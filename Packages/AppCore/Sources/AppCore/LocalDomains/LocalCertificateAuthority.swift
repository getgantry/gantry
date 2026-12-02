import Foundation
import CryptoKit
import Security
import os
import NIOSSL
import X509

/// The certificate of the local domains feature: the CA certificate, and one
/// server certificate for `*.gantry.localhost` and `gantry.localhost` with its
/// key. The private key of the CA is not kept: it signs the server certificate
/// once and is then discarded.
public struct LocalCertificate: Sendable {
    public var authority: Certificate
    public var leaf: Certificate
    public var leafKey: P256.Signing.PrivateKey

    public init(authority: Certificate, leaf: Certificate, leafKey: P256.Signing.PrivateKey) {
        self.authority = authority
        self.leaf = leaf
        self.leafKey = leafKey
    }
}

/// Where the certificate lives, and the trust calls. The app uses
/// ``KeychainLocalCertificateStore``; tests use an in-memory store.
public protocol LocalCertificateStore: Sendable {
    /// The stored certificate, or nil when there is none (or only part of one).
    func load() throws -> LocalCertificate?
    /// Stores the certificate and replaces an earlier one.
    func save(_ certificate: LocalCertificate) throws
    /// Asks macOS to trust the CA certificate. This shows the system dialog.
    func trust(_ authority: Certificate) throws
    /// True when the CA certificate has trust settings of this user.
    func hasTrustSettings(_ authority: Certificate) -> Bool
    /// Removes the trust settings, the certificates and the key.
    func remove() throws
    /// Anchors for the trust check: nil means the trust store of macOS.
    func evaluationAnchors() -> [Certificate]?
}

extension LocalCertificateStore {
    public func evaluationAnchors() -> [Certificate]? { nil }
}

public enum LocalCertificateError: Error, LocalizedError, Equatable {
    case keychain(OSStatus)
    case trustCancelled
    case notTrusted

    public var errorDescription: String? {
        switch self {
        case .keychain(let status):
            let text = SecCopyErrorMessageString(status, nil) as String? ?? "\(status)"
            return String(localized: "Keychain error: \(text)", bundle: .module)
        case .trustCancelled:
            return String(localized: "The certificate is not trusted. You cancelled the dialog.", bundle: .module)
        case .notTrusted:
            return String(localized: "macOS does not trust the certificate.", bundle: .module)
        }
    }
}

/// The CA key exists only while it signs the one wildcard certificate, so
/// nobody can sign more certificates with the trusted CA. The name
/// constraint limits it to `gantry.localhost`. Renewal needs a new CA and a
/// new trust approval.
public final class LocalCertificateAuthority: Sendable {
    public static let commonName = "Gantry Local Domains CA"
    /// Apple accepts at most 825 days for a TLS server certificate.
    static let leafLifetime: TimeInterval = 824 * 86_400

    private let store: any LocalCertificateStore
    private let state = OSAllocatedUnfairLock<LocalCertificate?>(initialState: nil)

    public init(store: any LocalCertificateStore) {
        self.store = store
    }

    /// The stored certificate, without making one.
    public func existingCertificate() throws -> LocalCertificate? {
        if let current = state.withLock({ $0 }) { return current }
        let loaded = try store.load()
        state.withLock { $0 = loaded }
        return loaded
    }

    /// The certificate; makes and stores one when there is none.
    @discardableResult
    public func ensureCertificate(now: Date = .now) throws -> LocalCertificate {
        if let current = try existingCertificate() { return current }
        let made = try Self.issue(now: now)
        try store.save(made)
        state.withLock { $0 = made }
        return made
    }

    /// Asks macOS to trust the CA (system dialog), then checks the trust. An
    /// expired certificate is replaced first by a new CA.
    public func trust(now: Date = .now) throws {
        if let current = try existingCertificate(), current.leaf.notValidAfter <= now {
            try remove()
        }
        let current = try ensureCertificate(now: now)
        try store.trust(current.authority)
        guard isTrusted() else { throw LocalCertificateError.notTrusted }
    }

    /// True when macOS accepts the server certificate for a name in the zone.
    public func isTrusted() -> Bool {
        guard let current = try? existingCertificate(), store.hasTrustSettings(current.authority) else { return false }
        let host = "probe.\(LocalDomainName.zone)"
        return Self.evaluate(leaf: current.leaf, ca: current.authority, host: host, anchors: store.evaluationAnchors())
    }

    /// Removes the certificate from the Keychain.
    public func remove() throws {
        try store.remove()
        state.withLock { $0 = nil }
    }

    /// A TLS server context with the wildcard certificate and the CA.
    public func makeServerContext() throws -> NIOSSLContext {
        let current = try ensureCertificate()
        let configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try Self.chain(current),
            privateKey: .privateKey(try Self.nioKey(current.leafKey))
        )
        return try NIOSSLContext(configuration: configuration)
    }

    /// Makes a CA and the wildcard server certificate. The CA key is a local
    /// value: it goes away when this function returns.
    static func issue(now: Date) throws -> LocalCertificate {
        let caKey = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let authority = try makeCACertificate(key: caKey, now: now)
        let leafKey = P256.Signing.PrivateKey()
        let leaf = try makeLeafCertificate(
            names: ["*.\(LocalDomainName.zone)", LocalDomainName.zone],
            key: leafKey, caKey: caKey, ca: authority, now: now
        )
        return LocalCertificate(authority: authority, leaf: leaf, leafKey: leafKey)
    }

    // MARK: - Certificates

    static func caName() throws -> DistinguishedName {
        try DistinguishedName {
            CommonName(commonName)
            OrganizationName("Gantry")
        }
    }

    static func makeCACertificate(key: Certificate.PrivateKey, now: Date) throws -> Certificate {
        let name = try caName()
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.isCertificateAuthority(maxPathLength: 0))
            Critical(KeyUsage(keyCertSign: true, cRLSign: true))
            Critical(NameConstraints(permittedDNSDomains: [LocalDomainName.zone]))
            SubjectKeyIdentifier(hash: key.publicKey)
        }
        return try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: key.publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(leafLifetime + 2 * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: key
        )
    }

    static func makeLeafCertificate(
        names: [String], key: P256.Signing.PrivateKey, caKey: Certificate.PrivateKey, ca: Certificate, now: Date
    ) throws -> Certificate {
        let publicKey = Certificate.PublicKey(key.publicKey)
        let authority = SubjectKeyIdentifier(hash: caKey.publicKey).keyIdentifier
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.notCertificateAuthority)
            Critical(KeyUsage(digitalSignature: true))
            try ExtendedKeyUsage([.serverAuth])
            SubjectAlternativeNames(names.map { .dnsName($0) })
            AuthorityKeyIdentifier(keyIdentifier: authority)
            SubjectKeyIdentifier(hash: publicKey)
        }
        let start = now.addingTimeInterval(-3600)
        return try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: publicKey,
            notValidBefore: start,
            notValidAfter: start.addingTimeInterval(leafLifetime),
            issuer: ca.subject,
            subject: try DistinguishedName { CommonName(names.first ?? LocalDomainName.zone) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: caKey
        )
    }

    static func der(_ certificate: Certificate) throws -> [UInt8] {
        try certificate.serializeAsPEM().derBytes
    }

    static func chain(_ current: LocalCertificate) throws -> [NIOSSLCertificateSource] {
        [
            .certificate(try NIOSSLCertificate(bytes: try der(current.leaf), format: .der)),
            .certificate(try NIOSSLCertificate(bytes: try der(current.authority), format: .der))
        ]
    }

    static func nioKey(_ key: P256.Signing.PrivateKey) throws -> NIOSSLPrivateKey {
        try NIOSSLPrivateKey(bytes: Array(key.derRepresentation), format: .der)
    }

    /// Evaluates a leaf with the SSL policy and the system trust store only.
    static func evaluate(leaf: Certificate, ca: Certificate, host: String, anchors: [Certificate]? = nil) -> Bool {
        guard let leafRef = try? secCertificate(leaf), let caRef = try? secCertificate(ca) else { return false }
        var trust: SecTrust?
        let policy = SecPolicyCreateSSL(true, host as CFString)
        guard SecTrustCreateWithCertificates([leafRef, caRef] as CFArray, policy, &trust) == errSecSuccess,
              let trust else { return false }
        if let anchors {
            let refs = anchors.compactMap { try? secCertificate($0) }
            SecTrustSetAnchorCertificates(trust, refs as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
        }
        return SecTrustEvaluateWithError(trust, nil)
    }

    static func secCertificate(_ certificate: Certificate) throws -> SecCertificate {
        guard let ref = SecCertificateCreateWithData(nil, Data(try der(certificate)) as CFData) else {
            throw LocalCertificateError.keychain(errSecDecode)
        }
        return ref
    }
}

/// The certificate in the login Keychain: the CA certificate as a
/// certificate item, and the server certificate with its key as one password
/// item. Both are labelled "Gantry Local Domains CA".
public struct KeychainLocalCertificateStore: LocalCertificateStore {
    static let service = "com.andrewkomkov.Gantry.local-domains"
    static let account = "server-certificate"
    static let label = LocalCertificateAuthority.commonName

    public init() {}

    public func load() throws -> LocalCertificate? {
        guard let ref = copyCertificate(), let authority = try? Certificate(ref),
              let data = copyLeafData(),
              let fields = try? PropertyListDecoder().decode(StoredLeaf.self, from: data),
              let leaf = try? Certificate(derEncoded: Array(fields.certificate)),
              let key = try? P256.Signing.PrivateKey(rawRepresentation: fields.key),
              leaf.publicKey == Certificate.PublicKey(key.publicKey),
              leaf.issuer == authority.subject,
              authority.publicKey.isValidSignature(leaf.signature, for: leaf) else { return nil }
        return LocalCertificate(authority: authority, leaf: leaf, leafKey: key)
    }

    public func save(_ certificate: LocalCertificate) throws {
        if let old = copyCertificate() { deleteCertificate(old) }
        deleteLeaf()
        let ref = try LocalCertificateAuthority.secCertificate(certificate.authority)
        var status = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: ref,
            kSecAttrLabel as String: Self.label
        ] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw LocalCertificateError.keychain(status) }
        let stored = StoredLeaf(
            certificate: Data(try LocalCertificateAuthority.der(certificate.leaf)),
            key: certificate.leafKey.rawRepresentation
        )
        var add = leafQuery()
        add[kSecValueData as String] = try PropertyListEncoder().encode(stored)
        add[kSecAttrLabel as String] = Self.label
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw LocalCertificateError.keychain(status) }
    }

    public func trust(_ authority: Certificate) throws {
        let ref = try LocalCertificateAuthority.secCertificate(authority)
        let settings: [[String: Any]] = [[
            kSecTrustSettingsPolicy as String: SecPolicyCreateSSL(true, nil),
            kSecTrustSettingsResult as String: SecTrustSettingsResult.trustRoot.rawValue
        ]]
        // macOS shows its own authorization dialog for this call.
        let status = SecTrustSettingsSetTrustSettings(ref, .user, settings as CFArray)
        if status == errAuthorizationCanceled || status == errSecUserCanceled { throw LocalCertificateError.trustCancelled }
        guard status == errSecSuccess else { throw LocalCertificateError.keychain(status) }
    }

    public func hasTrustSettings(_ authority: Certificate) -> Bool {
        guard let ref = try? LocalCertificateAuthority.secCertificate(authority) else { return false }
        var settings: CFArray?
        return SecTrustSettingsCopyTrustSettings(ref, .user, &settings) == errSecSuccess
    }

    public func remove() throws {
        if let ref = copyCertificate() {
            let status = SecTrustSettingsRemoveTrustSettings(ref, .user)
            if status == errAuthorizationCanceled || status == errSecUserCanceled { throw LocalCertificateError.trustCancelled }
            deleteCertificate(ref)
        }
        deleteLeaf()
    }

    private struct StoredLeaf: Codable {
        var certificate: Data
        var key: Data
    }

    private func leafQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
    }

    private func copyLeafData() -> Data? {
        var query = leafQuery()
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private func deleteLeaf() {
        SecItemDelete(leafQuery() as CFDictionary)
    }

    private func copyCertificate() -> SecCertificate? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: Self.label,
            kSecReturnRef as String: true
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let item, CFGetTypeID(item) == SecCertificateGetTypeID() else { return nil }
        return (item as! SecCertificate)
    }

    private func deleteCertificate(_ ref: SecCertificate) {
        SecItemDelete([kSecClass as String: kSecClassCertificate, kSecValueRef as String: ref] as CFDictionary)
    }
}

/// A store in memory, for tests and previews. `trustAnswer` is what the fake
/// trust dialog answers.
public final class InMemoryLocalCertificateStore: LocalCertificateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var current: LocalCertificate?
    private var trustedSerials: Set<Certificate.SerialNumber> = []
    public var trustAnswer = true
    public private(set) var saveCount = 0

    public init() {}

    public func load() throws -> LocalCertificate? { lock.withLock { current } }

    public func save(_ certificate: LocalCertificate) throws {
        lock.withLock {
            current = certificate
            saveCount += 1
        }
    }

    public func trust(_ authority: Certificate) throws {
        guard lock.withLock({ trustAnswer }) else { throw LocalCertificateError.trustCancelled }
        lock.withLock { _ = trustedSerials.insert(authority.serialNumber) }
    }

    public func hasTrustSettings(_ authority: Certificate) -> Bool {
        lock.withLock { trustedSerials.contains(authority.serialNumber) }
    }

    public func evaluationAnchors() -> [Certificate]? {
        lock.withLock { current.map { trustedSerials.contains($0.authority.serialNumber) ? [$0.authority] : [] } ?? [] }
    }

    public func remove() throws {
        lock.withLock {
            current = nil
            trustedSerials = []
        }
    }
}
