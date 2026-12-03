import Foundation
import zlib

/// Compresses a byte stream to gzip, chunk by chunk (zlib, level 6).
public final class GzipEncoder: @unchecked Sendable {
    private var stream = z_stream()
    private var finished = false

    public init(level: Int32 = 6) throws {
        // Window bits 15 + 16 make zlib write a gzip header and trailer.
        let status = deflateInit2_(
            &stream, level, Z_DEFLATED, 15 + 16, 8, Z_DEFAULT_STRATEGY, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)
        )
        guard status == Z_OK else { throw OperationFailure("zlib error \(status)") }
    }

    deinit { deflateEnd(&stream) }

    /// The compressed bytes for `data`. Can be empty while zlib collects input.
    public func encode(_ data: Data) throws -> Data {
        try run(data, flush: Z_NO_FLUSH)
    }

    /// The last compressed bytes and the gzip trailer.
    public func finish() throws -> Data {
        guard !finished else { return Data() }
        finished = true
        return try run(Data(), flush: Z_FINISH)
    }

    private func run(_ input: Data, flush: Int32) throws -> Data {
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var input = input
        try input.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) in
            stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress
            stream.avail_in = uInt(raw.count)
            repeat {
                let status = buffer.withUnsafeMutableBufferPointer { out -> Int32 in
                    stream.next_out = out.baseAddress
                    stream.avail_out = uInt(out.count)
                    return deflate(&stream, flush)
                }
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else {
                    throw OperationFailure("zlib error \(status)")
                }
                output.append(contentsOf: buffer[0..<(buffer.count - Int(stream.avail_out))])
                if status == Z_STREAM_END { break }
            } while stream.avail_out == 0 || (flush == Z_FINISH)
            stream.next_in = nil
        }
        return output
    }

    /// True when `header` starts with the gzip magic bytes.
    public static func isGzip(_ header: Data) -> Bool {
        header.count >= 2 && header[header.startIndex] == 0x1f && header[header.startIndex + 1] == 0x8b
    }
}
