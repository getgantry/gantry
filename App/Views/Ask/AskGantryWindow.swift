import SwiftUI
import AppCore

/// What an Ask Gantry window opens with. The same question on the same host
/// brings its window forward.
struct AskRequest: Codable, Hashable {
    var question: String
    var hostID: UUID?

    static let windowID = "askGantry"
}

/// The host that the questions of one window go to.
@MainActor
@Observable
final class AskHostChoice {
    var hostID: UUID?
}

@MainActor
enum AskFactory {
    static func availability() -> ExplainAvailability {
        AskAvailability.check(enabled: AskSettings.isEnabled, locale: ExplainFactory.answerLanguage.locale)
    }

    static func controller(model: AppModel, choice: AskHostChoice) -> AskController {
        let language = ExplainFactory.answerLanguage.name
        return AskController(
            availability: availability,
            assistant: { AskAssistant(session: OnDeviceAskSession(), language: language) },
            context: {
                guard let id = choice.hostID, let session = model.session(id: id), session.status.isConnected else { return nil }
                return .init(snapshot: session.askSnapshot(), data: session.askDataSource(), performer: session)
            }
        )
    }

    /// The requested host when it is connected, else the first connected host.
    static func host(preferred: UUID?, model: AppModel) -> UUID? {
        let connected = model.sessions.filter { $0.status.isConnected }
        if let preferred, connected.contains(where: { $0.host.id == preferred }) { return preferred }
        return connected.first?.host.id ?? preferred
    }
}

struct AskGantryWindow: View {
    @Environment(AppModel.self) private var model
    let request: AskRequest?
    @State private var choice = AskHostChoice()
    @State private var controller: AskController?

    var body: some View {
        Group {
            if let controller {
                AskPanel(controller: controller, choice: choice)
            } else {
                ProgressView()
            }
        }
        .frame(minWidth: 560, idealWidth: 640, minHeight: 420, idealHeight: 560)
        .navigationTitle(String(localized: "Ask Gantry"))
        .task(id: request) { start() }
        .onDisappear { controller?.cancel() }
    }

    private func start() {
        choice.hostID = AskFactory.host(preferred: request?.hostID, model: model)
        let made = controller ?? AskFactory.controller(model: model, choice: choice)
        controller = made
        made.refreshAvailability()
        if let question = request?.question, !question.isEmpty {
            made.question = question
            made.ask()
        }
    }
}

/// The question bar and the state of the answer.
struct AskPanel: View {
    @Bindable var controller: AskController
    @Bindable var choice: AskHostChoice

    var body: some View {
        VStack(spacing: 0) {
            AskQuestionBar(controller: controller, choice: choice)
            Divider()
            AskStateView(controller: controller)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .destructiveConfirmation($controller.pendingConfirmation) { action, force in
            controller.confirmed(action, force: force)
        }
    }
}

private struct AskQuestionBar: View {
    @Environment(AppModel.self) private var model
    @Bindable var controller: AskController
    @Bindable var choice: AskHostChoice
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "apple.intelligence")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(String(localized: "Ask about containers, or ask for a change"), text: $controller.question)
                .textFieldStyle(.plain)
                .font(.title3)
                .focused($focused)
                .onSubmit { controller.ask() }
            hostPicker
            askButton
        }
        .padding(12)
        .onAppear { focused = true }
    }

    private var hostPicker: some View {
        Picker(String(localized: "Host"), selection: $choice.hostID) {
            ForEach(model.sessions, id: \.host.id) { session in
                Text(session.host.name).tag(Optional(session.host.id))
            }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(controller.isWorking)
        .accessibilityLabel(Text("Host"))
    }

    @ViewBuilder
    private var askButton: some View {
        if controller.phase == .thinking {
            Button(String(localized: "Stop"), action: controller.cancel)
        } else {
            Button(String(localized: "Ask"), action: controller.ask)
                .buttonStyle(.borderedProminent)
                .disabled(!controller.canAsk)
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct AskStateView: View {
    let controller: AskController

    var body: some View {
        switch controller.phase {
        case .idle:
            ContentUnavailableView(
                String(localized: "Ask Gantry"), systemImage: "apple.intelligence",
                description: Text("Ask about the containers of a host, or ask for a change. Gantry shows each change as a plan. Nothing runs before you click Run. The model runs on this Mac.")
            )
        case .unavailable(let reason):
            ContentUnavailableView(
                AskTexts.title(for: reason), systemImage: "apple.intelligence",
                description: Text(AskTexts.detail(for: reason))
            )
        case .notConnected:
            ContentUnavailableView(
                String(localized: "Host Not Connected"), systemImage: "bolt.horizontal.circle",
                description: Text("Connect the host, then ask again.")
            )
        case .thinking:
            ProgressView(String(localized: "Thinking…"))
        case .failed(let message):
            ContentUnavailableView(
                String(localized: "Could Not Answer"), systemImage: "exclamationmark.triangle", description: Text(message)
            )
        case .answered, .running, .finished:
            if let answer = controller.answer {
                AskAnswerView(controller: controller, answer: answer)
            }
        }
    }
}

enum AskTexts {
    static func title(for reason: ExplainUnavailableReason) -> String {
        reason == .turnedOff
            ? String(localized: "Ask Gantry is turned off")
            : String(localized: "Apple Intelligence is not available")
    }

    static func detail(for reason: ExplainUnavailableReason) -> String {
        switch reason {
        case .turnedOff:
            String(localized: "Turn on Ask Gantry in Settings > Agents.")
        case .deviceNotEligible:
            String(localized: "This Mac does not support Apple Intelligence.")
        case .appleIntelligenceNotEnabled:
            String(localized: "Turn on Apple Intelligence in System Settings > Apple Intelligence & Siri, then try again.")
        case .modelNotReady:
            String(localized: "The Apple Intelligence model is not ready yet. It can still be downloading. Try again later.")
        case .unsupportedLanguage:
            String(localized: "Apple Intelligence does not support the language of Gantry.")
        case .other(let detail):
            String(localized: "Apple Intelligence reports: \(detail).")
        }
    }
}
