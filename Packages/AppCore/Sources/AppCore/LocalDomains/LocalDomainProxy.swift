import Foundation
import NIOCore
import NIOPosix
import NIOSSL

/// The reverse proxy of the local domains feature. Each connection: read the
/// request head, find the route by its `Host` header, connect to the
/// upstream, send the head, then relay the bytes both ways unchanged. Thus
/// keep-alive and WebSocket upgrades pass through.
public final class LocalDomainProxy: Sendable {
    public typealias Lookup = @Sendable (String) -> LocalDomainUpstream?
    /// Called when the upstream of a `Host` header does not answer; a new
    /// upstream gets one more connect.
    public typealias Reresolve = @Sendable (String) async -> LocalDomainUpstream?
    typealias Connection = NIOAsyncChannel<ByteBuffer, ByteBuffer>
    typealias Server = NIOAsyncChannel<Connection, Never>

    /// The port the listener is bound to (useful when 0 was asked for).
    public let port: Int
    private let servers: [Server]
    private let task: Task<Void, Never>

    private init(port: Int, servers: [Server], task: Task<Void, Never>) {
        self.port = port
        self.servers = servers
        self.task = task
    }

    /// The addresses to bind. Below 1024 only the wildcard address works
    /// without root (checked on macOS 27), so the proxy binds `::` (dual
    /// stack) and refuses peers that are not loopback. Otherwise it binds
    /// loopback only. Port 0 (tests) binds `127.0.0.1` only.
    public static func bindHosts(port: Int) -> [String] {
        if port == 0 { return ["127.0.0.1"] }
        return port < 1024 ? ["::"] : ["127.0.0.1", "::1"]
    }

    /// True for `127.0.0.0/8`, `::1` and IPv4-mapped loopback.
    public static func isLoopback(_ ip: String?) -> Bool {
        guard var ip = ip?.lowercased() else { return false }
        if ip.hasPrefix("::ffff:") { ip.removeFirst(7) }
        return ip == "::1" || ip.hasPrefix("127.")
    }

    /// Opens the listener. `tls` turns it into an HTTPS listener.
    public static func start(
        port: Int, tls: NIOSSLContext? = nil, lookup: @escaping Lookup, reresolve: Reresolve? = nil
    ) async throws -> LocalDomainProxy {
        var servers: [Server] = []
        var lastError: Error?
        for host in bindHosts(port: port) {
            // Tests bind port 0: the second address would get another port.
            let wanted = servers.first?.channel.localAddress?.port ?? port
            do {
                servers.append(try await bind(host: host, port: wanted, tls: tls))
            } catch {
                lastError = error
                // A Mac without IPv6 has no ::1; any other failure (port in
                // use) stops the whole listener.
                let errno = (error as? IOError)?.errnoCode
                if errno != EADDRNOTAVAIL, errno != EAFNOSUPPORT {
                    for server in servers { try? await server.channel.close() }
                    servers = []
                    break
                }
            }
        }
        guard let first = servers.first else {
            throw LocalDomainProxyError.bind(port: port, reason: lastError.map(describe) ?? "")
        }
        let bound = first.channel.localAddress?.port ?? port
        let running = servers
        let task = Task<Void, Never> {
            await withDiscardingTaskGroup { group in
                for server in running {
                    group.addTask { await accept(server, lookup: lookup, reresolve: reresolve) }
                }
            }
        }
        return LocalDomainProxy(port: bound, servers: servers, task: task)
    }

    public func stop() {
        task.cancel()
        for server in servers { server.channel.close(promise: nil) }
    }

    private static func bind(host: String, port: Int, tls: NIOSSLContext?) async throws -> Server {
        try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .bind(host: host, port: port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    // Refuse other computers before any byte is read.
                    if !isLoopback(channel.remoteAddress?.ipAddress) {
                        channel.close(promise: nil)
                    } else if let tls {
                        try channel.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: tls))
                    }
                    return try Connection(wrappingChannelSynchronously: channel)
                }
            }
    }

    private static func accept(_ server: Server, lookup: @escaping Lookup, reresolve: Reresolve?) async {
        _ = try? await server.executeThenClose { inbound in
            await withDiscardingTaskGroup { group in
                do {
                    for try await connection in inbound {
                        guard isLoopback(connection.channel.remoteAddress?.ipAddress) else {
                            connection.channel.close(promise: nil)
                            continue
                        }
                        group.addTask { try? await handle(connection, lookup: lookup, reresolve: reresolve) }
                    }
                } catch {
                    // The listener closed: stop the open connections below.
                }
                group.cancelAll()
            }
        }
    }

    static func handle(_ connection: Connection, lookup: @escaping Lookup, reresolve: Reresolve? = nil) async throws {
        try await connection.executeThenClose { inbound, outbound in
            var iterator = inbound.makeAsyncIterator()
            var head = ByteBuffer()
            var parsed = LocalDomainRequestHead.Result.incomplete
            while parsed == .incomplete {
                guard var chunk = try await iterator.next() else { return }
                head.writeBuffer(&chunk)
                parsed = LocalDomainRequestHead.parse(head.readableBytesView)
            }
            let upstream: LocalDomainUpstream
            let hostHeader: String
            switch parsed {
            case .incomplete:
                return
            case .tooLarge:
                try await outbound.write(ByteBuffer(string: LocalDomainPages.tooLarge()))
                return
            case .complete(let host):
                guard let host else {
                    try await outbound.write(ByteBuffer(string: LocalDomainPages.noHost()))
                    return
                }
                guard let found = lookup(host) else {
                    try await outbound.write(ByteBuffer(string: LocalDomainPages.notFound(host)))
                    return
                }
                upstream = found
                hostHeader = host
            }

            let loop = connection.channel.eventLoop
            guard let remote = await connect(upstream, hostHeader: hostHeader, reresolve: reresolve, on: loop) else {
                try await outbound.write(ByteBuffer(string: LocalDomainPages.badGateway(upstream)))
                return
            }
            let client = connection.channel
            try await remote.executeThenClose { remoteInbound, remoteOutbound in
                try await remoteOutbound.write(head)
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        defer { client.close(promise: nil) }
                        for try await buffer in remoteInbound {
                            try await outbound.write(buffer)
                        }
                    }
                    // Client → upstream runs here: the iterator cannot move
                    // into a child task.
                    do {
                        while let buffer = try await iterator.next() {
                            try await remoteOutbound.write(buffer)
                        }
                    } catch {
                        // The client went away: finish the upstream side below.
                    }
                    remoteOutbound.finish()
                    try await group.waitForAll()
                }
            }
        }
    }

    private static func connect(
        _ upstream: LocalDomainUpstream, hostHeader: String, reresolve: Reresolve?, on loop: any EventLoop
    ) async -> Connection? {
        if let first = try? await connect(upstream, on: loop) { return first }
        guard let fresh = await reresolve?(hostHeader), fresh != upstream else { return nil }
        return try? await connect(fresh, on: loop)
    }

    private static func connect(_ upstream: LocalDomainUpstream, on loop: any EventLoop) async throws -> Connection {
        try await ClientBootstrap(group: loop)
            .connectTimeout(.seconds(5))
            .channelOption(.allowRemoteHalfClosure, value: true)
            .connect(host: upstream.host, port: upstream.port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try Connection(
                        wrappingChannelSynchronously: channel,
                        configuration: .init(isOutboundHalfClosureEnabled: true)
                    )
                }
            }
    }

    static func describe(_ error: Error) -> String {
        if let io = error as? IOError { return String(cString: strerror(io.errnoCode)) }
        return String(describing: error)
    }
}

public enum LocalDomainProxyError: Error, LocalizedError, Equatable {
    case bind(port: Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case .bind(let number, let reason):
            // A plain port number, without a group separator.
            let port = String(number)
            return reason.isEmpty
                ? String(localized: "Gantry cannot listen on port \(port).", bundle: .module)
                : String(localized: "Gantry cannot listen on port \(port): \(reason)", bundle: .module)
        }
    }
}

/// The error responses of the proxy.
enum LocalDomainPages {
    static func notFound(_ host: String) -> String {
        let name = LocalDomainName.normalizeHostHeader(host) ?? host
        return page(404, "Not Found",
                    title: String(localized: "No Container", bundle: .module),
                    message: String(localized: "No running container has the name \(name).", bundle: .module))
    }

    static func badGateway(_ upstream: LocalDomainUpstream) -> String {
        page(502, "Bad Gateway",
             title: String(localized: "Container Not Reachable", bundle: .module),
             message: String(localized: "Gantry cannot connect to the container at \(upstream.host):\(String(upstream.port)).", bundle: .module))
    }

    static func noHost() -> String {
        page(400, "Bad Request",
             title: String(localized: "Bad Request", bundle: .module),
             message: String(localized: "The request has no Host header.", bundle: .module))
    }

    static func tooLarge() -> String {
        page(431, "Request Header Fields Too Large",
             title: String(localized: "Request Too Large", bundle: .module),
             message: String(localized: "The request headers are larger than 64 KB.", bundle: .module))
    }

    private static func page(_ status: Int, _ reason: String, title: String, message: String) -> String {
        LocalDomainRequestHead.response(
            status: status, reason: reason,
            body: LocalDomainRequestHead.errorPage(title: title, message: message)
        )
    }
}
