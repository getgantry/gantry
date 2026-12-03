import SwiftUI
import AppKit
import AppCore
import Sparkle
import UniformTypeIdentifiers

/// All requests for the primary interface use the same scene value. SwiftUI
/// brings the existing window for that value forward instead of making another.
enum MainWindowID: String, Codable, Hashable {
    case main
}

@main
struct GantryApp: App {
    @State private var model = AppModel(buildHistory: .live())
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    /// Sparkle auto-updater; starts checking per Info.plist (SUFeedURL,
    /// SUEnableAutomaticChecks) as soon as the app launches.
    private let updaterController = SPUStandardUpdaterController(
        startingUpdater: true,
        updaterDelegate: nil,
        userDriverDelegate: nil
    )

    /// Whether the menu-bar panel is shown. Bound to the system menu bar item.
    @AppStorage("showMenuBarExtra") private var showMenuBarExtra = true

    /// Whether the app appears in the Dock. Off switches the activation
    /// policy to `.accessory` (menu-bar-only app).
    @AppStorage("showDockIcon") private var showDockIcon = true

    /// Preferred app appearance: "system", "light", or "dark".
    @AppStorage("appearance") private var appearance = "system"

    /// Guards one-time notification setup against repeated `onAppear` calls.
    @State private var notificationsConfigured = false

    var body: some Scene {
        WindowGroup(id: "main", for: MainWindowID.self, content: { _ in
            ContentView()
                // Keep the window at least as wide as the sum of the split
                // view's column minimums (220 + 300 + 640). Below that,
                // NavigationSplitView demotes the sidebar to a floating
                // overlay that collides with the traffic lights.
                .frame(minWidth: 1160, minHeight: 520)
                // An open window takes files from the Dock and Finder; without
                // this, SwiftUI opens a new main window for each open event.
                .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                .environment(model)
                .onAppear {
                    applyAppearance(appearance)
                    applyActivationPolicy()
                    configureNotifications()
                }
                // Docker may have been installed or removed while Gantry was
                // in the background: hide or restore the Local host to match.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    model.applyLocalDockerPolicy()
                }
                // Port-forward listeners must not outlive the app.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                    model.kubernetes.portForwards.stopAll()
                    model.localDomains.stopAll()
                }
                .onChange(of: appearance) { _, newValue in
                    applyAppearance(newValue)
                }
                .onChange(of: showDockIcon) {
                    // The app must stay reachable: no Dock icon requires the
                    // menu bar icon.
                    if !showDockIcon { showMenuBarExtra = true }
                    applyActivationPolicy()
                }
                .onChange(of: showMenuBarExtra) {
                    if !showMenuBarExtra { showDockIcon = true }
                }
        }, defaultValue: { .main })
        .defaultSize(width: 1180, height: 740)
        .commands {
            // Gantry is not a document-based app: "New" gives way to the dev container opener.
            CommandGroup(replacing: .newItem) {
                Button("Open Dev Container…") { DevContainerOpen.choose() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            CommandGroup(after: .appInfo) {
                CheckForUpdatesView(updater: updaterController.updater)
            }

            CommandGroup(after: .importExport) {
                Button("Move from Docker Desktop or OrbStack…") {
                    NotificationCenter.default.post(name: .gantryShowMigration, object: nil)
                }
            }

            RemoveSelectionCommands()
            SectionCommands(openComposeFile: openComposeFile, openDockerfile: openDockerfile)
            LogCommands()
            DiagnosticsCommands()
        }
        // An open event never makes a main window: the open one takes it, and
        // with no window `MainWindowActivation` reopens one.
        .handlesExternalEvents(matching: [])

        // Standalone host shell windows (one per open request).
        WindowGroup(id: "hostTerminal", for: UUID.self) { $hostID in
            HostTerminalWindow(hostID: hostID)
                .environment(model)
        }
        .defaultSize(width: 840, height: 520)
        .handlesExternalEvents(matching: [])

        // "Explain this failure" panels and their suggested-command terminals.
        WindowGroup(id: ExplainTarget.windowID, for: ExplainTarget.self) { $target in
            ExplainWindow(target: target)
                .environment(model)
        }
        .defaultSize(width: 600, height: 620)
        .handlesExternalEvents(matching: [])

        // Ask Gantry: one window per question and host.
        WindowGroup(id: AskRequest.windowID, for: AskRequest.self) { $request in
            AskGantryWindow(request: request)
                .environment(model)
        }
        .defaultSize(width: 640, height: 560)
        .handlesExternalEvents(matching: [])

        WindowGroup(id: ExplainTerminalRequest.windowID, for: ExplainTerminalRequest.self) { $request in
            ExplainTerminalWindow(request: request)
                .environment(model)
        }
        .defaultSize(width: 760, height: 460)
        .handlesExternalEvents(matching: [])

        MenuBarExtra(isInserted: $showMenuBarExtra) {
            MenuBarView()
                .environment(model)
        } label: {
            MenuBarLabel(center: model.operations)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }

    /// Shows an open panel for a compose file, routing the choice through the
    /// same flow as a Finder open.
    private func openComposeFile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.yaml]
        panel.message = String(localized: "Choose a docker-compose file to run on any host")
        if panel.runModal() == .OK, let url = panel.url {
            AppDelegate.openCompose(url)
        }
    }

    /// Shows an open panel for a Dockerfile, routing the choice through the same
    /// flow as a Finder open / drag-and-drop.
    private func openDockerfile() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.message = String(localized: "Choose a Dockerfile to build into an image")
        if panel.runModal() == .OK, let url = panel.url {
            AppDelegate.openDockerfile(url)
        }
    }

    /// Wires container alerts to system notifications and requests
    /// authorization. Runs once; later `onAppear` calls are no-ops.
    private func configureNotifications() {
        guard !notificationsConfigured else { return }
        notificationsConfigured = true
        appDelegate.pendingRemovals = model.pendingRemovals
        ContainerNotifier.shared.start()
        SystemIntegration.shared.attach(model)
        DiskMountWatcher.shared.start(model: model)
        BackupSchedulerHost.start(model: model) { alert in
            ContainerNotifier.shared.presentBackupFailure(alert)
        }
        model.containerAlertHandler = { alert in
            ContainerNotifier.shared.present(alert)
        }
        model.operations.onFinish = { operation in
            ContainerNotifier.shared.presentOperation(operation)
            // A failure must not go unseen: open the activity list.
            if case .failed = operation.state, NSApp.isActive {
                NotificationCenter.default.post(name: .gantryShowActivity, object: nil)
            }
        }
    }

    /// Applies the Dock-visibility preference. `.accessory` removes the app
    /// from the Dock and the Cmd-Tab switcher while keeping its windows.
    private func applyActivationPolicy() {
        NSApp.setActivationPolicy(showDockIcon ? .regular : .accessory)
        // Switching to accessory deactivates the app; bring it back so an
        // open window does not vanish behind other apps.
        if !showDockIcon {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Applies the stored appearance preference to the running app. Passing
    /// `nil` lets macOS follow the system setting.
    private func applyAppearance(_ value: String) {
        switch value {
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        default:
            NSApp.appearance = nil
        }
    }
}

/// "Check for Updates…" menu item that stays enabled/disabled in sync with
/// the Sparkle updater state.
private struct CheckForUpdatesView: View {
    let updater: SPUUpdater
    @State private var canCheck = true

    var body: some View {
        Button("Check for Updates…") {
            updater.checkForUpdates()
        }
        .disabled(!canCheck)
        .onReceive(updater.publisher(for: \.canCheckForUpdates)) { canCheck = $0 }
    }
}
