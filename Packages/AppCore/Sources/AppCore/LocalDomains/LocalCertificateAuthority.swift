import Foundation
import CryptoKit
import Security
import os
import NIOSSL
import X509

/// The CA of the local domains feature: its key and its certificate.
public struct LocalCA: Sendable {
    public var privateKey: Certificate.PrivateKey
    public var certificate: Certificate

    public init(privateKey: Certificate.PrivateKey, certificate: Certificate) {
        self.privateKey = privateKey
        self.certificate = certificate
    }
}

/// Where the CA lives, and the trust calls. The app uses
/// ``KeychainLocalCertificateStore``; tests use an in-memory store.
public protocol LocalCertificateStore: Sendable {
    /// The stored CA, or nil when there is none (or only half of one).
    func load() throws -> LocalCA?
    /// Makes a new key, gives it to `issue` for the certificate, stores both.
    func create(issue: (Certificate.PrivateKey) throws -> Certificate) throws -> LocalCA
    /// Asks macOS to trust the certificate. This shows the system dialog.
    func trust(_ certificate: Certificate) throws
    /// True when the certificate has trust settings of this user.
    func hasTrustSettings(_ certificate: Certificate) -> Bool
    /// Removes the trust settings, the certificate and the key.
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

/// Makes the CA on demand and the leaf certificates for each name. The CA
/// has a critical name constraint: it can sign only names under
/// `gantry.localhost`, so a trusted CA cannot sign other sites.
public final class LocalCertificateAuthority: Sendable {
    public static let commonName = "Gantry Local Domains CA"

    struct Leaf {
        var certificate: Certificate
        var key: P256.Signing.PrivateKey
    }

    private let store: any LocalCertificateStore
    private let state = OSAllocatedUnfairLock<(ca: LocalCA?, leaves: [String: Leaf])>(initialState: (nil, [:]))

    public init(store: any LocalCertificateStore) {
        self.store = store
    }

    /// The stored CA, without making one.
    public func existingCA() throws -> LocalCA? {
        if let ca = state.withLock({ $0.ca }) { return ca }
        let ca = try store.load()
        state.withLock { $0.ca = ca }
        return ca
    }

    /// The CA; makes and stores one when there is none.
    @discardableResult
    public func ensureCA(now: Date = .now) throws -> LocalCA {
        if let ca = try existingCA() { return ca }
        let ca = try store.create { key in try Self.makeCACertificate(key: key, now: now) }
        state.withLock { $0 = (ca, [:]) }
        return ca
    }

    /// Asks macOS to trust the CA (system dialog), then checks the trust.
    public func trust() throws {
        let ca = try ensureCA()
        try store.trust(ca.certificate)
        guard isTrusted() else { throw LocalCertificateError.notTrusted }
    }

    /// True when macOS accepts a leaf of this CA for a TLS server.
    public func isTrusted() -> Bool {
        guard let ca = try? existingCA(), store.hasTrustSettings(ca.certificate),
              let leaf = try? leaf(for: "probe.\(LocalDomainName.zone)") else { return false }
        return Self.evaluate(
            leaf: leaf.certificate, ca: ca.certificate,
            host: "probe.\(LocalDomainName.zone)", anchors: store.evaluationAnchors()
        )
    }

    /// Removes the CA from the Keychain and forgets the leaves.
    public func remove() throws {
        try store.remove()
        state.withLock { $0 = (nil, [:]) }
    }

    /// The leaf for one name, made once and kept in memory.
    func leaf(for host: String, now: Date = .now) throws -> Leaf {
        let name = host.lowercased()
        if let leaf = state.withLock({ $0.leaves[name] }) { return leaf }
        let ca = try ensureCA(now: now)
        let key = P256.Signing.PrivateKey()
        let certificate = try Self.makeLeafCertificate(host: name, key: key, ca: ca, now: now)
        let leaf = Leaf(certificate: certificate, key: key)
        state.withLock { $0.leaves[name] = leaf }
        return leaf
    }

    /// A TLS server context that selects the leaf by the server name of the
    /// client hello. Names outside the zone get the leaf of the zone itself.
    public func makeServerContext() throws -> NIOSSLContext {
        let ca = try ensureCA()
        let fallback = try leaf(for: LocalDomainName.zone)
        var configuration = TLSConfiguration.makeServerConfiguration(
            certificateChain: try Self.chain(fallback, ca),
            privateKey: .privateKey(try Self.nioKey(fallback.key))
        )
        configuration.sslContextCallback = { [self] values, promise in
            let requested = values.serverHostname.flatMap(LocalDomainName.normalizeHostHeader)
            guard let requested, requested.hasSuffix(".\(LocalDomainName.zone)") else {
                promise.succeed(.noChanges)
                return
            }
            // Signing can wait for the Keychain: keep it off the event loop.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let leaf = try self.leaf(for: requested)
                    var override = NIOSSLContextConfigurationOverride()
                    override.certificateChain = try Self.chain(leaf, ca)
                    override.privateKey = .privateKey(try Self.nioKey(leaf.key))
                    promise.succeed(override)
                } catch {
                    promise.fail(error)
                }
            }
        }
        return try NIOSSLContext(configuration: configuration)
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
            notValidAfter: now.addingTimeInterval(10 * 365 * 86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: key
        )
    }

    static func makeLeafCertificate(host: String, key: P256.Signing.PrivateKey, ca: LocalCA, now: Date) throws -> Certificate {
        let publicKey = Certificate.PublicKey(key.publicKey)
        let authority = SubjectKeyIdentifier(hash: ca.privateKey.publicKey).keyIdentifier
        let extensions = try Certificate.Extensions {
            Critical(BasicConstraints.notCertificateAuthority)
            Critical(KeyUsage(digitalSignature: true))
            try ExtendedKeyUsage([.serverAuth])
            SubjectAlternativeNames([.dnsName(host)])
            AuthorityKeyIdentifier(keyIdentifier: authority)
            SubjectKeyIdentifier(hash: publicKey)
        }
        // Apple accepts at most 825 days for a TLS leaf; leaves are made per
        // launch, so a short life is enough.
        return try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(90 * 86_400),
            issuer: ca.certificate.subject,
            subject: try DistinguishedName { CommonName(host) },
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: extensions,
            issuerPrivateKey: ca.privateKey
        )
    }

    static func der(_ certificate: Certificate) throws -> [UInt8] {
        try certificate.serializeAsPEM().derBytes
    }

    static func chain(_ leaf: Leaf, _ ca: LocalCA) throws -> [NIOSSLCertificateSource] {
        [
            .certificate(try NIOSSLCertificate(bytes: try der(leaf.certificate), format: .der)),
            .certificate(try NIOSSLCertificate(bytes: try der(ca.certificate), format: .der))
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

/// The CA in the login Keychain: a P-256 key that cannot leave the Keychain,
/// and the certificate, both labelled "Gantry Local Domains CA".
public struct KeychainLocalCertificateStore: LocalCertificateStore {
    static let keyTag = Data("com.andrewkomkov.Gantry.local-domains-ca".utf8)
    static let label = LocalCertificateAuthority.commonName

    public init() {}

    public func load() throws -> LocalCA? {
        guard let key = copyKey() else {
            // A certificate without its key is useless: remove it.
            if let certificate = copyCertificate() { deleteCertificate(certificate) }
            return nil
        }
        let privateKey = try Certificate.PrivateKey(key)
        guard let ref = copyCertificate(), let certificate = try? Certificate(ref),
              certificate.publicKey == privateKey.publicKey else { return nil }
        return LocalCA(privateKey: privateKey, certificate: certificate)
    }

    public func create(issue: (Certificate.PrivateKey) throws -> Certificate) throws -> LocalCA {
        let key = try copyKey() ?? makeKey()
        let privateKey = try Certificate.PrivateKey(key)
        let certificate = try issue(privateKey)
        if let old = copyCertificate() { deleteCertificate(old) }
        let ref = try LocalCertificateAuthority.secCertificate(certificate)
        let status = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: ref,
            kSecAttrLabel as String: Self.label
        ] as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw LocalCertificateError.keychain(status) }
        return LocalCA(privateKey: privateKey, certificate: certificate)
    }

    public func trust(_ certificate: Certificate) throws {
        let ref = try LocalCertificateAuthority.secCertificate(certificate)
        let settings: [[String: Any]] = [[
            kSecTrustSettingsPolicy as String: SecPolicyCreateSSL(true, nil),
            kSecTrustSettingsResult as String: SecTrustSettingsResult.trustRoot.rawValue
        ]]
        // macOS shows its own authorization dialog for this call.
        let status = SecTrustSettingsSetTrustSettings(ref, .user, settings as CFArray)
        if status == errAuthorizationCanceled || status == errSecUserCanceled { throw LocalCertificateError.trustCancelled }
        guard status == errSecSuccess else { throw LocalCertificateError.keychain(status) }
    }

    public func hasTrustSettings(_ certificate: Certificate) -> Bool {
        guard let ref = try? LocalCertificateAuthority.secCertificate(certificate) else { return false }
        var settings: CFArray?
        return SecTrustSettingsCopyTrustSettings(ref, .user, &settings) == errSecSuccess
    }

    public func remove() throws {
        if let ref = copyCertificate() {
            let status = SecTrustSettingsRemoveTrustSettings(ref, .user)
            if status == errAuthorizationCanceled || status == errSecUserCanceled { throw LocalCertificateError.trustCancelled }
            deleteCertificate(ref)
        }
        let status = SecItemDelete([
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Self.keyTag
        ] as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LocalCertificateError.keychain(status) }
    }

    private func makeKey() throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrLabel as String: Self.label,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: Self.keyTag,
                kSecAttrIsExtractable as String: false
            ]
        ]
        var error: Unmanaged<CFError>?
        // The proxy signs a leaf for each new name without a prompt, so the key
        // has no user-presence control. It cannot be exported, and the CA name
        // constraint limits it to gantry.localhost.
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let status = error.map { OSStatus(CFErrorGetCode($0.takeRetainedValue())) } ?? errSecParam
            throw LocalCertificateError.keychain(status)
        }
        return key
    }

    private func copyKey() -> SecKey? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Self.keyTag,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecReturnRef as String: true
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() else { return nil }
        return (item as! SecKey)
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

/// A store in memory, for tests and previews. `trusted` is what the fake
/// trust dialog answers.
public final class InMemoryLocalCertificateStore: LocalCertificateStore, @unchecked Sendable {
    private let lock = NSLock()
    private var ca: LocalCA?
    private var trustedSerials: Set<Certificate.SerialNumber> = []
    public var trustAnswer = true
    public private(set) var createCount = 0

    public init() {}

    public func load() throws -> LocalCA? { lock.withLock { ca } }

    public func create(issue: (Certificate.PrivateKey) throws -> Certificate) throws -> LocalCA {
        let key = Certificate.PrivateKey(P256.Signing.PrivateKey())
        let made = LocalCA(privateKey: key, certificate: try issue(key))
        lock.withLock {
            ca = made
            createCount += 1
        }
        return made
    }

    public func trust(_ certificate: Certificate) throws {
        guard lock.withLock({ trustAnswer }) else { throw LocalCertificateError.trustCancelled }
        lock.withLock { _ = trustedSerials.insert(certificate.serialNumber) }
    }

    public func hasTrustSettings(_ certificate: Certificate) -> Bool {
        lock.withLock { trustedSerials.contains(certificate.serialNumber) }
    }

    public func evaluationAnchors() -> [Certificate]? {
        lock.withLock { ca.map { trustedSerials.contains($0.certificate.serialNumber) ? [$0.certificate] : [] } ?? [] }
    }

    public func remove() throws {
        lock.withLock {
            ca = nil
            trustedSerials = []
        }
    }
}
