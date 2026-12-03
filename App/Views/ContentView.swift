import SwiftUI
import AppCore
import DockerKit

/// The sections each host exposes in the sidebar.
enum HostSection: String, Hashable, CaseIterable, Identifiable {
    case overview
    case containers
    case images
    case builds
    case models
    case volumes
    case networks
    case machines
    case clusters
    case hostFiles
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: String(localized: "Overview")
        case .containers: String(localized: "Containers")
        case .images: String(localized: "Images")
        case .builds: String(localized: "Builds")
        case .models: String(localized: "Models")
        case .volumes: String(localized: "Volumes")
        case .networks: String(localized: "Networks")
        case .machines: String(localized: "Machines")
        case .clusters: String(localized: "Clusters")
        case .hostFiles: String(localized: "Host Files")
        case .system: String(localized: "System")
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "gauge.with.dots.needle.50percent"
        case .containers: "shippingbox"
        case .images: "square.stack.3d.up"
        case .builds: "hammer"
        case .models: "brain"
        case .volumes: "externaldrive"
        case .networks: "network"
        case .machines: "cube.transparent"
        case .clusters: "steeringwheel"
        case .hostFiles: "folder"
        case .system: "gearshape.2"
        }
    }

    /// Sections without a master list: they fill the width next to the
    /// sidebar instead of leaving an empty detail column.
    var isFullWidth: Bool {
        switch self {
        case .overview, .builds, .models, .hostFiles, .system: true
        default: false
        }
    }

    /// Sections shown for a host: SFTP-backed host file browsing exists only
    /// for SSH hosts; `container machine` exists only for apple/container, and
    /// `container cluster` only when its CLI is 1.5 or later; Models only on
    /// Docker hosts where Docker Model Runner answered.
    static func sections(for host: DockerHost, clusters: Bool = false, models: Bool = false) -> [HostSection] {
        allCases.filter { section in
            switch section {
            case .hostFiles: host.isSSH
            case .machines: host.isAppleContainer
            case .clusters: host.isAppleContainer && clusters
            case .models: !host.isAppleContainer && models
            case .system: host.isAppleContainer
            default: true
            }
        }
    }
}

/// An opened Compose file awaiting the Compose Up sheet. Identifiable so it can
/// drive a `.sheet(item:)`.
struct ComposeFileRequest: Identifiable {
    let id = UUID()
    let url: URL
}

/// A dropped/opened Dockerfile awaiting the Build Image sheet. Identifiable so
/// it can drive a `.sheet(item:)`.
struct DockerfileBuildRequest: Identifiable {
    let id = UUID()
    let url: URL
}

/// One atomic value drives the setup sheet and supplies all of its content.
/// A Boolean presentation flag can outlive a separate optional status value,
/// causing SwiftUI to present an empty sheet when the status is absent.
private struct ContainerSetupRequest: Identifiable {
    let id = UUID()
    let status: ContainerTooling.Status
}

/// A sidebar selection identifies both the host and the section within it.
struct SidebarSelection: Hashable {
    var hostID: UUID
    var section: HostSection
}

/// Top-level sidebar item: the cross-host dashboard or a section of a host.
enum SidebarItem: Hashable {
    case dashboard
    /// Resource Usage: the running containers of every host in one table.
    case usage
    /// The Kubernetes browser; it reads kubeconfig contexts, not a host.
    case kubernetes
    case host(SidebarSelection)

    var hostSelection: SidebarSelection? {
        if case .host(let selection) = self { return selection }
        return nil
    }
}

/// Identifies the item shown in the detail column. The host comes from the
/// sidebar selection; these cases carry the per-section resource id.
enum DetailSelection: Hashable {
    case container(String)
    case image(String)
    case volume(String)
    case network(String)
    case machine(String)
    /// A Docker Model Runner model, by its id (digest).
    case model(String)
    case cluster(String)
    case appleSystem(String)
    /// Several items of one list; the detail column shows a summary.
    case many(BulkResource, Set<String>)

    /// The id of the selected list item; nil for a System pane or several items.
    var resourceID: String? {
        switch self {
        case .container(let id), .image(let id), .volume(let id), .network(let id),
             .machine(let id), .cluster(let id), .model(let id):
            id
        case .appleSystem, .many:
            nil
        }
    }

    /// The list of a container, image, volume or network selection.
    var bulkResource: BulkResource? {
        switch self {
        case .container: .containers
        case .image: .images
        case .volume: .volumes
        case .network: .networks
        case .many(let resource, _): resource
        case .machine, .cluster, .model, .appleSystem: nil
        }
    }

    /// One id gives the plain detail, several give the summary, none clears.
    static func from(_ ids: Set<String>, resource: BulkResource) -> DetailSelection? {
        if ids.count > 1 { return .many(resource, ids) }
        guard let id = ids.first else { return nil }
        return switch resource {
        case .containers: .container(id)
        case .images: .image(id)
        case .volumes: .volume(id)
        case .networks: .network(id)
        }
    }

    /// The selected ids when this selection belongs to `resource`.
    func ids(for resource: BulkResource) -> Set<String> {
        switch (self, resource) {
        case (.many(let owner, let ids), _): owner == resource ? ids : []
        case (.container(let id), .containers), (.image(let id), .images),
             (.volume(let id), .volumes), (.network(let id), .networks):
            [id]
        default: []
        }
    }
}

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    /// Land on the fleet dashboard at launch.
    @State private var selection: SidebarItem? = .dashboard
    @State private var detailSelection: DetailSelection?
    /// Shared by the two- and three-column layouts so a hidden sidebar stays
    /// hidden when the section changes.
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    /// Detail item to restore right after a programmatic sidebar jump (the
    /// `onChange(of: selection)` handler clears `detailSelection` otherwise).
    @State private var pendingDetailSelection: DetailSelection?
    @State private var showingAddHost = false
    /// The "Move from Docker Desktop or OrbStack" assistant (spec 026).
    /// The step it opens at; nil when it is closed.
    @State private var migrationRequest: MigrationStep?
    @State private var hostRemoval: DestructiveAction?
    /// A Compose file opened from Finder/menu, awaiting the Compose Up sheet.
    @State private var composeRequest: ComposeFileRequest?
    /// A Dockerfile dropped/opened, awaiting the Build Image sheet.
    @State private var buildRequest: DockerfileBuildRequest?
    @State private var devContainerRequest: DevContainerRequest?
    @State private var rejectedDrop: RejectedDockerfile?
    /// Whether a drag is currently hovering a valid drop over the window.
    @State private var isDropTargeted = false
    /// apple/container setup is presented only with a status payload.
    @State private var containerSetupRequest: ContainerSetupRequest?
    @State private var showingPalette = false
    @State private var showingDiagnostics = false
    /// The window of this ContentView; links act only on the target window.
    @State private var hostWindow: NSWindow?
    /// The palette result to run once the palette sheet has closed.
    @State private var paletteChoice: PaletteChoice?
    @State private var paletteConfirm: DestructiveAction?
    @State private var paletteConfirmHost: UUID?
    @State private var paletteRecents = PaletteRecents.load()
    #if DEBUG
    @State private var testPromptSession: HostSession?
    #endif

    /// A file or folder opened from Finder or the Dock goes to one window: the
    /// key main window, else the front one (spec 033).
    private var isOpenTarget: Bool { hostWindow == nil || hostWindow === AppLinkTarget.window }

    /// The URL of an open request that did not go through a buffer (an open
    /// from inside a window). A window that does not know its NSWindow yet
    /// leaves it, so that two new windows do not both show the sheet.
    private func posted(_ note: Notification) -> URL? {
        hostWindow == nil ? nil : note.object as? URL
    }

    /// Hosts whose sidebar section is collapsed; persisted across launches.
    @State private var collapsedHosts: Set<UUID> = ContentView.loadCollapsedHosts()

    private static func loadCollapsedHosts() -> Set<UUID> {
        let raw = UserDefaults.standard.stringArray(forKey: "collapsedHosts") ?? []
        return Set(raw.compactMap { UUID(uuidString: $0) })
    }

    private func expansionBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { !collapsedHosts.contains(id) },
            set: { expanded in
                if expanded { collapsedHosts.remove(id) } else { collapsedHosts.insert(id) }
                UserDefaults.standard.set(collapsedHosts.map(\.uuidString), forKey: "collapsedHosts")
            }
        )
    }

    /// The first session currently awaiting a host-key trust decision, if any.
    private var hostKeySession: HostSession? {
        #if DEBUG
        if let testPromptSession, testPromptSession.pendingHostKeyPrompt != nil {
            return testPromptSession
        }
        #endif
        return model.sessions.first { $0.pendingHostKeyPrompt != nil }
    }

    /// The first session currently awaiting a credential, if any.
    private var credentialSession: HostSession? {
        #if DEBUG
        if let testPromptSession, testPromptSession.pendingCredentialRequest != nil {
            return testPromptSession
        }
        #endif
        return model.sessions.first { $0.pendingCredentialRequest != nil }
    }

    // The modifier chain is split into helpers: as one expression it exceeds
    // the type checker's time budget on CI runners.
    var body: some View {
        withCommandPalette(withHostPrompts(withSetupAndLaunchTasks(withRefreshAndFileOpening(withSelectionTracking(splitView)))))
    }

    private func withSelectionTracking(_ content: some View) -> some View {
        content
        .navigationTitle("Gantry")
        .overlay(alignment: .bottom) { PendingRemovalToast(queue: model.pendingRemovals) }
        // A remove that waits for an undo runs when the window closes.
        .onDisappear { Task { await model.pendingRemovals.commitAll() } }
        .focusedSceneValue(\.gantrySection, focusedSection)
        .onChange(of: selection) {
            // Switching host or section clears the stale detail selection —
            // unless a programmatic jump staged a target to restore.
            detailSelection = pendingDetailSelection
            pendingDetailSelection = nil
        }
        .onChange(of: liveDetailIDs) { old, new in
            // Removed items leave a multi-selection; the rest stays selected.
            if case .many(let resource, let ids) = detailSelection {
                let kept = ids.intersection(new)
                if kept != ids { detailSelection = .from(kept, resource: resource) }
                return
            }
            // The selected item was removed: go back to no selection instead
            // of a "… Unavailable" page.
            guard let id = detailSelection?.resourceID, old.contains(id), !new.contains(id) else { return }
            detailSelection = nil
        }
        .onChange(of: model.sessions.map(\.id)) { _, ids in
            // A host can go away without the sidebar (the Local host is hidden
            // when Docker is missing); do not stay on a section of it.
            if let hostID = selection?.hostSelection?.hostID, !ids.contains(hostID) {
                selection = .dashboard
            }
        }
    }

    private func withRefreshAndFileOpening(_ content: some View) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: .gantryRefreshAll)) { _ in
            refreshAllHosts()
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryRefreshSection)) { note in
            refreshWithoutSectionView(note.object as? HostSection)
        }
        .sheet(isPresented: $showingAddHost) {
            AddHostSheet()
        }
        .sheet(isPresented: $showingDiagnostics) {
            DiagnosticsSheet()
                .environment(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryShowDiagnostics)) { _ in
            guard hostWindow == nil || hostWindow === AppLinkTarget.window else { return }
            showingDiagnostics = true
        }
        .sheet(item: $migrationRequest) { step in
            MigrationAssistantSheet(step: step)
                .environment(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryShowMigration)) { _ in
            guard isOpenTarget else { return }
            migrationRequest = .hosts
        }
        .sheet(item: $composeRequest) { request in
            ComposeUpSheet(fileURL: request.url)
                .environment(model)
        }
        .sheet(item: $buildRequest) { request in
            BuildImageSheet(dockerfileURL: request.url)
                .environment(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryOpenComposeFile)) { note in
            guard isOpenTarget else { return }
            if let url = PendingComposeOpens.drain().last ?? posted(note) {
                composeRequest = ComposeFileRequest(url: url)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryOpenDockerfile)) { note in
            guard isOpenTarget else { return }
            if let url = PendingDockerfileOpens.drain().last ?? posted(note) {
                buildRequest = DockerfileBuildRequest(url: url)
            }
        }
        .sheet(item: $devContainerRequest) { request in
            DevContainerSheet(model: request.model ?? DevContainerModel(url: request.url))
                .environment(model)
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantryOpenDevContainer)) { note in
            guard isOpenTarget else { return }
            if let url = PendingDevContainerOpens.drain().last {
                devContainerRequest = DevContainerRequest(url: url)
            } else if hostWindow != nil, let request = note.object as? DevContainerRequest {
                devContainerRequest = request
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
        .overlay {
            if isDropTargeted { dropOverlay }
        }
        .rejectedDockerfileAlert($rejectedDrop)
        .onReceive(NotificationCenter.default.publisher(for: .gantrySelectHostContainers)) { note in
            if let hostID = note.object as? UUID {
                selection = .host(SidebarSelection(hostID: hostID, section: .containers))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .gantrySelectContainer)) { note in
            if let jump = note.object as? ContainerJump {
                selectContainer(jump)
            }
        }
        .onAppear {
            // Drain any files opened before the window was ready (cold launch
            // via Finder).
            for url in PendingComposeOpens.drain() { composeRequest = ComposeFileRequest(url: url) }
            for url in PendingDockerfileOpens.drain() { buildRequest = DockerfileBuildRequest(url: url) }
            for url in PendingDevContainerOpens.drain() { devContainerRequest = DevContainerRequest(url: url) }
            if let jump = PendingContainerJump.take() { selectContainer(jump) }
        }
    }

    private func withSetupAndLaunchTasks(_ content: some View) -> some View {
        content
        .sheet(item: $containerSetupRequest) { request in
            ContainerSetupSheet(status: request.status) { snoozeContainerCheck() }
        }
        .task { await checkContainerToolingAtLaunch() }
        #if DEBUG
        .task { await runTestPromptScenario() }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .gantryShowContainerSetup)) { _ in
            Task {
                let status = await containerToolingStatus()
                containerSetupRequest = ContainerSetupRequest(status: status)
            }
        }
    }

    private func withHostPrompts(_ content: some View) -> some View {
        content
        .sheet(isPresented: hostKeySheetBinding) {
            if let session = hostKeySession, let prompt = session.pendingHostKeyPrompt {
                HostKeySheet(session: session, prompt: prompt)
            }
        }
        .sheet(isPresented: credentialSheetBinding) {
            if let session = credentialSession, let request = session.pendingCredentialRequest {
                CredentialSheet(session: session, request: request)
            }
        }
        .destructiveConfirmation($hostRemoval) { action, _ in
            guard let hostID = await HostRemoval.remove(action, from: model) else { return }
            if selection?.hostSelection?.hostID == hostID { selection = .dashboard }
        }
        .toolbar { ActivityToolbarItem() }
    }

    private func withCommandPalette(_ content: some View) -> some View {
        content
        .onReceive(NotificationCenter.default.publisher(for: .gantryShowPalette)) { _ in
            showingPalette = true
            // The Kubernetes section loads the contexts when it opens. Load
            // them here too, so that the palette shows them before that.
            if model.kubernetes.contexts.isEmpty {
                Task { await model.kubernetes.prepare() }
            }
        }
        .background(WindowReader { window in if hostWindow !== window { hostWindow = window } })
        .onReceive(NotificationCenter.default.publisher(for: .gantryOpenLink)) { _ in
            guard hostWindow == nil || hostWindow === AppLinkTarget.window else { return }
            PendingAppLinks.drain().forEach(apply)
        }
        .onAppear { PendingAppLinks.drain().forEach(apply) }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .gantryDumpState)) { note in
            guard let path = note.object as? String, hostWindow === AppLinkTarget.window else { return }
            let windows = NSApp.windows.map { "\($0.identifier?.rawValue ?? "-") visible=\($0.isVisible)" }
            let state: [String: String] = [
                "windows": windows.joined(separator: "; "),
                "selection": selection.map { String(describing: $0) } ?? "none",
                "detail": detailSelection.map { String(describing: $0) } ?? "none",
                "palette": String(showingPalette),
                "diagnostics": String(showingDiagnostics),
                "migration": migrationRequest.map { String(describing: $0) } ?? "none",
                "hosts": model.sessions.map { "\($0.host.name)=\($0.id)" }.joined(separator: ", "),
            ]
            let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys])
            let url = URL(fileURLWithPath: path)
            try? data?.write(to: url)
        }
        #endif
        // The choice runs after the sheet closes, so a confirmation or
        // another sheet it opens can be shown.
        .sheet(isPresented: $showingPalette, onDismiss: runPaletteChoice) {
            CommandPaletteView(
                items: PaletteSource.items(model: model), recents: paletteRecents.ids,
                showsAsk: AskSettings.isEnabled, choice: $paletteChoice
            )
        }
        .destructiveConfirmation($paletteConfirm) { action, force in
            guard let hostID = paletteConfirmHost, let session = model.session(id: hostID) else { return }
            await PaletteRunner.perform(action, force: force, on: session)
        }
    }

    private func runPaletteChoice() {
        guard let choice = paletteChoice else { return }
        paletteChoice = nil
        if !choice.item.target.hasPrefix(AskPalette.prefix) {
            paletteRecents.record(choice.item.id)
            paletteRecents.save()
        }
        PaletteRunner(
            model: model,
            navigate: navigate,
            showDashboard: { selection = .dashboard },
            showUsage: { selection = .usage },
            showKubernetes: { context in
                if let context { model.kubernetes.selectedContext = context }
                selection = .kubernetes
            },
            showAddHost: { showingAddHost = true },
            openSettings: { openSettings() },
            openHostTerminal: { openWindow(id: "hostTerminal", value: $0) },
            openAsk: { question in
                openWindow(id: AskRequest.windowID, value: AskRequest(question: question, hostID: selection?.hostSelection?.hostID))
            },
            confirm: { action, hostID in
                paletteConfirmHost = hostID
                paletteConfirm = action
            }
        ).run(choice.item, choice.action)
    }

    // MARK: - Refresh

    private func refreshAllHosts() {
        for session in model.sessions where session.status.isConnected {
            Task { await session.refreshAll() }
        }
    }

    /// ⌘R where no section view handles it: the dashboard refreshes every
    /// host, and a host that is down tries to connect again.
    private func refreshWithoutSectionView(_ section: HostSection?) {
        guard let section else {
            refreshAllHosts()
            return
        }
        guard section != .system,
              let hostID = selection?.hostSelection?.hostID,
              let session = model.session(id: hostID) else { return }
        switch session.status {
        case .failed, .disconnected: Task { await session.connect() }
        case .connected, .connecting: break
        }
    }

    // MARK: - Layout

    /// Sections without a master list fill the width next to the sidebar; a
    /// third column would only say "Nothing Selected".
    private var usesFullWidth: Bool {
        switch selection {
        case .dashboard, .usage, .kubernetes, nil: true
        case .host(let hostSelection): hostSelection.section.isFullWidth
        }
    }

    @ViewBuilder
    private var splitView: some View {
        if usesFullWidth {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarColumn
            } detail: {
                content
                    .navigationSplitViewColumnWidth(min: 640, ideal: 900)
            }
        } else {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarColumn
            } content: {
                content
                    .navigationSplitViewColumnWidth(min: 300, ideal: 440)
            } detail: {
                // The detail column hosts the container tab strip and the log
                // toolbar; below this width they overflow and SwiftUI clips them
                // centered, cutting both edges. Keep the column at least this wide.
                detail
                    .navigationSplitViewColumnWidth(min: 640, ideal: 820)
            }
        }
    }

    private var sidebarColumn: some View {
        sidebar
            .navigationSplitViewColumnWidth(min: 220, ideal: 250)
    }

    /// The section that the menu commands (⌘N, ⌘R) act on.
    private var focusedSection: FocusedSection? {
        switch selection {
        case .dashboard, .usage: FocusedSection(section: nil)
        case .host(let hostSelection): FocusedSection(section: hostSelection.section)
        case .kubernetes, nil: nil
        }
    }

    /// Ids of the items in the list that owns the detail selection; used to
    /// notice that the selected item was removed.
    /// The ids of the detail's list; items that wait for a remove count as gone.
    private var liveDetailIDs: [String] {
        guard let hostID = selection?.hostSelection?.hostID,
              let session = model.session(id: hostID),
              let detailSelection else { return [] }
        let ids = allDetailIDs(detailSelection, in: session)
        guard let resource = detailSelection.bulkResource else { return ids }
        let hidden = model.pendingRemovals.hiddenIDs(hostID: hostID, resource: resource)
        return hidden.isEmpty ? ids : ids.filter { !hidden.contains($0) }
    }

    private func allDetailIDs(_ detailSelection: DetailSelection, in session: HostSession) -> [String] {
        switch detailSelection {
        case .container: return session.containers.map(\.id)
        case .image: return session.images.map(\.id)
        case .volume: return session.volumes.map(\.name)
        case .network: return session.networks.map(\.id)
        case .machine: return session.machines.map(\.id)
        case .cluster: return session.clusters.map(\.name)
        case .model: return session.models.map(\.id)
        case .appleSystem: return []
        case .many(let resource, _): return bulkIDs(resource, in: session)
        }
    }

    private func bulkIDs(_ resource: BulkResource, in session: HostSession) -> [String] {
        switch resource {
        case .containers: session.containers.map(\.id)
        case .images: session.images.map(\.id)
        case .volumes: session.volumes.map(\.name)
        case .networks: session.networks.map(\.id)
        }
    }

    private var hostKeySheetBinding: Binding<Bool> {
        Binding(
            get: { hostKeySession != nil },
            set: { presented in
                // Dismissal without a button = reject.
                if !presented { hostKeySession?.submitHostKeyDecision(trust: false) }
            }
        )
    }

    private var credentialSheetBinding: Binding<Bool> {
        Binding(
            get: { credentialSession != nil },
            set: { presented in
                if !presented { credentialSession?.cancelCredential() }
            }
        )
    }

    // MARK: - apple/container tooling

    #if DEBUG
    private func runTestPromptScenario() async {
        let args = ProcessInfo.processInfo.arguments
        guard let scenario = args.first(where: {
            $0.hasPrefix("--gantry-test-clear-host-key") ||
            $0.hasPrefix("--gantry-test-clear-credential")
        }) else { return }
        let session = HostSession(host: DockerHost(name: "Prompt fixture", kind: .local))
        testPromptSession = session
        if scenario.contains("host-key") {
            Task { await session.testRequestHostKey() }
        } else {
            Task { await session.testRequestCredential() }
        }
        try? await Task.sleep(for: .seconds(5))
        if scenario.contains("disconnect") {
            await session.disconnect()
        } else if scenario.contains("host-key") {
            session.submitHostKeyDecision(trust: false)
        } else {
            session.cancelCredential()
        }
    }
    #endif

    /// The current app version, used to re-prompt once per Gantry update.
    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// Checks the apple/container CLI at launch. Prompts when it is missing or
    /// outdated, but only once per Gantry version and only if the user has an
    /// Apple Container host configured.
    private func checkContainerToolingAtLaunch() async {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // A populated request becoming absent used to leave the old Boolean
        // presenter true and display the observed empty modal.
        if args.contains("--gantry-test-clear-container-setup") {
            containerSetupRequest = ContainerSetupRequest(status: await containerToolingStatus())
            try? await Task.sleep(for: .seconds(8))
            containerSetupRequest = nil
            return
        }
        if args.contains("--gantry-test-no-container-check") { return }
        if args.contains(where: { $0.hasPrefix("--gantry-test-container-") }) {
            let status = await containerToolingStatus()
            if status.needsAttention {
                containerSetupRequest = ContainerSetupRequest(status: status)
            }
            return
        }
        #endif
        let hasAppleHost = model.sessions.contains { $0.host.isAppleContainer }
        guard hasAppleHost else { return }

        let key = "containerCheckDismissedVersion"
        if UserDefaults.standard.string(forKey: key) == appVersion { return }
        let status = await containerToolingStatus()
        if status.needsAttention {
            containerSetupRequest = ContainerSetupRequest(status: status)
        } else {
            // Up to date — record so we don't re-check until the next update.
            UserDefaults.standard.set(appVersion, forKey: key)
        }
    }

    private func containerToolingStatus() async -> ContainerTooling.Status {
        var status = await ContainerTooling.check()
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        // UI tests use a nonexistent override path, so the check never invokes
        // the user's container CLI. Override only the resulting state.
        if args.contains("--gantry-test-container-outdated") {
            status.state = .outdated(current: "0.12.0")
            status.brewAvailable = false
        } else if args.contains("--gantry-test-container-current") {
            status.state = .ok(version: ContainerTooling.minimumVersion)
            status.brewAvailable = false
        } else if args.contains(where: { $0.hasPrefix("--gantry-test-") }) {
            status.state = .notInstalled
            status.brewAvailable = false
        }
        #endif
        return status
    }

    /// Records that the prompt was handled for this Gantry version.
    private func snoozeContainerCheck() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--gantry-test-") }) { return }
        #endif
        UserDefaults.standard.set(appVersion, forKey: "containerCheckDismissedVersion")
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $selection) {
            Label("Dashboard", systemImage: "square.grid.2x2")
                .tag(SidebarItem.dashboard)
            Label("Resource Usage", systemImage: "chart.bar.xaxis")
                .tag(SidebarItem.usage)
            Label("Kubernetes", systemImage: "helm")
                .tag(SidebarItem.kubernetes)

            ForEach(model.sessions) { session in
                Section(isExpanded: expansionBinding(for: session.host.id)) {
                    ForEach(HostSection.sections(for: session.host, clusters: session.supportsClusters, models: session.supportsModels)) { section in
                        Label(section.title, systemImage: section.systemImage)
                            .tag(SidebarItem.host(SidebarSelection(hostID: session.host.id, section: section)))
                    }
                } header: {
                    HostSectionHeader(session: session) {
                        hostRemoval = HostRemoval.action(for: session)
                    }
                        .contextMenu {
                            Button {
                                Task {
                                    await session.disconnect()
                                    await session.connect()
                                }
                            } label: {
                                Label("Reconnect", systemImage: "arrow.clockwise")
                            }

                            Divider()
                            Button {
                                model.moveHost(id: session.host.id, by: -1)
                            } label: {
                                Label("Move Up", systemImage: "arrow.up")
                            }
                            .disabled(model.sessions.first?.id == session.id)
                            Button {
                                model.moveHost(id: session.host.id, by: 1)
                            } label: {
                                Label("Move Down", systemImage: "arrow.down")
                            }
                            .disabled(model.sessions.last?.id == session.id)

                            if session.supportsHostAccess {
                                Button {
                                    openWindow(id: "hostTerminal", value: session.host.id)
                                } label: {
                                    Label("Open Host Terminal", systemImage: "terminal")
                                }
                            }

                            if session.host.removable {
                                Divider()
                                Button(role: .destructive) {
                                    hostRemoval = HostRemoval.action(for: session)
                                } label: {
                                    Label("Remove Host…", systemImage: "trash")
                                }
                            }
                        }
                }
            }
        }
        // A bar on the glass sidebar: the system scroll edge effect
        // replaces the old `.bar` fill and divider.
        .safeAreaBar(edge: .bottom) {
            Button {
                showingAddHost = true
            } label: {
                Label("Add Host…", systemImage: "plus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    // MARK: - Content column

    @ViewBuilder
    private var content: some View {
        switch selection {
        case .dashboard:
            FleetDashboardView(navigate: navigate)
        case .usage:
            FleetActivityView(navigate: navigate)
        case .kubernetes:
            KubernetesView()
        case .host(let hostSelection):
            if let session = model.session(id: hostSelection.hostID) {
                sectionContent(for: hostSelection.section, session: session)
            } else {
                noSelectionPlaceholder
            }
        case nil:
            noSelectionPlaceholder
        }
    }

    private var noSelectionPlaceholder: some View {
        ContentUnavailableView(
            "No Selection",
            systemImage: "sidebar.left",
            description: Text("Select a section from a host in the sidebar.")
        )
    }

    /// Programmatic jump from the dashboard into a host's section, optionally
    /// landing on a specific detail item (e.g. an unhealthy container).
    private func selectContainer(_ jump: ContainerJump) {
        PendingContainerJump.clear(jump)
        navigate(to: jump.hostID, section: .containers, detail: .container(jump.containerID))
    }

    /// Opens the place that a `gantry://` link names (see `AppLink`).
    private func apply(_ link: AppLink) {
        if link.closesPalette { showingPalette = false }
        switch link {
        case .open(let target, let hostName, let item):
            if target == "dashboard" { selection = .dashboard; return }
            if target == "kubernetes" { selection = .kubernetes; return }
            if target == "usage" { selection = .usage; return }
            guard let section = HostSection(rawValue: target),
                  let hostID = AppLink.resolveHost(hostName, in: model.sessions.map { ($0.id, $0.host.name) }),
                  let session = model.session(id: hostID) else { return }
            let detail = item.flatMap { AppLinkItem.detail($0, section: section, session: session) }
            navigate(to: hostID, section: section, detail: detail)
        case .palette:
            showingPalette = true
        case .settings:
            openSettings()
        case .migrate(let step):
            migrationRequest = MigrationStep(name: step)
        case .snapshot, .appearance, .state, .activity, .menuBarSnapshot, .debugPull, .cancelNewestOperation,
             .debugCompose, .debugImageSearch, .containerTab, .windowSize,
             .debugVolume, .debugMigrate, .debugDiagnostics, .responderAction,
             .debugDevContainer, .debugAsk:
            break
        }
    }

    private func navigate(to hostID: UUID, section: HostSection, detail: DetailSelection?) {
        let target = SidebarItem.host(SidebarSelection(hostID: hostID, section: section))
        if selection == target {
            detailSelection = detail
        } else {
            pendingDetailSelection = detail
            selection = target
        }
    }

    // MARK: - Drag & drop

    /// A subtle full-window hint shown while a Dockerfile (or any file) hovers.
    private var dropOverlay: some View {
        ZStack {
            Color.accentColor.opacity(0.08)
            VStack(spacing: 10) {
                Image(systemName: "hammer.circle.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(.tint)
                Text("Drop a Dockerfile to build an image")
                    .font(.headline)
                Text("Drop a project folder to open its dev container")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(28)
            .floatingGlass(in: .rect(cornerRadius: 16))
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }

    /// Opens a dropped folder with a dev container configuration in the dev
    /// container sheet; else resolves it to a Dockerfile (file or a directory
    /// containing one) and opens the Build Image sheet. Returns true when an
    /// item was accepted for loading.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            let isDevContainer = DevContainerOpen.hasConfiguration(url)
            let dockerfile = isDevContainer ? nil : DockerfileDetector.resolveDockerfile(at: url)
            Task { @MainActor in
                if isDevContainer {
                    devContainerRequest = DevContainerRequest(url: url)
                } else if let dockerfile {
                    buildRequest = DockerfileBuildRequest(url: dockerfile)
                } else {
                    rejectedDrop = RejectedDockerfile(url: url)
                }
            }
        }
        return true
    }

    @ViewBuilder
    private func sectionView(for section: HostSection, session: HostSession) -> some View {
        switch section {
        case .overview:
            HostOverviewView(session: session)
        case .containers:
            ContainerListView(session: session, selection: containerSelectionBinding)
        case .images:
            ImageListView(session: session, selection: imageSelectionBinding)
        case .builds:
            BuildHistoryView(session: session)
        case .models:
            ModelsView(session: session, selection: modelSelectionBinding)
        case .volumes:
            VolumeListView(session: session, selection: volumeSelectionBinding)
        case .networks:
            NetworkListView(session: session, selection: networkSelectionBinding)
        case .machines:
            MachineListView(session: session, selection: machineSelectionBinding)
        case .clusters:
            ClusterListView(session: session, selection: clusterSelectionBinding)
        case .hostFiles:
            HostFilesView(session: session)
        case .system:
            AppleSystemView(session: session, selection: appleSystemSelectionBinding)
        }
    }

    @ViewBuilder
    private func sectionContent(for section: HostSection, session: HostSession) -> some View {
        Group {
            // The System section stays usable without a connection: it is
            // where stopped services are started and diagnosed. Every other
            // section is replaced while the host is down, so its toolbar and
            // background loads do not run against a missing client.
            if section == .system || session.status.isConnected {
                sectionView(for: section, session: session)
            } else {
                HostUnavailableView(session: session, section: section)
            }
        }
        // Action errors: a non-modal banner titled by host kind, not a modal
        // alert. Sheets show their own errors inline (HostSession.attempt).
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                HostStorageBanner(session: session)
                DiskAccessBanner(session: session)
                ActionErrorBanner(session: session)
            }
        }
        .animation(.snappy, value: session.lastError)
        .modifier(AppleMissingKernelAlert(session: session))
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detail: some View {
        if let hostSelection = selection?.hostSelection,
                  let session = model.session(id: hostSelection.hostID),
                  let detailSelection {
            if session.status.isConnected || hostSelection.section == .system {
                detailContent(detailSelection, session: session)
            } else {
                HostUnavailableDetailView()
            }
        } else {
            nothingSelected
        }
    }

    private var nothingSelected: some View {
        ContentUnavailableView(
            "Nothing Selected",
            systemImage: "rectangle.righthalf.inset.filled",
            description: Text("Pick an item to see its details.")
        )
    }

    /// Resolves the selected id against the session's live arrays and renders
    /// the matching detail view. A removed item clears the selection (see
    /// `liveDetailIDs`); until then the column shows no selection.
    @ViewBuilder
    private func detailContent(_ selection: DetailSelection, session: HostSession) -> some View {
        switch selection {
        case .container(let id):
            if let container = session.containers.first(where: { $0.id == id }) {
                ContainerDetailView(container: container, session: session)
            } else {
                nothingSelected
            }
        case .image(let id):
            if let image = session.images.first(where: { $0.id == id }) {
                ImageDetailView(image: image, session: session)
            } else {
                nothingSelected
            }
        case .volume(let name):
            if let volume = session.volumes.first(where: { $0.name == name }) {
                VolumeDetailView(volume: volume, session: session)
            } else {
                nothingSelected
            }
        case .network(let id):
            if let network = session.networks.first(where: { $0.id == id }) {
                NetworkDetailView(network: network, session: session)
            } else {
                nothingSelected
            }
        case .machine(let id):
            if let machine = session.machines.first(where: { $0.id == id }) {
                MachineDetailView(machine: machine, session: session)
            } else {
                nothingSelected
            }
        case .cluster(let name):
            if let cluster = session.clusters.first(where: { $0.name == name }) {
                ClusterDetailView(cluster: cluster, session: session) {
                    model.kubernetes.selectedContext = cluster.kubectlContext
                    self.selection = .kubernetes
                }
            } else {
                nothingSelected
            }
        case .appleSystem(let pane):
            AppleSystemDetailView(paneID: pane, session: session)
        case .model:
            // The Models section is full width and shows its own detail.
            nothingSelected
        case .many(let resource, let ids):
            BulkSummaryView(session: session, resource: resource, ids: ids)
        }
    }

    // MARK: - Detail selection bindings

    // Each section binds its `List(selection:)` to a plain id; the wrapper maps
    // it onto the shared `DetailSelection` so the detail column stays the single
    // source of truth. Reads project the current case back to an id (or nil when
    // a different section owns the selection).

    private var containerSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { detailSelection?.ids(for: .containers) ?? [] },
            set: { detailSelection = .from($0, resource: .containers) }
        )
    }

    private var imageSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { detailSelection?.ids(for: .images) ?? [] },
            set: { detailSelection = .from($0, resource: .images) }
        )
    }

    private var volumeSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { detailSelection?.ids(for: .volumes) ?? [] },
            set: { detailSelection = .from($0, resource: .volumes) }
        )
    }

    private var networkSelectionBinding: Binding<Set<String>> {
        Binding(
            get: { detailSelection?.ids(for: .networks) ?? [] },
            set: { detailSelection = .from($0, resource: .networks) }
        )
    }

    private var modelSelectionBinding: Binding<String?> {
        Binding(
            get: { if case .model(let id) = detailSelection { id } else { nil } },
            set: { detailSelection = $0.map(DetailSelection.model) }
        )
    }

    private var machineSelectionBinding: Binding<String?> {
        Binding(
            get: { if case .machine(let id) = detailSelection { id } else { nil } },
            set: { detailSelection = $0.map(DetailSelection.machine) }
        )
    }

    private var clusterSelectionBinding: Binding<String?> {
        Binding(
            get: { if case .cluster(let name) = detailSelection { name } else { nil } },
            set: { detailSelection = $0.map(DetailSelection.cluster) }
        )
    }

    private var appleSystemSelectionBinding: Binding<String?> {
        Binding(
            get: { if case .appleSystem(let pane) = detailSelection { pane } else { nil } },
            set: { detailSelection = $0.map(DetailSelection.appleSystem) }
        )
    }
}

/// Host header with name, a tiny live status dot, and a hover-revealed
/// actions menu (the discoverable way to reconnect or remove a host).
private struct HostSectionHeader: View {
    var session: HostSession
    var onRemove: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var isHovered = false
    @FocusState private var menuFocused: Bool

    /// Hover shows the menu; keyboard focus and VoiceOver keep it shown.
    private var showsMenu: Bool { isHovered || menuFocused || voiceOver }

    var body: some View {
        HStack(spacing: 6) {
            title
            Spacer()
            actionsMenu
        }
        .onHover { isHovered = $0 }
        .animation(.easeInOut(duration: 0.15), value: showsMenu)
        .help(session.dockerNotInstalled
              ? String(localized: "Docker is not installed on this Mac.")
              : session.status.shortDescription)
        .task(id: session.host.id) {
            // Connect once per visible host, guarding against re-entry.
            if case .disconnected = session.status {
                await session.connect()
            }
        }
    }

    private var title: some View {
        HStack(spacing: 6) {
            HostStatusSymbol(session: session, size: 7)
            Text(session.host.name)
            if let badge = session.host.badgeSystemImage {
                Image(systemName: badge)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.host.name)
        .accessibilityValue(session.accessibilityStatus)
        .accessibilityAddTraits(.isHeader)
    }

    private var actionsMenu: some View {
        Menu {
            Button {
                Task {
                    await session.disconnect()
                    await session.connect()
                }
            } label: {
                Label("Reconnect", systemImage: "arrow.clockwise")
            }

            if session.supportsHostAccess {
                Button {
                    openWindow(id: "hostTerminal", value: session.host.id)
                } label: {
                    Label("Open Host Terminal", systemImage: "terminal")
                }
            }

            Divider()
            Button {
                model.moveHost(id: session.host.id, by: -1)
            } label: {
                Label("Move Up", systemImage: "arrow.up")
            }
            .disabled(model.sessions.first?.id == session.id)
            Button {
                model.moveHost(id: session.host.id, by: 1)
            } label: {
                Label("Move Down", systemImage: "arrow.down")
            }
            .disabled(model.sessions.last?.id == session.id)

            if session.host.removable {
                Divider()
                Button(role: .destructive, action: onRemove) {
                    Label("Remove Host…", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .focused($menuFocused)
        // Near-zero, not zero: a view at opacity 0 leaves the accessibility tree.
        .opacity(showsMenu ? 1 : 0.011)
        .accessibilityLabel("Host actions for \(session.host.name)")
    }
}
