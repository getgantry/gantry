import Foundation
import os
import Testing
import NIOCore
import NIOPosix
@testable import AppCore

/// A tiny upstream on a free loopback port. It answers a request with its
/// `Host` header and switches to echo after an `Upgrade` request.
private final class TestUpstream: Sendable {
    let server: NIOAsyncChannel<NIOAsyncChannel<ByteBuffer, ByteBuffer>, Never>
    let task: Task<Void, Never>
    var port: Int { server.channel.localAddress?.port ?? 0 }

    init() async throws {
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }
        self.server = server
        task = Task {
            _ = try? await server.executeThenClose { inbound in
                await withDiscardingTaskGroup { group in
                    do {
                        for try await connection in inbound {
                            group.addTask { try? await Self.serve(connection) }
                        }
                    } catch {
                        // The test closed the upstream listener.
                    }
                }
            }
        }
    }

    static func serve(_ connection: NIOAsyncChannel<ByteBuffer, ByteBuffer>) async throws {
        try await connection.executeThenClose { inbound, outbound in
            var text = ""
            var upgraded = false
            for try await buffer in inbound {
                if upgraded {
                    try await outbound.write(buffer)
                    continue
                }
                text += String(buffer: buffer)
                guard text.contains("\r\n\r\n") else { continue }
                if text.lowercased().contains("upgrade: websocket") {
                    upgraded = true
                    try await outbound.write(ByteBuffer(string: "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"))
                    continue
                }
                let host = text.split(separator: "\r\n").first { $0.lowercased().hasPrefix("host:") } ?? ""
                let body = "upstream saw \(host)"
                try await outbound.write(ByteBuffer(string: "HTTP/1.1 200 OK\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"))
                return
            }
        }
    }

    func stop() {
        task.cancel()
        server.channel.close(promise: nil)
    }
}

/// Sends raw bytes to the proxy and reads until the peer closes or `until`
/// shows up in the answer.
private func exchange(port: Int, send: [String], until marker: String? = nil) async throws -> String {
    let client = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
        .connect(host: "127.0.0.1", port: port) { channel in
            channel.eventLoop.makeCompletedFuture {
                try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
            }
        }
    return try await client.executeThenClose { inbound, outbound in
        var answer = ""
        var pending = send
        try await outbound.write(ByteBuffer(string: pending.removeFirst()))
        for try await buffer in inbound {
            answer += String(buffer: buffer)
            if answer.contains("\r\n\r\n"), !pending.isEmpty {
                try await outbound.write(ByteBuffer(string: pending.removeFirst()))
            }
            if let marker, answer.contains(marker) { break }
        }
        return answer
    }
}

@Suite("Local domain proxy", .timeLimit(.minutes(1)))
struct LocalDomainProxyTests {
    @Test func bindRules() {
        #expect(LocalDomainProxy.bindHosts(port: 80) == ["::"])
        #expect(LocalDomainProxy.bindHosts(port: 443) == ["::"])
        #expect(LocalDomainProxy.bindHosts(port: 8080) == ["127.0.0.1", "::1"])
        #expect(LocalDomainProxy.bindHosts(port: 0) == ["127.0.0.1"])
    }

    @Test func loopbackPeers() {
        #expect(LocalDomainProxy.isLoopback("127.0.0.1"))
        #expect(LocalDomainProxy.isLoopback("127.1.2.3"))
        #expect(LocalDomainProxy.isLoopback("::1"))
        #expect(LocalDomainProxy.isLoopback("::FFFF:127.0.0.1"))
        #expect(!LocalDomainProxy.isLoopback("192.168.1.20"))
        #expect(!LocalDomainProxy.isLoopback("::ffff:10.0.0.1"))
        #expect(!LocalDomainProxy.isLoopback("fe80::1"))
        #expect(!LocalDomainProxy.isLoopback(nil))
    }

    @Test func routesByHostHeader() async throws {
        let upstream = try await TestUpstream()
        defer { upstream.stop() }
        let target = LocalDomainUpstream(host: "127.0.0.1", port: upstream.port)
        let proxy = try await LocalDomainProxy.start(port: 0) { host in
            LocalDomainName.normalizeHostHeader(host) == "web.gantry.localhost" ? target : nil
        }
        defer { proxy.stop() }

        let ok = try await exchange(port: proxy.port, send: ["GET / HTTP/1.1\r\nHost: Web.gantry.localhost:80\r\n\r\n"])
        #expect(ok.hasPrefix("HTTP/1.1 200 OK"))
        // The Host header reaches the upstream unchanged.
        #expect(ok.contains("upstream saw Host: Web.gantry.localhost:80"))

        let missing = try await exchange(port: proxy.port, send: ["GET / HTTP/1.1\r\nHost: other.gantry.localhost\r\n\r\n"])
        #expect(missing.hasPrefix("HTTP/1.1 404 Not Found"))
        #expect(missing.contains("other.gantry.localhost"))

        let noHost = try await exchange(port: proxy.port, send: ["GET / HTTP/1.0\r\n\r\n"])
        #expect(noHost.hasPrefix("HTTP/1.1 400 Bad Request"))
    }

    @Test func deadUpstreamGives502() async throws {
        // Take a free port and close it again, so nothing listens there.
        let free = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0).get()
        let port = free.localAddress?.port ?? 1
        try await free.close()
        let proxy = try await LocalDomainProxy.start(port: 0) { _ in LocalDomainUpstream(host: "127.0.0.1", port: port) }
        defer { proxy.stop() }
        let answer = try await exchange(port: proxy.port, send: ["GET / HTTP/1.1\r\nHost: web.gantry.localhost\r\n\r\n"])
        #expect(answer.hasPrefix("HTTP/1.1 502 Bad Gateway"))
    }

    @Test func deadUpstreamIsResolvedAgain() async throws {
        let free = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0).get()
        let deadPort = free.localAddress?.port ?? 1
        try await free.close()
        let upstream = try await TestUpstream()
        defer { upstream.stop() }
        let live = LocalDomainUpstream(host: "127.0.0.1", port: upstream.port)
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let proxy = try await LocalDomainProxy.start(
            port: 0,
            lookup: { _ in LocalDomainUpstream(host: "127.0.0.1", port: deadPort) },
            reresolve: { host in
                asked.withLock { $0.append(host) }
                return live
            }
        )
        defer { proxy.stop() }
        let answer = try await exchange(port: proxy.port, send: ["GET / HTTP/1.1\r\nHost: web.gantry.localhost\r\n\r\n"])
        #expect(answer.hasPrefix("HTTP/1.1 200 OK"))
        #expect(asked.withLock { $0 } == ["web.gantry.localhost"])
    }

    @Test func sameUpstreamAfterResolveGives502() async throws {
        let free = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .bind(host: "127.0.0.1", port: 0).get()
        let dead = LocalDomainUpstream(host: "127.0.0.1", port: free.localAddress?.port ?? 1)
        try await free.close()
        let proxy = try await LocalDomainProxy.start(port: 0, lookup: { _ in dead }, reresolve: { _ in dead })
        defer { proxy.stop() }
        let answer = try await exchange(port: proxy.port, send: ["GET / HTTP/1.1\r\nHost: web.gantry.localhost\r\n\r\n"])
        #expect(answer.hasPrefix("HTTP/1.1 502 Bad Gateway"))
    }

    @Test func upgradePassesThrough() async throws {
        let upstream = try await TestUpstream()
        defer { upstream.stop() }
        let target = LocalDomainUpstream(host: "127.0.0.1", port: upstream.port)
        let proxy = try await LocalDomainProxy.start(port: 0) { _ in target }
        defer { proxy.stop() }
        let request = "GET /ws HTTP/1.1\r\nHost: web.gantry.localhost\r\nConnection: Upgrade\r\nUpgrade: websocket\r\n\r\n"
        let answer = try await exchange(port: proxy.port, send: [request, "frame-after-upgrade"], until: "frame-after-upgrade")
        #expect(answer.hasPrefix("HTTP/1.1 101 Switching Protocols"))
        #expect(answer.hasSuffix("frame-after-upgrade"))
    }

    @Test func oversizedHeadGives431() async throws {
        let proxy = try await LocalDomainProxy.start(port: 0) { _ in nil }
        defer { proxy.stop() }
        let big = "GET / HTTP/1.1\r\nX: " + String(repeating: "a", count: 70_000) + "\r\n\r\n"
        let answer = try await exchange(port: proxy.port, send: [big])
        #expect(answer.hasPrefix("HTTP/1.1 431"))
    }
}
