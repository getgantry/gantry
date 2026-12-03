import Foundation
import DockerKit

/// One tool call of the model, without FoundationModels types, so the
/// routing can be tested with a fake session.
public enum AskToolCall: Sendable, Hashable {
    public enum ContainerFilter: String, Sendable, CaseIterable {
        case all, running, stopped
    }

    public enum StorageKind: String, Sendable, CaseIterable {
        case diskUsage, images, volumes
    }

    case listContainers(project: String, filter: ContainerFilter)
    case readLogs(container: String, lines: Int, contains: String)
    case inspectContainer(container: String)
    case readStorage(StorageKind)
    case propose(AskProposal)
}

/// Read-only access to one host. Every closure reads; none changes the host.
public struct AskDataSource: Sendable {
    public var logs: @Sendable (_ containerID: String, _ tail: Int) async throws -> [String]
    /// Settings, state and recent events of a container as plain text,
    /// without environment values.
    public var inspect: @Sendable (_ containerID: String) async -> String?
    public var diskUsage: @Sendable () async -> SystemDiskUsage?
    public var redactor: SecretRedactor

    public init(
        logs: @escaping @Sendable (String, Int) async throws -> [String],
        inspect: @escaping @Sendable (String) async -> String?,
        diskUsage: @escaping @Sendable () async -> SystemDiskUsage?,
        redactor: SecretRedactor = SecretRedactor()
    ) {
        self.logs = logs
        self.inspect = inspect
        self.diskUsage = diskUsage
        self.redactor = redactor
    }
}

/// Runs the tool calls of one question. Read-only calls run at once and
/// add a source; proposals (from the structured reply) are only recorded. Each result is cut to the
/// token budget, and the number of calls is limited.
public final class AskToolbox: @unchecked Sendable {
    public let snapshot: AskSnapshot
    public let limits: AskLimits
    private let data: AskDataSource
    private let lock = NSLock()
    private var recordedSources: [AskSource]
    private var recordedProposals: [AskProposal] = []
    private var calls: [AskToolCall] = []

    public init(snapshot: AskSnapshot, data: AskDataSource, limits: AskLimits = .standard) {
        self.snapshot = snapshot
        self.data = data
        self.limits = limits
        self.recordedSources = [AskSource(kind: .overview, subject: snapshot.hostName)]
    }

    public var sources: [AskSource] { lock.withLock { recordedSources } }
    public var proposals: [AskProposal] { lock.withLock { recordedProposals } }
    public var callLog: [AskToolCall] { lock.withLock { calls } }

    public func call(_ call: AskToolCall) async -> String {
        let count = lock.withLock { () -> Int in
            calls.append(call)
            return calls.filter { if case .propose = $0 { false } else { true } }.count
        }
        // Proposals do not read data, so they do not count against the limit.
        if case .propose(let proposal) = call { return propose(proposal) }
        guard count <= limits.maxToolCalls else {
            return "Tool limit reached. Answer with the data you have."
        }
        switch call {
        case .listContainers(let project, let filter):
            return listContainers(project: project, filter: filter)
        case .readLogs(let container, let lines, let contains):
            return await readLogs(container, lines: lines, contains: contains)
        case .inspectContainer(let container):
            return await inspect(container)
        case .readStorage(let kind):
            return await readStorage(kind)
        case .propose:
            return ""
        }
    }

    private func addSource(_ source: AskSource) {
        lock.withLock {
            if !recordedSources.contains(source) { recordedSources.append(source) }
        }
    }

    private func clip(_ text: String, keepEnd: Bool = false) -> String {
        AskPromptBuilder.clip(text, budget: limits.toolResultTokens, keepEnd: keepEnd)
    }

    // MARK: - Read-only tools

    func listContainers(project: String, filter: AskToolCall.ContainerFilter) -> String {
        var rows = snapshot.containers
        let name = project.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { rows = AskResolver.project(name, in: rows) }
        switch filter {
        case .all: break
        case .running: rows = rows.filter { $0.state.isRunning }
        case .stopped: rows = rows.filter { !$0.state.isRunning }
        }
        addSource(AskSource(kind: .containers, subject: name.isEmpty ? nil : name))
        guard !rows.isEmpty else { return "No containers match." }
        let lines = AskPromptBuilder.sortedForSummary(rows).map(AskPromptBuilder.row)
        return clip((["name | state | image | project"] + lines).joined(separator: "\n"))
    }

    func readLogs(_ text: String, lines: Int, contains: String) async -> String {
        guard let container = AskResolver.container(text, in: snapshot.containers) else { return notFound(text) }
        let tail = min(max(lines, 20), 500)
        let raw = (try? await data.logs(container.id, tail)) ?? []
        let needle = contains.trimmingCharacters(in: .whitespaces)
        let matched = needle.isEmpty ? raw : raw.filter { $0.localizedCaseInsensitiveContains(needle) }
        let redacted = data.redactor.redact(matched.map { String($0.prefix(300)) })
        addSource(AskSource(kind: .logs, subject: container.displayName, count: redacted.count))
        guard !redacted.isEmpty else { return "No log lines for \(container.displayName)." }
        return clip(redacted.joined(separator: "\n"), keepEnd: true)
    }

    func inspect(_ text: String) async -> String {
        guard let container = AskResolver.container(text, in: snapshot.containers) else { return notFound(text) }
        guard let raw = await data.inspect(container.id) else { return "No settings for \(container.displayName)." }
        addSource(AskSource(kind: .settings, subject: container.displayName))
        return clip(data.redactor.redact(raw))
    }

    func readStorage(_ kind: AskToolCall.StorageKind) async -> String {
        switch kind {
        case .diskUsage:
            addSource(AskSource(kind: .diskUsage))
            guard let usage = await data.diskUsage() else { return "Disk use is not available on this host." }
            return Self.render(usage)
        case .images:
            addSource(AskSource(kind: .images))
            let used = Set(snapshot.containers.map(\.imageID))
            let lines = snapshot.images.sorted { $0.size > $1.size }.map { image in
                "\(image.displayName) | \(Self.bytes(image.size)) | \(used.contains(image.id) ? "used" : "unused")"
            }
            return lines.isEmpty ? "No images." : clip((["image | size | use"] + lines).joined(separator: "\n"))
        case .volumes:
            addSource(AskSource(kind: .volumes))
            let unused = Set(snapshot.unusedVolumes.map(\.name))
            let lines = snapshot.volumes.map { "\($0.name) | \(unused.contains($0.name) ? "unused" : "used")" }
            return lines.isEmpty ? "No volumes." : clip((["volume | use"] + lines).joined(separator: "\n"))
        }
    }

    static func render(_ usage: SystemDiskUsage) -> String {
        [
            "Images: \(usage.imagesCount), \(bytes(usage.imagesSize))",
            "Containers: \(usage.containersCount), \(bytes(usage.containersSize))",
            "Volumes: \(usage.volumesCount), \(bytes(usage.volumesSize))"
        ].joined(separator: "\n")
    }

    static func bytes(_ value: Int64) -> String {
        let mib = Double(max(value, 0)) / 1_048_576
        return mib >= 1024 ? String(format: "%.1f GB", mib / 1024) : String(format: "%.0f MB", mib)
    }

    private func notFound(_ text: String) -> String {
        let names = snapshot.containers.prefix(20).map(\.displayName).joined(separator: ", ")
        return "No container named \"\(text)\". Containers: \(names.isEmpty ? "none" : names)."
    }

    // MARK: - Proposals

    func propose(_ proposal: AskProposal) -> String {
        lock.withLock { recordedProposals.append(proposal) }
        let plan = AskPlanBuilder.build([proposal], snapshot: snapshot)
        let targets = plan.steps.flatMap(\.targets).map(\.name)
        if targets.isEmpty {
            return "Nothing to do: no item matches. Tell the user."
        }
        return "Recorded for the user to confirm: \(proposal.action.rawValue) \(targets.joined(separator: ", ")). " +
            "It has not run."
    }
}
