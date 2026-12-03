import SwiftUI
import AppKit
import AppCore
import DockerKit

/// How the volumes list is ordered.
enum VolumeSort: String, CaseIterable, Identifiable {
    case name = "Name"
    case size = "Size"
    case driver = "Driver"
    case created = "Created"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .name: String(localized: "Name")
        case .size: String(localized: "Size")
        case .driver: String(localized: "Driver")
        case .created: String(localized: "Created")
        }
    }
    var systemImage: String {
        switch self {
        case .name: "textformat"
        case .size: "externaldrive"
        case .driver: "gearshape"
        case .created: "clock"
        }
    }
}

struct VolumeListView: View {
    @Bindable var session: HostSession
    @Binding var selection: Set<String>
    @Environment(AppModel.self) private var model

    @State private var searchText = ""
    @State private var removeAction: DestructiveAction?
    @State private var showingNew = false
    @State private var pruneConfirm = false
    @State private var pruneOutcome: PruneOutcome?
    @State private var volumeMove: VolumeMove?
    @State private var backupDraft: BackupSchedule?
    @State private var copyRequest: VolumeCopyRequest?
    @AppStorage("volumeSort") private var sort: VolumeSort = .name
    @AppStorage("volumeSortAscending") private var ascending = true

    /// Filtered by the search field, then ordered by the active sort. Volumes
    /// whose size hasn't been measured yet sort as if zero so they don't jump
    /// around as `df` results stream in.
    private var displayed: [Volume] {
        let base: [Volume]
        let volumes = model.pendingRemovals.visible(session.volumes, hostID: session.id, resource: .volumes, id: \.name)
        if searchText.isEmpty {
            base = volumes
        } else {
            let needle = searchText.lowercased()
            base = volumes.filter {
                $0.name.lowercased().contains(needle) || $0.driver.lowercased().contains(needle)
            }
        }
        let sorted = base.sorted { a, b in
            switch sort {
            case .name:
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            case .driver:
                let c = a.driver.localizedStandardCompare(b.driver)
                return c == .orderedSame
                    ? a.name.localizedStandardCompare(b.name) == .orderedAscending
                    : c == .orderedAscending
            case .created:
                // CreatedAt is RFC3339, so lexical order is chronological.
                return a.createdAt == b.createdAt
                    ? a.name.localizedStandardCompare(b.name) == .orderedAscending
                    : a.createdAt < b.createdAt
            case .size:
                let sa = session.volumeSizes[a.name] ?? 0
                let sb = session.volumeSizes[b.name] ?? 0
                return sa == sb
                    ? a.name.localizedStandardCompare(b.name) == .orderedAscending
                    : sa < sb
            }
        }
        return ascending ? sorted : sorted.reversed()
    }

    /// The Delete key removes the selected volumes.
    private func deleteSelected() -> DestructiveAction? {
        if selection.count > 1 { return session.bulkRemoveAction(on: .volumes, ids: selection) }
        guard let name = selection.first else { return nil }
        return .removeVolume(name: name, containers: session.containers, engine: .init(session.host))
    }

    /// One clicked volume keeps its menu; several get the bulk menu.
    @ViewBuilder
    private func contextMenu(_ ids: Set<String>) -> some View {
        if ids.count > 1 {
            BulkActionsMenu(session: session, resource: .volumes, ids: ids, removeAction: $removeAction)
        } else if let name = ids.first {
            Button {
                copyToPasteboard(name)
            } label: {
                Label("Copy Name", systemImage: "doc.on.doc")
            }
            if session.usesLocalPaths { storageItems(name) }
            copyItems(name)
            Button {
                backupDraft = BackupSchedule(
                    hostID: session.host.id, hostName: session.host.name, volume: name, folder: ""
                )
            } label: {
                Label("Back Up on a Schedule…", systemImage: "clock.arrow.circlepath")
            }
            Divider()
            Button(role: .destructive) {
                removeAction = .removeVolume(name: name, containers: session.containers, engine: .init(session.host))
            } label: {
                Label("Remove…", systemImage: "trash")
            }
        }
    }

    /// Clone, export and copy: on every host kind, the data comes through Gantry.
    @ViewBuilder
    private func copyItems(_ name: String) -> some View {
        Divider()
        Button {
            copyRequest = .clone(source: name)
        } label: {
            Label("Clone…", systemImage: "plus.square.on.square")
        }
        Button {
            VolumeCopyActions.export(session: session, volume: name)
        } label: {
            Label("Export as .tar.gz…", systemImage: "archivebox")
        }
        Button {
            copyRequest = .copy(source: name)
        } label: {
            Label("Copy to Another Host…", systemImage: "arrow.left.arrow.right")
        }
    }

    /// Move, export and import; host paths only exist on this Mac.
    @ViewBuilder
    private func storageItems(_ name: String) -> some View {
        Divider()
        Button {
            volumeMove = .toFolder(volume: name)
        } label: {
            Label("Move to a Disk…", systemImage: "externaldrive.badge.plus")
        }
        Button {
            VolumeArchiveActions.export(session: session, volume: .named(name), name: name)
        } label: {
            Label("Export to Archive…", systemImage: "square.and.arrow.up")
        }
        Button {
            VolumeArchiveActions.importArchive(session: session, into: .named(name), name: name)
        } label: {
            Label("Import from Archive…", systemImage: "square.and.arrow.down")
        }
    }

    var body: some View {
        List(selection: $selection) {
            FolderVolumeSection(session: session)
            ForEach(displayed) { volume in
                VolumeRow(
                    volume: volume,
                    size: session.volumeSizes[volume.name],
                    sizesLoaded: session.volumeSizesLoaded
                )
                .tag(volume.name)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .contextMenu(forSelectionType: String.self, menu: contextMenu)
        .listEmptyState(
            ListEmptyState(
                title: "No Volumes",
                systemImage: "externaldrive",
                description: "Volumes keep container data after the container is removed.",
                actionTitle: "New Volume…",
                action: { showingNew = true }
            ),
            total: session.volumes.count,
            filtered: displayed.count,
            search: searchText,
            loaded: session.info != nil
        )
        .animation(.snappy, value: displayed)
        .task(id: session.id) { await session.refreshVolumeSizes(force: false) }
        .navigationTitle("Volumes")
        .searchable(text: $searchText, prompt: "Filter by name or driver")
        .toolbar { toolbarContent }
        .onSectionCommand(.newItem, .volumes, host: session.host.id) { showingNew = true }
        .onSectionCommand(.refresh, .volumes) { Task { await refresh() } }
        .sheet(isPresented: $showingNew) {
            NewVolumeSheet(session: session)
        }
        .sheet(item: $volumeMove) { move in
            VolumeTransferSheet(session: session, move: move)
        }
        .sheet(item: $backupDraft) { BackupScheduleSheet(initial: $0) }
        .sheet(item: $copyRequest) { VolumeCopySheet(session: session, request: $0) }
        .confirmationDialog(
            "Prune Unused Volumes?",
            isPresented: $pruneConfirm,
            titleVisibility: .visible
        ) {
            Button("Prune", role: .destructive) {
                pruneConfirm = false
                Task {
                    if let result = await session.pruneVolumes() {
                        pruneOutcome = PruneOutcome(title: String(localized: "Volumes Pruned"), result: result)
                    }
                }
            }
            Button("Cancel", role: .cancel) { pruneConfirm = false }
        } message: {
            Text("Removes all volumes not used by at least one container. This permanently deletes their data.")
        }
        .pruneResultAlert($pruneOutcome)
        .bulkRemoveConfirmation(
            $removeAction, session: session, resource: .volumes, onDelete: deleteSelected
        ) { action, force in
            for name in action.targets { await session.removeVolume(name: name, force: force) }
        }
    }

    // Split out of `body`: one expression with the toolbar exceeds the
    // type checker's time budget.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if selection.count > 1 {
            ToolbarItem(placement: .primaryAction) {
                BulkToolbarMenu(session: session, resource: .volumes, ids: selection, removeAction: $removeAction)
            }
            .toolbarPriority(.high)
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showingNew = true
            } label: {
                Label("New Volume…", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: .command)
        }
        .toolbarPriority(.high)
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(VolumeSort.allCases) { option in
                        Label(option.title, systemImage: option.systemImage).tag(option)
                    }
                }
                Divider()
                Picker("Order", selection: $ascending) {
                    Label("Ascending", systemImage: "arrow.up").tag(true)
                    Label("Descending", systemImage: "arrow.down").tag(false)
                }
            } label: {
                Label("Sort", systemImage: "arrow.up.arrow.down")
            }
            .menuIndicator(.hidden)
        }
        .toolbarPriority(.low)
        ToolbarItem(placement: .primaryAction) {
            Button {
                Task { await refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .keyboardShortcut("r", modifiers: .command)
        }
        .toolbarPriority(.low)
        ToolbarItem(placement: .primaryAction) {
            Menu {
                Button("Import Volume from Archive…") {
                    VolumeCopyActions.chooseArchiveAndImport(session: session) { copyRequest = $0 }
                }
                Divider()
                Button("Prune Unused Volumes…") { pruneConfirm = true }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
        }
        .toolbarPriority(.low)
    }

    private func refresh() async {
        await session.refreshVolumes()
        await session.refreshVolumeSizes()
    }
}

private struct VolumeRow: View {
    let volume: Volume
    /// Per-volume size in bytes, or `nil` if not present in the measured map.
    let size: Int64?
    /// Whether the `df` measure has completed for this session.
    let sizesLoaded: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.fill")
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(volume.name)
                    .font(.headline)
                    .lineLimit(1)
                Text("\(volume.driver) · \(volume.scope)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            sizeLabel
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var sizeLabel: some View {
        if let size {
            Text(Formatters.bytes(size, style: .file))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        } else if sizesLoaded {
            // Measured, but this volume had no `df` entry (e.g. created after
            // the last measure, or a backend that doesn't size volumes).
            Text("—")
                .font(.caption)
                .foregroundStyle(.tertiary)
        } else {
            ProgressView()
                .controlSize(.small)
        }
    }
}

struct VolumeDetailView: View {
    let volume: Volume
    let session: HostSession

    @State private var tab = 0

    /// Size from the session's `df`-sourced map, falling back to any size the
    /// volume already carried from its inspect payload.
    private var volumeSize: Int64? {
        session.volumeSizes[volume.name] ?? volume.usageData?.size
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(volume.name)
                .font(.largeTitle.weight(.bold))
                .lineLimit(2)
                .padding([.horizontal, .top])

            Picker("Section", selection: $tab) {
                Text("Overview").tag(0)
                Text("Inspect").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding()

            Divider()

            if tab == 0 {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TimelineView(RelativeTimeSchedule(anchor: Formatters.date(fromRFC3339: volume.createdAt) ?? .now)) { _ in
                            FactGrid {
                                Fact("Driver", volume.driver)
                                Fact("Scope", volume.scope)
                                Fact("Name", volume.name, monospaced: true, copyable: true)
                                Fact("Mountpoint", volume.mountpoint, monospaced: true, copyable: !volume.mountpoint.isEmpty)
                                if let folder = FolderVolumeRules.dockerBindPath(options: volume.options) {
                                    Fact("Folder", folder, monospaced: true, copyable: true)
                                }
                                if let size = volumeSize, size >= 0 {
                                    Fact("Size", Formatters.bytes(size, style: .file))
                                }
                                if !volume.createdAt.isEmpty {
                                    Fact("Created", Formatters.relative(fromRFC3339: volume.createdAt))
                                }
                            }
                        }
                        if !volume.labels.isEmpty {
                            SectionTitle("Labels")
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(volume.labels.keys.sorted(), id: \.self) { key in
                                    Text("\(key)=\(volume.labels[key] ?? "")")
                                        .font(.system(.caption, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                InspectJSONView {
                    await session.rawInspectVolume(name: volume.name)
                }
            }
        }
        // Pin the pane to the top: a tab whose content doesn't
        // expand would otherwise let the VStack shrink to fit and
        // SwiftUI would centre the header and tab strip vertically.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle(volume.name)
    }
}
