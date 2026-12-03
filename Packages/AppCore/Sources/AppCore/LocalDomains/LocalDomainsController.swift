import Foundation
import Observation
import os
import DockerKit

/// Owns the local domains feature: the settings, the HTTP and HTTPS
/// listeners, the routing table made from the host sessions, and the CA.
@MainActor
@Observable
public final class LocalDomainsController {
    public enum ListenerState: Equatable, Sendable {
        case off
        case starting
        case running(port: Int)
        case failed(String)
    }

    public enum Keys {
        public static let enabled = "localDomains.enabled"
        public static let httpPort = "localDomains.httpPort"
        public static let httpsEnabled = "localDomains.httpsEnabled"
        public static let httpsPort = "localDomains.httpsPort"
    }

    public static let defaultHTTPPort = 80
    public static let defaultHTTPSPort = 443
    /// How often the table follows the container lists of the hosts.
    static let refreshInterval: Duration = .seconds(2)

    // MARK: Settings

    /// The feature switch. Off by default.
    public var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: Keys.enabled); apply() }
    }

    public var httpPort: Int {
        didSet { defaults.set(httpPort, forKey: Keys.httpPort); apply() }
    }

    public var isHTTPSEnabled: Bool {
        didSet { defaults.set(isHTTPSEnabled, forKey: Keys.httpsEnabled); apply() }
    }

    public var httpsPort: Int {
        didSet { defaults.set(httpsPort, forKey: Keys.httpsPort); apply() }
    }

    // MARK: State

    public private(set) var httpState: ListenerState = .off
    public private(set) var httpsState: ListenerState = .off
    public private(set) var table = LocalDomainRoutingTable()
    public private(set) var certificateExists = false
    public private(set) var certificateTrusted = false
    public private(set) var certificateError: String?
    /// True while a Keychain or trust call runs (the system dialog may show).
    public private(set) var isWorkingOnCertificate = false

    /// The host sessions, in the order of the host list. `AppModel` sets it.
    @ObservationIgnored public var sessions: @MainActor () -> [HostSession] = { [] }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let authority: LocalCertificateAuthority
    @ObservationIgnored private let routes = OSAllocatedUnfairLock(initialState: LocalDomainRoutingTable())
    @ObservationIgnored private var http: LocalDomainProxy?
    @ObservationIgnored private var https: LocalDomainProxy?
    @ObservationIgnored private var applyTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var addresses = LocalDomainAddressTracker()

    public init(defaults: UserDefaults = .standard, store: any LocalCertificateStore = KeychainLocalCertificateStore()) {
        self.defaults = defaults
        authority = LocalCertificateAuthority(store: store)
        isEnabled = defaults.bool(forKey: Keys.enabled)
        httpPort = Self.port(defaults, Keys.httpPort, default: Self.defaultHTTPPort)
        isHTTPSEnabled = defaults.bool(forKey: Keys.httpsEnabled)
        httpsPort = Self.port(defaults, Keys.httpsPort, default: Self.defaultHTTPSPort)
        if isEnabled || isHTTPSEnabled { apply(checkCertificate: isHTTPSEnabled) }
    }

    private static func port(_ defaults: UserDefaults, _ key: String, default value: Int) -> Int {
        let stored = defaults.integer(forKey: key)
        return (1...65535).contains(stored) ? stored : value
    }

    // MARK: URLs

    /// The key of a container on a session.
    public func key(for container: ContainerSummary, in session: HostSession) -> LocalDomainContainerKey {
        LocalDomainContainerKey(hostID: session.id, containerID: container.id)
    }

    /// The URL to show for a container, or nil when it has no local domain or
    /// no listener runs.
    public func url(for container: ContainerSummary, in session: HostSession) -> URL? {
        guard let host = table.primaryHost(for: key(for: container, in: session)) else { return nil }
        return url(forHost: host)
    }

    /// `https://` when the HTTPS listener runs, else `http://`.
    public func url(forHost host: String) -> URL? {
        if case .running(let port) = httpsState { return LocalDomainName.url(host: host, https: true, port: port) }
        if case .running(let port) = httpState { return LocalDomainName.url(host: host, https: false, port: port) }
        return nil
    }

    /// The name another container owns, when this container lost it.
    public func conflict(for container: ContainerSummary, in session: HostSession) -> String? {
        guard isEnabled else { return nil }
        return table.conflicts[key(for: container, in: session)]
    }

    // MARK: Certificate

    /// Reads whether a CA exists and is trusted. It makes nothing.
    public func refreshCertificateState() async {
        let authority = authority
        let result = await Task.detached { () -> (Bool, Bool) in
            let exists = (try? authority.existingCertificate()) != nil
            return (exists, exists && authority.isTrusted())
        }.value
        (certificateExists, certificateTrusted) = result
    }

    /// Makes the CA when there is none, then asks macOS to trust it. macOS
    /// shows its own dialog; Gantry never sets trust in another way.
    public func trustCertificate() async {
        await certificateWork { authority in
            try authority.trust()
        }
    }

    /// Removes the trust, the certificate and the key, and stops HTTPS.
    public func removeCertificate() async {
        await certificateWork { authority in
            try authority.remove()
        }
        if !certificateExists { isHTTPSEnabled = false }
    }

    private func certificateWork(_ work: @escaping @Sendable (LocalCertificateAuthority) throws -> Void) async {
        isWorkingOnCertificate = true
        certificateError = nil
        let authority = authority
        let result: (exists: Bool, trusted: Bool, error: String?) = await Task.detached {
            var message: String?
            do { try work(authority) } catch {
                message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            let exists = (try? authority.existingCertificate()) != nil
            return (exists, exists && authority.isTrusted(), message)
        }.value
        certificateExists = result.exists
        certificateTrusted = result.trusted
        certificateError = result.error
        isWorkingOnCertificate = false
        apply()
    }

    // MARK: Listeners

    /// Brings the listeners in line with the settings. Calls run one after
    /// the other, so a quick on-off-on does not leave two listeners.
    private func apply(checkCertificate: Bool = false) {
        let previous = applyTask
        applyTask = Task { [weak self] in
            await previous?.value
            await self?.reconcile(checkCertificate: checkCertificate)
        }
    }

    private func reconcile(checkCertificate: Bool) async {
        if checkCertificate { await refreshCertificateState() }

        let wantHTTP = isEnabled ? httpPort : nil
        if let running = http, !Self.serves(running, wantHTTP) || httpState != .running(port: running.port) {
            running.stop()
            http = nil
            httpState = .off
        }
        if let port = wantHTTP, http == nil {
            httpState = .starting
            do {
                let proxy = try await LocalDomainProxy.start(port: port, lookup: lookup, reresolve: reresolver)
                http = proxy
                httpState = .running(port: proxy.port)
            } catch {
                httpState = .failed(Self.message(error))
            }
        }

        let wantHTTPS = (isEnabled && isHTTPSEnabled && certificateTrusted) ? httpsPort : nil
        if let running = https, !Self.serves(running, wantHTTPS) {
            running.stop()
            https = nil
            httpsState = .off
        }
        if wantHTTPS == nil { httpsState = .off }
        if let port = wantHTTPS, https == nil {
            httpsState = .starting
            do {
                let authority = authority
                let context = try await Task.detached { try authority.makeServerContext() }.value
                let proxy = try await LocalDomainProxy.start(port: port, tls: context, lookup: lookup, reresolve: reresolver)
                https = proxy
                httpsState = .running(port: proxy.port)
            } catch {
                httpsState = .failed(Self.message(error))
            }
        }
        // Turning HTTPS on makes the certificate (not its trust).
        if isEnabled, isHTTPSEnabled, !certificateExists, !isWorkingOnCertificate {
            await certificateWork { authority in try authority.ensureCertificate() }
        }

        if isEnabled {
            startRefreshing()
        } else {
            refreshTask?.cancel()
            refreshTask = nil
            setTable(LocalDomainRoutingTable())
        }
    }

    private var lookup: LocalDomainProxy.Lookup {
        let routes = routes
        return { host in routes.withLock { $0.route(forHostHeader: host)?.upstream } }
    }

    private var reresolver: LocalDomainProxy.Reresolve {
        { [weak self] host in await self?.reresolve(hostHeader: host) }
    }

    /// The upstream did not answer: an Apple container may run again under
    /// the same name with a new IP. Inspect it now and return the new route.
    func reresolve(hostHeader host: String) async -> LocalDomainUpstream? {
        guard let route = table.route(forHostHeader: host),
              let session = sessions().first(where: { $0.id == route.key.hostID }),
              session.host.isAppleContainer else { return nil }
        guard let container = session.containers.first(where: { $0.id == route.key.containerID }) else { return nil }
        _ = await session.details(for: container.id)
        addresses.markInspected(route.key, created: container.created)
        refresh()
        return table.route(forHostHeader: host)?.upstream
    }

    /// Port 0 asks the system for a free port, so any port serves it.
    private static func serves(_ proxy: LocalDomainProxy, _ wanted: Int?) -> Bool {
        guard let wanted else { return false }
        return wanted == 0 || proxy.port == wanted
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    // MARK: Routing table

    private func startRefreshing() {
        guard refreshTask == nil else { return }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    /// Rebuilds the table from the running containers of all hosts.
    public func refresh() {
        var candidates: [LocalDomainCandidate] = []
        var running: Set<LocalDomainContainerKey> = []
        for session in sessions() {
            for container in session.containers where container.state.isRunning {
                running.insert(key(for: container, in: session))
                guard let candidate = candidate(for: container, in: session) else { continue }
                candidates.append(candidate)
            }
        }
        addresses.keep(only: running)
        setTable(LocalDomainRouting.table(candidates))
    }

    private func candidate(for container: ContainerSummary, in session: HostSession) -> LocalDomainCandidate? {
        let key = key(for: container, in: session)
        let host = session.host
        if host.isAppleContainer {
            let (ip, inspect) = addresses.resolve(
                key, created: container.created, cachedIP: session.containerIP(for: container)
            )
            if inspect {
                Task { [weak self] in
                    _ = await session.details(for: container.id)
                    self?.refresh()
                }
            }
            return LocalDomainCandidate(
                key: key, source: .apple, name: container.displayName,
                labels: container.labels, ports: container.ports, containerIP: ip
            )
        }
        if host.isSSH {
            let active = session.portForwards.filter { $0.containerID == container.id && $0.status == .active }
            guard !active.isEmpty else { return nil }
            let forwards = Dictionary(active.map { ($0.remotePort, $0.localPort) }, uniquingKeysWith: { first, _ in first })
            return LocalDomainCandidate(
                key: key, source: .ssh, name: container.displayName,
                labels: container.labels, ports: container.ports, forwards: forwards
            )
        }
        return LocalDomainCandidate(
            key: key, source: .localDocker, name: container.displayName,
            labels: container.labels, ports: container.ports
        )
    }

    private func setTable(_ new: LocalDomainRoutingTable) {
        routes.withLock { $0 = new }
        if table != new { table = new }
    }

    /// Stops the listeners (app quit).
    public func stopAll() {
        refreshTask?.cancel()
        refreshTask = nil
        http?.stop()
        https?.stop()
        http = nil
        https = nil
    }
}
