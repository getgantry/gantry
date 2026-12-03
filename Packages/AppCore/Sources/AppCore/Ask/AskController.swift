import Foundation
import Observation

/// The user setting of the feature (UserDefaults key).
public enum AskSettings {
    public static let enabledKey = "askGantryEnabled"

    public static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }
}

/// Runs the steps of a plan on a host.
@MainActor
public protocol AskActionPerforming: AnyObject {
    /// The shared confirmation of a remove step, or nil for other steps.
    func askConfirmation(for step: AskStep) -> DestructiveAction?
    func performAskStep(_ step: AskStep, force: Bool) async -> AskStepOutcome
}

public enum AskStepOutcome: Sendable, Equatable {
    case done
    case failed(String)
}

/// Drives the Ask Gantry window: availability, the question, the answer,
/// and the run of the plan after the user confirms it.
@MainActor
@Observable
public final class AskController {
    public enum Phase: Equatable {
        case idle
        case unavailable(ExplainUnavailableReason)
        case notConnected
        case thinking
        case answered
        case running
        case finished
        case failed(String)
    }

    /// What a question needs from the host: the lists and the read-only data.
    public struct HostContext {
        public var snapshot: AskSnapshot
        public var data: AskDataSource
        public var performer: any AskActionPerforming

        public init(snapshot: AskSnapshot, data: AskDataSource, performer: any AskActionPerforming) {
            self.snapshot = snapshot
            self.data = data
            self.performer = performer
        }
    }

    public var question = ""
    public private(set) var phase: Phase = .idle
    public private(set) var answer: AskAnswer?
    /// The outcome of each step after Run, by step id.
    public private(set) var outcomes: [AskActionKind: AskStepOutcome] = [:]
    /// The remove step that waits for the shared confirmation.
    public var pendingConfirmation: DestructiveAction?

    @ObservationIgnored private let availability: @MainActor () -> ExplainAvailability
    @ObservationIgnored private let assistant: @MainActor () -> AskAssistant
    @ObservationIgnored private let context: @MainActor () -> HostContext?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var performer: (any AskActionPerforming)?
    @ObservationIgnored private var queue: [(step: AskStep, action: DestructiveAction)] = []
    @ObservationIgnored private var forced: Set<AskActionKind> = []

    public init(
        availability: @escaping @MainActor () -> ExplainAvailability,
        assistant: @escaping @MainActor () -> AskAssistant,
        context: @escaping @MainActor () -> HostContext?
    ) {
        self.availability = availability
        self.assistant = assistant
        self.context = context
    }

    public var isWorking: Bool { phase == .thinking || phase == .running }

    public var canAsk: Bool {
        !isWorking && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var canRun: Bool {
        phase == .answered && !(answer?.plan.isEmpty ?? true) && pendingConfirmation == nil
    }

    /// Checks the model only; the window shows the reason before a question.
    public func refreshAvailability() {
        guard !isWorking else { return }
        if case .unavailable(let reason) = availability() {
            phase = .unavailable(reason)
        } else if case .unavailable = phase {
            phase = .idle
        }
    }

    public func ask() {
        guard canAsk else { return }
        task?.cancel()
        if case .unavailable(let reason) = availability() {
            phase = .unavailable(reason)
            return
        }
        guard let host = context() else {
            phase = .notConnected
            return
        }
        answer = nil
        outcomes = [:]
        queue = []
        pendingConfirmation = nil
        performer = host.performer
        phase = .thinking
        let text = question
        let assistant = assistant()
        task = Task { [weak self] in
            do {
                let result = try await assistant.ask(text, snapshot: host.snapshot, data: host.data)
                guard !Task.isCancelled else { return }
                self?.answer = result
                self?.phase = .answered
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    public func cancel() {
        task?.cancel()
        task = nil
        if phase == .thinking { phase = .idle }
    }

    /// Drops the plan; the answer stays.
    public func discardPlan() {
        guard phase == .answered, var current = answer else { return }
        current.plan = AskPlan(steps: [], notes: current.plan.notes)
        answer = current
        queue = []
        pendingConfirmation = nil
    }

    /// Starts the plan. Remove steps ask for the shared confirmation first,
    /// one after the other; a step runs only when all are confirmed.
    public func run() {
        guard canRun, let plan = answer?.plan, let performer else { return }
        forced = []
        queue = plan.steps.compactMap { step in
            guard step.isDestructive else { return nil }
            return performer.askConfirmation(for: step).map { (step, $0) }
        }
        if queue.isEmpty {
            execute()
        } else {
            pendingConfirmation = queue[0].action
        }
    }

    /// Called by the shared confirmation after the user confirmed `action`
    /// (and Touch ID, when it is on). A cancelled dialog never calls it, so
    /// nothing runs.
    public func confirmed(_ action: DestructiveAction, force: Bool) {
        guard let index = queue.firstIndex(where: { $0.action.id == action.id }) else { return }
        if force { forced.insert(queue[index].step.action) }
        queue.remove(at: index)
        if let next = queue.first {
            pendingConfirmation = next.action
        } else {
            pendingConfirmation = nil
            execute()
        }
    }

    private func execute() {
        guard let plan = answer?.plan, let performer else { return }
        phase = .running
        let forced = forced
        task = Task { [weak self] in
            for step in plan.steps {
                let outcome = await performer.performAskStep(step, force: forced.contains(step.action))
                self?.outcomes[step.action] = outcome
            }
            self?.phase = .finished
        }
    }

    /// Waits for the current question or run; for tests.
    public func wait() async {
        await task?.value
    }
}
