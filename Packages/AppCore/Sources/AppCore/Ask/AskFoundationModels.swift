#if canImport(FoundationModels)
import Foundation
import FoundationModels

/// The on-device session. Only `SystemLanguageModel.default` answers, so
/// the request and the host data stay on this Mac.
public struct OnDeviceAskSession: AskModelSession {
    public init() {}

    public func respond(instructions: String, prompt: String, toolbox: AskToolbox) async throws -> String {
        let session = LanguageModelSession(
            model: .default, tools: AskTools.all(toolbox), instructions: instructions
        )
        let reply: GeneratedAskAnswer
        do {
            reply = try await session.respond(
                to: prompt, generating: GeneratedAskAnswer.self, options: GenerationOptions(temperature: 0.2)
            ).content
        } catch where FoundationModelsExplainer.isContextOverflow(error) {
            throw AskModelError.contextOverflow
        }
        // The guided schema is more reliable than a "propose" tool with the
        // small model; the proposals go through the same toolbox route.
        for action in reply.actions {
            if let proposal = action.proposal { _ = await toolbox.call(.propose(proposal)) }
        }
        return reply.answer
    }
}

/// The structured reply of the model: the text and the changes it proposes.
@Generable(description: "The answer to a request about a container host")
struct GeneratedAskAnswer {
    @Guide(description: "The answer for the user, at most six short sentences.")
    var answer: String

    @Guide(description: "The changes that the request asks for. Empty when the request only asks a question.", .maximumCount(4))
    var actions: [GeneratedAskAction]
}

@Generable
struct GeneratedAskAction {
    @Guide(description: "The change.")
    var action: Action
    @Guide(description: "named: the names in targets. project: the Compose project in project. Or running, stopped, all, dangling, unused.")
    var scope: Scope
    @Guide(description: "Container, image or volume names for scope named; otherwise empty.", .maximumCount(20))
    var targets: [String]
    @Guide(description: "The Compose project for scope project; otherwise empty.")
    var project: String

    @Generable
    enum Action: String {
        case start, stop, restart, removeContainers, removeImages, removeVolumes
    }

    @Generable
    enum Scope: String {
        case named, project, running, stopped, all, dangling, unused
    }

    var proposal: AskProposal? {
        guard let kind = AskActionKind(rawValue: action.rawValue), let scope = AskScope(rawValue: scope.rawValue) else {
            return nil
        }
        return AskProposal(action: kind, scope: scope, targets: targets, project: project)
    }
}

public enum AskAvailability {
    /// Checks the setting and the on-device model. Private Cloud Compute is
    /// never used for Ask Gantry.
    public static func check(enabled: Bool, locale: Locale) -> ExplainAvailability {
        guard enabled else { return .unavailable(.turnedOff) }
        let model = SystemLanguageModel.default
        return FoundationModelsAvailability.map(model.availability, supportsLocale: model.supportsLocale(locale))
    }
}

/// The read-only FoundationModels tools. Each converts its arguments to an
/// ``AskToolCall`` and hands it to the toolbox.
public enum AskTools {
    public static func all(_ toolbox: AskToolbox) -> [any Tool] {
        [
            ListContainersTool(toolbox: toolbox),
            AskReadLogsTool(toolbox: toolbox),
            AskInspectTool(toolbox: toolbox),
            ReadStorageTool(toolbox: toolbox)
        ]
    }
}

struct ListContainersTool: Tool {
    let name = "listContainers"
    let description = "Lists containers with state, image and Compose project."

    @Generable
    struct Arguments {
        @Guide(description: "A Compose project name, or an empty string for all containers.")
        var project: String
        @Guide(description: "Which containers to list.")
        var filter: Filter
    }

    @Generable
    enum Filter: String {
        case all, running, stopped
    }

    let toolbox: AskToolbox

    func call(arguments: Arguments) async throws -> String {
        await toolbox.call(.listContainers(
            project: arguments.project, filter: AskToolCall.ContainerFilter(rawValue: arguments.filter.rawValue) ?? .all
        ))
    }
}

struct AskReadLogsTool: Tool {
    let name = "readLogs"
    let description = "Reads the last log lines of one container."

    @Generable
    struct Arguments {
        @Guide(description: "The container name.")
        var container: String
        @Guide(description: "How many lines from the end.", .range(20...500))
        var lines: Int
        @Guide(description: "Keep only lines with this text. Empty keeps all lines.")
        var contains: String
    }

    let toolbox: AskToolbox

    func call(arguments: Arguments) async throws -> String {
        await toolbox.call(.readLogs(container: arguments.container, lines: arguments.lines, contains: arguments.contains))
    }
}

struct AskInspectTool: Tool {
    let name = "inspectContainer"
    let description = "Reads the state, restart count, exit code, limits, health and recent events of one container."

    @Generable
    struct Arguments {
        @Guide(description: "The container name.")
        var container: String
    }

    let toolbox: AskToolbox

    func call(arguments: Arguments) async throws -> String {
        await toolbox.call(.inspectContainer(container: arguments.container))
    }
}

struct ReadStorageTool: Tool {
    let name = "readStorage"
    let description = "Reads the disk use, the images with size and use, or the volumes with use."

    @Generable
    struct Arguments {
        @Guide(description: "What to read.")
        var kind: Kind
    }

    @Generable
    enum Kind: String {
        case diskUsage, images, volumes
    }

    let toolbox: AskToolbox

    func call(arguments: Arguments) async throws -> String {
        await toolbox.call(.readStorage(AskToolCall.StorageKind(rawValue: arguments.kind.rawValue) ?? .diskUsage))
    }
}
#endif
