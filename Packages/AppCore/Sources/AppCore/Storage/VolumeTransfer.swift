import Foundation
import DockerKit

/// One side of a volume copy.
public enum VolumeEndpoint: Sendable, Equatable, Hashable {
    /// A named volume of the engine.
    case named(String)
    /// A folder on a disk (a folder volume or any bind source).
    case folder(String)

    /// The `-v` source: the volume name or the folder path.
    public var mountSource: String {
        switch self {
        case .named(let name): name
        case .folder(let path): StoragePaths.normalized(path)
        }
    }
}

/// A short-lived helper container that does file work on mounts.
public struct HelperJob: Sendable, Equatable {
    public struct Mount: Sendable, Equatable {
        public var source: String
        public var target: String
        public var readOnly: Bool

        public var spec: String { "\(source):\(target)" + (readOnly ? ":ro" : "") }
    }

    /// A small image with `sh`, `cp` and `tar`.
    public static let defaultImage = "docker.io/library/alpine:latest"

    public var image: String = HelperJob.defaultImage
    public var mounts: [Mount]
    /// A fixed `sh -c` script; values come in as `$1`, `$2`, so no
    /// file name is ever parsed as shell code.
    public var script: String
    public var arguments: [String] = []

    /// The `container run` arguments for an apple host.
    /// With `interactive`, stdin of the CLI goes to the script (`-i`).
    public func appleArguments(name: String, interactive: Bool = false) -> [String] {
        var result = ["run", "--rm"] + (interactive ? ["-i"] : []) + ["--name", name]
        for mount in mounts { result += ["-v", mount.spec] }
        result += [image, "sh", "-c", script, "sh"] + arguments
        return result
    }

    /// The create request for a Docker host. The caller waits for the exit
    /// and removes the container.
    public func dockerRequest(name: String) -> ContainerCreateRequest {
        ContainerCreateRequest(
            image: image,
            cmd: ["sh", "-c", script, "sh"] + arguments,
            binds: mounts.map(\.spec),
            labels: [HelperJob.label: "1"],
            name: name
        )
    }

    /// Marks helper containers, so a left-over one is easy to find.
    public static let label = "app.gantry.storage-helper"

    /// A unique container name for a helper.
    public static func containerName(_ purpose: String, id: UUID = UUID()) -> String {
        "gantry-\(purpose)-" + id.uuidString.prefix(8).lowercased()
    }
}

/// Plans of volume copies, exports and imports.
public enum VolumeTransferPlan {
    /// Copies every file, with owners and modes, from one side to the other.
    public static func copy(from source: VolumeEndpoint, to destination: VolumeEndpoint) -> HelperJob {
        HelperJob(
            mounts: [
                .init(source: source.mountSource, target: "/from", readOnly: true),
                .init(source: destination.mountSource, target: "/to", readOnly: false)
            ],
            script: "cp -a /from/. /to/"
        )
    }

    /// Writes the volume as `<folder>/<fileName>` (a tar archive).
    public static func exportTar(_ volume: VolumeEndpoint, toFolder folder: String, fileName: String) -> HelperJob {
        HelperJob(
            mounts: [
                .init(source: volume.mountSource, target: "/from", readOnly: true),
                .init(source: StoragePaths.normalized(folder), target: "/out", readOnly: false)
            ],
            script: "tar -cf \"/out/$1\" -C /from .",
            arguments: [fileName]
        )
    }

    /// Writes the volume as a tar to stdout. Gantry reads the stream, so the
    /// helper needs no mount of a folder on this Mac.
    public static func streamOut(_ volume: VolumeEndpoint) -> HelperJob {
        HelperJob(mounts: [.init(source: volume.mountSource, target: "/from", readOnly: true)], script: "tar -cf - -C /from .")
    }

    /// The import script: exit 3 when `/to` holds names other than
    /// `lost+found`, else unpack the tar from stdin (`$1` is `z` for gzip).
    static let streamInScript =
        "if ls -A /to | grep -qv '^lost+found$'; then exit 3; fi; tar -x${1}f - -C /to"

    /// Unpacks a tar from stdin into an empty volume (Apple hosts).
    public static func streamIn(into volume: VolumeEndpoint, gzip: Bool) -> HelperJob {
        HelperJob(
            mounts: [.init(source: volume.mountSource, target: "/to", readOnly: false)],
            script: streamInScript,
            arguments: [gzip ? "z" : ""]
        )
    }

    /// The helper of a Docker import: the volume at `/to`, never started.
    public static func dockerTarget(_ volume: VolumeEndpoint) -> HelperJob {
        HelperJob(mounts: [.init(source: volume.mountSource, target: "/to", readOnly: false)], script: "true")
    }

    /// `<volume>-<yyyyMMdd-HHmmss>.tar.gz`, the default name of an export.
    public static func compressedArchiveName(for volume: String, date: Date = Date()) -> String {
        archiveName(for: volume, date: date) + ".gz"
    }

    /// Unpacks the tar archive at `file` into the volume.
    public static func importTar(file: String, into volume: VolumeEndpoint) -> HelperJob {
        let path = StoragePaths.normalized(file)
        return HelperJob(
            mounts: [
                .init(source: (path as NSString).deletingLastPathComponent, target: "/in", readOnly: true),
                .init(source: volume.mountSource, target: "/to", readOnly: false)
            ],
            script: "tar -xf \"/in/$1\" -C /to",
            arguments: [(path as NSString).lastPathComponent]
        )
    }

    /// A refusal when the disk has less free space than `needed`.
    public static func spaceIssue(needed: Int64, on disk: StorageDisk?) -> StorageIssue? {
        guard let disk, needed > disk.availableBytes else { return nil }
        return .notEnoughSpace(needed: needed, available: disk.availableBytes)
    }

    /// A default archive name: `<volume>-<yyyyMMdd-HHmmss>.tar`.
    public static func archiveName(for volume: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "\(volume)-\(formatter.string(from: date)).tar"
    }

    /// The containers that mount `volume` (by name or by folder path).
    public static func users(of volume: VolumeEndpoint, in containers: [ContainerSummary]) -> [ContainerSummary] {
        containers.filter { container in
            container.mounts.contains { mount in
                switch volume {
                case .named(let name):
                    mount.name == name || mount.source == name
                case .folder(let path):
                    StoragePaths.normalized(mount.source) == StoragePaths.normalized(path)
                }
            }
        }
    }

    /// The binds of a container with every mount of `old` changed to `new`.
    /// Bind strings are `source:target[:mode]`.
    public static func replacingSource(in binds: [String], old: VolumeEndpoint, new: VolumeEndpoint) -> [String] {
        binds.map { bind in
            var parts = bind.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard let first = parts.first else { return bind }
            let matches: Bool
            switch old {
            case .named(let name): matches = first == name
            case .folder(let path): matches = StoragePaths.normalized(first) == StoragePaths.normalized(path)
            }
            guard matches else { return bind }
            parts[0] = new.mountSource
            return parts.joined(separator: ":")
        }
    }
}

/// Names of new volumes.
public enum VolumeCopyNames {
    /// The rule of Docker for volume names: `[a-zA-Z0-9][a-zA-Z0-9_.-]*`.
    public static func isValid(_ name: String) -> Bool {
        name.range(of: #"^[A-Za-z0-9][A-Za-z0-9_.-]*$"#, options: .regularExpression) != nil
    }

    /// "<name>-copy", or "<name>-copy-2" and so on when that is taken.
    public static func suggestion(for name: String, taken: Set<String>) -> String {
        let base = name + "-copy"
        guard taken.contains(base) else { return base }
        var index = 2
        while taken.contains("\(base)-\(index)") { index += 1 }
        return "\(base)-\(index)"
    }
}

/// Image archives on a disk.
public enum ImageArchive {
    /// `container image save [--platform os/arch] -o <path> <refs>`.
    public static func appleSaveArguments(references: [String], platform: String? = nil, to path: String) -> [String] {
        var args = ["image", "save"]
        if let platform { args += ["--platform", platform] }
        return args + ["--output", StoragePaths.normalized(path)] + references
    }

    /// The `--platform` of an Apple save. apple/container 1.7.1 cannot save a
    /// multi-platform image without it. One platform shared by all the images,
    /// else `linux/` and the host architecture; nil when neither is known.
    public static func applePlatform(for references: [String], images: [ImageSummary], hostArchitecture: String) -> String? {
        let platforms = Set(references.map { reference -> String? in
            guard let image = images.first(where: { $0.repoTags.contains(reference) }) else { return nil }
            return ImageScanPlan.platformString(os: image.os, architecture: image.architecture)
        })
        if platforms.count == 1, let shared = platforms.first, let shared { return shared }
        return ImageScanPlan.platformString(os: "", architecture: hostArchitecture)
    }

    /// `container image load -i <path>`.
    public static func appleLoadArguments(from path: String) -> [String] {
        ["image", "load", "--input", StoragePaths.normalized(path)]
    }

    /// A default archive name for an image reference ("nginx-latest.tar").
    public static func archiveName(for reference: String) -> String {
        let last = reference.split(separator: "/").last.map(String.init) ?? reference
        let cleaned = last.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" || $0 == "_" ? $0 : "-" }
        let name = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return (name.isEmpty ? "image" : name) + ".tar"
    }
}
