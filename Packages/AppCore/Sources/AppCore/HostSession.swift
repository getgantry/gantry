import Foundation
import Observation
import DockerKit
import SSHKit

/// Observable per-host session: owns the DockerClient and mirrors the daemon's
/// resources into UI-friendly state on the main actor.
@MainActor
@Observable
public final class HostSession: Identifiable {
    public let host: DockerHost
    public nonisolated var id: UUID { host.id }

    public private(set) var status: ConnectionStatus = .disconnected
    public private(set) var containers: [ContainerSummary] = []
    public private(set) var images: [ImageSummary] = []
    public private(set) var volumes: [Volume] = []
    /// Per-volume size in bytes keyed by volume name, sourced from
    /// `GET /system/df`. Populated lazily by ``refreshVolumeSizes()`` because
    /// `df` walks the disk and is far slower than listing volumes. A name absent
    /// from the map simply hasn't been measured yet.
    public private(set) var volumeSizes: [String: Int64] = [:]
    /// Whether ``refreshVolumeSizes()`` has completed at least once this session.
    /// Lets the UI measure sizes once on first view and then cache them, instead
    /// of re-running the costly `df` every time the volumes list reappears. An
    /// empty ``volumeSizes`` can't carry this — a host with no volumes also
    /// yields an empty map.
    public private(set) var volumeSizesLoaded = false
    public private(set) var networks: [NetworkResource] = []
    /// `container machine` environments (apple/container 1.0+); empty elsewhere.
    public private(set) var machines: [ContainerMachine] = []
    public private(set) var info: SystemInfo?
    /// Whether this host can make container checkpoints; set after `/info`.
    public internal(set) var checkpointSupport: CheckpointSupport = .unknown

    /// Why the last machine listing failed; nil after a listing that worked.
    /// Lets the Machines section tell "no machines" from "cannot list them".
    public private(set) var machineListError: String?

    /// Whether this host exposes `container machine` (apple/container only).
    public var supportsMachines: Bool { host.isAppleContainer }

    /// Local Kubernetes clusters (`container cluster`, apple/container 1.5+).
    public private(set) var clusters: [ContainerCluster] = []
    /// Why the last cluster listing failed; nil after a listing that worked.
    public private(set) var clusterListError: String?
    /// Cluster creations that run or that failed, in start order.
    public private(set) var clusterCreations: [ClusterCreation] = []
    /// Set when a cluster command found the cluster service unreachable
    /// (missing plugin or services not running); nil after a listing that worked.
    public private(set) var clusterServiceProblem: ClusterServiceProblem?
    /// The CLI features for clusters; nil until ``loadClusterSupport()`` runs.
    public private(set) var clusterFeatures: ContainerTooling.Features?

    /// Whether this host's CLI has `container cluster` (or `container k8s`).
    public var supportsClusters: Bool {
        host.isAppleContainer && (clusterFeatures?.clusters ?? false)
    }

    /// True when this Local host found no Docker socket at all. That is not
    /// an error (Gantry also runs on apple/container alone): the status stays
    /// `.disconnected`, so the host is grey and not counted as unreachable.
    public private(set) var dockerNotInstalled = false

    /// Finds the local Docker socket. A seam so tests can simulate a Mac
    /// without Docker.
    @ObservationIgnored
    var discoverDockerSocket: () -> String? = { DockerSocketDiscovery.discover() }

    /// The last action error, shown in the content-area banner; settable so
    /// a view can dismiss it. Sheets read their errors with ``attempt(_:)``.
    public var lastError: String?

    /// A disk access that waits for a macOS permission dialog; the UI shows
    /// a hint with a Cancel button while it is set.
    public var diskAccessWait: DiskAccessWait?
    /// Checks first access to external disks (a seam for tests).
    @ObservationIgnored public var diskAccessGate = DiskAccessGate.shared

    /// Where this session reports long operations (cluster creation). Set
    /// by ``AppModel``.
    @ObservationIgnored public weak var operations: OperationCenter?

    /// Routes an error to the user, swallowing cancellations: a SwiftUI task
    /// cancelled by navigation is not a failure. See ``report(_:)``.
    func surface(_ error: Error) {
        if error is CancellationError { return }
        if let docker = error as? DockerError, case .cancelled = docker { return }
        report(error.localizedDescription)
    }

    /// A banner action that works makes the older banner error stale (#35).
    /// Work inside ``attempt(_:)`` belongs to a sheet and leaves it alone.
    func clearStaleError() {
        if ErrorCaptureScope.current == nil { lastError = nil }
    }

    /// Sends an action error to the sheet that runs it inside ``attempt(_:)``,
    /// or else to the content-area banner (``lastError``).
    func report(_ message: String) {
        if let capture = ErrorCaptureScope.current {
            capture.message = message
        } else {
            lastError = message
        }
    }

    /// True while the daemon event stream is delivering live updates; false
    /// when we have fallen back to polling.
    public private(set) var liveUpdatesActive = false

    // MARK: - SSH interactive prompts

    /// A request for a secret (SSH password or key passphrase) that the UI must
    /// satisfy before the in-flight connection can proceed.
    public struct CredentialRequest: Identifiable, Sendable {
        public enum Kind: Sendable, Equatable {
            case password
            case keyPassphrase(file: String)
        }

        public let id = UUID()
        public let kind: Kind
        public let hostName: String
    }

    /// First-time host key prompt (trust-on-first-use). Presented when the
    /// remote presents an unknown host key.
    public struct HostKeyPromptState: Identifiable, Sendable {
        public let id = UUID()
        public let host: String
        public let fingerprint: String
        public let keyType: String
    }

    /// Set while `connect()` is waiting for the UI to supply a secret.
    public private(set) var pendingCredentialRequest: CredentialRequest?

    /// Set while `connect()` is waiting for a trust-on-first-use decision.
    public private(set) var pendingHostKeyPrompt: HostKeyPromptState?

    /// Continuation resumed once the UI answers a credential request. Carries
    /// the secret plus whether to persist it to the Keychain, or nil on cancel.
    private var credentialContinuation: CheckedContinuation<(secret: String, store: Bool)?, Never>?

    /// Continuation resumed once the UI answers a host-key prompt.
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?

    private(set) var client: DockerClient?

    /// Recent container lifecycle events, for "Explain this failure".
    @ObservationIgnored
    public let containerEventLog = ContainerEventLog()

    /// Resolves registry credentials from `~/.docker/config.json` for private
    /// pulls (Docker/SSH hosts only). Stateless; safe to hold for the session.
    let registryCredentials = RegistryCredentialStore()

    /// The shared registry check results (spec 017). Tests give their own.
    @ObservationIgnored public var imageUpdateMonitor: ImageUpdateMonitor = .shared

    /// The periodic image update check; runs while connected.
    @ObservationIgnored var imageUpdateTask: Task<Void, Never>?

    /// Invoked on the main actor when a notable container event arrives (crash,
    /// OOM, unhealthy). The app layer turns these into user notifications. Set
    /// by `AppModel`; nil means alerting is off for this session.
    @ObservationIgnored
    public var onContainerAlert: ((ContainerAlert) -> Void)?

    /// Containers currently flagged unhealthy, so a health check that keeps
    /// reporting unhealthy notifies only on the transition into that state.
    private var unhealthyContainers: Set<String> = []

    /// Containers whose imminent exit was triggered by the user from within
    /// Gantry (stop/restart/kill/remove). Their `die` event is expected and must
    /// not be reported as a crash.
    private var expectedExits: Set<String> = []

    /// Background task that consumes the daemon event stream and, when events
    /// are unavailable, polls for container changes instead.
    private var eventTask: Task<Void, Never>?

    /// In-flight debounced container refresh; coalesces bursts of container
    /// events into a single list reload.
    private var pendingContainerRefresh: Task<Void, Never>?

    /// Previous one-shot counters per container, for the inter-tick deltas
    /// (CPU, network, disk) behind `containerLoad()`.
    private var loadBaseline: [String: ContainerCounters] = [:]

    /// Per-container load history for list sparklines and the top-containers
    /// cards. Updated with `loadHistory`, one point per sample.
    public private(set) var containerLoadHistory = ContainerLoadHistory(capacity: 60)

    /// Rolling container-load history (~10 minutes at one sample every 5 s),
    /// collected for the whole lifetime of the connection so dashboards have
    /// data the moment they appear instead of starting from scratch.
    public private(set) var loadHistory: [LoadSample] = []

    /// Background sampler feeding `loadHistory`; runs while connected.
    private var loadSamplingTask: Task<Void, Never>?

    /// Periodic reconcile + heartbeat; runs while connected, independent of the
    /// event stream. Guards against missed or stalled `/events` (see
    /// `startReconcileLoop`).
    private var reconcileTask: Task<Void, Never>?

    private static let loadHistoryWindow = 120

    /// Pending automatic reconnect after a lost connection; cancelled by
    /// `disconnect()` and superseded by a user-initiated retry.
    private var autoReconnectTask: Task<Void, Never>?

    /// True while a `connect()` runs on behalf of the auto-reconnect loop,
    /// so a failure inside it doesn't spawn a second, competing retry chain.
    private var autoReconnectInProgress = false

    /// Monotonic token invalidating in-flight connect attempts. `disconnect()`
    /// bumps it, so a connect that was already dialing (e.g. inside the
    /// auto-reconnect loop, where task cancellation can't interrupt the dial)
    /// notices on completion and bails instead of resurrecting the session.
    private var connectionGeneration = 0

    /// Factory for additional SSH connections to this host (host shell, SFTP
    /// file browsing). Set while an SSH host is connected; nil for local.
    var sshClientFactory: (@Sendable () async throws -> SSHClient)?

    /// Where Gantry records the builds it starts on this host (nil: no record).
    public var buildHistory: BuildHistoryStore?
    /// The socket of a connected local host, for the `docker` CLI.
    var connectedSocketPath: String?
    /// The result of the last buildx check, kept until the host reconnects.
    var buildxAvailabilityCache: BuildxAvailability?

    /// Lazy SFTP browser for the host filesystem; one per session.
    private var hostFileSystemStorage: SSHHostFileSystem?

    /// Active local port forwards for this host, mirrored for the UI. Only SSH
    /// hosts populate this; local and apple/container ports are reachable
    /// directly without a tunnel.
    public internal(set) var portForwards: [PortForward] = []

    /// The running SSH forward services, keyed by `PortForward.id`.
    var portForwardServices: [UUID: SSHPortForward] = [:]

    /// Active public Cloudflare tunnels for this host's containers, mirrored for
    /// the UI. The running `cloudflared` processes are owned privately by
    /// `cloudflaredServices`.
    public internal(set) var cloudflareTunnels: [CloudflareTunnel] = []

    /// The running `cloudflared` tunnel services, keyed by `CloudflareTunnel.id`.
    var cloudflaredServices: [UUID: CloudflaredTunnelService] = [:]

    /// Session cache of container inspect results, so reselecting a container
    /// renders its Overview instantly while a fresh copy loads in the
    /// background. Keyed by container id; cleared on disconnect.
    private var detailsCache: [String: ContainerDetails] = [:]

    /// Counts the resource changes of each container. The Overview and the
    /// Stats tab use it in `.task(id:)`, so they load again after a change.
    public internal(set) var resourceRevisions: [String: Int] = [:]

    /// Whether this Docker host has Docker Model Runner (spec 030).
    public internal(set) var modelRunnerStatus: ModelRunnerStatus = .unknown
    /// The local models of Docker Model Runner.
    public internal(set) var models: [ModelRunnerModel] = []
    /// Why the last model listing failed; nil after a listing that worked.
    public internal(set) var modelListError: String?
    /// The client for the current route; made on first use.
    @ObservationIgnored var modelRunnerClientCache: ModelRunnerClient?
    /// The SSH tunnel to the controller port of an SSH host.
    @ObservationIgnored var modelRunnerForward: SSHPortForward?
    /// Test seam: makes the transport for a route instead of a socket or tunnel.
    @ObservationIgnored var modelRunnerTransportFactory: (@MainActor (ModelRunnerRoute) async throws -> ModelRunnerTransport)?

    public init(host: DockerHost) {
        self.host = host
    }

#if DEBUG
    /// Two real in-memory ContainerSummary values for window-routing UI tests.
    /// No client is created, and this session never connects or persists.
    func installWindowRouteFixtureContainers() {
        let payload = """
        [
          {"Id":"fixture-a","Names":["/Gantry Fixture A"],"Image":"fixture-a:1", "State":"running","Status":"Up"},
          {"Id":"fixture-b","Names":["/Gantry Fixture B"],"Image":"fixture-b:1", "State":"running","Status":"Up"}
        ]
        """
        containers = (try? JSONDecoder().decode([ContainerSummary].self, from: Data(payload.utf8))) ?? []
        let version = (try? JSONDecoder().decode(SystemVersion.self, from: Data("{}".utf8)))
        if let version { status = .connected(version) }
    }
#endif

    // MARK: - Connection

    public func connect() async {
        status = .connecting
        lastError = nil
        dockerNotInstalled = false
        let generation = connectionGeneration

        switch host.kind {
        case .local:
            let socketPath: String?
            if let override = host.socketPathOverride {
                socketPath = override
            } else {
                socketPath = discoverDockerSocket()
            }
            guard let socketPath else {
                // No Docker on this Mac: a neutral state, with no alert and no
                // retry loop. A later connect() checks the sockets again.
                dockerNotInstalled = true
                status = .disconnected
                return
            }

            let transport = UnixSocketTransport(socketPath: socketPath)
            connectedSocketPath = socketPath
            buildxAvailabilityCache = nil
            await finishConnect(with: transport, generation: generation)

        case .ssh(let endpoint):
            await connectSSH(endpoint, generation: generation)

        case .appleContainer:
            guard let transport = AppleContainerTransport(cliPathOverride: host.socketPathOverride) else {
                status = .failed(
                    String(localized: "The apple/container CLI was not found. Install it with `brew install container`.", bundle: .module)
                )
                return
            }
            await finishConnect(with: transport, generation: generation)
        }
    }

    /// Negotiates and brings the session up over an already-built transport.
    /// Shared by the local and SSH paths so status transitions stay identical.
    /// `generation` is the token captured when this attempt started; if
    /// `disconnect()` ran in the meantime the result is discarded.
    private func finishConnect(with transport: DockerTransport, generation: Int) async {
        let client = DockerClient(transport: transport)
        do {
            let version = try await client.negotiate()
            guard generation == connectionGeneration else {
                // disconnect() arrived while we were dialing — stay down.
                await client.shutdown()
                return
            }
            self.client = client
            status = .connected(version)
            await refreshAll()
            startEventMonitoring()
            startLoadSampling()
            startReconcileLoop()
            startImageUpdateLoop()
            startModelRunnerDetection()
        } catch {
            await client.shutdown()
            guard generation == connectionGeneration else { return }
            self.client = nil
            // DockerClient.shutdown forwards to the transport; nothing more to release.
            status = .failed(error.localizedDescription)
            // Transient failures (handshake drops, flaky networks) retry on
            // their own — unless this attempt already came from the
            // auto-reconnect loop, which manages its own schedule.
            if !autoReconnectInProgress {
                scheduleRetryIfTransient(error)
            }
        }
    }

    /// Auto-retries an initial connect failure that looks transient (network
    /// or handshake trouble). Auth, host-key and credential failures need the
    /// user, not a retry loop that would only aggravate server-side limits.
    private func scheduleRetryIfTransient(_ error: Error) {
        let text = (String(describing: error) + " " + error.localizedDescription).lowercased()
        guard !text.contains("authentication"),
              !text.contains("host key"),
              !text.contains("credential"),
              !text.contains("cancel") else { return }
        scheduleAutoReconnect(after: 5, attemptsLeft: 6)
    }

    /// TEST SEAM: injects an already-negotiated `DockerClient` and marks the
    /// session connected, bypassing the real socket/SSH dial. This exists only
    /// so the test suite can drive `refresh*`, `perform`, `mutate*`, prune/remove/
    /// create, inspection and stats paths against a `MockTransport`-backed client
    /// without a live daemon. Not used by the app at runtime.
    func _setConnectedClientForTesting(_ client: DockerClient, version: SystemVersion) {
        self.client = client
        status = .connected(version)
    }

    // MARK: - SSH connection

    private func connectSSH(_ endpoint: SSHEndpoint, generation: Int) async {
        // Resolve ssh_config to fill any gaps the user left blank (shared with
        // the headless paths so the GUI and MCP/Intents dial the same host).
        let resolved = ResolvedSSHEndpoint.resolve(endpoint)
        let hostName = resolved.hostName
        let port = resolved.port
        let username = resolved.username

        // Build the host-key policy: known hosts pass; unknown hosts prompt the
        // user (trust-on-first-use) by hopping back to the main actor.
        let knownHosts = KnownHostsStore()
        let policy = HostKeyPolicy.acceptKnown(knownHosts) { [weak self] promptHost, candidate in
            await self?.promptHostKey(host: promptHost, candidate: candidate) ?? .reject
        }

        // Resolve auth, possibly suspending for a Keychain miss / user prompt.
        let auth: AuthSource
        do {
            auth = try await resolveAuth(
                endpoint: endpoint,
                hostName: hostName,
                resolvedIdentityFiles: resolved.identityFiles
            )
        } catch is CancellationError {
            if generation == connectionGeneration { status = .failed(String(localized: "Connection cancelled", bundle: .module)) }
            return
        } catch {
            if generation == connectionGeneration { status = .failed(error.localizedDescription) }
            return
        }

        // ProxyJump hops authenticate non-interactively: each hop offers
        // every loadable key from its ssh_config identities plus defaults.
        let jumps = resolved.jumps.map { hop in
            SSHJumpHop(
                host: hop.hostName,
                port: hop.port,
                username: hop.username,
                auth: .keys(loadAllUsableKeys(
                    from: hop.identityFiles + SSHKeyLoader.defaultKeyCandidates(),
                    hostID: host.id
                ))
            )
        }

        let parameters = SSHConnectionParameters(
            host: hostName,
            port: port,
            username: username,
            auth: auth,
            jumps: jumps
        )

        let makeClient: @Sendable () async throws -> SSHClient = {
            try await SSHConnector.connect(parameters: parameters, policy: policy)
        }
        let transport = SSHDialStdioTransport(makeClient: makeClient)

        buildxAvailabilityCache = nil
        await finishConnect(with: transport, generation: generation)
        if status.isConnected {
            sshClientFactory = makeClient
        }
    }

    /// Determines the authentication method, consulting the Keychain and, when
    /// necessary, prompting the user for a secret. Throws `CancellationError`
    /// if the user cancels.
    private func resolveAuth(
        endpoint: SSHEndpoint,
        hostName: String,
        resolvedIdentityFiles: [String]
    ) async throws -> AuthSource {
        switch endpoint.auth {
        case .automatic:
            let candidates = resolvedIdentityFiles + SSHKeyLoader.defaultKeyCandidates()
            // Offer every loadable key over one connection (OpenSSH-style):
            // which key the server accepts is unknowable up front, and a
            // single guess used to fail hosts whose key was further down the
            // list. Encrypted keys without a stored passphrase are skipped
            // here; if nothing loads, fall back to the single-key path, which
            // prompts for a passphrase.
            let loaded = loadAllUsableKeys(from: candidates, hostID: host.id)
            if !loaded.isEmpty {
                return .keys(loaded)
            }
            return try await loadFirstUsableKey(from: candidates, hostName: hostName)

        case .keyFile(let path):
            return try await loadFirstUsableKey(from: [path], hostName: hostName)

        case .password:
            let account = KeychainStore.sshPasswordAccount(hostID: host.id)
            if let stored = KeychainStore.get(account: account) {
                return .password(stored)
            }
            let answer = try await requestCredential(.init(kind: .password, hostName: hostName))
            if answer.store {
                KeychainStore.set(answer.secret, account: account)
            }
            return .password(answer.secret)
        }
    }

    /// Loads every candidate key that is readable without user interaction:
    /// plain keys plus encrypted ones whose passphrase is in the Keychain.
    /// Duplicate paths (ssh_config + defaults) are loaded once.
    private func loadAllUsableKeys(from paths: [String], hostID: UUID) -> [LoadedKey] {
        let passphraseAccount = KeychainStore.keyPassphraseAccount(hostID: hostID)
        var seen = Set<String>()
        var keys: [LoadedKey] = []
        for path in paths {
            let expanded = (path as NSString).expandingTildeInPath
            guard seen.insert(expanded).inserted else { continue }
            do {
                keys.append(try SSHKeyLoader.load(contentsOf: expanded, passphrase: nil))
            } catch SSHKeyError.needsPassphrase {
                guard let stored = KeychainStore.get(account: passphraseAccount),
                      let key = try? SSHKeyLoader.load(contentsOf: expanded, passphrase: stored)
                else { continue }
                keys.append(key)
            } catch {
                continue
            }
        }
        return keys
    }

    /// Tries each candidate key path in order, returning the first that loads.
    /// Passphrase-protected keys are unlocked via the Keychain or a user prompt.
    private func loadFirstUsableKey(
        from paths: [String],
        hostName: String
    ) async throws -> AuthSource {
        let passphraseAccount = KeychainStore.keyPassphraseAccount(hostID: host.id)
        var lastError: Error?

        for path in paths {
            do {
                let key = try SSHKeyLoader.load(contentsOf: path, passphrase: nil)
                return .key(key)
            } catch SSHKeyError.needsPassphrase {
                // Try a stored passphrase first.
                if let stored = KeychainStore.get(account: passphraseAccount) {
                    if let key = try? SSHKeyLoader.load(contentsOf: path, passphrase: stored) {
                        return .key(key)
                    }
                }
                // Ask the user.
                let answer = try await requestCredential(
                    .init(kind: .keyPassphrase(file: path), hostName: hostName)
                )
                do {
                    let key = try SSHKeyLoader.load(contentsOf: path, passphrase: answer.secret)
                    if answer.store {
                        KeychainStore.set(answer.secret, account: passphraseAccount)
                    }
                    return .key(key)
                } catch {
                    lastError = error
                    continue
                }
            } catch {
                // Unloadable / missing file: try the next candidate.
                lastError = error
                continue
            }
        }

        throw lastError ?? DockerError.connectionFailed(String(localized: "No usable SSH key found", bundle: .module))
    }

    // MARK: - Interactive prompt plumbing

    /// Publishes a credential request and suspends until the UI answers.
    /// Cancellation-safe: a cancelled task resumes the continuation with nil
    /// and surfaces as `CancellationError`.
    private func requestCredential(_ request: CredentialRequest) async throws -> (secret: String, store: Bool) {
        let answer = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<(secret: String, store: Bool)?, Never>) in
                self.credentialContinuation = continuation
                self.pendingCredentialRequest = request
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelCredential()
            }
        }

        guard let answer else { throw CancellationError() }
        return answer
    }

    /// UI entry point: supply the requested secret, optionally storing it.
    public func submitCredential(_ secret: String, store: Bool) {
        pendingCredentialRequest = nil
        let continuation = credentialContinuation
        credentialContinuation = nil
        continuation?.resume(returning: (secret: secret, store: store))
    }

    /// UI entry point: abandon the credential request.
    public func cancelCredential() {
        pendingCredentialRequest = nil
        let continuation = credentialContinuation
        credentialContinuation = nil
        continuation?.resume(returning: nil)
    }

    /// Publishes a host-key prompt and suspends until the user decides.
    private func promptHostKey(host: String, candidate: HostKeyCandidate) async -> HostKeyDecision {
        let trusted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            self.hostKeyContinuation = continuation
            self.pendingHostKeyPrompt = HostKeyPromptState(
                host: host,
                fingerprint: candidate.fingerprintSHA256,
                keyType: candidate.keyType
            )
        }
        return trusted ? .trust : .reject
    }

    #if DEBUG
    /// Exercises the production prompt plumbing without opening a connection
    /// or consulting the user's trust store. Used only by the UI test fixture.
    public func testRequestHostKey() async {
        _ = await promptHostKey(
            host: "fixture.invalid",
            candidate: HostKeyCandidate(keyType: "ssh-ed25519", base64: "AQID")
        )
    }

    /// Exercises the production credential continuation without a secret or
    /// a Keychain lookup. Tests cancel or disconnect before supplying one.
    public func testRequestCredential() async {
        _ = try? await requestCredential(
            CredentialRequest(kind: .password, hostName: "fixture.invalid")
        )
    }
    #endif

    /// UI entry point: accept or reject the pending host key.
    public func submitHostKeyDecision(trust: Bool) {
        pendingHostKeyPrompt = nil
        let continuation = hostKeyContinuation
        hostKeyContinuation = nil
        continuation?.resume(returning: trust)
    }

    public func disconnect() async {
        // Invalidate any connect already in flight (auto-reconnect or manual):
        // cancelling its task can't interrupt a dial that has started, so the
        // attempt checks this token on completion and discards itself.
        connectionGeneration += 1
        autoReconnectTask?.cancel()
        autoReconnectTask = nil
        autoReconnectInProgress = false
        eventTask?.cancel()
        eventTask = nil
        loadSamplingTask?.cancel()
        loadSamplingTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        imageUpdateTask?.cancel()
        imageUpdateTask = nil
        loadHistory = []
        loadBaseline = [:]
        containerLoadHistory.removeAll()
        pendingContainerRefresh?.cancel()
        pendingContainerRefresh = nil
        sshClientFactory = nil
        if let fs = hostFileSystemStorage {
            hostFileSystemStorage = nil
            Task { await fs.close() }
        }
        stopAllPortForwards()
        stopAllCloudflareTunnels()
        resetModelRunner()
        detailsCache.removeAll()
        unhealthyContainers.removeAll()
        expectedExits.removeAll()
        liveUpdatesActive = false
        // Resolve any prompt left hanging by an interrupted connect attempt.
        cancelCredential()
        if pendingHostKeyPrompt != nil { submitHostKeyDecision(trust: false) }
        if let client {
            await client.shutdown()
        }
        client = nil
        containers = []
        images = []
        volumes = []
        volumeSizes = [:]
        volumeSizesLoaded = false
        networks = []
        info = nil
        status = .disconnected
    }

    // MARK: - Live monitoring

    /// Starts (or restarts) the background monitor: subscribes to the daemon
    /// event stream and refreshes the affected resource lists as changes
    /// arrive. If events are unavailable it falls back to periodic polling.
    /// Safe to call repeatedly — any previous task is cancelled first.
    public func startEventMonitoring() {
        guard let client else { return }
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            await self?.monitorLoop(client: client)
        }
    }

    /// Long-lived loop driving live updates. Each iteration tries the event
    /// stream; on stream end or error it falls back to polling, then retries
    /// the event stream with backoff.
    private func monitorLoop(client: DockerClient) async {
        var backoff = 2  // seconds; grows up to 10 between event-stream retries.

        while !Task.isCancelled {
            do {
                let events = try await client.events()
                liveUpdatesActive = true
                backoff = 2
                try await consumeEvents(events)
                // Clean stream end (rare): treat like any other reconnect.
                liveUpdatesActive = false
            } catch is CancellationError {
                break
            } catch {
                liveUpdatesActive = false
            }

            if Task.isCancelled { break }

            // Distinguish an events-endpoint hiccup from a dead transport: if
            // even a ping fails, the daemon is unreachable (dropped SSH tunnel,
            // stopped Docker) — hand over to the auto-reconnect path instead
            // of polling a corpse.
            if status.isConnected, await connectionLost() {
                handleConnectionLoss()
                return
            }

            // Events unavailable: poll while we wait, so the UI stays fresh, and
            // sleep the configured interval before retrying the event stream.
            if status.isConnected {
                await refreshContainers()
            }

            let waited = await sleepForPollInterval(retryBackoff: backoff)
            if !waited { break }
            backoff = min(backoff * 2, 10)
        }

        liveUpdatesActive = false
    }

    /// True when the daemon no longer answers even a ping.
    private func connectionLost() async -> Bool {
        guard let client else { return true }
        do {
            try await client.ping()
            return false
        } catch is CancellationError {
            return false
        } catch {
            return true
        }
    }

    /// Tears down the dead client (keeping the stale resource lists on screen
    /// so the UI doesn't blank out) and starts reconnecting with backoff.
    private func handleConnectionLoss() {
        guard status.isConnected else { return }
        eventTask?.cancel()
        eventTask = nil
        loadSamplingTask?.cancel()
        loadSamplingTask = nil
        reconcileTask?.cancel()
        reconcileTask = nil
        imageUpdateTask?.cancel()
        imageUpdateTask = nil
        resetModelRunner()
        sshClientFactory = nil
        liveUpdatesActive = false
        if let dead = client {
            client = nil
            Task { await dead.shutdown() }
        }
        status = .failed(String(localized: "Connection lost. Reconnecting…", bundle: .module))
        scheduleAutoReconnect(after: 3, attemptsLeft: 8)
    }

    /// Retries `connect()` after a delay, doubling it between attempts (3s,
    /// 6s, … capped at 60s; ~4.5 minutes in total). Gives up once the
    /// attempts are spent — the host card then shows the plain failure with
    /// its manual Retry. A user action that changes the status (retry,
    /// remove) makes the pending attempt a no-op.
    private func scheduleAutoReconnect(after seconds: Int, attemptsLeft: Int) {
        autoReconnectTask?.cancel()
        autoReconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            guard case .failed = self.status else { return }
            self.autoReconnectInProgress = true
            await self.connect()
            self.autoReconnectInProgress = false
            if case .failed = self.status, !Task.isCancelled, attemptsLeft > 1 {
                self.scheduleAutoReconnect(after: min(seconds * 2, 60), attemptsLeft: attemptsLeft - 1)
            }
        }
    }

    /// Sleeps for the polling cadence: the larger of the user's configured
    /// `refreshInterval` (default 5s) and the current reconnect backoff.
    /// Returns false if the sleep was cancelled.
    private func sleepForPollInterval(retryBackoff: Int) async -> Bool {
        let stored = UserDefaults.standard.integer(forKey: "refreshInterval")
        let interval = stored > 0 ? stored : 5
        let seconds = max(interval, retryBackoff)
        do {
            try await Task.sleep(for: .seconds(seconds))
            return true
        } catch {
            return false
        }
    }

    /// Consumes the event stream, debouncing bursts of container events so a
    /// rapid sequence (e.g. create → start → health) triggers a single refresh.
    private func consumeEvents(_ events: AsyncThrowingStream<DockerEvent, Error>) async throws {
        for try await event in events {
            if Task.isCancelled { break }
            switch event.type {
            case "container":
                containerEventLog.record(event)
                evaluateContainerAlert(event)
                scheduleContainerRefresh()
            case "image":
                await refreshImages()
            case "volume":
                await refreshVolumes()
            case "network":
                await refreshNetworks()
            default:
                break
            }
        }

        pendingContainerRefresh?.cancel()
        pendingContainerRefresh = nil
    }

    /// Derives a user-facing alert from a container `/events` message: a
    /// non-zero `die`, an `oom`, or a transition to unhealthy. App-initiated
    /// stops are suppressed via `expectedExits` so a manual stop/restart never
    /// looks like a crash. No-op when no alert handler is attached.
    func evaluateContainerAlert(_ event: DockerEvent) {
        guard onContainerAlert != nil else { return }
        let id = event.actorID
        guard !id.isEmpty else { return }
        let name = event.containerName ?? String(id.prefix(12))

        func emit(_ kind: ContainerAlert.Kind) {
            onContainerAlert?(ContainerAlert(
                hostID: host.id,
                hostName: host.name,
                containerID: id,
                containerName: name,
                kind: kind
            ))
        }

        switch event.action {
        case "oom":
            unhealthyContainers.remove(id)
            emit(.outOfMemory)
        case "die":
            let code = Int(event.actorAttributes["exitCode"] ?? "") ?? 0
            let expected = expectedExits.remove(id) != nil
            unhealthyContainers.remove(id)
            if code != 0 && !expected {
                emit(.exited(code: code))
            }
        case let action where action.hasPrefix("health_status"):
            if action.contains("unhealthy") {
                // Notify once per unhealthy episode, not on every recheck.
                if unhealthyContainers.insert(id).inserted {
                    emit(.unhealthy)
                }
            } else {
                unhealthyContainers.remove(id)
            }
        case "start", "destroy", "stop", "rename":
            unhealthyContainers.remove(id)
        default:
            break
        }
    }

    /// Records that the user asked Gantry to stop/restart/kill/remove a
    /// container, so its resulting `die` is not reported as a crash. Self-clears
    /// after a grace period in case the daemon never emits the expected event.
    func markExpectedExit(_ id: String) {
        expectedExits.insert(id)
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.expectedExits.remove(id)
        }
    }

    /// Schedules a container list refresh ~300ms out, coalescing any further
    /// container events that arrive within that window into the same reload.
    private func scheduleContainerRefresh() {
        guard pendingContainerRefresh == nil else { return }
        pendingContainerRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            // Clear the marker before the refresh so an event arriving while
            // the reload is in flight schedules another one (no lost update).
            self?.pendingContainerRefresh = nil
            await self?.refreshContainers()
        }
    }

    // MARK: - Refresh

    public func refreshAll() async {
        guard let client else { return }

        async let containersResult = fetch { try await client.listContainers(all: true) }
        async let imagesResult = fetch { try await client.listImages() }
        async let volumesResult = fetch { try await client.listVolumes() }
        async let networksResult = fetch { try await client.listNetworks() }
        async let infoResult = fetch { try await client.systemInfo() }

        if let value = await containersResult {
            containers = value
            // A refresh that works makes an older action error stale (#35).
            lastError = nil
        }
        if let value = await imagesResult { images = value }
        if let value = await volumesResult { volumes = value }
        if let value = await networksResult { networks = value }
        if let value = await infoResult { info = value }
        await refreshCheckpointSupport()

        if supportsMachines { await refreshMachines() }
        if host.isAppleContainer {
            await loadClusterSupport()
            await refreshClusters()
        }
    }

    public func refreshContainers() async {
        guard let client else { return }
        if let value = await fetch({ try await client.listContainers(all: true) }) {
            containers = value
        } else if status.isConnected, await connectionLost() {
            // The fetch failed and the daemon no longer answers a ping: the
            // transport has gone half-open (a silently dropped SSH tunnel).
            // Recover instead of sitting on a stale list — this is what makes a
            // manual Refresh on a dead connection reconnect rather than no-op.
            handleConnectionLoss()
        }
    }

    public func refreshImages() async {
        await refresh(\.images) { try await $0.listImages() }
    }

    public func refreshVolumes() async {
        await refresh(\.volumes) { try await $0.listVolumes() }
    }

    /// Loads per-volume sizes from `GET /system/df` into ``volumeSizes``. Kept
    /// separate from ``refreshVolumes()`` because `df` walks the filesystem and
    /// can take seconds; the list renders immediately and sizes fill in after.
    ///
    /// The cheap auto-measure on first view passes `force: false` so it runs
    /// only once per session; the Refresh button passes `force: true` to
    /// re-measure on demand.
    public func refreshVolumeSizes(force: Bool = true) async {
        guard let client else { return }
        guard force || !volumeSizesLoaded else { return }
        if let usage = await fetch({ try await client.systemDF() }) {
            volumeSizes = usage.volumeSizes
            volumeSizesLoaded = true
        }
    }

    public func refreshNetworks() async {
        await refresh(\.networks) { try await $0.listNetworks() }
    }

    // MARK: - Machines (apple/container 1.0+)

    /// The CLI path override for machine commands (the apple host's stored
    /// `container` path, if any).
    private var machineCLIOverride: String? { host.socketPathOverride }

    /// Trims the disks of running apple/container containers (`container
    /// clean`, CLI 1.4+), returning freed blocks to macOS. `ids` defaults to
    /// every running container. Returns how many were trimmed, or nil when the
    /// host is not apple/container or the CLI failed (the error lands in
    /// `lastError`).
    @discardableResult
    public func trimContainerDisks(_ ids: [String]? = nil) async -> Int? {
        guard host.isAppleContainer else { return nil }
        let targets = ids ?? containers.filter { $0.state.isRunning }.map(\.id)
        guard !targets.isEmpty else { return 0 }
        do {
            let cleaned = try await AppleContainerControl.cleanContainers(targets, cliOverride: machineCLIOverride)
            return cleaned.count
        } catch {
            report(Self.message(for: error))
            return nil
        }
    }

    /// Reloads the `container machine` list. No-op on non-apple hosts.
    public func refreshMachines() async {
        guard supportsMachines else { return }
        do {
            machines = try await AppleContainerControl.listMachines(cliOverride: machineCLIOverride)
            machineListError = nil
        } catch {
            guard !(error is CancellationError) else { return }
            machineListError = Self.message(for: error)
        }
    }

    /// Runs a machine action, surfacing failures via `lastError` and refreshing
    /// the list on completion. Returns whether it succeeded.
    @discardableResult
    private func machineAction(_ body: () async throws -> Void) async -> Bool {
        guard supportsMachines else { return false }
        do {
            try await body()
            await refreshMachines()
            return true
        } catch {
            report(Self.message(for: error))
            await refreshMachines()
            return false
        }
    }

    @discardableResult
    public func createMachine(
        image: String,
        name: String,
        cpus: Int? = nil,
        memory: String? = nil,
        nestedVirtualization: Bool = false,
        kernelPath: String? = nil
    ) async -> Bool {
        await machineAction {
            try await AppleContainerControl.createMachine(
                image: image,
                name: name,
                cpus: cpus,
                memory: memory,
                nestedVirtualization: nestedVirtualization,
                kernelPath: kernelPath,
                cliOverride: machineCLIOverride
            )
        }
    }

    /// Pretty JSON for `container machine inspect <name>`; nil on failure.
    public func rawInspectMachine(_ name: String) async -> String? {
        try? await AppleContainerControl.rawInspectMachine(name, cliOverride: machineCLIOverride)
    }

    @discardableResult
    public func startMachine(_ name: String) async -> Bool {
        await machineAction { try await AppleContainerControl.startMachine(name, cliOverride: machineCLIOverride) }
    }

    @discardableResult
    public func stopMachine(_ name: String) async -> Bool {
        await machineAction { try await AppleContainerControl.stopMachine(name, cliOverride: machineCLIOverride) }
    }

    @discardableResult
    public func deleteMachine(_ name: String) async -> Bool {
        await machineAction { try await AppleContainerControl.deleteMachine(name, cliOverride: machineCLIOverride) }
    }

    @discardableResult
    public func setDefaultMachine(_ name: String) async -> Bool {
        await machineAction {
            try await AppleContainerControl.setDefaultMachine(name, cliOverride: machineCLIOverride)
        }
    }

    @discardableResult
    public func setMachineResources(_ name: String, settings: [String]) async -> Bool {
        await machineAction {
            try await AppleContainerControl.setMachine(name, settings: settings, cliOverride: machineCLIOverride)
        }
    }

    /// Applies typed boot settings (CPUs, memory, nested virtualization,
    /// custom kernel) to a machine. They take effect on the next start.
    @discardableResult
    public func setMachineSettings(
        _ name: String,
        _ settings: AppleContainerControl.MachineSettings
    ) async -> Bool {
        guard !settings.isEmpty else { return true }
        return await machineAction {
            try await AppleContainerControl.setMachine(name, settings: settings, cliOverride: machineCLIOverride)
        }
    }

    // MARK: - Kubernetes clusters (apple/container 1.5+)

    /// A `container cluster create` that runs in the background. Creation
    /// pulls the node image and boots each node, which takes minutes.
    public struct ClusterCreation: Identifiable, Sendable, Equatable {
        public var id: String { options.name }
        public var options: AppleContainerControl.ClusterCreateOptions
        public var progress: ClusterCreateProgress?
        /// The output lines without the repeated status lines, capped.
        public var log: [String] = []
        /// Set when the CLI failed; the creation then stays until dismissed.
        public var failure: String?

        public var isRunning: Bool { failure == nil }
    }

    private var clusterCreationTasks: [String: Task<Void, Never>] = [:]
    /// The operation-center entry of each running creation.
    private var clusterOperations: [String: LongOperation] = [:]
    /// Creations that found the name free right before the CLI started:
    /// only their nodes may be deleted on cancel.
    private var ownedClusterCreations: Set<String> = []

    /// Reads the version of this host's CLI (cached per binary) to decide
    /// whether clusters are available.
    public func loadClusterSupport() async {
        guard host.isAppleContainer else { return }
        clusterFeatures = await ContainerTooling.currentFeatures(cliOverride: machineCLIOverride)
    }

    /// Reloads the cluster list. No-op when the CLI has no clusters.
    public func refreshClusters() async {
        guard supportsClusters, let command = clusterFeatures?.clusterCommand else { return }
        do {
            clusters = try await AppleContainerControl.listClusters(
                command: command,
                perClusterList: clusterFeatures?.clusterService ?? false,
                cliOverride: machineCLIOverride
            )
            clusterListError = nil
            clusterServiceProblem = nil
        } catch {
            guard !(error is CancellationError) else { return }
            clusterListError = Self.message(for: error)
            noteClusterError(Self.message(for: error))
        }
    }

    /// Records why the cluster service is unreachable, when `message` says so.
    func noteClusterError(_ message: String) {
        guard let problem = ClusterServiceDiagnosis.problem(
            forError: message,
            cliPath: AppleContainerControl.cliPath(override: machineCLIOverride)
        ) else { return }
        clusterServiceProblem = problem
    }

    private func clusterAction(_ body: (String) async throws -> Void) async -> Bool {
        guard supportsClusters, let command = clusterFeatures?.clusterCommand else { return false }
        do {
            try await body(command)
            await refreshClusters()
            return true
        } catch {
            surface(error)
            noteClusterError(Self.message(for: error))
            await refreshClusters()
            return false
        }
    }

    /// Starts `container cluster create` in the background and returns at
    /// once. Follow ``clusterCreations`` for progress. Returns false when a
    /// creation with the same name already runs.
    @discardableResult
    public func startClusterCreation(_ options: AppleContainerControl.ClusterCreateOptions) -> Bool {
        guard supportsClusters, let command = clusterFeatures?.clusterCommand else { return false }
        let name = options.name
        if clusterCreations.contains(where: { $0.id == name && $0.isRunning }) { return false }
        clusterCreations.removeAll { $0.id == name }
        clusterCreations.append(ClusterCreation(options: options))
        clusterOperations[name] = operations?.begin(
            .clusterCreate,
            title: String(localized: "Create cluster \(name)", bundle: .module),
            host: host.name,
            cancelConfirmation: String(
                localized: "The nodes that this creation made so far are deleted.", bundle: .module
            ),
            cancel: { [weak self] in Task { await self?.cancelClusterCreation(name) } }
        )
        let cli = machineCLIOverride
        let perClusterList = clusterFeatures?.clusterService ?? false
        clusterCreationTasks[name] = Task { [weak self] in
            do {
                // The sheet's list can be stale: check the name right before the CLI runs.
                let existing = try await AppleContainerControl.listClusters(
                    command: command, perClusterList: perClusterList, cliOverride: cli
                )
                if existing.contains(where: { $0.name == name }) {
                    throw AppleControlError.command(String(localized: "A cluster named \u{201C}\(name)\u{201D} already exists.", bundle: .module))
                }
                try Task.checkCancellation()
            } catch {
                await self?.finishClusterCreation(name, error: Task.isCancelled ? CancellationError() : error)
                return
            }
            await self?.claimClusterCreation(name, kubeconfigPath: options.kubeconfigPath)
            // One stream, read here, keeps the lines in order and delivers
            // the last one before the finish.
            let (lines, sink) = AsyncStream<String>.makeStream()
            async let failure = Self.runClusterCreation(options, command: command, cli: cli, sink: sink)
            for await line in lines { self?.recordClusterOutput(name, line) }
            let error = await failure
            await self?.finishClusterCreation(name, error: Task.isCancelled ? CancellationError() : error)
        }
        Task { await refreshClusters() }
        return true
    }

    /// Runs the creation, sends its output lines to `sink` and closes it.
    nonisolated private static func runClusterCreation(
        _ options: AppleContainerControl.ClusterCreateOptions,
        command: String,
        cli: String?,
        sink: AsyncStream<String>.Continuation
    ) async -> Error? {
        defer { sink.finish() }
        do {
            try await AppleContainerControl.createCluster(options, command: command, cliOverride: cli) { sink.yield($0) }
            return nil
        } catch {
            return error
        }
    }

    private func recordClusterOutput(_ name: String, _ line: String) {
        guard let index = clusterCreations.firstIndex(where: { $0.id == name }) else { return }
        if let progress = ClusterCreateProgress.parse(line) {
            clusterCreations[index].progress = progress
            clusterOperations[name]?.update(progress: progress.message, fraction: progress.fraction)
            return
        }
        clusterOperations[name]?.append(log: line)
        clusterCreations[index].log.append(line)
        if clusterCreations[index].log.count > 200 {
            clusterCreations[index].log.removeFirst(clusterCreations[index].log.count - 200)
        }
    }

    private func claimClusterCreation(_ name: String, kubeconfigPath: String?) {
        ownedClusterCreations.insert(name)
        ClusterKubeconfigStore.record(kubeconfigPath, host: host.id.uuidString, cluster: name)
    }

    private func finishClusterCreation(_ name: String, error: Error?) async {
        clusterCreationTasks[name] = nil
        if let operation = clusterOperations.removeValue(forKey: name) {
            let state: OperationState = switch error {
            case nil: .succeeded(nil)
            case is CancellationError: .cancelled
            case let error?: .failed(Self.message(for: error))
            }
            operations?.finish(operation, state)
        }
        // A cancelled creation stays owned until cancelClusterCreation cleans up.
        if !(error is CancellationError) { ownedClusterCreations.remove(name) }
        if let error, !(error is CancellationError) {
            if let index = clusterCreations.firstIndex(where: { $0.id == name }) {
                clusterCreations[index].failure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            noteClusterError(Self.message(for: error))
        } else {
            clusterCreations.removeAll { $0.id == name }
        }
        await refreshClusters()
    }

    /// Stops a running creation and deletes the nodes it already made. A
    /// cluster that existed before, or that this run did not start to
    /// create, is never deleted.
    public func cancelClusterCreation(_ name: String) async {
        guard let task = clusterCreationTasks[name] else { return }
        let kubeconfig = clusterCreations.first { $0.id == name }?.options.kubeconfigPath
        task.cancel()
        await task.value
        clusterCreations.removeAll { $0.id == name }
        let owned = ownedClusterCreations.remove(name) != nil
        await refreshClusters()
        guard owned, clusters.contains(where: { $0.name == name }) else {
            if owned { ClusterKubeconfigStore.record(nil, host: host.id.uuidString, cluster: name) }
            return
        }
        let deleted = await clusterAction { command in
            try await AppleContainerControl.deleteCluster(
                name, kubeconfigPath: kubeconfig, command: command, cliOverride: machineCLIOverride
            )
        }
        if deleted { ClusterKubeconfigStore.record(nil, host: host.id.uuidString, cluster: name) }
    }

    /// Removes a failed creation from ``clusterCreations``.
    public func dismissClusterCreation(_ name: String) {
        guard clusterCreationTasks[name] == nil else { return }
        clusterCreations.removeAll { $0.id == name }
    }

    /// Deletes a cluster and removes its context from the kubeconfig it
    /// was created with (default `~/.kube/config`).
    @discardableResult
    public func deleteCluster(_ name: String) async -> Bool {
        let hostID = host.id.uuidString
        let kubeconfig = ClusterKubeconfigStore.path(host: hostID, cluster: name)
        let deleted = await clusterAction { command in
            try await AppleContainerControl.deleteCluster(
                name, kubeconfigPath: kubeconfig, command: command, cliOverride: machineCLIOverride
            )
        }
        if deleted { ClusterKubeconfigStore.record(nil, host: hostID, cluster: name) }
        return deleted
    }

    /// Writes (merges) the cluster context into the kubeconfig at `path`.
    @discardableResult
    public func writeClusterKubeconfig(_ name: String, to path: String) async -> Bool {
        await clusterAction { command in
            try await AppleContainerControl.writeClusterConfig(
                name, kubeconfigPath: path, command: command, cliOverride: machineCLIOverride
            )
        }
    }

    /// Pretty JSON for the node containers of a cluster; nil on failure.
    public func rawInspectCluster(_ name: String) async -> String? {
        guard let cluster = clusters.first(where: { $0.name == name }) else { return nil }
        return try? await AppleContainerControl.rawInspectClusterNodes(
            cluster.nodes.map(\.name), cliOverride: machineCLIOverride
        )
    }

    /// The container networks of the cluster nodes. A gateway container on
    /// the same network reaches the cluster services.
    public func clusterNetworks(_ name: String) async -> [String] {
        guard let raw = await rawInspectCluster(name) else { return [] }
        return ContainerCluster.networkNames(fromInspectJSON: Data(raw.utf8))
    }

    /// Copies a local image into the containerd of every node of `cluster`.
    @discardableResult
    public func loadImageIntoCluster(_ image: String, cluster: String) async -> Bool {
        guard clusterFeatures?.clusterLoadImage == true else { return false }
        return await clusterAction { command in
            try await AppleContainerControl.loadImageIntoCluster(
                image, cluster: cluster, command: command, cliOverride: machineCLIOverride
            )
        }
    }

    /// Reloads one resource list, storing the result on success.
    private func refresh<T>(
        _ keyPath: ReferenceWritableKeyPath<HostSession, [T]>,
        _ body: (DockerClient) async throws -> [T]
    ) async {
        guard let client else { return }
        if let value = await fetch({ try await body(client) }) {
            self[keyPath: keyPath] = value
        }
    }

    // MARK: - Container actions

    public func perform(_ action: ContainerAction, on id: String) async -> Bool {
        if let cluster = clusterNodeCluster(id) {
            report(AppleClusterNode.lifecycleExplanation(cluster: cluster))
            return false
        }
        // A bind mount from a disk that is not connected cannot start.
        if action == .start || action == .restart,
           let container = containers.first(where: { $0.id == id }) {
            if let block = storageBlock(for: container) {
                report(block.startMessage)
                return false
            }
            do {
                try await awaitDiskAccess(storagePaths(of: container))
            } catch {
                report(Self.diskAccessFailure(error))
                return false
            }
        }
        // A user-driven stop/restart/kill/remove makes the container's exit
        // expected, so its `die` event is not reported as a crash.
        switch action {
        case .stop, .restart, .kill, .remove:
            markExpectedExit(id)
        case .start, .pause, .unpause:
            break
        }
        return await mutate(refresh: refreshContainers) { client in
            switch action {
            case .start:
                try await client.startContainer(id: id)
            case .stop:
                try await client.stopContainer(id: id, timeout: nil)
            case .restart:
                try await client.restartContainer(id: id, timeout: nil)
            case .kill:
                try await client.killContainer(id: id, signal: nil)
            case .pause:
                try await client.pauseContainer(id: id)
            case .unpause:
                try await client.unpauseContainer(id: id)
            case .remove(let force):
                try await client.removeContainer(id: id, force: force, removeVolumes: false)
            }
        }
    }

    /// The cluster of the container `id` when it is a cluster node on an
    /// apple/container host; the cluster plugin owns its lifecycle.
    public func clusterNodeCluster(_ id: String) -> String? {
        guard host.isAppleContainer, let container = containers.first(where: { $0.id == id }) else { return nil }
        return AppleClusterNode.clusterName(of: container)
    }

    /// The last inspected details for a container, if still cached this session.
    /// The Overview shows this immediately (no spinner) while `details(for:)`
    /// refreshes in the background.
    public func cachedDetails(for containerID: String) -> ContainerDetails? {
        detailsCache[containerID]
    }

    public func details(for containerID: String) async -> ContainerDetails? {
#if DEBUG
        // The in-memory UI fixture has real ContainerSummary values but no
        // Docker client. Its automatic Overview inspection is intentionally
        // unavailable inline; do not raise the production connection alert.
        if ProcessInfo.processInfo.arguments.contains("--gantry-test-in-memory-containers") {
            return detailsCache[containerID]
        }
#endif
        // No client means the host is down: the section shows its own
        // unavailable state, so a background inspect raises no alert.
        guard let client else { return detailsCache[containerID] }
        // A failure here is not surfaced as the modal: the Overview tab renders
        // its own inline "Details Unavailable" placeholder when this returns
        // nil, and the inspect runs automatically when the tab appears, so a
        // transient decode/fetch error must not pop a blocking alert.
        let details = try? await client.inspectContainer(id: containerID)
        if let details { detailsCache[containerID] = details }
        return details
    }

    /// A recipe that creates the container again, for "Copy as docker run".
    /// The image config is subtracted when the image can be inspected.
    public func recipe(for container: ContainerSummary) async -> ContainerRecipe? {
        guard let details = await details(for: container.id) else { return nil }
        var defaults: ContainerRecipe.ImageDefaults?
        if let client, let data = try? await client.rawInspectImage(id: details.image) {
            defaults = ContainerRecipe.ImageDefaults(inspectJSON: data)
        }
        return ContainerRecipe(details: details, summary: container, image: defaults)
    }

    // MARK: - Log / stats streams

    /// Opens a follow log stream for a container. Inspects the container first
    /// to learn whether it allocated a TTY (which changes the wire framing),
    /// then tails the last 100 lines and follows new output.
    public func logStream(for containerID: String) async throws -> AsyncThrowingStream<LogEntry, Error> {
        guard let client else {
            throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module))
        }
        let details = try await client.inspectContainer(id: containerID)
        return try await client.containerLogs(
            id: containerID,
            tty: details.config.tty,
            follow: true,
            tail: 100,
            timestamps: true,
            since: nil
        )
    }

    /// The last `tail` log lines of a container, without following.
    public func recentLogLines(for containerID: String, tail: Int) async throws -> [String] {
        guard let client else {
            throw DockerError.connectionFailed("Not connected")
        }
        let details = try await client.inspectContainer(id: containerID)
        let stream = try await client.containerLogs(
            id: containerID, tty: details.config.tty, follow: false, tail: tail, timestamps: false
        )
        var lines: [String] = []
        for try await entry in stream { lines.append(entry.text) }
        return lines
    }

    /// Opens a streaming stats feed for a container.
    public func statsStream(for containerID: String) async throws -> AsyncThrowingStream<ContainerStatsSample, Error> {
        guard let client else {
            throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module))
        }
        return try await client.containerStats(id: containerID)
    }

    // MARK: - Raw inspection

    /// The inspect JSON with the values of Keychain secret variables hidden.
    /// The Inspect tab and Explain read it.
    public func rawInspectContainer(id: String) async -> String {
        await rawInspect { client in
            SecretEnvRedaction.redactInspectJSON(try await client.rawInspectContainer(id: id))
        }
    }

    public func rawInspectImage(id: String) async -> String {
        await rawInspect { client in try await client.rawInspectImage(id: id) }
    }

    public func rawInspectVolume(name: String) async -> String {
        await rawInspect { client in try await client.rawInspectVolume(name: name) }
    }

    public func rawInspectNetwork(id: String) async -> String {
        await rawInspect { client in try await client.rawInspectNetwork(id: id) }
    }

    // MARK: - Helpers

    /// The user-facing text of an error from a CLI or the daemon.
    static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    /// Runs a throwing client call for a background/periodic refresh, returning
    /// the value or nil on failure.
    ///
    /// Failures are deliberately NOT surfaced as the `lastError` modal: these
    /// calls run on a timer (the event loop and the reconcile loop poll every
    /// few seconds), so a transient hiccup — a decode of partial CLI output
    /// while an apple/container machine boots, a list fetched mid–state-change,
    /// a momentarily unreachable daemon — must not interrupt the user with a
    /// blocking alert. The previous good data simply stays on screen; genuine
    /// connection loss is handled separately via the reconnect path, and
    /// user-initiated actions surface their own errors through `mutate`.
    private func fetch<T>(_ body: () async throws -> T) async -> T? {
        try? await body()
    }

    /// Runs a mutation against the client; on success runs `refresh` and
    /// returns true. Failures are recorded in `lastError`.
    private func mutate(
        refresh: () async -> Void = {},
        _ body: (DockerClient) async throws -> Void
    ) async -> Bool {
        guard let client else {
            report(String(localized: "Not connected", bundle: .module))
            return false
        }
        do {
            try await body(client)
            clearStaleError()
            await refresh()
            return true
        } catch {
            surface(error)
            return false
        }
    }

    /// Like `mutate`, but for calls that produce a value: returns it on
    /// success (after running `refresh`), or nil with `lastError` set.
    private func mutateValue<T>(
        refresh: () async -> Void = {},
        _ body: (DockerClient) async throws -> T
    ) async -> T? {
        guard let client else {
            report(String(localized: "Not connected", bundle: .module))
            return nil
        }
        do {
            let value = try await body(client)
            clearStaleError()
            await refresh()
            return value
        } catch {
            surface(error)
            return nil
        }
    }

    private func rawInspect(_ body: (DockerClient) async throws -> Data) async -> String {
        guard let client else { return String(localized: "Not connected", bundle: .module) }
        do {
            let data = try await body(client)
            return Self.prettyJSON(from: data)
        } catch {
            return error.localizedDescription
        }
    }

    /// Re-encodes JSON data sorted and indented; falls back to the raw string.
    /// `internal` (not `private`) only so the test suite can exercise the
    /// formatting/fallback branches directly.
    static func prettyJSON(from data: Data) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data),
           let pretty = try? JSONSerialization.data(
               withJSONObject: object,
               options: [.prettyPrinted, .sortedKeys]
           ),
           let string = String(data: pretty, encoding: .utf8) {
            return string
        }
        return String(data: data, encoding: .utf8) ?? ""
    }
}

// MARK: - Host shell & host filesystem (SSH hosts)

extension HostSession {
    /// True when this host can open a host shell / browse the host
    /// filesystem — i.e. it is a connected SSH host.
    public var supportsHostAccess: Bool {
        sshClientFactory != nil && status.isConnected
    }

    /// Opens an interactive PTY shell on the SSH host over a dedicated
    /// connection (independent of the Docker tunnel).
    public func openHostShell() throws -> HostShellSession {
        guard let factory = sshClientFactory else {
            throw DockerError.connectionFailed(String(localized: "A host shell requires a connected SSH host", bundle: .module))
        }
        return HostShellSession(shell: SSHHostShell(makeClient: factory))
    }

    /// The SFTP browser for the host filesystem, created on first use and
    /// torn down on disconnect.
    public func hostFileSystem() throws -> SSHHostFileSystem {
        guard let factory = sshClientFactory else {
            throw DockerError.connectionFailed(String(localized: "Host file browsing requires a connected SSH host", bundle: .module))
        }
        if let existing = hostFileSystemStorage { return existing }
        let fs = SSHHostFileSystem(makeClient: factory)
        hostFileSystemStorage = fs
        return fs
    }
}

// MARK: - Interactive exec

extension HostSession {
    /// Creates and starts a single-command interactive exec, returning a live
    /// `ExecSession` the UI drives. The command is run with a TTY. Shell
    /// fallback (e.g. try `bash` then `sh`) is the caller's concern: this method
    /// runs exactly one command and surfaces the failure if it cannot start.
    public func openExecSession(containerID: String, command: [String]) async throws -> ExecSession {
        guard let client else {
            throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module))
        }
        let execID = try await client.createExec(containerID: containerID, command: command, tty: true)
        let connection = try await client.startExecHijacked(execID: execID, tty: true)
        return ExecSession(execID: execID, tty: true, connection: connection, client: client)
    }
}

// MARK: - Container management wrappers
//
// Thin pass-throughs over the DockerClient endpoints used by the container
// views. They follow the existing perform/refresh style: surface failures via
// `lastError` where a Bool/void result is enough, and rethrow where the view
// needs the value or wants inline error handling.

extension HostSession {
    /// Creates a container from `config` and immediately starts it, refreshing
    /// the list afterwards. Returns the new container ID, or throws so the
    /// caller can offer a "pull image and retry" path on a 404.
    @discardableResult
    public func createAndRun(_ config: ContainerCreateRequest) async throws -> String {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        try await awaitDiskAccess(bindSources(of: config))
        let id = try await client.createContainer(config: config, name: config.name)
        try await client.startContainer(id: id)
        await refreshContainers()
        return id
    }

    /// A container that stopped soon after it was started.
    public struct EarlyExit: Sendable, Equatable {
        /// nil where the runtime does not report it (apple/container).
        public var exitCode: Int?
        public init(exitCode: Int?) { self.exitCode = exitCode }
    }

    /// Watches a container that was just started for `window`. Returns an
    /// ``EarlyExit`` when it stopped in that time, so a create sheet can say
    /// "Exited (code N)" instead of closing as if all went well. Returns nil
    /// while it still runs, or when it can no longer be inspected.
    public func earlyExit(
        containerID: String,
        window: Duration = .seconds(3),
        interval: Duration = .milliseconds(500)
    ) async -> EarlyExit? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: window)
        while !Task.isCancelled {
            if let details = await details(for: containerID),
               [.exited, .dead].contains(details.state.status) {
                return EarlyExit(exitCode: host.isAppleContainer ? nil : details.state.exitCode)
            }
            guard clock.now < deadline else { return nil }
            try? await Task.sleep(for: interval)
        }
        return nil
    }

    /// Creates a container from `config` without starting it.
    @discardableResult
    public func createContainer(_ config: ContainerCreateRequest) async throws -> String {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        try await awaitDiskAccess(bindSources(of: config))
        let id = try await client.createContainer(config: config, name: config.name)
        await refreshContainers()
        return id
    }

    /// Renames a container, refreshing the list. Returns false on failure.
    @discardableResult
    public func rename(containerID: String, to name: String) async -> Bool {
        await mutate(refresh: refreshContainers) {
            try await $0.renameContainer(id: containerID, to: name)
        }
    }

    /// Commits a container to a new image and refreshes the image list.
    /// Returns false on failure. `pause` defaults to true, the same as Docker.
    @discardableResult
    public func commit(
        containerID: String,
        repo: String,
        tag: String,
        comment: String,
        author: String = "",
        pause: Bool = true
    ) async -> Bool {
        await mutate(refresh: refreshImages) {
            _ = try await $0.commitContainer(
                id: containerID, repo: repo, tag: tag, comment: comment, author: author, pause: pause
            )
        }
    }

    /// Updates a container's restart policy, refreshing the list afterwards.
    @discardableResult
    public func updateRestartPolicy(containerID: String, policy: String, maxRetries: Int) async -> Bool {
        await mutate(refresh: refreshContainers) {
            try await $0.updateRestartPolicy(id: containerID, policy: policy, maxRetries: maxRetries)
        }
    }

    /// Removes all stopped containers. Returns the prune result, or nil on
    /// failure (recorded in `lastError`).
    public func pruneStoppedContainers() async -> PruneResult? {
        await mutateValue(refresh: refreshContainers) { try await $0.pruneContainers() }
    }

    /// Opens the export byte stream for a container's filesystem (a tar).
    public func exportFilesystem(containerID: String) async throws -> DockerByteStream {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        return try await client.exportContainer(id: containerID)
    }

    // MARK: Processes

    /// Lists the running processes inside a container (`docker top`).
    public func processes(containerID: String) async throws -> ContainerTop {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        return try await client.containerProcesses(id: containerID)
    }

    // MARK: Changes

    /// The paths that a container added, changed or deleted compared to its
    /// image (`docker diff`). The decode runs in the client actor.
    public func containerChanges(containerID: String) async throws -> [ContainerChange] {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        return try await client.containerChanges(id: containerID)
    }

    // MARK: Files

    /// Lists a directory inside a container with `ls` over exec. Without a
    /// usable shell it falls back to the archive listing, which tars the
    /// subtree (bounded at 64 MB); apple/container hosts have no fallback.
    public func listDirectory(containerID: String, path: String) async throws -> [ContainerFileEntry] {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        do {
            return try await client.listDirectoryFast(containerID: containerID, path: path)
        } catch let error as ExecListError {
            // No shell / command failed — fall back to the archive listing.
            return try await client.listDirectoryFallback(after: error, containerID: containerID, path: path)
        }
    }

    /// Downloads a path from a container as a tar byte stream.
    public func downloadArchive(containerID: String, path: String) async throws -> DockerByteStream {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        return try await client.downloadArchive(containerID: containerID, path: path)
    }

    /// Uploads a tar archive into a container at `path`.
    public func uploadArchive(containerID: String, path: String, tar: Data) async throws {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        try await client.uploadArchive(containerID: containerID, path: path, tar: tar)
    }
}

// MARK: - Resource operations (M7)
//
// Wrappers for the image / volume / network / system resource views. Same
// style as the rest of the file: void/Bool/optional results record failures in
// `lastError`; streaming + value-returning calls rethrow so the view can drive
// inline feedback. Each mutation refreshes the affected list on success.

extension HostSession {
    // MARK: Images

    /// Pulls an image, returning the daemon's live per-layer progress stream.
    /// Pull errors surface as a thrown `DockerError` from the stream itself.
    /// Callers should `refreshImages()` once the stream finishes.
    public func pullImage(
        reference: String,
        auth: RegistryAuth? = nil,
        platform: String? = nil
    ) async throws -> AsyncThrowingStream<PullProgress, Error> {
        guard let client else {
            throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module))
        }
        // When the caller didn't pass explicit credentials, resolve them from
        // `~/.docker/config.json` the way the docker CLI would. This is what
        // lets create-and-run, quick-run and compose pull private images without
        // each call site wiring up auth. apple/container pulls go through its own
        // CLI, which handles auth itself, so we leave those anonymous here.
        let resolvedAuth: RegistryAuth?
        if let auth {
            resolvedAuth = auth
        } else if host.isAppleContainer {
            resolvedAuth = nil
        } else {
            resolvedAuth = await registryCredentials.auth(forImageReference: reference)
        }
        return try await client.pullImage(reference: reference, auth: resolvedAuth, platform: platform)
    }

    /// Builds an image from a local context directory, returning the build log.
    /// Works on every engine: apple/container via its CLI, Docker (local and
    /// over SSH) via the daemon `/build` tar upload. Refreshes images on success.
    @discardableResult
    public func buildImage(_ spec: ImageBuildSpec) async throws -> String {
        var log = ""
        for try await line in try buildImageStream(spec) {
            log += line.text
        }
        return log
    }

    /// Builds an image, streaming the build log line by line. Refreshes the
    /// image list once the stream completes (the caller awaits the final yield).
    /// Records the build in `buildHistory`.
    public func buildImageStream(
        _ spec: ImageBuildSpec
    ) throws -> AsyncThrowingStream<BuildLogLine, Error> {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        let upstream = client.buildImageStream(spec)
        let recordID = buildHistory?.begin(spec, hostID: host.id)
        return AsyncThrowingStream { continuation in
            let task = Task {
                var recorder = BuildLogRecorder()
                do {
                    for try await line in upstream {
                        recorder.append(line)
                        continuation.yield(line)
                    }
                    try Task.checkCancellation()
                    self.finishBuildRecord(recordID, recorder: recorder, error: nil)
                    await self.refreshImages()
                    continuation.finish()
                } catch {
                    self.finishBuildRecord(recordID, recorder: recorder, error: error)
                    await self.refreshImages()
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Returns the layer history for an image (newest first), or nil on failure.
    /// The detail view loads it on its own, so no connection gives nil quietly.
    public func imageHistory(id: String) async -> [ImageHistoryEntry]? {
        guard client != nil else { return nil }
        return await mutateValue { try await $0.imageHistory(id: id) }
    }

    /// Adds a `repo:tag` to an existing image. Refreshes images on success.
    @discardableResult
    public func tagImage(id: String, repo: String, tag: String) async -> Bool {
        await mutate(refresh: refreshImages) {
            try await $0.tagImage(id: id, repo: repo, tag: tag)
        }
    }

    /// Removes an image. Refreshes images on success.
    @discardableResult
    public func removeImage(id: String, force: Bool = false) async -> Bool {
        await mutate(refresh: refreshImages) {
            try await $0.removeImage(id: id, force: force)
        }
    }

    /// Prunes images. When `dangling` is true only untagged layers are removed;
    /// otherwise all unused images are pruned. Refreshes images on success.
    public func pruneImages(dangling: Bool) async -> PruneResult? {
        await mutateValue(refresh: refreshImages) { try await $0.pruneImages(dangling: dangling) }
    }

    // MARK: Volumes

    /// Creates a volume and refreshes the list on success.
    @discardableResult
    public func createVolume(
        name: String,
        driver: String = "local",
        labels: [String: String] = [:],
        driverOptions: [String: String] = [:]
    ) async -> Volume? {
        await mutateValue(refresh: refreshVolumes) {
            try await $0.createVolume(name: name, driver: driver, labels: labels, driverOptions: driverOptions)
        }
    }

    /// Removes a volume. Refreshes the list on success.
    @discardableResult
    public func removeVolume(name: String, force: Bool = false) async -> Bool {
        await mutate(refresh: refreshVolumes) {
            try await $0.removeVolume(name: name, force: force)
        }
    }

    /// Prunes unused volumes. Refreshes the list on success.
    public func pruneVolumes() async -> PruneResult? {
        await mutateValue(refresh: refreshVolumes) { try await $0.pruneVolumes() }
    }

    // MARK: Networks

    /// Creates a network and refreshes the list on success. Returns the new id.
    @discardableResult
    public func createNetwork(
        name: String,
        driver: String = "bridge",
        labels: [String: String] = [:]
    ) async -> String? {
        await mutateValue(refresh: refreshNetworks) {
            try await $0.createNetwork(name: name, driver: driver, labels: labels)
        }
    }

    /// Removes a network. Refreshes the list on success.
    @discardableResult
    public func removeNetwork(id: String) async -> Bool {
        await mutate(refresh: refreshNetworks) {
            try await $0.removeNetwork(id: id)
        }
    }

    /// Prunes unused networks. Refreshes the list on success.
    public func pruneNetworks() async -> PruneResult? {
        await mutateValue(refresh: refreshNetworks) { try await $0.pruneNetworks() }
    }

    /// Attaches a container to a network. Refreshes networks on success.
    @discardableResult
    public func connectContainer(networkID: String, containerID: String) async -> Bool {
        await mutate(refresh: refreshNetworks) {
            try await $0.connectContainer(networkID: networkID, containerID: containerID)
        }
    }

    /// Detaches a container from a network. Refreshes networks on success.
    @discardableResult
    public func disconnectContainer(
        networkID: String,
        containerID: String,
        force: Bool = false
    ) async -> Bool {
        await mutate(refresh: refreshNetworks) {
            try await $0.disconnectContainer(networkID: networkID, containerID: containerID, force: force)
        }
    }

    // MARK: System

    /// Returns aggregate disk usage across images, containers and volumes,
    /// or nil on failure. Views load this in the background (footers, gauges,
    /// a 30 s poll), so a failure or no connection gives nil without an alert.
    public func systemDF() async -> SystemDiskUsage? {
        guard let client else { return nil }
        return await fetch { try await client.systemDF() }
    }

    /// Live aggregate load across the host's running containers: total CPU
    /// percentage (100 = one core) and memory used.
    ///
    /// Uses immediate one-shot stats (cheap even over the serialized SSH
    /// tunnel) and derives each container's CPU from the counter delta
    /// against the previous call, the same way `docker stats` does between
    /// frames. The first call after connect reports CPU as 0 — the baseline
    /// is established then. Containers that vanish mid-sample are skipped.
    public func containerLoad() async -> ContainerLoad? {
        guard let client else { return nil }
        // The hidden builder and debug sidecars do not count, as in the lists.
        let running = visibleContainers.filter { $0.state.isRunning }.map(\.id)
        guard !running.isEmpty else {
            loadBaseline = [:]
            return ContainerLoad(cpuPercent: 0, memoryUsedBytes: 0, sampled: 0)
        }

        let samples = await withTaskGroup(of: (String, ContainerStatsSample)?.self) { group in
            for id in running {
                group.addTask {
                    guard let sample = try? await client.containerStatsOnce(id: id) else { return nil }
                    return (id, sample)
                }
            }
            var collected: [(String, ContainerStatsSample)] = []
            for await pair in group {
                if let pair { collected.append(pair) }
            }
            return collected
        }

        let now = Date.now
        var points: [String: ContainerLoadPoint] = [:]
        var baseline: [String: ContainerCounters] = [:]
        for (id, sample) in samples {
            let counters = ContainerCounters(sample, date: now)
            points[id] = LoadMath.point(previous: loadBaseline[id], current: counters)
            baseline[id] = counters
        }
        loadBaseline = baseline

        let total = LoadMath.total(Array(points.values), date: now)
        return ContainerLoad(
            cpuPercent: total.cpuPercent,
            memoryUsedBytes: total.memoryBytes,
            sampled: samples.count,
            points: points
        )
    }

    /// Prunes the builder cache. Returns the reclaimed space report.
    public func pruneBuildCache() async -> PruneResult? {
        await mutateValue { try await $0.pruneBuildCache() }
    }

    /// Raw network inspect decoded into a minimal shape exposing the connected
    /// containers, used by `NetworkDetailView` to list attachments. Reuses the
    /// existing `rawInspectNetwork` so no new endpoint is required.
    public func networkContainers(id: String) async -> [NetworkAttachedContainer] {
        let json = await rawInspectNetwork(id: id)
        guard let data = json.data(using: .utf8) else { return [] }
        return NetworkAttachedContainer.decode(fromInspect: data)
    }
}

/// Aggregate live load across a host's running containers, for the Overview
/// dashboard. CPU is the sum of per-container percentages (100 = one core).
public struct ContainerLoad: Sendable, Hashable {
    public let cpuPercent: Double
    public let memoryUsedBytes: Int64
    /// How many running containers the sample covers.
    public let sampled: Int
    /// The load of each sampled container, by container id.
    public var points: [String: ContainerLoadPoint] = [:]
}

/// One point of a host's rolling load history (`HostSession.loadHistory`).
public struct LoadSample: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    /// 0…1 of the host's total CPU capacity.
    public let cpuFraction: Double
    /// Sum of per-container CPU percentages (100 = one core).
    public let cpuPercent: Double
    /// 0…1 of the host's physical memory.
    public let memFraction: Double
    public let memBytes: Int64
    /// How many running containers the sample covers.
    public let sampled: Int
    /// Network and disk rates across the sampled containers, bytes per second.
    public var networkInRate: Double = 0
    public var networkOutRate: Double = 0
    public var diskReadRate: Double = 0
    public var diskWriteRate: Double = 0

    public var networkRate: Double { networkInRate + networkOutRate }
    public var diskRate: Double { diskReadRate + diskWriteRate }
}

extension HostSession {
    /// Starts (or restarts) the periodic reconcile + heartbeat loop. Runs for
    /// the whole connected lifetime, independent of the live event stream.
    ///
    /// The event stream delivers instant updates, but it has two blind spots —
    /// especially over SSH: a `/events` message can be missed, and the stream
    /// can silently stall when the connection goes half-open (laptop sleep,
    /// network change, NAT timeout) — no error, no EOF, just nothing, so
    /// `consumeEvents` waits forever. Either way the container list, the
    /// running/stopped state, and the counts would freeze, and a manual Refresh
    /// would fail silently against the dead tunnel.
    ///
    /// This loop re-fetches the full list on the configured cadence so the UI
    /// always converges even when events are lost, and a failed round-trip whose
    /// ping also fails hands over to the reconnect path instead of holding a
    /// stale list (the reconnect detection lives in `refreshContainers`).
    private func startReconcileLoop() {
        reconcileTask?.cancel()
        reconcileTask = Task { [weak self] in
            while !Task.isCancelled {
                let waited = await self?.sleepForPollInterval(retryBackoff: 0) ?? false
                if !waited { break }
                guard let self, !Task.isCancelled, self.status.isConnected else { continue }
                await self.refreshContainers()
            }
        }
    }

    /// Starts (or restarts) the background load sampler. One sample every 5 s
    /// per host, independent of every other host and of what's on screen.
    private func startLoadSampling() {
        loadSamplingTask?.cancel()
        loadSamplingTask = Task { [weak self] in
            // Establish the CPU delta baseline right away so the first
            // recorded sample carries a real CPU figure, not zero.
            _ = await self?.containerLoad()
            try? await Task.sleep(for: .seconds(2))
            while !Task.isCancelled {
                guard let self else { return }
                await self.recordLoadSample()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func recordLoadSample() async {
        guard status.isConnected, let info, let load = await containerLoad() else { return }
        let cpuCapacity = Double(max(info.ncpu, 1)) * 100.0
        let memTotal = Double(max(info.memTotal, 1))
        let total = LoadMath.total(Array(load.points.values), date: .now)
        containerLoadHistory.record(load.points)
        loadHistory.append(
            LoadSample(
                date: .now,
                cpuFraction: min(load.cpuPercent / cpuCapacity, 1.0),
                cpuPercent: load.cpuPercent,
                memFraction: min(Double(load.memoryUsedBytes) / memTotal, 1.0),
                memBytes: load.memoryUsedBytes,
                sampled: load.sampled,
                networkInRate: total.networkInRate,
                networkOutRate: total.networkOutRate,
                diskReadRate: total.diskReadRate,
                diskWriteRate: total.diskWriteRate
            )
        )
        if loadHistory.count > Self.loadHistoryWindow {
            loadHistory.removeFirst(loadHistory.count - Self.loadHistoryWindow)
        }
    }
}

/// One container attached to a network, decoded from the `Containers` map of a
/// raw network inspect (`GET /networks/{id}`). Kept local to AppCore so the
/// resource views can render attachments without a dedicated DockerKit model.
public struct NetworkAttachedContainer: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let ipv4Address: String
    public let ipv6Address: String

    public var displayName: String {
        name.isEmpty ? String(id.prefix(12)) : name
    }

    /// Decodes the `Containers` object of a network inspect body.
    static func decode(fromInspect data: Data) -> [NetworkAttachedContainer] {
        guard
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let map = root["Containers"] as? [String: Any]
        else { return [] }

        var result: [NetworkAttachedContainer] = []
        for (containerID, value) in map {
            let entry = value as? [String: Any] ?? [:]
            result.append(
                NetworkAttachedContainer(
                    id: containerID,
                    name: entry["Name"] as? String ?? "",
                    ipv4Address: entry["IPv4Address"] as? String ?? "",
                    ipv6Address: entry["IPv6Address"] as? String ?? ""
                )
            )
        }
        return result.sorted { $0.displayName.lowercased() < $1.displayName.lowercased() }
    }
}
