import SwiftUI
import AppCore

/// The answer text, the plan with Run, and the sources.
struct AskAnswerView: View {
    let controller: AskController
    let answer: AskAnswer

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(answer.text)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if answer.usedLessData {
                    Label(String(localized: "The request was too long for the model. This answer used less data."), systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !answer.plan.isEmpty || !answer.plan.notes.isEmpty {
                    AskPlanView(controller: controller, plan: answer.plan)
                }
                AskSourcesView(sources: answer.sources)
            }
            .padding(16)
        }
    }
}

private struct AskPlanView: View {
    let controller: AskController
    let plan: AskPlan

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(plan.steps) { step in
                    AskStepRow(step: step, outcome: controller.outcomes[step.action])
                }
                ForEach(plan.notes, id: \.self) { note in
                    Label(note.text, systemImage: "minus.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !plan.isEmpty { footer }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            Text("Plan").font(.headline)
        }
    }

    private var footer: some View {
        HStack {
            Text(status)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            if controller.phase == .answered {
                Button(String(localized: "Discard"), action: controller.discardPlan)
                Button(String(localized: "Run"), action: controller.run)
                    .buttonStyle(.borderedProminent)
                    .disabled(!controller.canRun)
            }
        }
    }

    private var status: String {
        switch controller.phase {
        case .running: String(localized: "Running…")
        case .finished: String(localized: "Done. Activity shows the details.")
        default: String(localized: "Nothing runs before you click Run.")
        }
    }
}

private struct AskStepRow: View {
    let step: AskStep
    let outcome: AskStepOutcome?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: step.action.systemImage)
                .foregroundStyle(step.isDestructive ? .red : .secondary)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.action.title).fontWeight(.medium)
                Text(step.targets.map(\.name).joined(separator: ", "))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if let outcome { AskOutcomeLabel(outcome: outcome) }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AskOutcomeLabel: View {
    let outcome: AskStepOutcome

    var body: some View {
        switch outcome {
        case .done:
            Label(String(localized: "Done"), systemImage: "checkmark.circle")
                .font(.caption)
        case .failed(let message):
            Label(message, systemImage: "xmark.octagon")
                .font(.caption)
                .foregroundStyle(.red)
                .lineLimit(3)
        }
    }
}

private struct AskSourcesView: View {
    let sources: [AskSource]

    private func title(_ source: AskSource) -> String {
        guard source.kind == .logs, let count = source.count else { return source.title }
        return source.title + " · " + String(localized: "\(count) lines")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sources").font(.headline)
            ForEach(sources) { source in
                Label(title(source), systemImage: source.systemImage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
