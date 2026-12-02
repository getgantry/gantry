import Foundation
import Testing
@testable import DockerKit

@Suite("Chunked upload")
struct ChunkedUploadTests {
    @Test func chunkFramesTheBytes() {
        let frame = HTTP1ChunkEncoder.chunk(Data(repeating: 65, count: 26))
        #expect(String(decoding: frame, as: UTF8.self) == "1a\r\n" + String(repeating: "A", count: 26) + "\r\n")
        #expect(HTTP1ChunkEncoder.chunk(Data()).isEmpty)
        #expect(HTTP1ChunkEncoder.end == Data("0\r\n\r\n".utf8))
    }

    @Test func chunkedHeadHasNoContentLength() {
        let request = DockerRequest(
            method: .put, path: "/v1.47/containers/abc/archive",
            query: [URLQueryItem(name: "path", value: "/to")], headers: ["Content-Type": "application/x-tar"]
        )
        let head = String(decoding: HTTP1RequestSerializer.serializeChunkedHead(request), as: UTF8.self)
        #expect(head.hasPrefix("PUT /v1.47/containers/abc/archive?path=/to HTTP/1.1\r\n"))
        #expect(head.contains("Transfer-Encoding: chunked\r\n"))
        #expect(head.contains("Content-Type: application/x-tar\r\n"))
        #expect(!head.contains("Content-Length"))
        #expect(head.hasSuffix("\r\n\r\n"))
    }

    @Test func parserReadsBackAChunkedBody() throws {
        var body = Data()
        for part in ["hello ", "tar ", "stream"] { body.append(HTTP1ChunkEncoder.chunk(Data(part.utf8))) }
        body.append(HTTP1ChunkEncoder.end)
        var parser = HTTP1ResponseParser()
        let head = Data("HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n".utf8)
        var text = Data()
        var ended = false
        for event in try parser.ingest(head + body) {
            if case .body(let data) = event { text.append(data) }
            if case .end = event { ended = true }
        }
        #expect(String(decoding: text, as: UTF8.self) == "hello tar stream")
        #expect(ended)
    }
}
