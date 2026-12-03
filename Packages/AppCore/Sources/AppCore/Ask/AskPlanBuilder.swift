import Foundation
import DockerKit

/// Finds containers, images and volumes by the words the model uses: a
/// name, an id prefix, or a Compose project.
public enum AskResolver {
    /// The shortest id prefix that counts as an id.
    static let minimumIDPrefix = 4

    public static func container(_ text: String, in containers: [ContainerSummary]) -> ContainerSummary? {
        let needle = normalized(text)
        guard !needle.isEmpty else { return nil }
        if let exact = containers.first(where: { names(of: $0).contains(needle) }) { return exact }
        if isIDPrefix(needle), let byID = containers.first(where: { $0.id.lowercased().hasPrefix(needle) }) {
            return byID
        }
        // A Compose service name, when only one container has it.
        let services = containers.filter { $0.composeService?.lowercased() == needle }
        return services.count == 1 ? services[0] : nil
    }

    /// Ids are hex; a word like "shop" is a name, not an id.
    static func isIDPrefix(_ text: String) -> Bool {
        text.count >= minimumIDPrefix && text.allSatisfy(\.isHexDigit)
    }

    public static func project(_ text: String, in containers: [ContainerSummary]) -> [ContainerSummary] {
        let needle = normalized(text)
        guard !needle.isEmpty else { return [] }
        return containers.filter { $0.composeProject?.lowercased() == needle }
    }

    public static func image(_ text: String, in images: [ImageSummary]) -> ImageSummary? {
        let needle = normalized(text)
        guard !needle.isEmpty else { return nil }
        let bare = needle.hasPrefix("sha256:") ? String(needle.dropFirst(7)) : needle
        if let tagged = images.first(where: { image in
            image.repoTags.contains { tag in tag.lowercased() == needle || tag.lowercased() == needle + ":latest" }
        }) {
            return tagged
        }
        guard isIDPrefix(bare) else { return nil }
        return images.first { $0.id.lowercased().hasPrefix("sha256:" + bare) || $0.id.lowercased().hasPrefix(bare) }
    }

    public static func volume(_ text: String, in volumes: [Volume]) -> Volume? {
        let needle = normalized(text)
        return volumes.first { $0.name.lowercased() == needle }
    }

    static func names(of container: ContainerSummary) -> [String] {
        ([container.displayName] + container.names).map(normalized)
    }

    static func normalized(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`“”")))
        if value.hasPrefix("/") { value.removeFirst() }
        return value.lowercased()
    }
}

/// Turns the proposals of the model into exact steps. Targets that do not
/// exist or that the action does not apply to are left out with a note.
public enum AskPlanBuilder {
    public static func build(_ proposals: [AskProposal], snapshot: AskSnapshot) -> AskPlan {
        var steps: [AskStep] = []
        var notes: [AskPlanNote] = []
        for proposal in proposals {
            let (targets, found) = resolve(proposal, snapshot: snapshot)
            notes += found
            guard !targets.isEmpty else { continue }
            if let index = steps.firstIndex(where: { $0.action == proposal.action }) {
                let known = Set(steps[index].targets.map(\.id))
                steps[index].targets += targets.filter { !known.contains($0.id) }
            } else {
                steps.append(AskStep(action: proposal.action, targets: unique(targets)))
            }
        }
        return AskPlan(steps: steps, notes: unique(notes))
    }

    static func resolve(_ proposal: AskProposal, snapshot: AskSnapshot) -> ([AskTarget], [AskPlanNote]) {
        switch proposal.action.resource {
        case .containers: containers(proposal, snapshot: snapshot)
        case .images: images(proposal, snapshot: snapshot)
        case .volumes: volumes(proposal, snapshot: snapshot)
        case .networks: ([], [])
        }
    }

    // MARK: - Containers

    static func containers(_ proposal: AskProposal, snapshot: AskSnapshot) -> ([AskTarget], [AskPlanNote]) {
        let action = proposal.action
        var notes: [AskPlanNote] = []
        var picked: [ContainerSummary] = []
        let all = snapshot.containers
        switch proposal.scope {
        case .named:
            for text in proposal.targets {
                if let container = AskResolver.container(text, in: all) {
                    picked.append(container)
                } else {
                    let members = AskResolver.project(text, in: all)
                    if members.isEmpty {
                        notes.append(AskPlanNote(target: text, action: action, reason: .notFound))
                    }
                    picked += members
                }
            }
        case .project:
            let members = AskResolver.project(proposal.project, in: all)
            if members.isEmpty { notes.append(AskPlanNote(target: proposal.project, action: action, reason: .notFound)) }
            picked = members
        case .running: picked = all.filter { $0.state.isRunning }
        case .stopped: picked = all.filter { AskSnapshot.isStopped($0.state) }
        case .all: picked = all
        case .dangling, .unused:
            picked = all.filter { AskSnapshot.isStopped($0.state) }
        }
        if picked.isEmpty, proposal.scope != .named, proposal.scope != .project {
            notes.append(AskPlanNote(target: proposal.scope.title, action: action, reason: .nothingMatches))
        }
        var targets: [AskTarget] = []
        for container in picked {
            if let reason = skipReason(action, container.state) {
                // Broad scopes skip quietly; a named target gets a note.
                if proposal.scope == .named || proposal.scope == .project {
                    notes.append(AskPlanNote(target: container.displayName, action: action, reason: reason))
                }
            } else {
                targets.append(AskTarget(id: container.id, name: container.displayName))
            }
        }
        if targets.isEmpty, !picked.isEmpty, proposal.scope != .named, proposal.scope != .project {
            notes.append(AskPlanNote(target: proposal.scope.title, action: action, reason: .alreadyInState))
        }
        return (targets, notes)
    }

    static func skipReason(_ action: AskActionKind, _ state: ContainerState) -> AskPlanNote.Reason? {
        switch action {
        case .start: return state == .running || state == .restarting ? .alreadyInState : nil
        case .stop: return state == .running || state == .restarting || state == .paused ? nil : .alreadyInState
        case .restart: return state == .running || state == .restarting ? nil : .alreadyInState
        case .removeContainers: return state == .running || state == .restarting || state == .paused ? .running : nil
        case .removeImages, .removeVolumes: return nil
        }
    }

    // MARK: - Images and volumes

    static func images(_ proposal: AskProposal, snapshot: AskSnapshot) -> ([AskTarget], [AskPlanNote]) {
        let action = proposal.action
        let used = Set(snapshot.containers.map(\.imageID))
        var notes: [AskPlanNote] = []
        var picked: [ImageSummary] = []
        switch proposal.scope {
        case .dangling: picked = snapshot.danglingImages
        case .unused, .stopped, .all: picked = snapshot.unusedImages
        case .named, .project, .running:
            for text in proposal.targets {
                if let image = AskResolver.image(text, in: snapshot.images) {
                    picked.append(image)
                } else {
                    notes.append(AskPlanNote(target: text, action: action, reason: .notFound))
                }
            }
        }
        var targets: [AskTarget] = []
        for image in picked {
            if used.contains(image.id) {
                notes.append(AskPlanNote(target: image.displayName, action: action, reason: .inUse))
            } else {
                targets.append(AskTarget(id: image.id, name: image.displayName))
            }
        }
        if picked.isEmpty, proposal.scope == .dangling || proposal.scope == .unused {
            notes.append(AskPlanNote(target: proposal.scope.title, action: action, reason: .nothingMatches))
        }
        return (targets, notes)
    }

    static func volumes(_ proposal: AskProposal, snapshot: AskSnapshot) -> ([AskTarget], [AskPlanNote]) {
        let action = proposal.action
        let unused = Set(snapshot.unusedVolumes.map(\.name))
        var notes: [AskPlanNote] = []
        var picked: [Volume] = []
        switch proposal.scope {
        case .unused, .dangling, .stopped, .all: picked = snapshot.unusedVolumes
        case .named, .project, .running:
            for text in proposal.targets {
                if let volume = AskResolver.volume(text, in: snapshot.volumes) {
                    picked.append(volume)
                } else {
                    notes.append(AskPlanNote(target: text, action: action, reason: .notFound))
                }
            }
        }
        var targets: [AskTarget] = []
        for volume in picked {
            if unused.contains(volume.name) {
                targets.append(AskTarget(id: volume.name, name: volume.name))
            } else {
                notes.append(AskPlanNote(target: volume.name, action: action, reason: .inUse))
            }
        }
        if picked.isEmpty, proposal.scope != .named {
            notes.append(AskPlanNote(target: proposal.scope.title, action: action, reason: .nothingMatches))
        }
        return (targets, notes)
    }

    static func unique<T: Hashable>(_ items: [T]) -> [T] {
        var seen = Set<T>()
        return items.filter { seen.insert($0).inserted }
    }
}
