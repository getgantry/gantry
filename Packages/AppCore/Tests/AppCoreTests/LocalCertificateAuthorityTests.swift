import Foundation
import Testing
import NIOCore
import NIOPosix
import NIOSSL
import X509
@testable import AppCore

@Suite("Local certificate authority")
struct LocalCertificateAuthorityTests {
    @Test func noCAUntilAsked() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        #expect(try authority.existingCA() == nil)
        #expect(!authority.isTrusted())
        #expect(store.createCount == 0)
    }

    @Test func caHasConstraints() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        let ca = try authority.ensureCA()
        _ = try authority.ensureCA()
        #expect(store.createCount == 1)
        let extensions = ca.certificate.extensions
        #expect(try extensions.basicConstraints == .isCertificateAuthority(maxPathLength: 0))
        #expect(extensions[oid: .X509ExtensionID.basicConstraints]?.critical == true)
        let constraints = try #require(try extensions.nameConstraints)
        #expect(Array(constraints.permittedDNSDomains) == ["gantry.localhost"])
        #expect(extensions[oid: .X509ExtensionID.nameConstraints]?.critical == true)
        #expect(ca.certificate.subject == ca.certificate.issuer)
    }

    @Test func leafHasOnlyTheRequestedName() throws {
        let authority = LocalCertificateAuthority(store: InMemoryLocalCertificateStore())
        let ca = try authority.ensureCA()
        let leaf = try authority.leaf(for: "API.Shop.gantry.localhost")
        let names = try #require(try leaf.certificate.extensions.subjectAlternativeNames)
        #expect(Array(names) == [.dnsName("api.shop.gantry.localhost")])
        #expect(try leaf.certificate.extensions.basicConstraints == .notCertificateAuthority)
        #expect(leaf.certificate.issuer == ca.certificate.subject)
        #expect(ca.certificate.publicKey.isValidSignature(leaf.certificate.signature, for: leaf.certificate))
        // The same name gives the same leaf.
        #expect(try authority.leaf(for: "api.shop.gantry.localhost").certificate == leaf.certificate)
    }

    @Test func trustFollowsTheDialog() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        store.trustAnswer = false
        #expect(throws: LocalCertificateError.trustCancelled) { try authority.trust() }
        #expect(!authority.isTrusted())
        store.trustAnswer = true
        try authority.trust()
        #expect(authority.isTrusted())
        try authority.remove()
        #expect(try authority.existingCA() == nil)
        #expect(!authority.isTrusted())
    }

    @Test func nameConstraintRejectsOtherSites() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        let ca = try authority.ensureCA()
        let good = try authority.leaf(for: "web.gantry.localhost")
        #expect(LocalCertificateAuthority.evaluate(leaf: good.certificate, ca: ca.certificate, host: "web.gantry.localhost", anchors: [ca.certificate]))
        // A leaf for another site, signed by the same key, must fail.
        let evil = try LocalCertificateAuthority.makeLeafCertificate(host: "example.com", key: .init(), ca: ca, now: .now)
        #expect(!LocalCertificateAuthority.evaluate(leaf: evil, ca: ca.certificate, host: "example.com", anchors: [ca.certificate]))
    }

    @Test(.timeLimit(.minutes(1))) func proxyServesTLSWithTheLeafOfTheName() async throws {
        let authority = LocalCertificateAuthority(store: InMemoryLocalCertificateStore())
        let ca = try authority.ensureCA()
        let context = try authority.makeServerContext()
        let proxy = try await LocalDomainProxy.start(port: 0, tls: context) { _ in nil }
        defer { proxy.stop() }

        var client = TLSConfiguration.makeClientConfiguration()
        client.trustRoots = .certificates([try NIOSSLCertificate(bytes: try LocalCertificateAuthority.der(ca.certificate), format: .der)])
        let clientContext = try NIOSSLContext(configuration: client)
        let host = "web.gantry.localhost"
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connect(host: "127.0.0.1", port: proxy.port) { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(
                        try NIOSSLClientHandler(context: clientContext, serverHostname: host)
                    )
                    return try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel)
                }
            }
        let answer = try await channel.executeThenClose { inbound, outbound in
            try await outbound.write(ByteBuffer(string: "GET / HTTP/1.1\r\nHost: \(host)\r\n\r\n"))
            var text = ""
            do {
                for try await buffer in inbound { text += String(buffer: buffer) }
            } catch {
                // A TLS close without close_notify ends the read: keep the text.
            }
            return text
        }
        // The handshake passed hostname verification, and the proxy answered.
        #expect(answer.hasPrefix("HTTP/1.1 404 Not Found"))
    }
}
