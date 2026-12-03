import Foundation
import DockerKit

/// The running number of bytes moved by a volume stream.
public typealias ArchiveProgress = @Sendable (Int64) async -> Void

extension HostSession {
    // MARK: - Readers and writers

    /// A tar stream of the volume `name` (entries `./…`).
    func archiveReader(_ name: String, purpose: String) async throws -> any ArchiveReading {
        if host.isAppleContainer { return try appleArchiveReader(.named(name), purpose: purpose) }
        let (client, id) = try await createDockerHelper(Self.dockerBackupJob(volume: name), name: HelperJob.containerName(purpose))
        do {
            let stream = try await client.downloadArchive(containerID: id, path: "/from/.")
            return DockerArchiveReader(client: client, containerID: id, stream: stream)
        } catch {
            try? await client.removeContainer(id: id, force: true)
            throw error
        }
    }

    /// A sink that unpacks a tar (gzip when `gzip`) into the volume `name`.
    /// It throws ``VolumeCopyError/targetNotEmpty`` for a volume with files.
    func archiveWriter(_ name: String, gzip: Bool, purpose: String) async throws -> any ArchiveWriting {
        if host.isAppleContainer {
            guard let cli = AppleContainerControl.cliPath(override: storageCLIOverride) else { throw AppleControlError.cliNotFound }
            let job = VolumeTransferPlan.streamIn(into: .named(name), gzip: gzip)
            let helper = HelperJob.containerName(purpose)
            return try AppleArchiveWriter(
                cli: cli, arguments: job.appleArguments(name: helper, interactive: true), containerName: helper
            )
        }
        let job = VolumeTransferPlan.dockerTarget(.named(name))
        let (client, id) = try await createDockerHelper(job, name: HelperJob.containerName(purpose))
        do {
            guard try await Self.dockerFolderIsEmpty(client: client, containerID: id, path: "/to/.") else {
                throw VolumeCopyError.targetNotEmpty
            }
        } catch {
            try? await client.removeContainer(id: id, force: true)
            throw error
        }
        return DockerArchiveWriter(client: client, containerID: id, path: "/to")
    }

    /// Reads the archive of `path` only up to its first real entry.
    static func dockerFolderIsEmpty(client: DockerClient, containerID: String, path: String) async throws -> Bool {
        let stream = try await client.downloadArchive(containerID: containerID, path: path)
        var scanner = TarEntryScanner()
        for try await chunk in stream.bytes where scanner.consume(chunk) { return false }
        return true
    }

    /// Checks the name; makes the volume when the host does not have it.
    /// Returns true when it made the volume.
    func prepareTargetVolume(_ name: String, mustBeNew: Bool) async throws -> Bool {
        guard VolumeCopyNames.isValid(name) else { throw VolumeCopyError.invalidName(name) }
        try await waitForBackupConnection()
        await refreshVolumes()
        if volumes.contains(where: { $0.name == name }) {
            if mustBeNew { throw VolumeCopyError.nameTaken(name) }
            return false
        }
        guard await createVolume(name: name) != nil else {
            throw OperationFailure(lastError ?? String(localized: "Could not create the volume.", bundle: .module))
        }
        return true
    }

    /// Removes a volume that a failed operation made.
    private func discardVolume(_ name: String, made: Bool) async {
        // Not a child task: a cancelled operation must still remove it.
        if made { await Task { _ = await removeVolume(name: name, force: true) }.value }
    }

    // MARK: - Operations

    /// Makes the volume `name` with a copy of all files of `source`.
    public func cloneVolume(_ source: String, as name: String) async throws {
        let made = try await prepareTargetVolume(name, mustBeNew: true)
        do {
            try await runHelperJob(VolumeTransferPlan.copy(from: .named(source), to: .named(name)), purpose: "clone")
        } catch {
            await discardVolume(name, made: made)
            throw error
        }
        await refreshVolumeSizes()
    }

    /// Writes the volume as a gzip tar to `path` on this Mac. A hidden
    /// partial file gets the final name only after a complete stream.
    @discardableResult
    public func exportVolumeArchive(_ name: String, to path: String, progress: @escaping ArchiveProgress = { _ in }) async throws -> Int64 {
        try await awaitDiskAccess([path])
        try await waitForBackupConnection()
        let folder = (path as NSString).deletingLastPathComponent
        let partial = folder + "/." + (path as NSString).lastPathComponent + ".partial"
        let reader = try await archiveReader(name, purpose: "export")
        let writer: FileArchiveWriter
        do { writer = try FileArchiveWriter(path: partial, gzip: true) } catch { await reader.cancel(); throw error }
        let moved = try await ArchivePump.run(from: reader, to: writer, progress: progress)
        try await Task.detached {
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.removeItem(atPath: path) }
            try FileManager.default.moveItem(atPath: partial, toPath: path)
        }.value
        return moved
    }

    /// Unpacks a `.tar` or `.tar.gz` file on this Mac into the volume
    /// `name`: a new one, or an existing one without files.
    @discardableResult
    public func importVolumeArchive(file: String, into name: String, progress: @escaping ArchiveProgress = { _ in }) async throws -> Int64 {
        try await awaitDiskAccess([file])
        let reader = try FileArchiveReader(path: file)
        let gzip = try await Task.detached { () -> Bool in
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
            defer { try? handle.close() }
            return GzipEncoder.isGzip(try handle.read(upToCount: 2) ?? Data())
        }.value
        let made: Bool
        do { made = try await prepareTargetVolume(name, mustBeNew: false) } catch { await reader.cancel(); throw error }
        do {
            let writer = try await archiveWriter(name, gzip: gzip, purpose: "import")
            let moved = try await ArchivePump.run(from: reader, to: writer, progress: progress)
            await refreshVolumeSizes()
            return moved
        } catch {
            await reader.cancel()
            await discardVolume(name, made: made)
            throw error
        }
    }

    /// Streams the volume `source` into a new volume `name` on `target`.
    /// No file is written on this Mac.
    @discardableResult
    public func copyVolume(
        _ source: String, to target: HostSession, as name: String, progress: @escaping ArchiveProgress = { _ in }
    ) async throws -> Int64 {
        guard target.id != id else { throw VolumeCopyError.sameHost }
        try await waitForBackupConnection()
        let made = try await target.prepareTargetVolume(name, mustBeNew: true)
        do {
            let reader = try await archiveReader(source, purpose: "copy")
            let writer: any ArchiveWriting
            do { writer = try await target.archiveWriter(name, gzip: false, purpose: "copy") } catch {
                await reader.cancel()
                throw error
            }
            let moved = try await ArchivePump.run(from: reader, to: writer, progress: progress)
            await target.refreshVolumeSizes()
            return moved
        } catch {
            await target.discardVolume(name, made: made)
            throw error
        }
    }
}
