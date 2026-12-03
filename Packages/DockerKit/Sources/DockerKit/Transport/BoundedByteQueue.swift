import Foundation

/// A byte buffer between one producer and one consumer with a size limit.
///
/// `send` waits while the buffer cannot take the chunk, so a producer that
/// reads from a socket stops reading until the consumer takes bytes. The
/// buffer holds at most `max(limit, size of one chunk)` bytes.
public actor BoundedByteQueue {
    /// The limit for response streams: 2 MB.
    public static let defaultLimit = 2 * 1024 * 1024

    public nonisolated let limit: Int
    private var chunks: [Data] = []
    private var head = 0
    /// The bytes in the buffer now.
    public private(set) var buffered = 0
    /// The most bytes that the buffer held at one time.
    public private(set) var peak = 0
    private var finished = false
    private var failure: Error?
    private var closed = false
    private var producer: CheckedContinuation<Void, Error>?
    private var consumer: CheckedContinuation<Data?, Error>?

    public init(limit: Int = BoundedByteQueue.defaultLimit) {
        self.limit = max(1, limit)
    }

    /// Adds a chunk. Waits while the buffer is full.
    /// Throws `DockerError.streamClosed` when the consumer has gone.
    public func send(_ data: Data) async throws {
        guard !closed else { throw DockerError.streamClosed }
        guard !data.isEmpty, !finished else { return }
        while !closed, buffered > 0, buffered + data.count > limit {
            try await withCheckedThrowingContinuation { producer = $0 }
        }
        guard !closed else { throw DockerError.streamClosed }
        if let waiting = consumer {
            consumer = nil
            waiting.resume(returning: data)
            return
        }
        chunks.append(data)
        buffered += data.count
        peak = max(peak, buffered)
    }

    /// Ends the stream after the chunks in the buffer.
    public func finish(throwing error: Error? = nil) {
        guard !finished else { return }
        finished = true
        failure = error
        if let waiting = consumer {
            consumer = nil
            if let error { waiting.resume(throwing: error) } else { waiting.resume(returning: nil) }
        }
    }

    /// The next chunk, or nil at the end.
    public func next() async throws -> Data? {
        if head < chunks.count { return take() }
        if closed { return nil }
        if finished {
            if let failure {
                self.failure = nil
                throw failure
            }
            return nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { consumer = $0 }
        } onCancel: {
            Task { await self.cancelConsumer() }
        }
    }

    /// The consumer has gone: drop the buffer and stop the producer.
    public func close() {
        closed = true
        chunks = []
        head = 0
        buffered = 0
        producer?.resume(throwing: DockerError.streamClosed)
        producer = nil
        consumer?.resume(returning: nil)
        consumer = nil
    }

    private func take() -> Data {
        let data = chunks[head]
        chunks[head] = Data()
        head += 1
        if head == chunks.count {
            chunks.removeAll(keepingCapacity: true)
            head = 0
        } else if head > 64 {
            chunks.removeFirst(head)
            head = 0
        }
        buffered -= data.count
        producer?.resume()
        producer = nil
        return data
    }

    private func cancelConsumer() {
        consumer?.resume(throwing: CancellationError())
        consumer = nil
    }

    /// A stream of the chunks. When the stream is released or its task is
    /// cancelled, the queue closes and `onClose` runs.
    public nonisolated func stream(onClose: @escaping @Sendable () -> Void = {}) -> AsyncThrowingStream<Data, Error> {
        let token = ConsumerToken(queue: self, onClose: onClose)
        return AsyncThrowingStream {
            do {
                return try await token.queue.next()
            } catch is CancellationError {
                token.closeNow()
                throw DockerError.cancelled
            }
        }
    }
}

/// Closes the queue when the last reference to the stream goes.
private final class ConsumerToken: Sendable {
    let queue: BoundedByteQueue
    let onClose: @Sendable () -> Void

    init(queue: BoundedByteQueue, onClose: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.onClose = onClose
    }

    func closeNow() {
        let queue = self.queue
        onClose()
        Task { await queue.close() }
    }

    deinit { closeNow() }
}
