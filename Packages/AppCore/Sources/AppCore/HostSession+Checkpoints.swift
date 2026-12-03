import Foundation
import DockerKit

extension HostSession {
    /// Decides `checkpointSupport` from the capability and `/info`. The probe
    /// runs only on an experimental daemon, and only until it gives an answer.
    public func refreshCheckpointSupport() async {
        let hostSupports = host.capabilities.checkpoints
        let experimental = info?.experimentalBuild
        guard CheckpointSupport.needsProbe(hostSupports: hostSupports, experimentalBuild: experimental) else {
            checkpointSupport = CheckpointSupport.decide(
                hostSupports: hostSupports, experimentalBuild: experimental, probeStatus: nil
            )
            return
        }
        guard checkpointSupport != .supported, let client else { return }
        let status = try? await client.probeCheckpointEndpoint()
        checkpointSupport = CheckpointSupport.decide(
            hostSupports: hostSupports, experimentalBuild: experimental, probeStatus: status
        )
    }

    /// The checkpoints of a container.
    public func checkpoints(containerID: String) async throws -> [ContainerCheckpoint] {
        let client = try checkpointClient()
        return try await noteCheckpointFailure { try await client.listCheckpoints(containerID: containerID) }
    }

    /// Saves a running container to a checkpoint. Without `leaveRunning` the
    /// container stops after the checkpoint, so the list is refreshed.
    public func createCheckpoint(containerID: String, name: String, leaveRunning: Bool) async throws {
        let client = try checkpointClient()
        try await noteCheckpointFailure {
            try await client.createCheckpoint(containerID: containerID, name: name, leaveRunning: leaveRunning)
        }
        await refreshContainers()
    }

    /// Starts a stopped container from a checkpoint.
    public func restoreCheckpoint(containerID: String, name: String) async throws {
        let client = try checkpointClient()
        try await noteCheckpointFailure { try await client.startContainer(id: containerID, fromCheckpoint: name) }
        await refreshContainers()
    }

    public func deleteCheckpoint(containerID: String, name: String) async throws {
        let client = try checkpointClient()
        try await noteCheckpointFailure { try await client.deleteCheckpoint(containerID: containerID, name: name) }
    }

    private func checkpointClient() throws -> DockerClient {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        return client
    }

    /// Runs a checkpoint call. A daemon that left experimental mode hides the
    /// tab; the error goes on to the caller.
    private func noteCheckpointFailure<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            if ContainerCheckpoints.failure(for: error) == .notExperimental {
                checkpointSupport = .notExperimental
            }
            throw error
        }
    }
}
