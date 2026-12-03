import Foundation
import DockerKit

/// A Docker byte stream (for example `GET /images/get`) as an archive reader.
public final class ByteStreamArchiveReader: ArchiveReading, @unchecked Sendable {
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator?

    public init(bytes: AsyncThrowingStream<Data, Error>) {
        iterator = bytes.makeAsyncIterator()
    }

    public func next() async throws -> Data? {
        var current = lock.withLock { iterator }
        guard current != nil else { return nil }
        let chunk = try await current?.next()
        lock.withLock { iterator = chunk == nil ? nil : current }
        return chunk
    }

    /// Dropping the iterator ends the stream and its request.
    public func cancel() async {
        lock.withLock { iterator = nil }
    }
}

/// The stdin of `container image load`, which reads an OCI image archive.
public final class AppleImageLoadWriter: ArchiveWriting, @unchecked Sendable {
    /// No `--input`: the CLI reads stdin (checked on CLI 1.7.1).
    public static let arguments = ["image", "load"]
    let process: StreamingProcess

    public init(cli: String, environment: [String: String] = AppleContainerProcessRunner.environment) throws {
        process = try StreamingProcess(executable: cli, arguments: Self.arguments, environment: environment, input: true)
    }

    public func write(_ data: Data) async throws {
        do {
            try await process.write(data)
        } catch {
            // The CLI stopped reading: its own error says why.
            let (_, stderr) = await process.wait()
            throw MigrationCopyError.loadFailed(BackupSchedulePlan.shortMessage(stderr))
        }
    }

    public func finish() async throws {
        await process.closeInput()
        let (exit, stderr) = await process.wait()
        guard exit.succeeded else { throw MigrationCopyError.loadFailed(BackupSchedulePlan.shortMessage(stderr)) }
    }

    public func cancel() async {
        process.terminate()
    }
}

extension HostSession {
    /// Streams one image from this Docker host into the Apple host
    /// `target`. No file is written on this Mac, and the source keeps the image.
    @discardableResult
    public func copyImage(
        _ reference: String, to target: HostSession, progress: @escaping ArchiveProgress = { _ in }
    ) async throws -> Int64 {
        guard !host.isAppleContainer else { throw MigrationCopyError.needsDockerSource }
        guard target.host.isAppleContainer else { throw MigrationCopyError.needsAppleTarget }
        try await waitForBackupConnection()
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        guard let cli = AppleContainerControl.cliPath(override: target.storageCLIOverride) else {
            throw AppleControlError.cliNotFound
        }
        let stream = try await client.saveImages(references: [reference])
        let reader = ByteStreamArchiveReader(bytes: stream.bytes)
        let writer: AppleImageLoadWriter
        do { writer = try AppleImageLoadWriter(cli: cli) } catch {
            await reader.cancel()
            throw error
        }
        let moved = try await ArchivePump.run(from: reader, to: writer, progress: progress)
        await target.refreshImages()
        return moved
    }
}
