import SwiftUI
import AppKit
import UniformTypeIdentifiers
import AppCore

/// What the volume copy sheet does.
enum VolumeCopyRequest: Identifiable {
    /// A copy of `source` on the same host.
    case clone(source: String)
    /// A copy of `source` on another host.
    case copy(source: String)
    /// The archive `file` into a new or empty volume.
    case importArchive(file: URL)

    var id: String {
        switch self {
        case .clone(let source): "clone-\(source)"
        case .copy(let source): "copy-\(source)"
        case .importArchive(let file): "import-\(file.path)"
        }
    }

    var title: String {
        switch self {
        case .clone: String(localized: "Clone Volume")
        case .copy: String(localized: "Copy Volume to Another Host")
        case .importArchive: String(localized: "Import Volume")
        }
    }

    var message: String {
        switch self {
        case .clone(let source): String(localized: "Gantry makes a new volume with a copy of all files of \(source).")
        case .copy(let source): String(localized: "Gantry streams the files of \(source) into a new volume on the other host.")
        case .importArchive(let file): String(localized: "Gantry unpacks \(file.lastPathComponent) into a new volume, or into an existing volume without files.")
        }
    }

    var actionTitle: String {
        switch self {
        case .clone: String(localized: "Clone")
        case .copy: String(localized: "Copy")
        case .importArchive: String(localized: "Import")
        }
    }

    /// The first value of the name field.
    func suggestedName(taken: Set<String>) -> String {
        switch self {
        case .clone(let source): VolumeCopyNames.suggestion(for: source, taken: taken)
        case .copy(let source): source
        case .importArchive(let file): VolumeCopyActions.volumeName(fromArchive: file)
        }
    }
}

/// One sheet for clone, copy to a host and import: a name and, for a copy,
/// the target host. The work runs as an operation in Activity.
struct VolumeCopySheet: View {
    let session: HostSession
    let request: VolumeCopyRequest

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var targetID: UUID?

    private var targets: [HostSession] {
        model.sessions.filter { $0.id != session.id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(request.title).font(.title2.weight(.bold))
            Text(request.message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            fields
            footer
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            name = request.suggestedName(taken: Set(session.volumes.map(\.name)))
            targetID = targets.first?.id
        }
    }

    @ViewBuilder private var fields: some View {
        Form {
            if case .copy = request {
                Picker("Host", selection: $targetID) {
                    ForEach(targets) { Text($0.host.name).tag(Optional($0.id)) }
                }
            }
            TextField("Volume Name", text: $name)
        }
        .formStyle(.columns)
        if case .copy = request, targets.isEmpty {
            InlineErrorText(message: String(localized: "Add another host to Gantry to copy a volume to it."))
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    private var canStart: Bool {
        guard VolumeCopyNames.isValid(trimmedName) else { return false }
        if case .copy = request { return targetID != nil }
        return true
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button(request.actionTitle) { start() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canStart)
        }
    }

    private func start() {
        let volume = trimmedName
        switch request {
        case .clone(let source):
            VolumeCopyActions.clone(session: session, source: source, as: volume)
        case .copy(let source):
            guard let target = targets.first(where: { $0.id == targetID }) else { return }
            VolumeCopyActions.copy(session: session, source: source, to: target, as: volume)
        case .importArchive(let file):
            VolumeCopyActions.importArchive(session: session, file: file, into: volume)
        }
        dismiss()
    }
}

/// Starts the volume operations of spec 022 as operations in Activity.
@MainActor
enum VolumeCopyActions {
    static func clone(session: HostSession, source: String, as name: String) {
        LongOperationRunner.run(.storage, title: String(localized: "Clone volume \(source)"), session: session) { op in
            op.update(progress: String(localized: "Copying the files"))
            try await session.cloneVolume(source, as: name)
            return String(localized: "Made the volume \(name).")
        }
    }

    static func export(session: HostSession, volume: String) {
        let suggested = VolumeTransferPlan.compressedArchiveName(for: volume)
        guard let url = StorageFolderPanel.saveCompressedArchive(name: suggested) else { return }
        export(session: session, volume: volume, to: url)
    }

    static func export(session: HostSession, volume: String, to url: URL) {
        let total = session.volumeSizes[volume] ?? 0
        LongOperationRunner.run(.storage, title: String(localized: "Export volume \(volume)"), session: session) { op in
            op.update(progress: String(localized: "Writing the archive"))
            try await session.exportVolumeArchive(volume, to: url.path, progress: reporter(op, total: total))
            return String(localized: "Saved \(url.path).")
        }
    }

    static func chooseArchiveAndImport(session: HostSession, show: (VolumeCopyRequest) -> Void) {
        guard let file = StorageFolderPanel.chooseVolumeArchive() else { return }
        show(.importArchive(file: file))
    }

    static func importArchive(session: HostSession, file: URL, into name: String) {
        let total = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let title = String(localized: "Import \(file.lastPathComponent) into \(name)")
        LongOperationRunner.run(.storage, title: title, session: session) { op in
            op.update(progress: String(localized: "Reading the archive"))
            try await session.importVolumeArchive(file: file.path, into: name, progress: reporter(op, total: total))
            return String(localized: "Imported \(file.lastPathComponent).")
        }
    }

    @discardableResult
    static func copy(session: HostSession, source: String, to target: HostSession, as name: String) -> LongOperation {
        let total = session.volumeSizes[source] ?? 0
        let title = String(localized: "Copy volume \(source) to \(target.host.name)")
        return LongOperationRunner.run(.storage, title: title, session: session) { op in
            op.update(progress: String(localized: "Copying the files"))
            try await session.copyVolume(source, to: target, as: name, progress: reporter(op, total: total))
            return String(localized: "Made the volume \(name) on \(target.host.name).")
        }
    }

    /// Bytes moved, against the known size when there is one.
    static func reporter(_ op: LongOperation, total: Int64) -> ArchiveProgress {
        { moved in
            await MainActor.run {
                if total > 0 {
                    op.report(OperationProgress(bytes: .init(done: moved, total: max(total, moved))))
                } else {
                    let text = moved.formatted(ByteCountFormatStyle(style: .file))
                    op.update(progress: String(localized: "\(text) moved", comment: "Bytes moved so far, for example 12 MB moved"))
                }
            }
        }
    }

    /// "db" for "db-20261202-101010.tar.gz" or "db.tgz".
    nonisolated static func volumeName(fromArchive file: URL) -> String {
        var name = file.lastPathComponent
        for suffix in [".tar.gz", ".tgz", ".tar", ".gz"] where name.lowercased().hasSuffix(suffix) {
            name = String(name.dropLast(suffix.count))
            break
        }
        if let range = name.range(of: #"-\d{8}-\d{6}$"#, options: .regularExpression) { name.removeSubrange(range) }
        return VolumeCopyNames.isValid(name) ? name : "imported"
    }
}

extension StorageFolderPanel {
    static func chooseVolumeArchive() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "tar"), .gzip, UTType(filenameExtension: "tgz")]
            .compactMap { $0 }
        return panel.runModal() == .OK ? panel.url : nil
    }

    static func saveCompressedArchive(name: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [.gzip]
        return panel.runModal() == .OK ? panel.url : nil
    }
}
