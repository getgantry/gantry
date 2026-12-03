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

/// The error of a helper that failed.
public enum HelperJobFailure {
    static func make(stderr: String, exit: ChildProcessExit) -> Error {
        let text = BackupSchedulePlan.shortMessage(stderr)
        if let access = DiskAccessExplanation.message(for: text) { return OperationFailure(access) }
        return OperationFailure(text.isEmpty
            ? String(localized: "The helper container exited with code \(Int(exit.status)).", bundle: .module)
            : text)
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

// MARK: - Files on this Mac

/// Writes a new file on this Mac. A cancel removes the file.
public final class FileArchiveWriter: ArchiveWriting, @unchecked Sendable {
    let path: String
    let handle: FileHandle
    private let queue = DispatchQueue(label: "gantry.file-archive-writer")

    public init(path: String) throws {
        guard FileManager.default.createFile(atPath: path, contents: nil),
              let handle = FileHandle(forWritingAtPath: path) else {
            throw OperationFailure(String(localized: "Could not write \(path).", bundle: .module))
        }
        self.path = path
        self.handle = handle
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
            try handle.write(contentsOf: data)
        }
    }

    public func finish() async throws {
        try await onQueue { [self] in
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
