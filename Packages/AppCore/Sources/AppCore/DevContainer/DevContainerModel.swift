import Foundation
import Observation

/// The state of the Open Dev Container sheet: the configuration that was
/// read, the plan for the selected host, and the run.
@MainActor
@Observable
public final class DevContainerModel {
    public enum Phase: Equatable {
        case idle
        case running
        case done(DevContainerRunner.Outcome)
        case failed(String)
    }

    public let location: DevContainerLocator.Location?
    /// Nil when the file was read; else the reason it could not be used.
    public let loadError: String?
    public let config: DevContainerConfig?
    public private(set) var phase: Phase = .idle
    public private(set) var log: [String] = []
    public private(set) var operation: LongOperation?
    /// Where the outcome ran, for the actions after the run.
    public private(set) var runHostID: UUID?
    public private(set) var runWasApple = false

    static let logLimit = 2000

    public init(url: URL, fileSystem: any DevContainerFileSystem = LocalDevContainerFileSystem()) {
        guard let location = DevContainerLocator.locate(url, fileSystem: fileSystem) else {
            self.location = nil
            config = nil
            loadError = String(localized: "The folder has no .devcontainer/devcontainer.json or .devcontainer.json file.", bundle: .module)
            return
        }
        self.location = location
        do {
            config = try DevContainerConfig.parse(fileSystem.read(location.configFile))
            loadError = nil
        } catch let error as JSONC.ParseError {
            config = nil
            loadError = error.errorDescription
        } catch {
            config = nil
            loadError = error.localizedDescription
        }
    }

    /// Hosts that can mount a folder of this Mac: Apple hosts and local Docker.
    public static func canHost(_ host: DockerHost) -> Bool {
        host.isAppleContainer || host.isLocal
    }

    public func plan(isAppleHost: Bool) -> Result<DevContainerPlan, DevContainerPlan.PlanError>? {
        guard let config, let location else { return nil }
        do {
            return .success(try DevContainerPlan.make(config: config, location: location, isAppleHost: isAppleHost))
        } catch {
            return .failure(error)
        }
    }

    public var title: String {
        config?.name ?? location?.workspace.lastPathComponent ?? ""
    }

    /// Starts the run as an operation in `center`. Returns false when there is
    /// no plan for the host.
    @discardableResult
    public func start(session: HostSession, center: OperationCenter) -> Bool {
        guard phase != .running, case .success(let plan)? = plan(isAppleHost: session.host.isAppleContainer) else {
            return false
        }
        phase = .running
        log = []
        runHostID = session.id
        runWasApple = session.host.isAppleContainer
        operation = center.run(
            .devContainer,
            title: String(localized: "Dev container \(plan.displayName)", bundle: .module),
            host: session.host.name
        ) { [weak self] op in
            try await self?.run(plan, session: session, operation: op)
        }
        return true
    }

    private func run(_ plan: DevContainerPlan, session: HostSession, operation: LongOperation) async throws -> String? {
        do {
            if !session.status.isConnected { await session.connect() }
            guard session.status.isConnected else {
                throw OperationFailure(String(localized: "Could not connect to \(session.host.name).", bundle: .module))
            }
            let outcome = try await DevContainerRunner.run(
                plan, engine: session,
                log: { [weak self] line in
                    self?.append(line)
                    operation.append(log: line)
                },
                status: { status in operation.report(.none, status: status) }
            )
            phase = .done(outcome)
            return outcome.containerName
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            phase = Task.isCancelled ? .failed(String(localized: "Cancelled.", bundle: .module)) : .failed(message)
            append(message)
            throw error
        }
    }

    public func cancel(center: OperationCenter) {
        if let operation { center.cancel(operation) }
    }

    /// Back to the summary, after a failure.
    public func reset() {
        guard phase != .running else { return }
        phase = .idle
    }

    private func append(_ line: String) {
        log.append(line)
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }
}
