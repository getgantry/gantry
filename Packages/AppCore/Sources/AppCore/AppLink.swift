import Foundation

/// A `gantry://` link that opens a place in the app. Scripts, Shortcuts and
/// tests use it to drive the window without clicks:
///
///     gantry://open/containers?host=Apple%20Container&item=web
///     gantry://open/kubernetes        gantry://palette        gantry://settings
public enum AppLink: Equatable, Sendable {
    /// A top-level place: `dashboard`, `kubernetes`, `usage`, or a host section name.
    case open(target: String, host: String?, item: String?)
    case palette
    case settings
    /// The "Move from Docker Desktop or OrbStack" assistant, at a step:
    /// `hosts` (default), `copy` or `compose`.
    case migrate(step: String)
    /// Debug builds only: write a PNG of the main window to an absolute path.
    case snapshot(path: String)
    /// Debug builds only: write the window state (selection, sheets) as JSON.
    case state(path: String)
    /// Debug builds only: `light`, `dark` or `system`.
    case appearance(String)
    /// Debug builds only: write the menu bar activity summary as JSON.
    case activity(path: String)
    /// Debug builds only: write a PNG of the menu bar panel, drawn off screen.
    case menuBarSnapshot(path: String)
    /// Debug builds only: start a pull operation without the sheet.
    case debugPull(reference: String, host: String?)
    /// Debug builds only: cancel the newest running operation.
    case cancelNewestOperation
    /// Debug builds only: run Compose down or Compose pull on a project
    /// without the button and without the confirmation.
    case debugCompose(action: ComposeDebugAction, project: String, host: String?)
    /// Debug builds only: run an image search and write a PNG of the sheet.
    /// `source` is `hub` (default) or `registry`.
    case debugImageSearch(query: String, source: String, host: String?, path: String)
    /// Debug builds only: select a tab of the open container detail by its
    /// name in lower case, for example `changes`.
    case containerTab(String)
    /// Debug builds only: `delete` (the Delete key of the list with a
    /// selection), `undo` or `redo` (Edit > Undo / Redo of the window).
    case responderAction(String)

    /// The responder actions that `debug/action?name=` accepts.
    public static let responderActions: Set<String> = ["delete", "undo", "redo"]
    /// Debug builds only: collect a diagnostics report and write the zip.
    case debugDiagnostics(path: String, options: DiagnosticsRedactionOptions)
    /// Debug builds only: set the content size of the main window in points.
    /// The window's minimum size still applies; a missing height keeps it.
    case windowSize(width: Int, height: Int?)
    /// Debug builds only: clone, export, import or copy a volume without the
    /// sheet. `file` is the archive for export and import; `target` the host of a copy.
    case debugVolume(action: VolumeDebugAction, volume: String, name: String?, host: String?, target: String?, file: String?)

    /// Debug builds only: copy images and volumes from `host` to the Apple
    /// host `target` as the assistant does, without the sheet.
    case debugMigrate(host: String?, target: String?, images: [String], volumes: [String])

    public enum VolumeDebugAction: String, Sendable, Hashable {
        case clone, export, `import`, copy
    }
    /// Debug builds only: open the dev container sheet for a folder. With
    /// `start`, run it on `host`; with `shot`, write a PNG of the sheet.
    case debugDevContainer(path: String, host: String?, start: Bool, shot: String?)
    /// Debug builds only: ask Gantry a question on a host and write a PNG
    /// of the answer, the plan and the sources. Nothing in the plan runs.
    case debugAsk(question: String, host: String?, path: String)

    public enum ComposeDebugAction: String, Sendable, Hashable {
        case down, pull
    }

    /// Debug links keep the palette, so a script can take a snapshot of it.
    public var closesPalette: Bool {
        switch self {
        case .open, .settings, .migrate: true
        case .palette, .debugMigrate, .snapshot, .state, .appearance, .activity, .menuBarSnapshot, .debugPull,
             .cancelNewestOperation, .debugCompose, .debugImageSearch, .containerTab, .windowSize,
             .debugVolume, .debugDiagnostics, .responderAction,
             .debugDevContainer, .debugAsk: false
        }
    }

    /// Targets that do not belong to a host.
    public static let globalTargets: Set<String> = ["dashboard", "kubernetes", "usage"]
    /// Host section names, the same as `HostSection.rawValue` in the app.
    public static let sectionTargets: Set<String> = [
        "overview", "containers", "images", "builds", "models", "volumes", "networks",
        "machines", "clusters", "hostFiles", "system",
    ]

    /// Parses a `gantry://` URL. Returns nil for other URLs, for the
    /// `gantry://control` links of the widget extension, and for unknown places.
    public static func parse(_ url: URL, scheme: String = "gantry") -> AppLink? {
        guard url.scheme == scheme, let kind = url.host(percentEncoded: false) else { return nil }
        let query = Dictionary(
            (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
                .compactMap { item in item.value.map { (item.name, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let path = url.pathComponents.filter { $0 != "/" }
        switch kind {
        case "open":
            guard let target = path.first.map(canonicalTarget),
                  globalTargets.contains(target) || sectionTargets.contains(target) else { return nil }
            return .open(target: target, host: nonEmpty(query["host"]), item: nonEmpty(query["item"]))
        case "palette":
            return .palette
        case "settings":
            return .settings
        case "migrate":
            let step = query["step"] ?? "hosts"
            guard ["hosts", "copy", "compose"].contains(step) else { return nil }
            return .migrate(step: step)
        case "debug":
            switch path.first {
            case "snapshot":
                guard let file = query["path"], file.hasPrefix("/") else { return nil }
                return .snapshot(path: file)
            case "state":
                guard let file = query["path"], file.hasPrefix("/") else { return nil }
                return .state(path: file)
            case "appearance":
                guard let mode = query["mode"], ["light", "dark", "system"].contains(mode) else { return nil }
                return .appearance(mode)
            case "activity":
                guard let file = query["path"], file.hasPrefix("/") else { return nil }
                return .activity(path: file)
            case "menubar":
                guard let file = query["path"], file.hasPrefix("/") else { return nil }
                return .menuBarSnapshot(path: file)
            case "pull":
                guard let reference = nonEmpty(query["ref"]) else { return nil }
                return .debugPull(reference: reference, host: nonEmpty(query["host"]))
            case "cancel":
                return .cancelNewestOperation
            case "tab":
                guard let name = nonEmpty(query["name"]?.lowercased()) else { return nil }
                return .containerTab(name)
            case "action":
                guard let name = query["name"], responderActions.contains(name) else { return nil }
                return .responderAction(name)
            case "window":
                guard let width = query["width"].flatMap(Int.init), width >= 0 else { return nil }
                let height = query["height"].flatMap(Int.init)
                if let height, height < 0 { return nil }
                return .windowSize(width: width, height: height)
            case "compose":
                guard let action = query["action"].flatMap(ComposeDebugAction.init(rawValue:)),
                      let project = nonEmpty(query["project"]) else { return nil }
                return .debugCompose(action: action, project: project, host: nonEmpty(query["host"]))
            case "imagesearch":
                guard let text = nonEmpty(query["query"]), let file = query["path"], file.hasPrefix("/") else { return nil }
                let source = query["source"] ?? "hub"
                guard ["hub", "registry"].contains(source) else { return nil }
                return .debugImageSearch(query: text, source: source, host: nonEmpty(query["host"]), path: file)
            case "diagnostics":
                guard let file = query["path"], file.hasPrefix("/") else { return nil }
                let options = DiagnosticsRedactionOptions(
                    includeHostNames: ["1", "true", "yes"].contains(query["hostnames"]?.lowercased() ?? ""),
                    maskIPAddresses: query["ips"]?.lowercased() == "mask"
                )
                return .debugDiagnostics(path: file, options: options)
            case "volume":
                guard let action = query["action"].flatMap(VolumeDebugAction.init(rawValue:)),
                      let volume = nonEmpty(query["volume"]) else { return nil }
                let file = nonEmpty(query["file"])
                if action == .export || action == .import, file?.hasPrefix("/") != true { return nil }
                return .debugVolume(
                    action: action, volume: volume, name: nonEmpty(query["name"]),
                    host: nonEmpty(query["host"]), target: nonEmpty(query["target"]), file: file
                )
            case "migrate":
                let images = list(query["images"]), volumes = list(query["volumes"])
                guard !images.isEmpty || !volumes.isEmpty else { return nil }
                return .debugMigrate(
                    host: nonEmpty(query["host"]), target: nonEmpty(query["target"]), images: images, volumes: volumes
                )
            case "devcontainer":
                guard let folder = query["path"], folder.hasPrefix("/") else { return nil }
                let shot = query["shot"]
                if let shot, !shot.hasPrefix("/") { return nil }
                return .debugDevContainer(
                    path: folder, host: nonEmpty(query["host"]), start: query["start"] == "1", shot: shot
                )
            case "ask":
                guard let text = nonEmpty(query["q"]), let file = query["path"], file.hasPrefix("/") else { return nil }
                return .debugAsk(question: text, host: nonEmpty(query["host"]), path: file)
            default:
                return nil
            }
        default:
            return nil
        }
    }

    /// A comma-separated query value as a list without empty items.
    static func list(_ value: String?) -> [String] {
        (value ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Accepts any letter case and `files` / `host-files` for `hostFiles`.
    static func canonicalTarget(_ raw: String) -> String {
        switch raw.lowercased() {
        case "files", "host-files", "hostfiles": "hostFiles"
        default: raw.lowercased()
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    /// Picks the host for a link: by id, then by name (any case). Without a
    /// name, the only host or the first one in the list.
    public static func resolveHost(_ wanted: String?, in hosts: [(id: UUID, name: String)]) -> UUID? {
        guard let wanted else { return hosts.first?.id }
        if let id = UUID(uuidString: wanted), hosts.contains(where: { $0.id == id }) { return id }
        return hosts.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }?.id
    }
}

/// Holds links that arrive before the main window is ready (cold launch).
@MainActor
public enum PendingAppLinks {
    private static var links: [AppLink] = []
    public static func add(_ link: AppLink) { links.append(link) }
    public static func drain() -> [AppLink] {
        defer { links.removeAll() }
        return links
    }
}
