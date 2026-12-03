import Foundation
import Testing
@testable import DockerKit

@Suite("Streaming process")
struct StreamingProcessTests {
    @Test func readsStdoutToTheEndAndKeepsStderr() async throws {
        let process = try StreamingProcess(
            executable: "/bin/sh", arguments: ["-c", "head -c 3000000 /dev/zero; echo oops >&2; exit 4"]
        )
        var total = 0
        while let chunk = try await process.read() { total += chunk.count }
        let (exit, stderr) = await process.wait()
        #expect(total == 3_000_000)
        #expect(exit.status == 4)
        #expect(!exit.succeeded)
        #expect(stderr.contains("oops"))
    }

    @Test func writesStdinUntilClosed() async throws {
        let process = try StreamingProcess(executable: "/bin/sh", arguments: ["-c", "wc -c"], input: true)
        let chunk = Data(repeating: 7, count: 100_000)
        for _ in 0..<30 { try await process.write(chunk) }
        await process.closeInput()
        var output = Data()
        while let data = try await process.read() { output.append(data) }
        let (exit, _) = await process.wait()
        #expect(exit.succeeded)
        #expect(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "3000000")
    }

    @Test func writeFailsWhenTheChildStopsReading() async throws {
        let process = try StreamingProcess(executable: "/bin/sh", arguments: ["-c", "exit 3"], input: true)
        let chunk = Data(repeating: 1, count: 1 << 20)
        await #expect(throws: (any Error).self) {
            for _ in 0..<64 { try await process.write(chunk) }
        }
        #expect(await process.wait().exit.status == 3)
    }
}
