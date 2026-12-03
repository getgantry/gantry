import SwiftUI
import AppCore
import DockerKit

/// Asks for a model reference and starts the pull in Activity.
struct PullModelSheet: View {
    let session: HostSession

    @Environment(\.dismiss) private var dismiss
    @State private var reference = ""

    private var trimmed: String { reference.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Pull Model")
                .font(.title2.weight(.bold))
            TextField("Model (e.g. ai/smollm2)", text: $reference)
                .textFieldStyle(.roundedBorder)
                .onSubmit(pull)
            Text("Models from Docker Hub use the ai/ namespace. Models from Hugging Face start with hf.co/. The progress shows in Activity.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Pull", action: pull)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func pull() {
        guard !trimmed.isEmpty else { return }
        ModelPullOperation.start(reference: trimmed, session: session)
        dismiss()
    }
}

/// The pull of one model as an operation in Activity and the menu bar.
enum ModelPullOperation {
    @MainActor
    @discardableResult
    static func start(reference: String, session: HostSession) -> LongOperation {
        LongOperationRunner.run(.pull, title: String(localized: "Pull model \(reference)"), session: session) { op in
            let stream = try await session.pullModel(reference: reference)
            var tracker = ModelPullTracker()
            for try await message in stream {
                tracker.apply(message)
                op.report(tracker.progress, fraction: tracker.fraction)
                if message.kind == .warning { op.append(log: message.message) }
            }
            try Task.checkCancellation()
            await session.refreshModels()
            return tracker.note
        }
    }
}
