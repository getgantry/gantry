import Foundation
import DockerKit

/// What step 1 can do with a host candidate.
public enum HostCandidateState: Hashable, Sendable {
    case new
    /// A Gantry host with this name already uses the same engine.
    case alreadyAdded(String)
    /// Gantry cannot connect to this endpoint.
    case unsupported(String)

    public var isNew: Bool { self == .new }
}

/// Turns host candidates into Gantry hosts and skips the ones that a
/// Gantry host already has.
public enum MigrationHostPlan {
    public static func state(
        of candidate: HostCandidate, existing: [DockerHost], defaultLocalSocket: String?
    ) -> HostCandidateState {
        switch candidate.endpoint {
        case .unsupported(let text):
            return .unsupported(String(localized: "Gantry cannot connect to \(text). Use a Unix socket or SSH.", bundle: .module))
        case .socket(let path):
            let match = existing.first { host in
                guard let own = socketPath(of: host, defaultLocalSocket: defaultLocalSocket) else { return false }
                return MigrationPaths.same(own, path)
            }
            return match.map { .alreadyAdded($0.name) } ?? .new
        case .ssh(let endpoint):
            let match = existing.first { host in
                guard case .ssh(let other) = host.kind else { return false }
                return sameSSH(endpoint, other)
            }
            return match.map { .alreadyAdded($0.name) } ?? .new
        }
    }

    /// The socket of a local host. The Local host without an override uses
    /// the socket that Gantry finds at launch.
    static func socketPath(of host: DockerHost, defaultLocalSocket: String?) -> String? {
        guard host.isLocal else { return nil }
        return host.socketPathOverride ?? defaultLocalSocket
    }

    /// An empty user means "the user of ssh_config", so it matches any user.
    static func sameSSH(_ a: SSHEndpoint, _ b: SSHEndpoint) -> Bool {
        guard a.host.caseInsensitiveCompare(b.host) == .orderedSame, a.port == b.port else { return false }
        return a.username.isEmpty || b.username.isEmpty || a.username == b.username
    }

    /// The Gantry host for a candidate; nil for an unsupported endpoint.
    public static func host(for candidate: HostCandidate) -> DockerHost? {
        switch candidate.endpoint {
        case .socket(let path):
            DockerHost(name: candidate.name, kind: .local, socketPathOverride: path)
        case .ssh(let endpoint):
            DockerHost(name: candidate.name, kind: .ssh(endpoint))
        case .unsupported:
            nil
        }
    }

    /// The hosts to add for the selected candidates. A candidate that the
    /// list already has, or that an earlier candidate added, is skipped.
    public static func hostsToAdd(
        _ selected: [HostCandidate], existing: [DockerHost], defaultLocalSocket: String?
    ) -> [DockerHost] {
        var hosts = existing
        var added: [DockerHost] = []
        for candidate in selected where state(of: candidate, existing: hosts, defaultLocalSocket: defaultLocalSocket).isNew {
            guard let host = host(for: candidate) else { continue }
            hosts.append(host)
            added.append(host)
        }
        return added
    }

    /// The socket that the default Local host uses on this Mac.
    public static func liveDefaultLocalSocket() -> String? {
        DockerSocketDiscovery.discover()
    }
}
