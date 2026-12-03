import Foundation
import Darwin

/// A child process whose stdout the caller reads on demand and whose stdin
/// the caller writes. Reads and writes block a private queue, not a task, so
/// a slow reader slows the child through the pipe and no data piles up in
/// memory. Stderr is kept (the last 64 KB) for the error message.
public final class StreamingProcess: @unchecked Sendable {
    /// The size of one read from stdout.
    public static let chunkSize = 1 << 20
    static let stderrLimit = 64 * 1024

    private let process = Process()
    private let stdout = Pipe()
    private let stderr = Pipe()
    private let stdin: Pipe?
    private let readQueue = DispatchQueue(label: "gantry.streaming-process.read")
    private let writeQueue = DispatchQueue(label: "gantry.streaming-process.write")
    private let lock = NSLock()
    private var errorData = Data()
    private var stderrDone = false
    private var exitWaiters: [CheckedContinuation<ChildProcessExit, Never>] = []
    private var exit: ChildProcessExit?

    /// Starts the process. Without `input`, stdin is `/dev/null`.
    public init(executable: String, arguments: [String], environment: [String: String] = [:], input: Bool = false) throws {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        process.standardOutput = stdout
        process.standardError = stderr
        stdin = input ? Pipe() : nil
        // A write after the child exits must fail with EPIPE, not kill Gantry.
        if let stdin { _ = fcntl(stdin.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) }
        process.standardInput = stdin ?? FileHandle.nullDevice
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            self?.collectStderr(handle.availableData)
        }
        process.terminationHandler = { [weak self] process in
            let exit = ChildProcessExit(
                status: process.terminationStatus, signaled: process.terminationReason == .uncaughtSignal
            )
            self?.finish(exit)
        }
        try process.run()
    }

    private func collectStderr(_ data: Data) {
        if data.isEmpty { stderr.fileHandleForReading.readabilityHandler = nil }
        lock.withLock {
            if data.isEmpty {
                stderrDone = true
            } else {
                errorData.append(data)
                if errorData.count > Self.stderrLimit { errorData = errorData.suffix(Self.stderrLimit) }
            }
        }
    }

    private func finish(_ value: ChildProcessExit) {
        let waiters: [CheckedContinuation<ChildProcessExit, Never>] = lock.withLock {
            exit = value
            defer { exitWaiters = [] }
            return exitWaiters
        }
        for waiter in waiters { waiter.resume(returning: value) }
    }

    /// The next stdout bytes, or nil at the end of the output.
    public func read() async throws -> Data? {
        let handle = stdout.fileHandleForReading
        return try await withCheckedThrowingContinuation { continuation in
            readQueue.async {
                do {
                    let data = try handle.read(upToCount: Self.chunkSize)
                    continuation.resume(returning: (data?.isEmpty ?? true) ? nil : data)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Writes bytes to stdin. Throws when the child closed its stdin.
    public func write(_ data: Data) async throws {
        guard let handle = stdin?.fileHandleForWriting else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writeQueue.async {
                do {
                    try handle.write(contentsOf: data)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Closes stdin, so a reader such as `tar -xf -` sees the end.
    public func closeInput() async {
        guard let handle = stdin?.fileHandleForWriting else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writeQueue.async {
                try? handle.close()
                continuation.resume()
            }
        }
    }

    /// Waits for the exit and returns it with the stderr text.
    public func wait() async -> (exit: ChildProcessExit, stderr: String) {
        let value = await withCheckedContinuation { (continuation: CheckedContinuation<ChildProcessExit, Never>) in
            let ready: ChildProcessExit? = lock.withLock {
                if let exit { return exit }
                exitWaiters.append(continuation)
                return nil
            }
            if let ready { continuation.resume(returning: ready) }
        }
        // A grandchild can keep stderr open: wait for its end 3 s at most.
        for _ in 0..<60 where !lock.withLock({ stderrDone }) {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return (value, lock.withLock { String(decoding: errorData, as: UTF8.self) })
    }

    /// Stops the process (SIGTERM) when it still runs.
    public func terminate() {
        if process.isRunning { process.terminate() }
    }
}
