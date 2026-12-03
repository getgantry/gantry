import Foundation
import Testing
@testable import AppCore

/// A reader that gives fixed chunks, then fails or ends.
final class FakeArchiveReader: ArchiveReading, @unchecked Sendable {
    var chunks: [Data]
    var failure: Error?
    var cancelled = false

    init(_ chunks: [Data], failure: Error? = nil) {
        self.chunks = chunks
        self.failure = failure
    }

    func next() async throws -> Data? {
        if chunks.isEmpty {
            if let failure { throw failure }
            return nil
        }
        return chunks.removeFirst()
    }

    func cancel() async { cancelled = true }
}

final class FakeArchiveWriter: ArchiveWriting, @unchecked Sendable {
    var received = Data()
    var finished = false
    var cancelled = false
    var failOnWrite: Error?

    func write(_ data: Data) async throws {
        if let failOnWrite { throw failOnWrite }
        received.append(data)
    }

    func finish() async throws { finished = true }
    func cancel() async { cancelled = true }
}

@Suite("Volume archive streams")
struct VolumeArchiveIOTests {
    @Test func pumpMovesEveryChunkAndFinishes() async throws {
        let reader = FakeArchiveReader([Data([1, 2]), Data([3]), Data([4, 5, 6])])
        let writer = FakeArchiveWriter()
        let totals = Totals()
        let moved = try await ArchivePump.run(from: reader, to: writer) { await totals.add($0) }
        #expect(moved == 6)
        #expect(writer.received == Data([1, 2, 3, 4, 5, 6]))
        #expect(writer.finished)
        #expect(await totals.values == [2, 3, 6])
    }

    @Test func pumpCancelsBothSidesWhenTheReaderFails() async {
        let reader = FakeArchiveReader([Data([1])], failure: OperationFailure("tar failed"))
        let writer = FakeArchiveWriter()
        await #expect(throws: OperationFailure.self) { try await ArchivePump.run(from: reader, to: writer) }
        #expect(writer.cancelled)
        #expect(!writer.finished)
        #expect(reader.cancelled)
    }

    @Test func pumpCancelsBothSidesWhenTheWriterFails() async {
        let reader = FakeArchiveReader([Data([1]), Data([2])])
        let writer = FakeArchiveWriter()
        writer.failOnWrite = OperationFailure("disk full")
        await #expect(throws: OperationFailure.self) { try await ArchivePump.run(from: reader, to: writer) }
        #expect(reader.cancelled)
        #expect(writer.cancelled)
    }

    @Test func fileWriterWritesAndCancelRemovesTheFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gantry-io-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = folder.appendingPathComponent("a.tar").path
        let writer = try FileArchiveWriter(path: kept)
        try await writer.write(Data("hello".utf8))
        try await writer.finish()
        #expect(FileManager.default.contents(atPath: kept) == Data("hello".utf8))

        let dropped = folder.appendingPathComponent("b.tar").path
        let other = try FileArchiveWriter(path: dropped)
        try await other.write(Data("x".utf8))
        await other.cancel()
        #expect(!FileManager.default.fileExists(atPath: dropped))
    }

    @Test func streamOutHelperWritesTarToStdout() {
        let job = VolumeTransferPlan.streamOut(.named("data"))
        let args = job.appleArguments(name: "gantry-backup-1")
        #expect(args.contains("data:/from:ro"))
        #expect(args.suffix(4) == ["sh", "-c", "tar -cf - -C /from .", "sh"])
        #expect(!args.contains { $0.hasPrefix("/Volumes") })
    }

    @Test func sandboxExtensionErrorGetsAClearText() {
        let raw = "Error: internalError: \"Failed to issue Fuse sandbox extension for /Volumes/SanDisk2Tb/bak\""
        let text = DiskAccessExplanation.message(for: raw, path: "/Volumes/SanDisk2Tb/bak")
        #expect(text?.contains("SanDisk2Tb") == true)
        #expect(text?.contains("Full Disk Access") == true)
        #expect(DiskAccessExplanation.message(for: "no such volume") == nil)
    }
}

actor Totals {
    var values: [Int64] = []
    func add(_ value: Int64) { values.append(value) }
}
