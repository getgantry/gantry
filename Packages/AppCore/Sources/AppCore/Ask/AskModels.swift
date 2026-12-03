import Foundation
import DockerKit

/// The lists of one host that a question can use. Values only, so the
/// prompt and the plan can be built and tested without a session.
public struct AskSnapshot: Sendable {
    public var hostName: String
    /// "Docker", "Docker over SSH" or "apple/container".
    public var engine: String
    public var containers: [ContainerSummary]
    public var images: [ImageSummary]
    public var volumes: [Volume]

    public init(
        hostName: String, engine: String,
        containers: [ContainerSummary] = [], images: [ImageSummary] = [], volumes: [Volume] = []
    ) {
        self.hostName = hostName
        self.engine = engine
        self.containers = containers
        self.images = images
        self.volumes = volumes
    }

    public var isAppleContainer: Bool { engine == "apple/container" }

    /// Images that no container of the host uses.
    public var unusedImages: [ImageSummary] {
        let used = Set(containers.map(\.imageID))
        return images.filter { !used.contains($0.id) }
    }

    /// Images without a tag.
    public var danglingImages: [ImageSummary] {
        images.filter { $0.repoTags.allSatisfy { $0 == "<none>:<none>" } }
    }

    /// Volumes that no container of the host mounts.
    public var unusedVolumes: [Volume] {
        let used = Set(containers.flatMap { $0.mounts.compactMap(\.name) })
        return volumes.filter { !used.contains($0.name) }
    }

    public static func isStopped(_ state: ContainerState) -> Bool {
        state == .exited || state == .created || state == .dead
    }
}

/// One piece of data that an answer used. The window lists them below the
/// answer.
public struct AskSource: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case overview, containers, logs, settings, diskUsage, images, volumes
    }

    public let kind: Kind
    /// The container name for logs and settings, or the project filter.
    public let subject: String?
    /// The number of log lines read; the window shows it next to the title.
    public let count: Int?

    public init(kind: Kind, subject: String? = nil, count: Int? = nil) {
        self.kind = kind
        self.subject = subject
        self.count = count
    }

    public var id: String { "\(kind.rawValue):\(subject ?? "-"):\(count.map(String.init) ?? "-")" }

    public var title: String {
        let name = subject ?? ""
        switch kind {
        case .overview: return String(localized: "Summary of the host", bundle: .module)
        case .containers:
            return name.isEmpty
                ? String(localized: "Container list", bundle: .module)
                : String(localized: "Container list: \(name)", bundle: .module)
        case .logs: return String(localized: "Logs of \(name)", bundle: .module)
        case .settings: return String(localized: "Settings of \(name)", bundle: .module)
        case .diskUsage: return String(localized: "Disk use", bundle: .module)
        case .images: return String(localized: "Image list", bundle: .module)
        case .volumes: return String(localized: "Volume list", bundle: .module)
        }
    }

    public var systemImage: String {
        switch kind {
        case .overview: "server.rack"
        case .containers: "shippingbox"
        case .logs: "text.alignleft"
        case .settings: "slider.horizontal.3"
        case .diskUsage: "internaldrive"
        case .images: "square.stack.3d.up"
        case .volumes: "externaldrive"
        }
    }
}

/// A state change that the model can propose. Gantry shows it as a plan
/// step; nothing runs before the user clicks Run.
public enum AskActionKind: String, Sendable, CaseIterable, Hashable {
    case start, stop, restart
    case removeContainers, removeImages, removeVolumes

    public var isDestructive: Bool {
        switch self {
        case .removeContainers, .removeImages, .removeVolumes: true
        case .start, .stop, .restart: false
        }
    }

    public var resource: BulkResource {
        switch self {
        case .start, .stop, .restart, .removeContainers: .containers
        case .removeImages: .images
        case .removeVolumes: .volumes
        }
    }

    public var bulkAction: BulkAction {
        switch self {
        case .start: .start
        case .stop: .stop
        case .restart: .restart
        case .removeContainers, .removeImages, .removeVolumes: .remove(force: false)
        }
    }

    public var title: String {
        switch self {
        case .start: String(localized: "Start", bundle: .module)
        case .stop: String(localized: "Stop", bundle: .module)
        case .restart: String(localized: "Restart", bundle: .module)
        case .removeContainers: String(localized: "Remove Containers", bundle: .module)
        case .removeImages: String(localized: "Remove Images", bundle: .module)
        case .removeVolumes: String(localized: "Remove Volumes", bundle: .module)
        }
    }

    public var systemImage: String {
        switch self {
        case .start: "play.fill"
        case .stop: "stop.fill"
        case .restart: "arrow.clockwise"
        case .removeContainers, .removeImages, .removeVolumes: "trash"
        }
    }
}

/// Which items a proposal means.
public enum AskScope: String, Sendable, CaseIterable, Hashable {
    /// The names or ids in `targets`.
    case named
    /// The containers of the Compose project in `project`.
    case project
    case running
    case stopped
    case all
    /// Images without a tag.
    case dangling
    /// Images or volumes that no container uses.
    case unused

    /// The name of a broad scope in a plan note.
    public var title: String {
        switch self {
        case .named, .project: String(localized: "the named items", bundle: .module)
        case .running: String(localized: "running containers", bundle: .module)
        case .stopped: String(localized: "stopped containers", bundle: .module)
        case .all: String(localized: "all items", bundle: .module)
        case .dangling: String(localized: "images without a tag", bundle: .module)
        case .unused: String(localized: "unused items", bundle: .module)
        }
    }
}

/// What the model asked for, before Gantry checks it.
public struct AskProposal: Sendable, Hashable {
    public var action: AskActionKind
    public var scope: AskScope
    public var targets: [String]
    public var project: String

    public init(action: AskActionKind, scope: AskScope = .named, targets: [String] = [], project: String = "") {
        self.action = action
        self.scope = scope
        self.targets = targets
        self.project = project
    }
}

/// One exact target of a step.
public struct AskTarget: Hashable, Sendable, Identifiable {
    /// The container id, image id or volume name.
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct AskStep: Hashable, Sendable, Identifiable {
    public let action: AskActionKind
    public var targets: [AskTarget]

    public init(action: AskActionKind, targets: [AskTarget]) {
        self.action = action
        self.targets = targets
    }

    public var id: AskActionKind { action }
    public var isDestructive: Bool { action.isDestructive }
}

/// Why a proposed target is not in the plan.
public struct AskPlanNote: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        case notFound
        case alreadyInState
        case running
        case inUse
        case nothingMatches
    }

    public let target: String
    public let action: AskActionKind
    public let reason: Reason

    public init(target: String, action: AskActionKind, reason: Reason) {
        self.target = target
        self.action = action
        self.reason = reason
    }

    public var text: String {
        let verb = action.title
        switch reason {
        case .notFound: return String(localized: "\(verb): “\(target)” was not found.", bundle: .module)
        case .alreadyInState: return String(localized: "\(verb): “\(target)” is already in that state.", bundle: .module)
        case .running: return String(localized: "\(verb): “\(target)” is running. Stop it first.", bundle: .module)
        case .inUse: return String(localized: "\(verb): a container uses “\(target)”.", bundle: .module)
        case .nothingMatches: return String(localized: "\(verb): no item matches “\(target)”.", bundle: .module)
        }
    }
}

public struct AskPlan: Hashable, Sendable {
    public var steps: [AskStep]
    public var notes: [AskPlanNote]

    public init(steps: [AskStep] = [], notes: [AskPlanNote] = []) {
        self.steps = steps
        self.notes = notes
    }

    public var isEmpty: Bool { steps.isEmpty }
    public var hasDestructiveSteps: Bool { steps.contains(where: \.isDestructive) }
}

public struct AskAnswer: Sendable, Equatable {
    public var text: String
    public var sources: [AskSource]
    public var plan: AskPlan
    /// True when the first try filled the context window and the answer
    /// used a smaller summary.
    public var usedLessData: Bool

    public init(text: String, sources: [AskSource], plan: AskPlan, usedLessData: Bool = false) {
        self.text = text
        self.sources = sources
        self.plan = plan
        self.usedLessData = usedLessData
    }
}

/// Token budgets of one question. The on-device window is 8192 tokens
/// (macOS 27.2); the rest goes to instructions, tool definitions and the answer.
public struct AskLimits: Sendable, Equatable {
    public var summaryTokens: Int
    public var toolResultTokens: Int
    public var maxToolCalls: Int
    public var questionCharacters: Int

    public init(summaryTokens: Int = 2400, toolResultTokens: Int = 400, maxToolCalls: Int = 6, questionCharacters: Int = 800) {
        self.summaryTokens = summaryTokens
        self.toolResultTokens = toolResultTokens
        self.maxToolCalls = maxToolCalls
        self.questionCharacters = questionCharacters
    }

    public static let standard = AskLimits()
    /// The second try after a context overflow.
    public static let reduced = AskLimits(summaryTokens: 700, toolResultTokens: 200, maxToolCalls: 3, questionCharacters: 400)
}
