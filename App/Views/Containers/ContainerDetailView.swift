import SwiftUI
import AppKit
import AppCore
import DockerKit

struct ContainerDetailView: View {
    let container: ContainerSummary
    let session: HostSession

    @State private var tab: DetailTab = .overview

    // Overflow-menu sheets / alerts.
    @State private var showCommitSheet = false
    @State private var showResourcesSheet = false
    @State private var showRename = false
    @State private var renameText = ""
    @State private var composeExportTarget: ComposeExportTarget?
    @State private var updateTarget: ContainerSummary?

    enum DetailTab: String, CaseIterable, Identifiable {
        case overview = "Overview"
        case logs = "Logs"
        case stats = "Stats"
        case terminal = "Terminal"
        case files = "Files"
        case changes = "Changes"
        case processes = "Processes"
        case checkpoints = "Checkpoints"
        case inspect = "Inspect"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: String(localized: "Overview")
            case .logs: String(localized: "Logs")
            case .stats: String(localized: "Stats")
            case .terminal: String(localized: "Terminal")
            case .files: String(localized: "Files")
            case .changes: String(localized: "Changes")
            case .processes: String(localized: "Processes")
            case .checkpoints: String(localized: "Checkpoints")
            case .inspect: String(localized: "Inspect")
            }
        }
    }

    private var isRunning: Bool { container.state.isRunning }

    /// The tabs that the host supports: Apple hosts have no file changes,
    /// and checkpoints need an experimental Docker daemon.
    private var visibleTabs: [DetailTab] {
        DetailTab.allCases.filter { tab in
            switch tab {
            case .changes: session.host.capabilities.containerChanges
            case .checkpoints: session.checkpointSupport.isSupported
            default: true
            }
        }
    }

    /// The selected tab, or Overview when this host does not have it: the
    /// selection stays when the user moves to a container of another host.
    private var shownTab: Binding<DetailTab> {
        Binding(
            get: { visibleTabs.contains(tab) ? tab : .overview },
            set: { tab = $0 }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding([.horizontal, .top])
            ContainerStorageBanner(session: session, container: container)
                .padding([.horizontal, .top])

            Picker("Section", selection: shownTab) {
                ForEach(visibleTabs) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()

            Divider()

            tabContent
        }
        // Pin the pane to the top: a tab whose content doesn't
        // expand would otherwise let the VStack shrink to fit and
        // SwiftUI would centre the header and tab strip vertically.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(NotificationCenter.default.publisher(for: .gantryOpenDebugShell)) { note in
            // The list asked for this container's debug shell; the pane itself
            // picks the mode up from the same notification.
            if note.object as? String == container.id { tab = .terminal }
        }
        // A tab request (Show Logs, Open Debug Shell) can come before this view
        // exists, so it is read on appear too, not only from a notification.
        .task(id: container.id) { applyPendingTab() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .gantryDebugContainerTab)) { note in
            let name = note.object as? String
            if let match = visibleTabs.first(where: { $0.rawValue.lowercased() == name }) { tab = match }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .gantrySelectContainer)) { _ in
            applyPendingTab()
        }
        .navigationTitle(container.displayName)
        .onscreenContainer(hostID: session.id, containerID: container.id, name: container.displayName)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                actionButton(.start, systemImage: "play.fill", enabled: !isRunning && session.storageBlock(for: container) == nil)
                actionButton(.stop, systemImage: "stop.fill", enabled: isRunning)
                actionButton(.restart, systemImage: "arrow.clockwise", enabled: isRunning)
                overflowMenu
            }
        }
        .sheet(isPresented: $showCommitSheet) {
            CommitImageSheet(session: session, container: container)
        }
        .sheet(isPresented: $showResourcesSheet) {
            EditResourcesSheet(session: session, container: container)
        }
        .composeExportSheet($composeExportTarget, session: session)
        .containerUpdateConfirmation($updateTarget, session: session)
        .alert("Rename Container", isPresented: $showRename) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let newName = renameText.trimmingCharacters(in: .whitespaces)
                Task { _ = await session.rename(containerID: container.id, to: newName) }
            }
            .disabled(!RenameRules.canRename(renameText, container: container, session: session))
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(RenameRules.hint)
        }
    }

    /// Switches to the tab that a pending request asks for. The Terminal pane
    /// takes the debug-shell request itself, to pick its mode, and the Logs
    /// tab takes the export request.
    private func applyPendingTab() {
        switch ContainerTabRequest.peek(container.id) {
        case .logs:
            _ = ContainerTabRequest.take(container.id)
            tab = .logs
        case .stats:
            _ = ContainerTabRequest.take(container.id)
            tab = .stats
        case .terminal:
            _ = ContainerTabRequest.take(container.id)
            tab = .terminal
        case .debugShell:
            tab = .terminal
        case .exportLogs:
            // LogsView takes this request and opens the save panel.
            tab = .logs
        case nil:
            break
        }
    }

    // MARK: - Overflow menu

    private var overflowMenu: some View {
        let caps = session.host.capabilities
        return Menu {
            ContainerUpdateMenuItem(container: container, session: session, target: $updateTarget)
            if caps.renameContainer, session.clusterNodeCluster(container.id) == nil {
                Button {
                    renameText = container.displayName
                    showRename = true
                } label: {
                    Label("Rename…", systemImage: "pencil")
                }
            }
            if caps.commitContainer {
                Button {
                    showCommitSheet = true
                } label: {
                    Label("Commit to Image…", systemImage: "camera")
                }
            }
            Button {
                ContainerExport.run(session: session, container: container)
            } label: {
                Label("Export Filesystem…", systemImage: "square.and.arrow.up")
            }
            if session.clusterNodeCluster(container.id) == nil {
                Button {
                    showResourcesSheet = true
                } label: {
                    Label("Edit Resources…", systemImage: "slider.horizontal.3")
                }
            }
            if caps.restartPolicy {
                Menu {
                    ForEach(RestartPolicyOption.allCases) { option in
                        Button(option.label) {
                            Task {
                                _ = await session.updateRestartPolicy(
                                    containerID: container.id,
                                    policy: option.rawValue,
                                    maxRetries: 0
                                )
                            }
                        }
                    }
                } label: {
                    Label("Restart Policy", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            Divider()
            Button {
                copyToPasteboard(container.id)
            } label: {
                Label("Copy Container ID", systemImage: "doc.on.doc")
            }
            Button {
                ContainerPromptCopy.run(session: session, container: container)
            } label: {
                Label("Copy as Prompt", systemImage: "text.badge.star")
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            ExplainMenuItem(session: session, container: container)
            ContainerRunCopyItems(session: session, container: container)
            ComposeExportMenuItem(containerIDs: [container.id], target: $composeExportTarget)
        } label: {
            Label("More", systemImage: "ellipsis")
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(container.displayName)
                    .font(.largeTitle.weight(.bold))
                    .lineLimit(1)
                Text(container.image)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                if let cluster = session.clusterNodeCluster(container.id) {
                    Label(AppleClusterNode.lifecycleExplanation(cluster: cluster), systemImage: "steeringwheel")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            ExplainFailureButton(session: session, container: container)
            if session.imageUpdateStatus(for: container) == .updateAvailable {
                ImageUpdateBadge()
                    .padding(.top, 4)
            }
            stateBadge
        }
    }

    private var stateBadge: some View {
        BadgePill(
            text: container.state.label,
            tint: container.state.tint,
            font: .caption.weight(.semibold),
            opacity: 0.18,
            horizontalPadding: 10,
            verticalPadding: 5
        )
    }

    @ViewBuilder
    private func actionButton(_ action: ContainerAction, systemImage: String, enabled: Bool) -> some View {
        let nodeCluster = session.clusterNodeCluster(container.id)
        Button {
            Task { _ = await session.perform(action, on: container.id) }
        } label: {
            Label(action.displayName, systemImage: systemImage)
        }
        .disabled(!enabled || nodeCluster != nil)
        .help(nodeCluster.map { AppleClusterNode.lifecycleExplanation(cluster: $0) } ?? action.displayName)
    }

    // MARK: - Tabs

    @ViewBuilder
    private var tabContent: some View {
        switch shownTab.wrappedValue {
        case .overview:
            ContainerOverview(container: container, session: session)
        case .logs:
            LogsView(session: session, container: container)
        case .stats:
            StatsView(session: session, container: container)
        case .terminal:
            ContainerTerminalView(session: session, container: container)
        case .files:
            FilesView(session: session, container: container)
        case .changes:
            ContainerChangesView(session: session, container: container)
        case .processes:
            ProcessesView(session: session, container: container)
        case .checkpoints:
            ContainerCheckpointsView(session: session, container: container)
        case .inspect:
            InspectJSONView {
                await session.rawInspectContainer(id: container.id)
            }
        }
    }
}

// MARK: - Overview

private struct ContainerOverview: View {
    let container: ContainerSummary
    let session: HostSession

    @State private var details: ContainerDetails?
    @State private var isLoading = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isLoading {
                    ProgressView().controlSize(.large)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                } else if let details {
                    stateSection(details)
                    LocalDomainSection(session: session, container: container)
                    AppleAddressSection(session: session, container: container, details: details)
                    PortsSection(
                        session: session,
                        container: container,
                        sharesInAddressSection: AppleAddressSection.offersShare(session: session, details: details)
                    )
                    mountsSection(details)
                    networksSection(details)
                    configSection(details)
                    ResourcesSection(resources: ContainerResources(details: details))
                    environmentSection(details)
                } else {
                    ContentUnavailableView(
                        "Details Unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text("Could not load container details.")
                    )
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task(id: OverviewTaskKey(containerID: container.id, revision: session.resourceRevision(container.id))) {
            // Show the cached inspect immediately (no spinner) and refresh in
            // the background; only spin when there is nothing cached yet.
            if let cached = session.cachedDetails(for: container.id) {
                details = cached
                isLoading = false
            } else {
                details = nil
                isLoading = true
            }
            let fresh = await session.details(for: container.id)
            if fresh != nil { details = fresh }
            isLoading = false
        }
    }

    // MARK: Sections

    private func stateSection(_ d: ContainerDetails) -> some View {
        DetailSection("State") {
            FactGrid {
                Fact("ID", String(container.id.prefix(12)), monospaced: true, copyText: container.id)
                Fact("Status", d.state.status.label)
                if let date = Formatters.date(fromRFC3339: d.state.startedAt) {
                    Fact("Started", Formatters.relative(date))
                }
                if !d.state.running, d.state.exitCode != 0 {
                    Fact("Exit Code", "\(d.state.exitCode)")
                }
                Fact("Restarts", "\(d.restartCount)")
                if let health = d.state.health {
                    Fact("Health", health.status)
                }
                if let platform = d.platform, !platform.isEmpty {
                    Fact("Platform", platform)
                }
            }
        }
    }

    @ViewBuilder
    private func mountsSection(_ d: ContainerDetails) -> some View {
        if !d.mounts.isEmpty {
            DetailSection("Mounts") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(d.mounts, id: \.self) { mount in
                        HStack(spacing: 6) {
                            Text(mount.displaySource ?? "—")
                            Image(systemName: "arrow.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(mount.destination)
                            Spacer()
                            Text((mount.rw ?? true) ? "rw" : "ro")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func networksSection(_ d: ContainerDetails) -> some View {
        if let networks = d.networkSettings.networks, !networks.isEmpty {
            DetailSection("Networks") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(networks.keys.sorted(), id: \.self) { key in
                        HStack {
                            Text(key).fontWeight(.medium)
                            Spacer()
                            Text(networks[key]?.ipAddress ?? "—")
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func configSection(_ d: ContainerDetails) -> some View {
        DetailSection("Config") {
            FactGrid {
                if let entry = d.config.entrypoint, !entry.isEmpty {
                    Fact("Entrypoint", entry.joined(separator: " "), monospaced: true, copyable: true)
                }
                if let cmd = d.config.cmd, !cmd.isEmpty {
                    Fact("Command", cmd.joined(separator: " "), monospaced: true, copyable: true)
                }
                if let workdir = d.config.workingDir, !workdir.isEmpty {
                    Fact("Working Dir", workdir, monospaced: true)
                }
                if let user = d.config.user, !user.isEmpty {
                    Fact("User", user)
                }
                Fact("TTY", d.config.tty ? String(localized: "Yes") : String(localized: "No"))
                if let net = d.hostConfig.networkMode {
                    Fact("Network Mode", net)
                }
                if let policy = d.hostConfig.restartPolicy?.name, !policy.isEmpty {
                    Fact("Restart Policy", policy)
                }
            }
        }
    }

    @ViewBuilder
    private func environmentSection(_ d: ContainerDetails) -> some View {
        if let env = d.config.env, !env.isEmpty {
            DetailSection("Environment") {
                VStack(alignment: .leading, spacing: 2) {
                    // Variables filled from Keychain secrets show the secret
                    // name, never the value.
                    ForEach(Array(EnvSecrets.displayLines(env: env, labels: d.config.labels).enumerated()), id: \.offset) { _, line in
                        EnvironmentLine(line: line)
                    }
                }
            }
        }
    }
}

/// One `KEY=value` line of the inspector; a secret shows its name only.
private struct EnvironmentLine: View {
    let line: EnvSecrets.DisplayLine

    var body: some View {
        Group {
            if let secret = line.secret {
                Label {
                    Text(verbatim: "\(line.key)=\(EnvSecrets.referenceText(secret))")
                } icon: {
                    Image(systemName: "lock.fill").foregroundStyle(.secondary)
                }
                .help(String(localized: "The value comes from the Keychain secret “\(secret)”."))
            } else {
                Text(verbatim: "\(line.key)=\(line.value ?? "")")
                    .textSelection(.enabled)
            }
        }
        .font(.system(.caption, design: .monospaced))
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// `.task(id:)` of the Overview: a resource change loads the inspect again.
private struct OverviewTaskKey: Hashable {
    let containerID: String
    let revision: Int
}

/// The CPU and memory limits of the container; "No limit" when not set.
private struct ResourcesSection: View {
    let resources: ContainerResources

    var body: some View {
        DetailSection("Resources") {
            FactGrid {
                Fact("CPUs", resources.nanoCPUs > 0 ? ContainerResources.coresText(resources.nanoCPUs) : noLimit)
                Fact("Memory Limit", bytes(resources.memory))
                if resources.memoryReservation > 0 {
                    Fact("Memory Reservation", Formatters.bytes(resources.memoryReservation))
                }
                if resources.memorySwap != 0 {
                    Fact("Memory + Swap", resources.memorySwap < 0 ? noLimit : Formatters.bytes(resources.memorySwap))
                }
            }
        }
    }

    private var noLimit: String { String(localized: "No limit") }
    private func bytes(_ value: Int64) -> String { value > 0 ? Formatters.bytes(value) : noLimit }
}
