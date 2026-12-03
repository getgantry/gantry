import Foundation

extension DockerClient {
    /// `GET /containers/{id}/checkpoints` — the checkpoints of a container.
    /// A daemon without experimental mode answers 501.
    public func listCheckpoints(containerID: String) async throws -> [ContainerCheckpoint] {
        let path = "/containers/\(containerID)/checkpoints"
        let response = try await requestData(method: .get, path: path, expecting: [200])
        return try decode([ContainerCheckpoint]?.self, from: response.body, path: path) ?? []
    }

    /// `POST /containers/{id}/checkpoints` — saves the container state with
    /// CRIU. `leaveRunning` false stops the container after the checkpoint.
    public func createCheckpoint(containerID: String, name: String, leaveRunning: Bool = false) async throws {
        let body = try JSONEncoder().encode(CheckpointCreateRequest(checkpointID: name, exit: !leaveRunning))
        _ = try await requestData(
            method: .post,
            path: "/containers/\(containerID)/checkpoints",
            headers: ["Content-Type": "application/json"],
            body: body,
            expecting: [200, 201, 204]
        )
    }

    /// `DELETE /containers/{id}/checkpoints/{name}`.
    public func deleteCheckpoint(containerID: String, name: String) async throws {
        _ = try await requestData(
            method: .delete,
            path: "/containers/\(containerID)/checkpoints/\(name)",
            expecting: [200, 204]
        )
    }

    /// `POST /containers/{id}/start?checkpoint=` — starts a stopped container
    /// from a checkpoint.
    public func startContainer(id: String, fromCheckpoint checkpoint: String) async throws {
        try await postExpectingNoContent(
            "/containers/\(id)/start",
            query: [URLQueryItem(name: "checkpoint", value: checkpoint)]
        )
    }

    /// Whether the daemon serves the checkpoint endpoints. A container name
    /// that cannot exist gets 404 from an experimental daemon and 501 from
    /// one without experimental mode; any other status is returned as is.
    public func probeCheckpointEndpoint() async throws -> Int {
        do {
            let response = try await requestData(
                method: .get,
                path: "/containers/gantry-checkpoint-probe/checkpoints",
                expecting: [200, 404]
            )
            return response.status
        } catch DockerError.apiError(let status, _) {
            return status
        }
    }
}
