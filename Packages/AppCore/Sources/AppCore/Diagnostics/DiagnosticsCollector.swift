import Foundation
import DockerKit

/// The side effects of a report: system facts, the `container` CLI, a TCP
/// check and the unified log. Tests give a fake.
public protocol DiagnosticsProbes: Sendable {
    func system() async -> DiagnosticsSnapshot.System
    func appleSections(cliOverride: String?) async -> [DiagnosticsSnapshot.Section]
    /// "open", or why the port is not reachable.
    func checkPort(host: String, port: Int, timeout: Duration) async -> String
    func logEntries(since: Date) async throws -> [DiagnosticsSnapshot.LogEntry]
}

/// What a Docker host gives: its sections and the names it reports.
public struct DiagnosticsDockerFacts: Sendable {
    public var sections: [DiagnosticsSnapshot.Section]
    public var otherNames: [String]

    public init(sections: [DiagnosticsSnapshot.Section], otherNames: [String] = []) {
        self.sections = sections
        self.otherNames = otherNames
    }
}

/// One host to collect, made from a session on the main actor.
public struct DiagnosticsTarget: Sendable {
    public var host: DiagnosticsSnapshot.Host
    public var sshPort: Int?
    /// Set for an Apple host: the CLI path override, or "" for the default.
    public var appleCLI: String?
    public var docker: (@Sendable () async -> DiagnosticsDockerFacts)?

    public init(
        host: DiagnosticsSnapshot.Host, sshPort: Int? = nil, appleCLI: String? = nil,
        docker: (@Sendable () async -> DiagnosticsDockerFacts)? = nil
    ) {
        self.host = host
        self.sshPort = sshPort
        self.appleCLI = appleCLI
        self.docker = docker
    }
}

/// Reads the `log show --style ndjson` output.
public enum DiagnosticsLogParser {
    public static func parse(ndjson: String) -> [DiagnosticsSnapshot.LogEntry] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSSSSZ"
        return ndjson.split(whereSeparator: \.isNewline).compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  object["eventType"] as? String == "logEvent",
                  let stamp = object["timestamp"] as? String, let date = format.date(from: stamp) else { return nil }
            return DiagnosticsSnapshot.LogEntry(
                date: date,
                level: (object["messageType"] as? String ?? "default").lowercased(),
                category: object["category"] as? String ?? "",
                message: object["eventMessage"] as? String ?? "",
                processID: object["processID"] as? Int
            )
        }
    }
}

public enum DiagnosticsCollector {
    public static let hostTimeout: Duration = .seconds(10)
    public static let logWindow: TimeInterval = 3600
    public static let logEntryLimit = 1000
    public static let logTimeout: Duration = .seconds(20)

    /// Collects all hosts at the same time; each has its own time limit.
    public static func collect(
        app: DiagnosticsSnapshot.App,
        targets: [DiagnosticsTarget],
        operations: [DiagnosticsSnapshot.Operation],
        probes: any DiagnosticsProbes,
        now: Date = Date(),
        hostTimeout: Duration = hostTimeout,
        clock: some Clock<Duration> = ContinuousClock()
    ) async -> DiagnosticsSnapshot {
        let sleep: @Sendable (Duration) async throws -> Void = { try await clock.sleep(for: $0) }
        async let system = probes.system()
        let hosts = await withTaskGroup(of: (Int, DiagnosticsSnapshot.Host).self) { group in
            for (index, target) in targets.enumerated() {
                group.addTask {
                    let host = await withTimeout(hostTimeout, sleep: sleep) { await collectHost(target, probes: probes) }
                    return (index, host ?? timedOut(target, after: hostTimeout))
                }
            }
            var hosts = [DiagnosticsSnapshot.Host?](repeating: nil, count: targets.count)
            for await (index, host) in group { hosts[index] = host }
            return hosts.compactMap { $0 }
        }
        var snapshot = DiagnosticsSnapshot(
            createdAt: now, app: app, system: await system, hosts: hosts,
            operations: Array(operations.prefix(DiagnosticsReport.operationLimit))
        )
        let since = now.addingTimeInterval(-logWindow)
        let log = await withTimeout(logTimeout, sleep: sleep) { () -> Result<[DiagnosticsSnapshot.LogEntry], OperationFailure> in
            do { return .success(try await probes.logEntries(since: since)) }
            catch { return .failure(OperationFailure(error.localizedDescription)) }
        }
        switch log {
        case .success(let entries)?: snapshot.logEntries = Array(entries.suffix(logEntryLimit))
        case .failure(let error)?: snapshot.logProblem = error.message
        case nil: snapshot.logProblem = "no answer in \(logTimeout.components.seconds) seconds"
        }
        return snapshot
    }

    static func collectHost(_ target: DiagnosticsTarget, probes: any DiagnosticsProbes) async -> DiagnosticsSnapshot.Host {
        var host = target.host
        if let cli = target.appleCLI {
            host.sections += await probes.appleSections(cliOverride: cli.isEmpty ? nil : cli)
        }
        if let docker = target.docker {
            let facts = await docker()
            host.sections += facts.sections
            host.otherNames += facts.otherNames
        }
        if let sshHost = host.sshHost, let port = target.sshPort {
            let result = await probes.checkPort(host: sshHost, port: port, timeout: .seconds(5))
            host.sections.append(.init("SSH reachability", "TCP port \(port): \(result)"))
        }
        return host
    }

    static func timedOut(_ target: DiagnosticsTarget, after timeout: Duration) -> DiagnosticsSnapshot.Host {
        var host = target.host
        host.sections.append(.init("Time limit", "The host did not answer in \(timeout.components.seconds) seconds."))
        if host.reachability == .reachable { host.reachability = .unknown }
        return host
    }

    /// Returns nil when `work` takes longer than `timeout`. The work is
    /// cancelled but not awaited, so a stuck call cannot hold the report.
    static func withTimeout<T: Sendable>(
        _ timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        _ work: @escaping @Sendable () async -> T
    ) async -> T? {
        let once = ResumeOnce<T?>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            let task = Task { once.resume(await work()) }
            Task {
                try? await sleep(timeout)
                // Resume first: a cancelled work can finish at once and win the race.
                once.resume(nil)
                task.cancel()
            }
        }
    }

    // MARK: - From the app model

    @MainActor
    public static func collect(model: AppModel, probes: any DiagnosticsProbes = LiveDiagnosticsProbes()) async -> DiagnosticsSnapshot {
        await collect(
            app: .current,
            targets: model.sessions.map(target),
            operations: operations(model.operations),
            probes: probes
        )
    }

    @MainActor
    static func target(_ session: HostSession) -> DiagnosticsTarget {
        let host = session.host
        let (reachability, status) = describe(session.status)
        var item = DiagnosticsSnapshot.Host(name: host.name, kind: .localDocker, reachability: reachability, status: status)
        var target = DiagnosticsTarget(host: item)
        switch host.kind {
        case .local:
            break
        case .ssh(let endpoint):
            item.kind = .sshDocker
            item.sshHost = endpoint.host
            item.sshUser = endpoint.username.isEmpty ? nil : endpoint.username
            target.sshPort = endpoint.port
        case .appleContainer:
            item.kind = .appleContainer
            target.appleCLI = host.socketPathOverride ?? ""
        }
        target.host = item
        if !host.isAppleContainer, session.status.isConnected, let client = session.client {
            target.docker = { await dockerFacts(client) }
        }
        return target
    }

    static func describe(_ status: ConnectionStatus) -> (DiagnosticsSnapshot.Reachability, String) {
        switch status {
        case .connected(let version): (.reachable, "connected (engine \(version.version), API \(version.apiVersion))")
        case .failed(let message): (.unreachable, "failed: \(message)")
        case .connecting: (.unknown, "connecting")
        case .disconnected: (.unknown, "not connected")
        }
    }

    @MainActor
    static func operations(_ center: OperationCenter) -> [DiagnosticsSnapshot.Operation] {
        center.operations
            .filter { $0.state.isFinished }
            .map { operation in
                var state = "succeeded"
                var error: String?
                switch operation.state {
                case .failed(let message): state = "failed"; error = message
                case .cancelled: state = "cancelled"
                default: break
                }
                return DiagnosticsSnapshot.Operation(
                    kind: operation.kind.rawValue, title: operation.title, hostName: operation.hostName,
                    state: state, error: error, startedAt: operation.startedAt, finishedAt: operation.finishedAt
                )
            }
            .sorted { ($0.finishedAt ?? $0.startedAt) > ($1.finishedAt ?? $1.startedAt) }
    }

    // MARK: - Docker

    static func dockerFacts(_ client: DockerClient) async -> DiagnosticsDockerFacts {
        var sections: [DiagnosticsSnapshot.Section] = []
        var names: [String] = []
        do {
            sections.append(.init("GET /version", json(try await client.version())))
        } catch {
            sections.append(.init("GET /version", "error: \(error.localizedDescription)"))
        }
        do {
            let info = try await client.systemInfo()
            names.append(info.name)
            sections.append(.init("GET /info (summary)", infoSummary(info)))
        } catch {
            sections.append(.init("GET /info (summary)", "error: \(error.localizedDescription)"))
        }
        do {
            sections.append(.init("GET /system/df (summary)", diskSummary(try await client.systemDF())))
        } catch {
            sections.append(.init("GET /system/df (summary)", "error: \(error.localizedDescription)"))
        }
        return DiagnosticsDockerFacts(sections: sections, otherNames: names.filter { !$0.isEmpty })
    }

    static func infoSummary(_ info: SystemInfo) -> String {
        [
            "Server version: \(info.serverVersion)",
            "Name: \(info.name)",
            "Operating system: \(info.operatingSystem) (\(info.osType), \(info.architecture))",
            "CPUs: \(info.ncpu)",
            "Memory: \(ByteCountFormatter.string(fromByteCount: info.memTotal, countStyle: .memory))",
            "Containers: \(info.containers) (running \(info.containersRunning), paused \(info.containersPaused), stopped \(info.containersStopped))",
            "Images: \(info.images)",
            "Swarm active: \(info.swarmActive ? "yes" : "no")",
        ].joined(separator: "\n")
    }

    static func diskSummary(_ usage: SystemDiskUsage) -> String {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        return [
            "Images: \(usage.imagesCount), \(size(usage.imagesSize))",
            "Containers: \(usage.containersCount), \(size(usage.containersSize))",
            "Volumes: \(usage.volumesCount), \(size(usage.volumesSize))",
            "Layers: \(size(usage.layersSize))",
        ].joined(separator: "\n")
    }

    static func json(_ value: some Encodable) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return "?" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Resumes a continuation once; later calls do nothing.
final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var pending: T?
    private var done = false

    func set(_ continuation: CheckedContinuation<T, Never>) {
        lock.lock()
        defer { lock.unlock() }
        if done, let pending {
            continuation.resume(returning: pending)
            self.pending = nil
        } else {
            self.continuation = continuation
        }
    }

    func resume(_ value: T) {
        lock.lock()
        defer { lock.unlock() }
        guard !done else { return }
        done = true
        if let continuation {
            continuation.resume(returning: value)
            self.continuation = nil
        } else {
            pending = value
        }
    }
}
