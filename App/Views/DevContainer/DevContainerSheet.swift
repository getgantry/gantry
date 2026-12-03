import AppKit
import SwiftUI
import AppCore
import DockerKit

/// Opens a project folder as a dev container: shows what `devcontainer.json`
/// asks for, runs it on an Apple or local Docker host, then offers VS Code and
/// a terminal.
struct DevContainerSheet: View {
    @State var model: DevContainerModel
    var preferredHostID: UUID?

    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var selectedHostID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DevContainerHeader(model: model)
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .frame(width: 600, height: 620)
        .onAppear(perform: pickHost)
    }

    private var hosts: [HostSession] {
        appModel.sessions.filter { DevContainerModel.canHost($0.host) }
    }

    private var session: HostSession? {
        selectedHostID.flatMap { appModel.session(id: $0) }
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.loadError {
            ContentUnavailableView {
                Label("Cannot Open Dev Container", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            }
        } else if model.phase == .idle {
            DevContainerSummary(model: model, hosts: hosts, selectedHostID: $selectedHostID)
        } else {
            DevContainerLog(model: model)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            DevContainerStatus(model: model)
            Spacer()
            DevContainerFooterButtons(
                model: model,
                session: session,
                close: { dismiss() },
                start: start
            )
        }
        .padding(16)
    }

    private func pickHost() {
        guard selectedHostID == nil else { return }
        let candidates = hosts
        selectedHostID = candidates.first { $0.id == preferredHostID }?.id
            ?? candidates.first { $0.host.isAppleContainer && $0.status.isConnected }?.id
            ?? candidates.first { $0.status.isConnected }?.id
            ?? candidates.first?.id
    }

    private func start() {
        guard let session else { return }
        model.start(session: session, center: appModel.operations)
    }
}

// MARK: - Header

private struct DevContainerHeader: View {
    let model: DevContainerModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Open Dev Container")
                    .font(.title2.weight(.semibold))
                if let location = model.location {
                    Text(verbatim: "\(model.title) · \(relativeConfig(location))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer()
        }
        .padding(16)
    }

    private func relativeConfig(_ location: DevContainerLocator.Location) -> String {
        let base = location.workspace.path
        let path = location.configFile.path
        return path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : path
    }
}

// MARK: - Summary

private struct DevContainerSummary: View {
    let model: DevContainerModel
    let hosts: [HostSession]
    @Binding var selectedHostID: UUID?

    private var isApple: Bool {
        hosts.first { $0.id == selectedHostID }?.host.isAppleContainer ?? true
    }

    var body: some View {
        Form {
            Section {
                hostPicker
            }
            switch model.plan(isAppleHost: isApple) {
            case .success(let plan)?:
                DevContainerPlanSections(plan: plan)
            case .failure(let error)?:
                Section {
                    Label(error.errorDescription ?? "", systemImage: "xmark.octagon.fill")
                        .foregroundStyle(.red)
                }
            case nil:
                EmptyView()
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var hostPicker: some View {
        if hosts.isEmpty {
            Text("Add an apple/container host or a local Docker host first.")
                .foregroundStyle(.secondary)
        } else {
            Picker("Host", selection: $selectedHostID) {
                ForEach(hosts) { session in
                    Text(session.host.name).tag(Optional(session.id))
                }
            }
        }
    }
}

private struct DevContainerPlanSections: View {
    let plan: DevContainerPlan

    var body: some View {
        Section("Container") {
            LabeledContent("Image") { imageText }
            LabeledContent("Name") { Text(verbatim: plan.containerName).textSelection(.enabled) }
            LabeledContent("Workspace") { Text(verbatim: plan.workspaceFolder).textSelection(.enabled) }
            if !plan.recipe.ports.isEmpty {
                LabeledContent("Ports") { Text(verbatim: portsText) }
            }
            LabeledContent("Mounts") { mountsList }
        }
        if !plan.createSteps.isEmpty || !plan.startSteps.isEmpty {
            Section("Commands") {
                ForEach(Array((plan.createSteps + plan.startSteps).enumerated()), id: \.offset) { _, step in
                    DevContainerStepRow(step: step)
                }
            }
        }
        if !plan.notes.isEmpty {
            Section("Not Used") {
                ForEach(plan.notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                        .font(.callout)
                }
            }
        }
    }

    @ViewBuilder
    private var imageText: some View {
        switch plan.image {
        case .pull(let reference):
            Text(verbatim: reference).textSelection(.enabled)
        case .build(let spec):
            Text("Build \(spec.dockerfile ?? "Dockerfile")")
        }
    }

    private var portsText: String {
        plan.recipe.ports.map { "\($0.host) → \($0.container)" }.joined(separator: ", ")
    }

    private var mountsList: some View {
        VStack(alignment: .trailing, spacing: 2) {
            ForEach(Array(plan.recipe.volumes.enumerated()), id: \.offset) { _, volume in
                Text(verbatim: "\((volume.source as NSString).abbreviatingWithTildeInPath) → \(volume.target)")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(Text(verbatim: "\(volume.source) → \(volume.target)"))
            }
        }
    }
}

private struct DevContainerStepRow: View {
    let step: DevContainerPlan.Step

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: step.title)
                .font(.callout.weight(.medium))
            Text(verbatim: step.display)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .textSelection(.enabled)
        }
    }
}

// MARK: - Log

private struct DevContainerLog: View {
    let model: DevContainerModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(verbatim: logText)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                Color.clear.frame(height: 1).id("bottom")
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: model.log.count) {
                proxy.scrollTo("bottom", anchor: .bottom)
            }
        }
    }

    private var logText: String {
        model.log.isEmpty ? String(localized: "Starting…") : model.log.joined(separator: "\n")
    }
}

// MARK: - Footer

private struct DevContainerStatus: View {
    let model: DevContainerModel

    var body: some View {
        switch model.phase {
        case .running:
            ProgressView().controlSize(.small)
        case .done(let outcome):
            VStack(alignment: .leading, spacing: 2) {
                Label(
                    outcome.reused ? "Started the existing container" : "Dev container is running",
                    systemImage: "checkmark.circle.fill"
                )
                .foregroundStyle(.green)
                .font(.callout)
                if model.runWasApple {
                    Text("VS Code cannot attach to apple/container containers.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        case .failed:
            Label("Failed", systemImage: "xmark.octagon.fill")
                .foregroundStyle(.red)
                .font(.callout)
        case .idle:
            EmptyView()
        }
    }
}

private struct DevContainerFooterButtons: View {
    let model: DevContainerModel
    let session: HostSession?
    let close: () -> Void
    let start: () -> Void
    @Environment(AppModel.self) private var appModel

    var body: some View {
        switch model.phase {
        case .idle:
            Button("Cancel", action: close)
                .keyboardShortcut(.cancelAction)
            Button("Start", action: start)
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
        case .running:
            Button("Continue in Background", action: close)
                .help("The dev container keeps starting. Follow it in Activity.")
            Button("Cancel") {
                model.cancel(center: appModel.operations)
            }
            .keyboardShortcut(.cancelAction)
        case .failed:
            Button("Back") { model.reset() }
            Button("Close", action: close)
                .keyboardShortcut(.cancelAction)
        case .done(let outcome):
            DevContainerOpenButtons(model: model, outcome: outcome, close: close)
        }
    }

    private var canStart: Bool {
        guard let session, case .success? = model.plan(isAppleHost: session.host.isAppleContainer) else { return false }
        return true
    }
}

private struct DevContainerOpenButtons: View {
    let model: DevContainerModel
    let outcome: DevContainerRunner.Outcome
    let close: () -> Void

    var body: some View {
        if !model.runWasApple, let url = vscodeURL {
            Button("Open in VS Code") { NSWorkspace.shared.open(url) }
                .help("Needs the Dev Containers extension of VS Code.")
        }
        Button("Open Terminal", action: openTerminal)
            .keyboardShortcut(.defaultAction)
        Button("Done", action: close)
            .keyboardShortcut(.cancelAction)
    }

    private var vscodeURL: URL? {
        guard case .success(let plan)? = model.plan(isAppleHost: false),
              let url = DevContainerLinks.vscodeURL(containerName: outcome.containerName, folder: plan.workspaceFolder),
              NSWorkspace.shared.urlForApplication(toOpen: url) != nil else { return nil }
        return url
    }

    private func openTerminal() {
        guard let hostID = model.runHostID else { return }
        close()
        ContainerTabRequest.open(.terminal, hostID: hostID, containerID: outcome.containerID)
    }
}
