import Foundation
import AppCore

/// Starts the copies of the move assistant as operations in Activity, one
/// after the other: first the images, then the volumes.
@MainActor
enum MigrationActions {
    static func copy(images: [String], volumes: [String], from source: HostSession, to target: HostSession) {
        Task { @MainActor in
            for reference in images {
                await copyImage(reference, from: source, to: target).wait()
            }
            for volume in volumes {
                await VolumeCopyActions.copy(session: source, source: volume, to: target, as: volume).wait()
            }
        }
    }

    static func copyImage(_ reference: String, from source: HostSession, to target: HostSession) -> LongOperation {
        let total = source.images.first { $0.repoTags.contains(reference) }?.size ?? 0
        let title = String(localized: "Copy image \(reference) to \(target.host.name)")
        return LongOperationRunner.run(.storage, title: title, session: source) { op in
            op.update(progress: String(localized: "Copying the image"))
            try await source.copyImage(reference, to: target, progress: VolumeCopyActions.reporter(op, total: total))
            return String(localized: "Copied the image \(reference) to \(target.host.name).")
        }
    }
}
