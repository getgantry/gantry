import Foundation
import CryptoKit
import Testing
import NIOCore
import NIOPosix
import NIOSSL
import X509
@testable import AppCore

@Suite("Local certificate authority")
struct LocalCertificateAuthorityTests {
    @Test func noCertificateUntilAsked() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        #expect(try authority.existingCertificate() == nil)
        #expect(!authority.isTrusted())
        #expect(store.saveCount == 0)
    }

    @Test func caHasConstraints() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        let ca = try authority.ensureCertificate().authority
        _ = try authority.ensureCertificate()
        #expect(store.saveCount == 1)
        let extensions = ca.extensions
        #expect(try extensions.basicConstraints == .isCertificateAuthority(maxPathLength: 0))
        #expect(extensions[oid: .X509ExtensionID.basicConstraints]?.critical == true)
        let constraints = try #require(try extensions.nameConstraints)
        #expect(Array(constraints.permittedDNSDomains) == ["gantry.localhost"])
        #expect(extensions[oid: .X509ExtensionID.nameConstraints]?.critical == true)
        #expect(ca.subject == ca.issuer)
    }

    @Test func oneWildcardLeafCoversTheZone() throws {
        let made = try LocalCertificateAuthority(store: InMemoryLocalCertificateStore()).ensureCertificate()
        let names = try #require(try made.leaf.extensions.subjectAlternativeNames)
        #expect(Array(names) == [.dnsName("*.gantry.localhost"), .dnsName("gantry.localhost")])
        #expect(try made.leaf.extensions.basicConstraints == .notCertificateAuthority)
        #expect(made.leaf.issuer == made.authority.subject)
        #expect(made.authority.publicKey.isValidSignature(made.leaf.signature, for: made.leaf))
        #expect(made.leaf.publicKey == Certificate.PublicKey(made.leafKey.publicKey))
        // Apple accepts at most 825 days for a TLS server certificate.
        let days = made.leaf.notValidAfter.timeIntervalSince(made.leaf.notValidBefore) / 86_400
        #expect(days <= 825)
        #expect(made.authority.notValidAfter >= made.leaf.notValidAfter)
        let anchors = [made.authority]
        for host in ["web.gantry.localhost", "api-shop.gantry.localhost", "gantry.localhost"] {
            #expect(LocalCertificateAuthority.evaluate(leaf: made.leaf, ca: made.authority, host: host, anchors: anchors))
        }
        // The wildcard covers one label only.
        #expect(!LocalCertificateAuthority.evaluate(leaf: made.leaf, ca: made.authority, host: "a.b.gantry.localhost", anchors: anchors))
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
        #expect(try authority.existingCertificate() == nil)
        #expect(!authority.isTrusted())
    }

    @Test func expiredCertificateIsReplacedByANewCA() throws {
        let store = InMemoryLocalCertificateStore()
        let authority = LocalCertificateAuthority(store: store)
        let old = try authority.ensureCertificate(now: .now.addingTimeInterval(-900 * 86_400))
        try store.trust(old.authority)
        // The old leaf has expired, so macOS does not accept it.
        #expect(!authority.isTrusted())
        try authority.trust()
        let new = try #require(try authority.existingCertificate())
        #expect(new.authority.serialNumber != old.authority.serialNumber)
        #expect(store.saveCount == 2)
        #expect(authority.isTrusted())
    }

    @Test func nameConstraintRejectsOtherSites() throws {
        let caKey = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let ca = try LocalCertificateAuthority.makeCACertificate(key: caKey, now: .now)
        let good = try LocalCertificateAuthority.makeLeafCertificate(names: ["*.gantry.localhost"], key: .init(), caKey: caKey, ca: ca, now: .now)
        #expect(LocalCertificateAuthority.evaluate(leaf: good, ca: ca, host: "web.gantry.localhost", anchors: [ca]))
        // A leaf for another site, signed by the same CA key, must fail.
        let evil = try LocalCertificateAuthority.makeLeafCertificate(names: ["example.com"], key: .init(), caKey: caKey, ca: ca, now: .now)
        #expect(!LocalCertificateAuthority.evaluate(leaf: evil, ca: ca, host: "example.com", anchors: [ca]))
    }

    @Test(.timeLimit(.minutes(1))) func proxyServesTLSWithTheLeafOfTheName() async throws {
        let authority = LocalCertificateAuthority(store: InMemoryLocalCertificateStore())
        let ca = try authority.ensureCertificate().authority
        let context = try authority.makeServerContext()
        let proxy = try await LocalDomainProxy.start(port: 0, tls: context) { _ in nil }
        defer { proxy.stop() }

        var client = TLSConfiguration.makeClientConfiguration()
        client.trustRoots = .certificates([try NIOSSLCertificate(bytes: try LocalCertificateAuthority.der(ca), format: .der)])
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
