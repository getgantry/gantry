import SwiftUI
import AppCore

/// Step 2: copy images and volumes from a Docker host to an Apple host.
struct MigrationCopyStep: View {
    @Binding var sourceID: UUID?

    @Environment(AppModel.self) private var model
    @State private var targetID: UUID?
    @State private var selected: Set<String> = []
    @State private var started = false

    private var sources: [HostSession] { model.sessions.filter { !$0.host.isAppleContainer } }
    private var targets: [HostSession] { model.sessions.filter(\.host.isAppleContainer) }
    private var source: HostSession? { sources.first { $0.id == sourceID } }
    private var target: HostSession? { targets.first { $0.id == targetID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            pickers
            Divider()
            MigrationCopyList(source: source, target: target, selected: $selected)
            Divider()
            copyBar
        }
        .onAppear {
            if source == nil { sourceID = sources.first?.id }
            if target == nil { targetID = targets.first?.id }
        }
        .task(id: [sourceID, targetID]) { await load() }
    }

    private var pickers: some View {
        Form {
            Picker("Copy from", selection: $sourceID) {
                ForEach(sources) { Text($0.host.name).tag(Optional($0.id)) }
            }
            Picker("Copy to", selection: $targetID) {
                ForEach(targets) { Text($0.host.name).tag(Optional($0.id)) }
            }
        }
        .formStyle(.columns)
        .padding(12)
    }

    private func load() async {
        started = false
        guard let source, let target, source.status.isConnected else { return }
        await source.refreshImages()
        await source.refreshVolumes()
        await target.refreshImages()
        await target.refreshVolumes()
        await source.refreshVolumeSizes(force: false)
        selected = MigrationCopyPlan.defaultSelection(MigrationCopyList.items(source: source, target: target))
    }

    private var copyBar: some View {
        HStack {
            if started {
                Label("The copies run in Activity.", systemImage: "arrow.down.circle")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Copy") { copy() }
                .disabled(selected.isEmpty || source?.status.isConnected != true || target == nil || started)
        }
        .padding(12)
    }

    private func copy() {
        guard let source, let target else { return }
        let items = MigrationCopyList.items(source: source, target: target).filter { selected.contains($0.id) }
        MigrationActions.copy(
            images: items.filter { $0.kind == .image }.map(\.name),
            volumes: items.filter { $0.kind == .volume }.map(\.name),
            from: source, to: target
        )
        started = true
    }
}

/// The images and volumes of the source, or why there are none.
private struct MigrationCopyList: View {
    let source: HostSession?
    let target: HostSession?
    @Binding var selected: Set<String>

    static func items(source: HostSession, target: HostSession) -> [MigrationCopyItem] {
        MigrationCopyPlan.images(source: source.images, target: target.images)
            + MigrationCopyPlan.volumes(source: source.volumes, target: target.volumes, sizes: source.volumeSizes)
    }

    var body: some View {
        if let problem {
            ContentUnavailableView(problem.title, systemImage: problem.symbol, description: Text(problem.message))
        } else if let source, let target {
            list(source: source, target: target)
        }
    }

    private struct Problem {
        var title: String
        var symbol: String
        var message: String
    }

    private var problem: Problem? {
        if target == nil {
            return Problem(
                title: String(localized: "No Apple Host"), symbol: "apple.logo",
                message: String(localized: "To copy images and volumes, add an Apple container host.")
            )
        }
        guard let source else {
            return Problem(
                title: String(localized: "No Docker Host"), symbol: "shippingbox",
                message: String(localized: "Add a Docker host in step 1 first.")
            )
        }
        if !source.status.isConnected {
            return Problem(
                title: String(localized: "Not Connected"), symbol: "bolt.horizontal.circle",
                message: String(localized: "Start the engine of \(source.host.name), then try again. Gantry cannot read its images and volumes now.")
            )
        }
        return nil
    }

    private func list(source: HostSession, target: HostSession) -> some View {
        let items = Self.items(source: source, target: target)
        return List {
            if MigrationCopyPlan.needsEmulation(sourceArchitecture: source.info?.architecture ?? "") {
                Label(
                    String(localized: "The images of \(source.host.name) are for \(source.info?.architecture ?? ""). They run with emulation on this Mac."),
                    systemImage: "info.circle"
                )
                .foregroundStyle(.secondary)
            }
            Section("Images") {
                ForEach(items.filter { $0.kind == .image }) { MigrationCopyRow(item: $0, isOn: binding($0.id)) }
            }
            Section("Volumes") {
                ForEach(items.filter { $0.kind == .volume }) { MigrationCopyRow(item: $0, isOn: binding($0.id)) }
            }
        }
    }

    private func binding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { on in if on { selected.insert(id) } else { selected.remove(id) } }
        )
    }
}

/// One image or volume with its size and its state on the target.
private struct MigrationCopyRow: View {
    let item: MigrationCopyItem
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if item.isOnTarget {
                    Label(onTargetText, systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let size = item.size, size > 0 {
                    Text(size.formatted(ByteCountFormatStyle(style: .file)))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        // A volume name that the target has fails the copy: it is not offered.
        .disabled(item.kind == .volume && item.isOnTarget)
    }

    private var onTargetText: String {
        item.kind == .image ? String(localized: "On the target") : String(localized: "Name taken on the target")
    }
}
