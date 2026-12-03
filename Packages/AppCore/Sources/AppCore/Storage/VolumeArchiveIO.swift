import Foundation
import DockerKit

/// A tar byte stream that Gantry reads one chunk at a time.
public protocol ArchiveReading: Sendable {
    /// The next bytes, or nil at the end. At the end it also checks that
    /// the producer (a helper, a CLI process) finished without an error.
    func next() async throws -> Data?
    /// Stops the producer and releases its resources.
    func cancel() async
}

/// A sink for a tar byte stream.
public protocol ArchiveWriting: Sendable {
    func write(_ data: Data) async throws
    /// Ends the stream and waits until the consumer has all the data.
    func finish() async throws
    /// Stops the consumer after a failure.
    func cancel() async
}

/// Moves one archive from a reader to a writer, chunk by chunk. Each write
/// finishes before the next read, so at most one chunk is in memory.
public enum ArchivePump {
    /// Returns the number of bytes moved. `progress` gets the running total.
    @discardableResult
    public static func run(
        from reader: any ArchiveReading,
        to writer: any ArchiveWriting,
        progress: @escaping @Sendable (Int64) async -> Void = { _ in }
    ) async throws -> Int64 {
        var total: Int64 = 0
        do {
            while let chunk = try await reader.next() {
                try Task.checkCancellation()
                try await writer.write(chunk)
                total += Int64(chunk.count)
                await progress(total)
            }
            try Task.checkCancellation()
            try await writer.finish()
            return total
        } catch {
            await reader.cancel()
            await writer.cancel()
            throw error
        }
    }
}

// MARK: - Apple hosts

/// The stdout of a `container run` helper that writes a tar to stdout.
public final class AppleArchiveReader: ArchiveReading, @unchecked Sendable {
    let process: StreamingProcess
    let helper: AppleHelperCleanup

    public init(cli: String, arguments: [String], containerName: String) throws {
        process = try StreamingProcess(
            executable: cli, arguments: arguments, environment: AppleContainerProcessRunner.environment
        )
        helper = AppleHelperCleanup(cli: cli, name: containerName)
    }

    public func next() async throws -> Data? {
        if let data = try await process.read() { return data }
        let (exit, stderr) = await process.wait()
        guard exit.succeeded else { throw HelperJobFailure.make(stderr: stderr, exit: exit) }
        return nil
    }

    public func cancel() async {
        process.terminate()
        await helper.remove()
    }
}

/// The stdin of a `container run -i` helper that reads a tar from stdin.
public final class AppleArchiveWriter: ArchiveWriting, @unchecked Sendable {
    let process: StreamingProcess
    let helper: AppleHelperCleanup

    public init(cli: String, arguments: [String], containerName: String) throws {
        process = try StreamingProcess(
            executable: cli, arguments: arguments, environment: AppleContainerProcessRunner.environment, input: true
        )
        helper = AppleHelperCleanup(cli: cli, name: containerName)
    }

    public func write(_ data: Data) async throws {
        do {
            try await process.write(data)
        } catch {
            // The helper stopped reading: its own error says why.
            let (exit, stderr) = await process.wait()
            throw HelperJobFailure.make(stderr: stderr, exit: exit)
        }
    }

    public func finish() async throws {
        await process.closeInput()
        let (exit, stderr) = await process.wait()
        guard exit.succeeded else { throw HelperJobFailure.make(stderr: stderr, exit: exit) }
    }

    public func cancel() async {
        process.terminate()
        await helper.remove()
    }
}

/// Stopping the `container run` process does not stop its VM, so a cancel
/// also deletes the helper container by name.
struct AppleHelperCleanup: Sendable {
    let cli: String
    let name: String

    func remove() async {
        // Detached: a cancelled operation must still delete its helper.
        let (cli, name) = (self.cli, self.name)
        await Task.detached {
            _ = try? await ChildProcess.run(cli, ["delete", "--force", name], environment: AppleContainerProcessRunner.environment)
        }.value
    }
}

/// The error of a helper that failed. Exit code 3 of the import script means
/// that the target volume is not empty.
public enum HelperJobFailure {
    public static let notEmptyExitCode: Int32 = 3

    static func make(stderr: String, exit: ChildProcessExit) -> Error {
        if !exit.signaled, exit.status == notEmptyExitCode { return VolumeCopyError.targetNotEmpty }
        let text = BackupSchedulePlan.shortMessage(stderr)
        if let access = DiskAccessExplanation.message(for: text) { return OperationFailure(access) }
        return OperationFailure(text.isEmpty
            ? String(localized: "The helper container exited with code \(Int(exit.status)).", bundle: .module)
            : text)
    }
}

/// Why a volume copy, export or import cannot go on.
public enum VolumeCopyError: LocalizedError, Sendable, Equatable {
    case targetNotEmpty
    case nameTaken(String)
    case invalidName(String)
    case sameHost

    public var errorDescription: String? {
        switch self {
        case .targetNotEmpty:
            String(localized: "The target volume is not empty. Select a new or an empty volume.", bundle: .module)
        case .nameTaken(let name):
            String(localized: "A volume with the name \(name) already exists on the host.", bundle: .module)
        case .invalidName(let name):
            String(localized: "“\(name)” is not a valid volume name. Use letters, digits, “_”, “.” and “-”, and start with a letter or digit.", bundle: .module)
        case .sameHost:
            String(localized: "Select another host. To copy on the same host, use Clone.", bundle: .module)
        }
    }
}

/// A clear text for the error of the Virtualization framework when Gantry
/// has no macOS access to a disk that a helper mounts.
public enum DiskAccessExplanation {
    public static func message(for error: String, path: String? = nil) -> String? {
        guard error.localizedCaseInsensitiveContains("sandbox extension") else { return nil }
        if let path, let disk = StoragePaths.volumeName(of: path) {
            return String(localized: "Gantry has no access to the disk “\(disk)”. In System Settings > Privacy & Security, allow Gantry in Files and Folders (Removable Volumes) or in Full Disk Access, then try again.", bundle: .module)
        }
        return String(localized: "Gantry has no access to the disk. In System Settings > Privacy & Security, allow Gantry in Files and Folders (Removable Volumes) or in Full Disk Access, then try again.", bundle: .module)
    }
}

// MARK: - Docker hosts

/// The archive of `/from/.` of an unstarted Docker helper. The entries are
/// `./…`, the same as `tar -C /from .`. Cancel and end remove the helper.
public final class DockerArchiveReader: ArchiveReading, @unchecked Sendable {
    let client: DockerClient
    let containerID: String
    private let lock = NSLock()
    private var iterator: AsyncThrowingStream<Data, Error>.AsyncIterator?

    init(client: DockerClient, containerID: String, stream: DockerByteStream) {
        self.client = client
        self.containerID = containerID
        self.iterator = stream.bytes.makeAsyncIterator()
    }

    public func next() async throws -> Data? {
        var current = lock.withLock { iterator }
        let chunk = try await current?.next()
        lock.withLock { iterator = current }
        if chunk == nil { await cancel() }
        return chunk
    }

    public func cancel() async {
        let had = lock.withLock { () -> Bool in
            defer { iterator = nil }
            return iterator != nil
        }
        if had { await removeHelper(client: client, id: containerID) }
    }
}

/// Removes a Docker helper also from a cancelled task.
func removeHelper(client: DockerClient, id: String) async {
    await Task.detached { try? await client.removeContainer(id: id, force: true) }.value
}

/// Uploads a tar (plain or gzip) into `/to` of an unstarted Docker helper
/// with `PUT /containers/{id}/archive`. Each write waits until the upload
/// took the chunk.
public final class DockerArchiveWriter: ArchiveWriting, @unchecked Sendable {
    let client: DockerClient
    let containerID: String
    let channel = ByteChannel()
    private var upload: Task<Void, Error>?

    init(client: DockerClient, containerID: String, path: String) {
        self.client = client
        self.containerID = containerID
        let channel = self.channel
        upload = Task {
            // When the upload ends early, a waiting `send` must not hang.
            do {
                try await client.uploadArchive(containerID: containerID, path: path, stream: channel.stream())
            } catch {
                await channel.close(failing: true)
                throw error
            }
            await channel.close(failing: true)
        }
    }

    public func write(_ data: Data) async throws {
        do {
            try await channel.send(data)
        } catch {
            // The upload ended early: its error says why.
            try await upload?.value
            throw error
        }
    }

    public func finish() async throws {
        await channel.close()
        defer { Task { try? await client.removeContainer(id: containerID, force: true) } }
        try await upload?.value
    }

    public func cancel() async {
        await channel.close(failing: true)
        upload?.cancel()
        await removeHelper(client: client, id: containerID)
    }
}

/// A one-slot channel: `send` returns only after the reader took the chunk.
public actor ByteChannel {
    private var pending: (Data, CheckedContinuation<Void, Error>)?
    private var receiver: CheckedContinuation<Data?, Error>?
    private var closed = false
    private var failed = false

    public init() {}

    public func send(_ data: Data) async throws {
        guard !closed else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if let receiver {
                self.receiver = nil
                receiver.resume(returning: data)
                continuation.resume()
            } else {
                pending = (data, continuation)
            }
        }
    }

    func receive() async throws -> Data? {
        if let (data, sender) = pending {
            pending = nil
            sender.resume()
            return data
        }
        if closed {
            if failed { throw CancellationError() }
            return nil
        }
        return try await withCheckedThrowingContinuation { receiver = $0 }
    }

    /// Ends the stream. With `failing`, the reader gets an error, so a
    /// partial upload does not count as complete.
    public func close(failing: Bool = false) {
        closed = true
        failed = failing
        if let (_, sender) = pending {
            pending = nil
            sender.resume(throwing: CancellationError())
        }
        if let receiver {
            self.receiver = nil
            if failing { receiver.resume(throwing: CancellationError()) } else { receiver.resume(returning: nil) }
        }
    }

    /// The chunks as a stream that pulls one chunk per read.
    public nonisolated func stream() -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream(unfolding: { try await self.receive() })
    }
}

// MARK: - Files on this Mac

/// Reads a file on this Mac in chunks.
public final class FileArchiveReader: ArchiveReading, @unchecked Sendable {
    let handle: FileHandle
    private let queue = DispatchQueue(label: "gantry.file-archive-reader")

    public init(path: String) throws {
        handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
    }

    public func next() async throws -> Data? {
        let handle = self.handle
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let data = try handle.read(upToCount: StreamingProcess.chunkSize)
                    continuation.resume(returning: (data?.isEmpty ?? true) ? nil : data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func cancel() async { try? handle.close() }
}

/// Writes a new file on this Mac. With `gzip`, the bytes are compressed on
/// the way. A cancel removes the file.
public final class FileArchiveWriter: ArchiveWriting, @unchecked Sendable {
    let path: String
    let handle: FileHandle
    private var encoder: GzipEncoder?
    private let queue = DispatchQueue(label: "gantry.file-archive-writer")

    public init(path: String, gzip: Bool = false) throws {
        guard FileManager.default.createFile(atPath: path, contents: nil),
              let handle = FileHandle(forWritingAtPath: path) else {
            throw OperationFailure(String(localized: "Could not write \(path).", bundle: .module))
        }
        self.path = path
        self.handle = handle
        encoder = gzip ? try GzipEncoder() : nil
    }

    private func onQueue(_ work: @escaping @Sendable () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do { try work(); continuation.resume() } catch { continuation.resume(throwing: error) }
            }
        }
    }

    public func write(_ data: Data) async throws {
        try await onQueue { [self] in
            try handle.write(contentsOf: encoder.map { try $0.encode(data) } ?? data)
        }
    }

    public func finish() async throws {
        try await onQueue { [self] in
            if let encoder { try handle.write(contentsOf: try encoder.finish()) }
            try handle.synchronize()
            try handle.close()
        }
    }

    public func cancel() async {
        try? await onQueue { [self] in
            try? handle.close()
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}
