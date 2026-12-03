import Foundation
import Testing
import NIOCore
import NIOPosix
import NIOConcurrencyHelpers
@testable import DockerKit

@Suite("Bounded byte queue")
struct BoundedByteQueueTests {
    @Test func slowConsumerKeepsTheBufferUnderTheLimit() async throws {
        let limit = 1 << 20
        let chunk = 64 * 1024
        let count = 160 // 10 MB
        let queue = BoundedByteQueue(limit: limit)
        let producer = Task {
            for index in 0..<count {
                try await queue.send(Data(repeating: UInt8(index % 251), count: chunk))
            }
            await queue.finish()
        }
        var received = 0
        var index = 0
        let stream = queue.stream()
        for try await data in stream {
            #expect(data.count == chunk)
            #expect(data.first == UInt8(index % 251))
            received += data.count
            index += 1
            if index % 16 == 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
        try await producer.value
        #expect(received == chunk * count)
        let peak = await queue.peak
        #expect(peak <= limit)
        #expect(peak > 0)
    }

    @Test func producerWaitsWhileTheQueueIsFull() async throws {
        let queue = BoundedByteQueue(limit: 100)
        try await queue.send(Data(count: 100))
        let sent = NIOLockedValueBox(false)
        let producer = Task {
            try await queue.send(Data(count: 10))
            sent.withLockedValue { $0 = true }
        }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!sent.withLockedValue { $0 })
        _ = try await queue.next()
        try await producer.value
        #expect(sent.withLockedValue { $0 })
    }

    @Test func oneChunkLargerThanTheLimitStillPasses() async throws {
        let queue = BoundedByteQueue(limit: 10)
        try await queue.send(Data(count: 50))
        #expect(try await queue.next()?.count == 50)
    }

    @Test func releasedStreamStopsTheProducer() async throws {
        let queue = BoundedByteQueue(limit: 10)
        let closed = NIOLockedValueBox(false)
        var stream: AsyncThrowingStream<Data, Error>? = queue.stream(onClose: { closed.withLockedValue { $0 = true } })
        try await queue.send(Data(count: 10))
        let producer = Task { try await queue.send(Data(count: 10)) }
        #expect(stream != nil)
        stream = nil
        await #expect(throws: DockerError.self) { try await producer.value }
        #expect(closed.withLockedValue { $0 })
    }

    @Test func failureReachesTheConsumerAfterTheBufferedBytes() async throws {
        let queue = BoundedByteQueue()
        try await queue.send(Data([1, 2]))
        await queue.finish(throwing: DockerError.streamClosed)
        #expect(try await queue.next() == Data([1, 2]))
        await #expect(throws: DockerError.self) { try await queue.next() }
    }

    /// A real unix socket server sends 64 MB. The client reads 1 MB and then
    /// stops: the server can write only a small part, because the client
    /// stops reading the socket.
    @Test func unixSocketStreamStopsReadingWhenTheConsumerWaits() async throws {
        let total = 64 << 20
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("bq-\(UUID().uuidString.prefix(8)).sock").path
        let written = NIOLockedValueBox(0)
        let server = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .childChannelInitializer { channel in
                channel.pipeline.addHandler(BigResponseHandler(total: total, written: written))
            }
            .bind(unixDomainSocketPath: path, cleanupExistingSocketFile: true)
            .get()

        let transport = UnixSocketTransport(socketPath: path)
        let response = try await transport.stream(DockerRequest(method: .get, path: "/big"))
        var iterator = response.bytes.makeAsyncIterator()
        var read = 0
        while read < (1 << 20), let data = try await iterator.next() { read += data.count }
        try await Task.sleep(for: .milliseconds(500))
        let serverSent = written.withLockedValue { $0 }
        #expect(serverSent < 16 << 20, "server wrote \(serverSent) bytes while the client waited")

        while let data = try await iterator.next() { read += data.count }
        #expect(read == total)
        await transport.shutdown()
        try? await server.close()
        try? FileManager.default.removeItem(atPath: path)
    }
}

/// Answers any request with `total` bytes, one write after the other, so
/// it writes only as fast as the client reads.
private final class BigResponseHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    typealias OutboundOut = ByteBuffer

    let total: Int
    let written: NIOLockedValueBox<Int>
    private var started = false
    private var sent = 0

    init(total: Int, written: NIOLockedValueBox<Int>) {
        self.total = total
        self.written = written
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !started else { return }
        started = true
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(total)\r\n\r\n"
        context.writeAndFlush(wrapOutboundOut(context.channel.allocator.buffer(string: head)), promise: nil)
        writeNext(context: context)
    }

    private func writeNext(context: ChannelHandlerContext) {
        guard sent < total else { return }
        let size = min(64 * 1024, total - sent)
        var buffer = context.channel.allocator.buffer(capacity: size)
        buffer.writeRepeatingByte(7, count: size)
        sent += size
        context.writeAndFlush(wrapOutboundOut(buffer)).whenSuccess { [self] in
            written.withLockedValue { $0 += size }
            writeNext(context: context)
        }
    }
}
