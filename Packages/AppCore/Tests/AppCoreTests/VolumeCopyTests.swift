import Foundation
import Testing
import zlib
@testable import AppCore

/// Inflates gzip data with zlib, for checks.
private func gunzip(_ data: Data) throws -> Data {
    var stream = z_stream()
    let initStatus = inflateInit2_(&stream, 15 + 16, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
    if initStatus != Z_OK { throw OperationFailure("inflateInit \(initStatus)") }
    defer { inflateEnd(&stream) }
    var input = data
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 65536)
    var status: Int32 = Z_OK
    input.withUnsafeMutableBytes { raw in
        stream.next_in = raw.bindMemory(to: Bytef.self).baseAddress
        stream.avail_in = uInt(raw.count)
        repeat {
            status = buffer.withUnsafeMutableBufferPointer { out in
                stream.next_out = out.baseAddress
                stream.avail_out = uInt(out.count)
                return inflate(&stream, Z_NO_FLUSH)
            }
            output.append(contentsOf: buffer[0..<(buffer.count - Int(stream.avail_out))])
        } while status == Z_OK
    }
    if status != Z_STREAM_END { throw OperationFailure("inflate \(status)") }
    return output
}

/// A 512-byte ustar header for `name` with `size` bytes of data.
private func tarHeader(_ name: String, size: Int, type: Character = "0") -> Data {
    var header = Data(count: 512)
    header.replaceSubrange(0..<name.utf8.count, with: Data(name.utf8))
    let octal = String(format: "%011o", size)
    header.replaceSubrange(124..<135, with: Data(octal.utf8))
    header[156] = UInt8(ascii: type.unicodeScalars.first!)
    header.replaceSubrange(257..<262, with: Data("ustar".utf8))
    return header
}

@Suite("Volume copy")
struct VolumeCopyTests {
    @Test func gzipRoundTripInManyChunks() throws {
        var source = Data()
        for index in 0..<20000 { source.append(Data("line \(index) of the volume\n".utf8)) }
        source.append(Data((0..<300_000).map { _ in UInt8.random(in: 0...255) }))
        let encoder = try GzipEncoder()
        var compressed = Data()
        var offset = 0
        while offset < source.count {
            let end = min(offset + 70_000, source.count)
            compressed.append(try encoder.encode(source.subdata(in: offset..<end)))
            offset = end
        }
        compressed.append(try encoder.finish())
        #expect(GzipEncoder.isGzip(compressed))
        #expect(try gunzip(compressed) == source)
        #expect(try encoder.finish().isEmpty)
    }

    @Test func gzipOfNothingIsAValidEmptyStream() throws {
        let encoder = try GzipEncoder()
        #expect(try gunzip(try encoder.finish()).isEmpty)
        #expect(!GzipEncoder.isGzip(Data("ustar".utf8)))
    }

    @Test func scannerIgnoresRootAndLostAndFound() {
        var scanner = TarEntryScanner()
        var archive = tarHeader("./", size: 0, type: "5") + tarHeader("./lost+found/", size: 0, type: "5")
        archive += Data(count: 1024)
        // Fed in odd pieces, like a socket gives them.
        var found = false
        var offset = 0
        while offset < archive.count {
            let end = min(offset + 300, archive.count)
            found = found || scanner.consume(archive.subdata(in: offset..<end))
            offset = end
        }
        #expect(!found)
        #expect(scanner.names == ["./", "./lost+found/"])
    }

    @Test func scannerStopsAtTheFirstFileAndSkipsData() {
        var scanner = TarEntryScanner()
        var data = Data(repeating: 9, count: 700)
        data += Data(count: 1024 - 700)
        let first = tarHeader("./", size: 0, type: "5") + tarHeader("./lost+found/big", size: 700) + data
        let early = scanner.consume(first)
        let late = scanner.consume(tarHeader("./db/data.bin", size: 10))
        #expect(!early)
        #expect(late)
        #expect(TarEntryScanner.countsAsContent("./db"))
        #expect(!TarEntryScanner.countsAsContent("./lost+found/x"))
        #expect(!TarEntryScanner.countsAsContent("./"))
    }

    @Test func byteChannelHandsOverEveryChunkInOrder() async throws {
        let channel = ByteChannel()
        let reader = Task { () -> [Data] in
            var all: [Data] = []
            for try await chunk in channel.stream() { all.append(chunk) }
            return all
        }
        for index in 0..<50 { try await channel.send(Data([UInt8(index)])) }
        await channel.close()
        let received = try await reader.value
        #expect(received == (0..<50).map { Data([UInt8($0)]) })
    }

    @Test func byteChannelFailsTheReaderOnAFailingClose() async {
        let channel = ByteChannel()
        await channel.close(failing: true)
        await #expect(throws: CancellationError.self) {
            for try await _ in channel.stream() {}
        }
        await #expect(throws: CancellationError.self) { try await channel.send(Data([1])) }
    }

    @Test func appleImportHelperReadsStdin() {
        let job = VolumeTransferPlan.streamIn(into: .named("db"), gzip: true)
        let args = job.appleArguments(name: "gantry-import-1", interactive: true)
        #expect(Array(args.prefix(3)) == ["run", "--rm", "-i"])
        #expect(args.contains("db:/to"))
        #expect(args.last == "z")
        #expect(job.script.contains("exit 3"))
        #expect(VolumeTransferPlan.streamIn(into: .named("db"), gzip: false).arguments == [""])
    }

    @Test func dockerTargetMountsTheVolumeWritable() {
        let request = VolumeTransferPlan.dockerTarget(.named("db")).dockerRequest(name: "gantry-import-1")
        #expect(request.hostConfig?.binds == ["db:/to"])
    }

    @Test func namesAndSuggestions() {
        #expect(VolumeCopyNames.isValid("db-copy.2_x"))
        #expect(!VolumeCopyNames.isValid("-db"))
        #expect(!VolumeCopyNames.isValid("db copy"))
        #expect(!VolumeCopyNames.isValid(""))
        #expect(VolumeCopyNames.suggestion(for: "db", taken: []) == "db-copy")
        #expect(VolumeCopyNames.suggestion(for: "db", taken: ["db-copy", "db-copy-2"]) == "db-copy-3")
        let date = ISO8601DateFormatter().date(from: "2026-12-02T10:20:30Z")!
        #expect(VolumeTransferPlan.compressedArchiveName(for: "db", date: date) == "db-20261202-102030.tar.gz")
    }

    @Test func notEmptyExitBecomesAClearError() {
        let error = HelperJobFailure.make(stderr: "", exit: .init(status: 3, signaled: false))
        #expect(error as? VolumeCopyError == .targetNotEmpty)
        let other = HelperJobFailure.make(stderr: "[1/6] Fetching\ntar: invalid magic", exit: .init(status: 1, signaled: false))
        #expect(other.localizedDescription == "tar: invalid magic")
    }

    @Test func gzipFileWriterWritesAReadableArchive() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gantry-gz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appendingPathComponent("v.tar.gz").path
        let writer = try FileArchiveWriter(path: path, gzip: true)
        let reader = FakeArchiveReader([Data("abc".utf8), Data("def".utf8)])
        try await ArchivePump.run(from: reader, to: writer)
        let back = try FileArchiveReader(path: path)
        var data = Data()
        while let chunk = try await back.next() { data.append(chunk) }
        #expect(try gunzip(data) == Data("abcdef".utf8))
    }
}
