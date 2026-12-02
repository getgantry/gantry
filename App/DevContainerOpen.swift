import AppKit
import SwiftUI
import AppCore

extension Notification.Name {
    /// A folder to open as a dev container. Object: the folder `URL`.
    static let gantryOpenDevContainer = Notification.Name("gantryOpenDevContainer")
}

/// Drives the dev container sheet in ContentView.
struct DevContainerRequest: Identifiable {
    let id = UUID()
    let url: URL
    var model: DevContainerModel?
}

/// Buffers folders opened before the main window is ready (cold launch from
/// the Dock icon), as `PendingDockerfileOpens` does.
@MainActor
enum PendingDevContainerOpens {
    private(set) static var urls: [URL] = []

    static func add(_ url: URL) { urls.append(url) }

    static func drain() -> [URL] {
        defer { urls.removeAll() }
        return urls
    }
}

@MainActor
enum DevContainerOpen {
    /// True for a folder (or a `devcontainer.json`) that has a configuration.
    nonisolated static func hasConfiguration(_ url: URL) -> Bool {
        DevContainerLocator.locate(url) != nil
    }

    /// Routes a folder to the dev container sheet, buffering it for cold launch.
    static func open(_ url: URL) {
        PendingDevContainerOpens.add(url)
        NotificationCenter.default.post(name: .gantryOpenDevContainer, object: url)
        MainWindowActivation.activate()
    }

    /// File > Open Dev Container…: a folder chooser. A folder without a
    /// configuration still opens the sheet, which explains what is missing.
    static func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = String(localized: "Choose a project folder with a .devcontainer folder or a .devcontainer.json file")
        panel.prompt = String(localized: "Open")
        if panel.runModal() == .OK, let url = panel.url {
            open(url)
        }
    }
}

#if DEBUG
extension DebugActivity {
    /// `debug/devcontainer`: opens the sheet in an off-screen window, starts it
    /// when asked, and writes a PNG when the run ends (or at once).
    static func openDevContainer(path: String, host: String?, start: Bool, shot: String?) {
        guard let appModel = LiveFleet.model else { return }
        let model = DevContainerModel(url: URL(fileURLWithPath: path))
        let hostID = AppLink.resolveHost(host, in: appModel.sessions.map { ($0.id, $0.host.name) })
        guard let shot else {
            NotificationCenter.default.post(
                name: .gantryOpenDevContainer, object: DevContainerRequest(url: URL(fileURLWithPath: path), model: model)
            )
            return
        }
        Task {
            if start, let hostID, let session = appModel.session(id: hostID) {
                model.start(session: session, center: appModel.operations)
                for _ in 0..<1200 where model.phase == .running {
                    try? await Task.sleep(for: .milliseconds(500))
                }
            }
            let sheet = DevContainerSheet(model: model, preferredHostID: hostID)
                .environment(appModel)
                .background(Color(nsColor: .windowBackgroundColor))
            await writeOffscreenPNG(sheet, to: URL(fileURLWithPath: shot))
        }
    }

    private static func writeOffscreenPNG(_ view: some View, to url: URL) async {
        let hosting = NSHostingView(rootView: view)
        let size = hosting.fittingSize
        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height),
            styleMask: [.borderless], backing: .buffered, defer: false
        )
        window.contentView = hosting
        window.orderFrontRegardless()
        try? await Task.sleep(for: .milliseconds(500))
        hosting.layoutSubtreeIfNeeded()
        window.display()
        if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        window.orderOut(nil)
    }
}
#endif
