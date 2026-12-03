import Foundation

/// The model seam. The live version wraps an on-device
/// `LanguageModelSession` with tools over the toolbox; tests use a fake
/// that calls the toolbox like a model would.
public protocol AskModelSession: Sendable {
    func respond(instructions: String, prompt: String, toolbox: AskToolbox) async throws -> String
}

public enum AskModelError: Error, Equatable {
    /// The prompt and the tool results did not fit the context window.
    case contextOverflow
}

/// Answers one request: builds the prompt, asks the session, and turns the
/// proposals into a plan. On a context overflow it asks once more with
/// smaller budgets.
public struct AskAssistant: Sendable {
    public let session: any AskModelSession
    /// The language of the answer, as an English name.
    public let language: String

    public init(session: any AskModelSession, language: String = "English") {
        self.session = session
        self.language = language
    }

    public func ask(_ question: String, snapshot: AskSnapshot, data: AskDataSource) async throws -> AskAnswer {
        do {
            return try await attempt(question, snapshot: snapshot, data: data, limits: .standard)
        } catch AskModelError.contextOverflow {
            var answer = try await attempt(question, snapshot: snapshot, data: data, limits: .reduced)
            answer.usedLessData = true
            return answer
        }
    }

    private func attempt(_ question: String, snapshot: AskSnapshot, data: AskDataSource, limits: AskLimits) async throws -> AskAnswer {
        let toolbox = AskToolbox(snapshot: snapshot, data: data, limits: limits)
        let text = try await session.respond(
            instructions: AskPromptBuilder.instructions(engine: snapshot.engine, language: language),
            prompt: AskPromptBuilder.prompt(question: question, snapshot: snapshot, limits: limits),
            toolbox: toolbox
        )
        let plan = AskPlanBuilder.build(toolbox.proposals, snapshot: snapshot)
        return AskAnswer(
            text: text.trimmingCharacters(in: .whitespacesAndNewlines),
            sources: toolbox.sources,
            plan: plan
        )
    }
}
