import Foundation
import DockerKit

/// A remove, delete or stop that the user must confirm. The app shows one
/// dialog for all of them: the impact text, an optional Force button and,
/// when it is on in Settings, Touch ID before the work runs.
public struct DestructiveAction: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case removeContainer
        case removeImage
        case removeVolume
        case removeNetwork
        case deleteMachine
        case deleteCluster
        case deleteDomain
        case forgetCredential
        /// Delete Keychain secrets that environment variables refer to.
        case deleteSecret
        case removeHost
        case stopGroup
        case restartGroup
        case stopServices
        case restartServices
        case cancelClusterCreation
        case deleteKubeResource
        /// Stop the services and copy the data root to another disk.
        case moveDataRoot
        /// Delete the old copy of a data root after a move.
        case deleteOldDataRoot
        /// Make containers again with a moved volume.
        case switchVolume
        /// Forget a folder volume; the folder stays on the disk.
        case forgetFolderVolume
        /// Remove the containers and networks of a Compose project.
        case composeDown
        /// Remove the build records that Gantry keeps for a host.
        case clearBuildHistory
        /// Pull the new image and make the container again (spec 017).
        case updateContainer
        /// Remove a container and make it again with new limits.
        case recreateContainer
        /// Remove the local domains CA, its key and its trust (spec 025).
        case removeLocalCertificate
        /// Remove a local model of Docker Model Runner (spec 030).
        case removeModel
        /// Delete a CRIU checkpoint of a container (spec 031).
        case deleteCheckpoint
    }

    /// What else happens when the action runs.
    public enum Impact: Equatable, Sendable {
        case none
        /// N running containers stop.
        case runningContainersStop(Int)
        /// N containers use the image (a plain remove fails while they exist).
        case containersUseImage(Int)
        /// N containers mount the volume.
        case containersUseVolume(Int)
        /// N containers use one of the selected images.
        case containersUseImages(Int)
        /// N containers mount one of the selected volumes.
        case containersUseVolumes(Int)
        /// The nodes this creation made so far are deleted.
        case partialNodesDeleted
        /// The machine is running and stops.
        case machineStops
    }

    /// The container engine, for the features that differ.
    public enum Engine: Equatable, Sendable {
        case docker
        case appleContainer

        public init(_ host: DockerHost) {
            self = host.isAppleContainer ? .appleContainer : .docker
        }
    }

    public let id: UUID
    public let kind: Kind
    /// The ids the action works on (container ids, image ids, names).
    public let targets: [String]
    /// The names shown in the dialog.
    public let names: [String]
    public let impact: Impact
    /// Whether the dialog offers a Force variant.
    public let forceAvailable: Bool

    public init(kind: Kind, targets: [String], names: [String]? = nil, impact: Impact = .none, forceAvailable: Bool = false) {
        self.id = UUID()
        self.kind = kind
        self.targets = targets
        self.names = names ?? targets
        self.impact = impact
        self.forceAvailable = forceAvailable
    }

    /// Removes, deletes and forgets ask for Touch ID when it is on; stop
    /// and restart only ask for a confirmation.
    public var isGated: Bool {
        switch kind {
        case .stopGroup, .restartGroup, .stopServices, .restartServices, .cancelClusterCreation,
             .moveDataRoot, .forgetFolderVolume: false
        default: true
        }
    }

    /// Whether `engine` can force this kind of action.
    public static func supportsForce(_ kind: Kind, engine: Engine) -> Bool {
        switch kind {
        case .removeContainer, .removeImage, .removeModel: true
        case .removeVolume: engine == .docker
        default: false
        }
    }

    // MARK: - Builders

    public static func removeContainers(_ containers: [ContainerSummary], engine: Engine) -> DestructiveAction {
        let running = containers.filter { $0.state.isRunning }.count
        return DestructiveAction(
            kind: .removeContainer,
            targets: containers.map(\.id),
            names: containers.map(\.displayName),
            impact: running > 0 ? .runningContainersStop(running) : .none,
            forceAvailable: supportsForce(.removeContainer, engine: engine)
        )
    }

    public static func removeImage(
        id: String, name: String, containers: [ContainerSummary], engine: Engine
    ) -> DestructiveAction {
        let users = containers.filter { $0.imageID == id }.count
        return DestructiveAction(
            kind: .removeImage,
            targets: [id],
            names: [name],
            impact: users > 0 ? .containersUseImage(users) : .none,
            forceAvailable: supportsForce(.removeImage, engine: engine)
        )
    }

    public static func removeVolume(name: String, containers: [ContainerSummary], engine: Engine) -> DestructiveAction {
        let users = containers.filter { $0.mounts.contains { $0.name == name } }.count
        return DestructiveAction(
            kind: .removeVolume,
            targets: [name],
            impact: users > 0 ? .containersUseVolume(users) : .none,
            forceAvailable: supportsForce(.removeVolume, engine: engine)
        )
    }

    /// Stop All / Restart All on a compose group.
    public static func group(
        _ kind: Kind, project: String, containers: [ContainerSummary]
    ) -> DestructiveAction {
        precondition(kind == .stopGroup || kind == .restartGroup)
        let running = containers.filter { $0.state.isRunning }
        return DestructiveAction(
            kind: kind,
            targets: containers.map(\.id),
            names: [project],
            impact: running.isEmpty ? .none : .runningContainersStop(running.count)
        )
    }

    /// Compose down on a project: all its containers go, running ones stop.
    public static func composeDown(project: String, containers: [ContainerSummary]) -> DestructiveAction {
        let members = ComposeProjectPlan.members(project, in: containers)
        let running = members.filter { $0.state.isRunning }.count
        return DestructiveAction(
            kind: .composeDown,
            targets: members.map(\.id),
            names: [project],
            impact: running > 0 ? .runningContainersStop(running) : .none
        )
    }

    /// Stop or restart the apple/container services: every running
    /// container on the host stops.
    public static func services(_ kind: Kind, runningContainers: Int) -> DestructiveAction {
        precondition(kind == .stopServices || kind == .restartServices)
        return DestructiveAction(
            kind: kind,
            targets: [],
            names: [],
            impact: runningContainers > 0 ? .runningContainersStop(runningContainers) : .none
        )
    }

    /// Deletes a Kubernetes object; `targets` holds its id.
    public static func deleteKubeResource(_ resource: KubeResource) -> DestructiveAction {
        DestructiveAction(kind: .deleteKubeResource, targets: [resource.id], names: [resource.reference])
    }

    /// Moves the data root: the services stop during the copy.
    public static func moveDataRoot(to destination: String, runningContainers: Int) -> DestructiveAction {
        DestructiveAction(
            kind: .moveDataRoot,
            targets: [destination],
            impact: runningContainers > 0 ? .runningContainersStop(runningContainers) : .none
        )
    }

    /// Deletes the folder of an old data root; `targets` holds its path.
    public static func deleteOldDataRoot(_ path: String) -> DestructiveAction {
        DestructiveAction(kind: .deleteOldDataRoot, targets: [path])
    }

    /// Makes the containers that use a moved volume again.
    public static func switchVolume(_ volume: String, containers: [ContainerSummary]) -> DestructiveAction {
        let running = containers.filter { $0.state.isRunning }.count
        return DestructiveAction(
            kind: .switchVolume,
            targets: containers.map(\.id),
            names: [volume] + containers.map(\.displayName),
            impact: running > 0 ? .runningContainersStop(running) : .none
        )
    }

    /// Makes a container again with new CPU and memory limits.
    public static func recreateContainer(_ container: ContainerSummary) -> DestructiveAction {
        DestructiveAction(kind: .recreateContainer, targets: [container.id], names: [container.displayName])
    }

    /// Updates a container to the new image of its tag; `targets` holds its id.
    public static func updateContainer(_ container: ContainerSummary) -> DestructiveAction {
        DestructiveAction(kind: .updateContainer, targets: [container.id], names: [container.displayName])
    }

    /// Removes a Docker Model Runner model; `targets` holds the reference.
    public static func removeModel(_ model: ModelRunnerModel) -> DestructiveAction {
        DestructiveAction(kind: .removeModel, targets: [model.reference], names: [model.displayName], forceAvailable: true)
    }

    /// Deletes a checkpoint; `targets` holds the container id and the name.
    public static func deleteCheckpoint(_ name: String, containerID: String) -> DestructiveAction {
        DestructiveAction(kind: .deleteCheckpoint, targets: [containerID, name], names: [name])
    }

    /// Removes the Gantry build records of a host; `targets` holds the host id.
    public static func clearBuildHistory(hostID: UUID, hostName: String) -> DestructiveAction {
        DestructiveAction(kind: .clearBuildHistory, targets: [hostID.uuidString], names: [hostName])
    }

    /// Removes the CA of the local domains; `names` holds its common name.
    public static func removeLocalCertificate() -> DestructiveAction {
        DestructiveAction(
            kind: .removeLocalCertificate, targets: [LocalCertificateAuthority.commonName],
            names: [LocalCertificateAuthority.commonName]
        )
    }

    public static func forgetFolderVolume(_ name: String) -> DestructiveAction {
        DestructiveAction(kind: .forgetFolderVolume, targets: [name])
    }

    public static func deleteMachine(_ machine: ContainerMachine) -> DestructiveAction {
        DestructiveAction(
            kind: .deleteMachine,
            targets: [machine.id],
            impact: machine.status.lowercased() == "running" ? .machineStops : .none
        )
    }
}
