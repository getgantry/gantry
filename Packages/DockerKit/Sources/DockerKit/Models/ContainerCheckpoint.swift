import Foundation

/// One entry of `GET /containers/{id}/checkpoints`: a saved CRIU checkpoint of
/// a container. Experimental in the Docker Engine; the daemon must run in
/// experimental mode and the host must have `criu`.
public struct ContainerCheckpoint: Hashable, Codable, Sendable, Identifiable {
    public var name: String
    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
    }

    public init(name: String) {
        self.name = name
    }
}

/// The body of `POST /containers/{id}/checkpoints`. `exit` true stops the
/// container after the checkpoint, the same as the Docker CLI default;
/// false is `docker checkpoint create --leave-running`.
public struct CheckpointCreateRequest: Hashable, Codable, Sendable {
    public var checkpointID: String
    public var exit: Bool

    enum CodingKeys: String, CodingKey {
        case checkpointID = "CheckpointID"
        case exit = "Exit"
    }

    public init(checkpointID: String, exit: Bool) {
        self.checkpointID = checkpointID
        self.exit = exit
    }
}
