import Foundation
import Testing
import DockerKit
@testable import SSHKit

@Suite("SSH upload response")
struct UploadResponseTests {
    @Test func readsAFixedLengthResponse() async throws {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        continuation.yield(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 13\r\n\r\n{\"message\":".utf8))
        continuation.yield(Data("1}".utf8))
        let response = try await SSHDialStdioTransport.readResponse(from: stream)
        #expect(response?.status == 404)
        #expect(String(decoding: response?.body ?? Data(), as: UTF8.self) == "{\"message\":1}")
    }

    @Test func nilWhenTheTunnelEndsBeforeAHead() async throws {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        continuation.finish()
        #expect(try await SSHDialStdioTransport.readResponse(from: stream) == nil)
    }
}
