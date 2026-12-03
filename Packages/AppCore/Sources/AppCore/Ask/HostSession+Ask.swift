import Foundation
import DockerKit

extension HostSession: AskActionPerforming {
    /// The lists of this host for a question.
    public func askSnapshot() -> AskSnapshot {
        AskSnapshot(
            hostName: host.name, engine: explainEngineName,
            containers: containers, images: images, volumes: volumes
        )
    }

    /// Read-only data for the tools. Environment values of every container
    /// go to the redactor, so a log line that repeats one is hidden.
    public func askDataSource() -> AskDataSource {
        let environment = containers.flatMap { cachedDetails(for: $0.id)?.config.env ?? [] }
        return AskDataSource(
            logs: { [weak self] id, tail in
                guard let self else { return [] }
                return try await self.recentLogLines(for: id, tail: tail)
            },
            inspect: { [weak self] id in
                guard let self else { return nil }
                return await self.askInspect(containerID: id)
            },
            diskUsage: { [weak self] in
                await self?.systemDF()
            },
            redactor: SecretRedactor(environment: environment)
        )
    }

    func askInspect(containerID: String) async -> String? {
        guard let details = await details(for: containerID) else { return nil }
        let state = details.state
        var lines = [
            "Name: \(details.displayName)",
            "Image: \(details.image)",
            "State: \(state.status.rawValue), exit code \(state.exitCode), restart count \(details.restartCount)",
            "Started: \(state.startedAt), finished: \(state.finishedAt)"
        ]
        if !state.error.isEmpty { lines.append("Error: \(state.error)") }
        lines.append(ExplainInspectText.render(.limits, details: details))
        lines.append(ExplainInspectText.render(.healthcheck, details: details))
        let events = containerEventLog.events(for: containerID).suffix(8).map(\.summary)
        if !events.isEmpty { lines.append("Recent events: " + events.joined(separator: "; ")) }
        return lines.joined(separator: "\n")
    }

    public func askConfirmation(for step: AskStep) -> DestructiveAction? {
        let ids = Set(step.targets.map(\.id))
        let engine = DestructiveAction.Engine(host)
        switch step.action {
        case .removeContainers:
            return .removeContainers(containers.filter { ids.contains($0.id) }, engine: engine)
        case .removeImages:
            return .removeImages(images.filter { ids.contains($0.id) }, containers: containers, engine: engine)
        case .removeVolumes:
            return .removeVolumes(names: step.targets.map(\.id), containers: containers, engine: engine)
        case .start, .stop, .restart:
            return nil
        }
    }

    /// Runs a step as a bulk operation, so it shows in Activity.
    public func performAskStep(_ step: AskStep, force: Bool) async -> AskStepOutcome {
        var action = step.action.bulkAction
        if case .remove = action { action = .remove(force: force) }
        let ids = Set(step.targets.map(\.id))
        guard let operation = runBulk(action, on: step.action.resource, ids: ids) else {
            return .failed(String(localized: "No item of this step is on the host now.", bundle: .module))
        }
        await operation.wait()
        switch operation.state {
        case .failed(let message): return .failed(message)
        case .cancelled: return .failed(String(localized: "Cancelled", bundle: .module))
        default: return .done
        }
    }
}
