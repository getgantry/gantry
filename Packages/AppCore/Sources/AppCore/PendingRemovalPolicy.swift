import Foundation
import DockerKit

/// Which removes can wait in the undo queue (spec 023, User Story 3). A
/// remove that stops a container, needs Force or touches an item in use
/// keeps the shared confirmation.
public enum PendingRemovalPolicy {
    /// Container states that a plain remove accepts and that nothing stops.
    static let stoppedStates: Set<ContainerState> = [.created, .exited, .dead]

    /// The items of `action` that can wait, in its order, or nil when the
    /// action must use the confirmation. All items wait, or none.
    public static func items(
        for action: DestructiveAction, containers: [ContainerSummary], images: [ImageSummary]
    ) -> [BulkItem]? {
        guard !action.targets.isEmpty, action.impact == .none else { return nil }
        let pairs = zip(action.targets, action.names).map { BulkItem(id: $0, name: $1) }
        switch action.kind {
        case .removeContainer:
            let byID = Dictionary(containers.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let ok = action.targets.allSatisfy { id in byID[id].map { stoppedStates.contains($0.state) } ?? false }
            return ok ? pairs : nil
        case .removeImage:
            let byID = Dictionary(images.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let ok = action.targets.allSatisfy { id in
                guard let image = byID[id] else { return false }
                return image.containers <= 0 && realTags(image).count <= 1
                    && !containers.contains { $0.imageID == id }
            }
            return ok ? pairs : nil
        case .removeVolume:
            let names = Set(action.targets)
            let used = containers.contains { $0.mounts.contains { names.contains($0.name ?? "") } }
            return used ? nil : pairs
        case .removeNetwork:
            let builtIn = action.names.contains { BulkPlan.builtInNetworks.contains($0) }
            return builtIn ? nil : pairs
        default:
            return nil
        }
    }

    private static func realTags(_ image: ImageSummary) -> [String] {
        image.repoTags.filter { $0 != "<none>:<none>" && !$0.isEmpty }
    }
}

extension HostSession {
    /// The items of a remove that can wait for an undo, or nil when it must
    /// use the confirmation.
    public func deferrableRemoval(_ action: DestructiveAction) -> [BulkItem]? {
        PendingRemovalPolicy.items(for: action, containers: containers, images: images)
    }

    /// The real remove of a waited remove: one item through the single path,
    /// several through the bulk operation (progress in Activity).
    public func performRemoval(_ removal: PendingRemoval) async {
        let ids = removal.items.map(\.id)
        if ids.count > 1 {
            await runBulk(.remove(force: false), on: removal.resource, ids: Set(ids))?.wait()
            return
        }
        guard let id = ids.first else { return }
        switch removal.resource {
        case .containers: _ = await perform(.remove(force: false), on: id)
        case .images: _ = await removeImage(id: id)
        case .volumes: _ = await removeVolume(name: id)
        case .networks: _ = await removeNetwork(id: id)
        }
    }
}
