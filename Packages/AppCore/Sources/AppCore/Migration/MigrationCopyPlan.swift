import Foundation
import DockerKit

/// One image or volume that step 2 can copy.
public struct MigrationCopyItem: Identifiable, Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable {
        case image
        case volume
    }

    public var kind: Kind
    /// The image reference or the volume name.
    public var name: String
    /// Bytes, when the source knows them.
    public var size: Int64?
    /// The target already has an image with this reference or a volume
    /// with this name.
    public var isOnTarget: Bool

    public var id: String { kind.rawValue + ":" + name }

    public init(kind: Kind, name: String, size: Int64?, isOnTarget: Bool) {
        self.kind = kind
        self.name = name
        self.size = size
        self.isOnTarget = isOnTarget
    }
}

/// The lists of step 2.
public enum MigrationCopyPlan {
    /// One row for each tag of the source. Images without a tag cannot be
    /// loaded by name, so they are not listed.
    public static func images(source: [ImageSummary], target: [ImageSummary]) -> [MigrationCopyItem] {
        let targetTags = Set(target.flatMap(\.repoTags).compactMap(canonical))
        var seen: Set<String> = []
        var items: [MigrationCopyItem] = []
        for image in source {
            for tag in image.repoTags where isTag(tag) && seen.insert(tag).inserted {
                let onTarget = canonical(tag).map(targetTags.contains) ?? false
                items.append(MigrationCopyItem(kind: .image, name: tag, size: image.size, isOnTarget: onTarget))
            }
        }
        return items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public static func volumes(source: [Volume], target: [Volume], sizes: [String: Int64]) -> [MigrationCopyItem] {
        let taken = Set(target.map(\.name))
        return source.map {
            MigrationCopyItem(kind: .volume, name: $0.name, size: sizes[$0.name], isOnTarget: taken.contains($0.name))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The rows that step 2 selects at first: images that the target does
    /// not have. Volumes start off, because they can be large.
    public static func defaultSelection(_ items: [MigrationCopyItem]) -> Set<String> {
        Set(items.filter { $0.kind == .image && !$0.isOnTarget }.map(\.id))
    }

    /// True when images of a host with this architecture (`docker info`)
    /// run under emulation on Apple silicon.
    public static func needsEmulation(sourceArchitecture: String) -> Bool {
        let arch = sourceArchitecture.lowercased()
        return !arch.isEmpty && !["aarch64", "arm64"].contains(arch)
    }

    static func isTag(_ tag: String) -> Bool {
        !tag.isEmpty && tag != "<none>:<none>" && !tag.hasPrefix("<none>")
    }

    static func canonical(_ tag: String) -> String? {
        ImageReference.parse(tag)?.canonical
    }
}

/// Why step 2 cannot copy between two hosts.
public enum MigrationCopyError: LocalizedError, Sendable, Equatable {
    case needsDockerSource
    case needsAppleTarget
    case loadFailed(String)

    public var errorDescription: String? {
        switch self {
        case .needsDockerSource:
            String(localized: "Select a Docker host as the source.", bundle: .module)
        case .needsAppleTarget:
            String(localized: "Select an Apple container host as the target.", bundle: .module)
        case .loadFailed(let text):
            text.isEmpty
                ? String(localized: "The container CLI could not load the image.", bundle: .module)
                : text
        }
    }
}
