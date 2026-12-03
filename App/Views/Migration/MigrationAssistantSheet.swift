import SwiftUI
import AppCore

/// The three steps of the move assistant.
enum MigrationStep: Int, CaseIterable, Identifiable {
    case hosts
    case copy
    case compose

    var id: Int { rawValue }

    /// The step of a `gantry://migrate?step=` link.
    init(name: String) {
        self = switch name {
        case "copy": .copy
        case "compose": .compose
        default: .hosts
        }
    }

    var title: String {
        switch self {
        case .hosts: String(localized: "Hosts")
        case .copy: String(localized: "Images and Volumes")
        case .compose: String(localized: "Compose Projects")
        }
    }
}

/// "Move from Docker Desktop or OrbStack": add the old engines as hosts,
/// copy images and volumes to an Apple host, and show the Compose projects.
/// No step changes the source.
struct MigrationAssistantSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var step: MigrationStep
    @State private var scan: MigrationScan?
    @State private var sourceID: UUID?

    init(step: MigrationStep = .hosts) {
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            Divider()
            footer
        }
        .frame(width: 640, height: 540)
        .task { scan = await Task.detached { MigrationDetector.detect() }.value }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Move from Docker Desktop or OrbStack").font(.title2.weight(.semibold))
            MigrationStepIndicator(current: step)
        }
        .padding(16)
    }

    @ViewBuilder private var content: some View {
        if let scan {
            switch step {
            case .hosts: MigrationHostsStep(scan: scan, sourceID: $sourceID)
            case .copy: MigrationCopyStep(sourceID: $sourceID)
            case .compose: MigrationComposeStep(sourceID: sourceID, close: { dismiss() })
            }
        } else {
            ProgressView("Looking for Docker tools…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack {
            Text("Gantry only reads the source. It does not stop or remove anything there.")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if let previous = MigrationStep(rawValue: step.rawValue - 1) {
                Button("Back") { step = previous }
            }
            if let next = MigrationStep(rawValue: step.rawValue + 1) {
                Button("Next") { step = next }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

/// The step names with a number. The current step is bold and filled, so the
/// state does not depend on color only.
private struct MigrationStepIndicator: View {
    let current: MigrationStep

    var body: some View {
        HStack(spacing: 16) {
            ForEach(MigrationStep.allCases) { step in
                Label(step.title, systemImage: "\(step.rawValue + 1).circle\(step == current ? ".fill" : "")")
                    .fontWeight(step == current ? .semibold : .regular)
                    .foregroundStyle(step == current ? .primary : .secondary)
                    .accessibilityAddTraits(step == current ? .isSelected : [])
            }
        }
        .font(.callout)
    }
}
