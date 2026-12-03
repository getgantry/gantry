import Foundation
import DockerKit

/// Where the proxy sends the bytes of a local domain.
public struct LocalDomainUpstream: Hashable, Sendable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }
}

/// A container on a host, identified across all hosts.
public struct LocalDomainContainerKey: Hashable, Sendable {
    public var hostID: UUID
    public var containerID: String

    public init(hostID: UUID, containerID: String) {
        self.hostID = hostID
        self.containerID = containerID
    }
}

/// One running container as input of the routing table.
public struct LocalDomainCandidate: Sendable {
    public enum Source: Sendable, Hashable {
        /// apple/container: the container IP is routable from the Mac.
        case apple
        /// A Docker daemon on this Mac: published ports are on loopback.
        case localDocker
        /// A Docker daemon over SSH: reachable only through a port forward.
        case ssh
    }

    public var key: LocalDomainContainerKey
    public var source: Source
    public var name: String
    public var labels: [String: String]
    public var ports: [PortBinding]
    /// The container IP (Apple hosts), when known.
    public var containerIP: String?
    /// Active SSH forwards: published port on the remote host → local port.
    public var forwards: [Int: Int]

    public init(
        key: LocalDomainContainerKey, source: Source, name: String,
        labels: [String: String] = [:], ports: [PortBinding] = [],
        containerIP: String? = nil, forwards: [Int: Int] = [:]
    ) {
        self.key = key
        self.source = source
        self.name = name
        self.labels = labels
        self.ports = ports
        self.containerIP = containerIP
        self.forwards = forwards
    }
}

/// One name of the table.
public struct LocalDomainRoute: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case container, service }

    public var host: String
    public var key: LocalDomainContainerKey
    public var upstream: LocalDomainUpstream
    public var kind: Kind
}

/// All local domains, made by ``LocalDomainRouting/table(_:)``.
public struct LocalDomainRoutingTable: Sendable, Equatable {
    public private(set) var routes: [String: LocalDomainRoute] = [:]
    /// Container names that another container (on an earlier host) owns.
    public private(set) var conflicts: [LocalDomainContainerKey: String] = [:]

    public init() {}

    /// The route for a `Host` header value, or nil.
    public func route(forHostHeader value: String) -> LocalDomainRoute? {
        LocalDomainName.normalizeHostHeader(value).flatMap { routes[$0] }
    }

    /// The name to show for a container: its Compose service name when it owns
    /// it, else its container name.
    public func primaryHost(for key: LocalDomainContainerKey) -> String? {
        let owned = routes.values.filter { $0.key == key }
        return (owned.first { $0.kind == .service } ?? owned.first { $0.kind == .container })?.host
    }

    /// Every name a container owns, sorted.
    public func hosts(for key: LocalDomainContainerKey) -> [String] {
        routes.values.filter { $0.key == key }.map(\.host).sorted()
    }

    mutating func claim(_ route: LocalDomainRoute) -> Bool {
        guard routes[route.host] == nil else { return false }
        routes[route.host] = route
        return true
    }

    mutating func markConflict(_ key: LocalDomainContainerKey, host: String) {
        conflicts[key] = host
    }
}

public enum LocalDomainRouting {
    /// Label that selects the HTTP port of a container.
    public static let httpPortLabel = "gantry.http-port"

    /// Container ports of well-known services that do not speak plain HTTP,
    /// and TLS ports. Gantry does not pick them unless the label says so.
    public static let nonHTTPPorts: Set<Int> = [
        21, 22, 23, 25, 53, 110, 143, 389, 443, 465, 587, 636, 993, 995,
        1433, 1521, 2049, 3306, 3389, 4222, 5432, 5672, 6379, 6380, 7000, 7001,
        8443, 9042, 9092, 11211, 26257, 27017, 27018, 50051
    ]

    /// The routing table for the candidates. Earlier candidates win a name;
    /// the caller passes the hosts in the order of the host list.
    public static func table(_ candidates: [LocalDomainCandidate]) -> LocalDomainRoutingTable {
        // Stable order: host list order first, then the container name, so
        // the first replica of a service gets the service name.
        let ordered = candidates.enumerated().sorted { lhs, rhs in
            let l = hostRank(candidates, lhs.element.key.hostID)
            let r = hostRank(candidates, rhs.element.key.hostID)
            if l != r { return l < r }
            if lhs.element.name != rhs.element.name { return lhs.element.name < rhs.element.name }
            return lhs.offset < rhs.offset
        }.map(\.element)

        var table = LocalDomainRoutingTable()
        for candidate in ordered {
            guard let upstream = upstream(for: candidate) else { continue }
            if let project = candidate.labels["com.docker.compose.project"],
               let service = candidate.labels["com.docker.compose.service"],
               let host = LocalDomainName.serviceHost(service: service, project: project) {
                _ = table.claim(LocalDomainRoute(host: host, key: candidate.key, upstream: upstream, kind: .service))
            }
            if let host = LocalDomainName.containerHost(candidate.name) {
                let route = LocalDomainRoute(host: host, key: candidate.key, upstream: upstream, kind: .container)
                if !table.claim(route) { table.markConflict(candidate.key, host: host) }
            }
        }
        return table
    }

    private static func hostRank(_ candidates: [LocalDomainCandidate], _ hostID: UUID) -> Int {
        candidates.firstIndex { $0.key.hostID == hostID } ?? Int.max
    }

    /// The upstream of a container: the port of the `gantry.http-port` label
    /// first, else the lowest usable TCP port that is not a known non-HTTP port.
    public static func upstream(for candidate: LocalDomainCandidate) -> LocalDomainUpstream? {
        let tcp = candidate.ports.filter { $0.type.lowercased() == "tcp" }
        if let raw = candidate.labels[httpPortLabel],
           let wanted = Int(raw.trimmingCharacters(in: .whitespaces)), (1...65535).contains(wanted) {
            for binding in tcp where binding.privatePort == wanted {
                if let up = upstream(for: binding, in: candidate) { return up }
            }
            // An Apple container is reachable on any port of its IP.
            if candidate.source == .apple, let ip = usableIP(candidate.containerIP) {
                return LocalDomainUpstream(host: ip, port: wanted)
            }
            return nil
        }
        let usable = tcp
            .filter { !nonHTTPPorts.contains($0.privatePort) }
            .sorted { ($0.privatePort, $0.publicPort ?? 0) < ($1.privatePort, $1.publicPort ?? 0) }
        for binding in usable {
            if let up = upstream(for: binding, in: candidate) { return up }
        }
        return nil
    }

    static func upstream(for binding: PortBinding, in candidate: LocalDomainCandidate) -> LocalDomainUpstream? {
        switch candidate.source {
        case .apple:
            if let ip = usableIP(candidate.containerIP) {
                return LocalDomainUpstream(host: ip, port: binding.privatePort)
            }
            return published(binding)
        case .localDocker:
            return published(binding)
        case .ssh:
            guard let remote = binding.publicPort, let local = candidate.forwards[remote] else { return nil }
            return LocalDomainUpstream(host: "127.0.0.1", port: local)
        }
    }

    /// A published port on this Mac: a wildcard bind is reached on loopback.
    static func published(_ binding: PortBinding) -> LocalDomainUpstream? {
        guard let port = binding.publicPort, port > 0 else { return nil }
        let wildcards: Set<String> = ["", "0.0.0.0", "::", "[::]"]
        let bind = binding.ip ?? ""
        return LocalDomainUpstream(host: wildcards.contains(bind) ? "127.0.0.1" : bind, port: port)
    }

    static func usableIP(_ value: String?) -> String? {
        guard let value = value?.split(separator: "/").first.map(String.init)?
            .trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        return value
    }
}
