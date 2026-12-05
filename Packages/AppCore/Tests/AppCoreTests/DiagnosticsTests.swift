import Foundation
import Testing
@testable import AppCore

@Suite struct DiagnosticsRedactorTests {
    let plain = DiagnosticsRedactor(options: .init())

    @Test(arguments: [
        ("POSTGRES_PASSWORD=hunter2", "POSTGRES_PASSWORD=<redacted>"),
        ("db_password: hunter2 next", "db_password: <redacted> next"),
        ("\"API_TOKEN\": \"abc def\"", "\"API_TOKEN\": \"<redacted>\""),
        ("{\"client_secret\":\"x\\\"y\",\"name\":\"web\"}", "{\"client_secret\":\"<redacted>\",\"name\":\"web\"}"),
        ("\"Env\": [\"PATH=/usr/bin\", \"MODE=prod\"]", "\"Env\": [\"PATH=<redacted>\", \"MODE=<redacted>\"]"),
        ("run -e FOO=bar --env BAZ=\"q x\" --env=QUX=1 img", "run -e FOO=<redacted> --env BAZ=<redacted> --env=QUX=<redacted> img"),
        ("traefik.http.middlewares.auth.basicauth.users=admin:$apr1$xyz", "traefik.http.middlewares.auth.basicauth.users=<redacted>"),
        ("com.example.api-key=12345", "com.example.api-key=<redacted>"),
        ("AWS_ACCESS_KEY_ID=AKIAABCDEFGHIJKLMNOP", "AWS_ACCESS_KEY_ID=<redacted>"),
    ])
    func redactsKeyValues(input: String, expected: String) {
        #expect(plain.redact(input) == expected)
    }

    @Test(arguments: [
        "token ghp_abcdefghijklmnopqrstuvwxyz0123456789 end",
        "github_pat_11ABCDEFG0123456789_abcdefghijklmnop",
        "key sk-ant-api03-abcdefghijklmnopqrstuv",
        "slack xoxb-1234567890-abcdefghij",
        "id AKIAABCDEFGHIJKLMNOP",
        "jwt eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U",
        "glpat-abcdefghijklmnopqrst",
        "dckr_pat_abcdefghijklmnopqrstuvwx",
    ])
    func redactsTokens(input: String) {
        let out = plain.redact(input)
        #expect(out.contains("<redacted>"))
        for secret in ["ghp_abc", "github_pat_11", "sk-ant", "xoxb-12", "AKIAAB", "eyJhbGci", "glpat-a", "dckr_pat_a"] {
            #expect(!out.contains(secret))
        }
    }

    @Test func redactsHeadersURLsAndKeys() {
        #expect(plain.redact("Authorization: Bearer abcdefghijklmnop") == "Authorization: <redacted> <redacted>")
        #expect(plain.redact("pull https://bob:s3cr3t@registry.example.com/v2/") == "pull https://<redacted>@registry.example.com/v2/")
        let key = "a\n-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaA\nAAAA\n-----END OPENSSH PRIVATE KEY-----\nz"
        #expect(plain.redact(key) == "a\n<redacted private key>\nz")
    }

    @Test func keepsOrdinaryText() {
        let text = "Pulled nginx:1.27 in 10:42:07; status: running; 3 containers; Kernel: installed"
        #expect(plain.redact(text) == text)
        #expect(DiagnosticsRedactor(options: .init(maskIPAddresses: true)).redact(text) == text)
    }

    @Test func masksHostNamesAndUsers() {
        let redactor = DiagnosticsRedactor(
            options: .init(),
            hostNames: [["Apple Container"], ["Prod DB", "prod-db.example.com", "docker-01"]],
            computerNames: ["Johns-MacBook-Pro.local"],
            userNames: ["john", "deploy"]
        )
        let text = "ssh deploy@prod-db.example.com (Prod DB) on docker-01 from Johns-MacBook-Pro; /Users/john/.ssh; Apple Container"
        #expect(redactor.redact(text) == "ssh <user>@host-2 (host-2) on host-2 from this-mac; ~/.ssh; Apple Container")
        // A longer name that only starts with a host name stays.
        #expect(redactor.redact("docker-010 deployer") == "docker-010 deployer")
    }

    @Test func includeHostNamesStillMasksUsers() {
        let redactor = DiagnosticsRedactor(
            options: .init(includeHostNames: true),
            hostNames: [["prod-db.example.com"]],
            userNames: ["deploy"]
        )
        #expect(redactor.redact("deploy@prod-db.example.com") == "<user>@prod-db.example.com")
    }

    @Test func masksOtherHomeFolders() {
        #expect(plain.redact("/Users/alice/x /Users/Shared/y /home/bob/z") == "~/x /Users/Shared/y /home/<user>/z")
    }

    @Test func masksIPAddressesAsAnOption() {
        let text = "eth0 192.168.1.20 lo 127.0.0.1 any 0.0.0.0 v6 fe80::1 lo6 ::1 full 2001:db8:0:0:0:0:2:1 bad 999.1.1.1"
        #expect(plain.redact(text) == text)
        let masked = DiagnosticsRedactor(options: .init(maskIPAddresses: true)).redact(text)
        #expect(masked == "eth0 <ip> lo 127.0.0.1 any 0.0.0.0 v6 <ip> lo6 ::1 full <ip> bad 999.1.1.1")
    }
}

@Suite struct DiagnosticsReportTests {
    static let date = Date(timeIntervalSince1970: 1_796_000_000)

    static func snapshot(operations: Int = 3, hosts: [DiagnosticsSnapshot.Host]? = nil) -> DiagnosticsSnapshot {
        let system = DiagnosticsSnapshot.System(
            macOS: "Version 26.2 (Build 25C56)", hardwareModel: "Mac16,1", architecture: "arm64",
            userName: "john", computerNames: ["Johns-MacBook-Pro.local"]
        )
        let defaultHosts = [
            DiagnosticsSnapshot.Host(
                name: "Apple Container", kind: .appleContainer, reachability: .reachable, status: "connected (engine 1.7.1, API 1.43)",
                sections: [.init("container --version", "container CLI version 1.7.1 (build: release, commit: a15b460)")]
            ),
            DiagnosticsSnapshot.Host(
                name: "nettop", kind: .sshDocker, reachability: .unreachable, status: "failed: connection refused by nettop.local",
                sshHost: "nettop.local", sshUser: "andrew", otherNames: ["nettop-box"],
                sections: [.init("GET /info (summary)", "Name: nettop-box\nServer version: 29.1.3"),
                           .init("SSH reachability", "TCP port 22: not reachable")]
            ),
        ]
        let ops = (0..<operations).map { i in
            DiagnosticsSnapshot.Operation(
                kind: "pull", title: "Pull image \(i)", hostName: "nettop", state: i % 2 == 0 ? "failed" : "succeeded",
                error: i % 2 == 0 ? "pull access denied, token ghp_abcdefghijklmnopqrstuvwxyz0123" : nil,
                startedAt: date.addingTimeInterval(Double(i)), finishedAt: date.addingTimeInterval(Double(i) + 1)
            )
        }
        return DiagnosticsSnapshot(
            createdAt: date, app: .init(version: "0.30.0", build: "42"), system: system, hosts: hosts ?? defaultHosts,
            logEntries: [.init(date: date, level: "error", category: "AppModel", message: "save failed for /Users/john/hosts.json on 10.0.0.5")],
            operations: ops
        )
    }

    @Test func makesTheFiles() {
        let report = DiagnosticsReport(snapshot: Self.snapshot(), options: .init())
        #expect(report.files.map(\.name) == ["summary.md", "hosts/host-1.txt", "hosts/host-2.txt", "gantry-log.txt", "activity.txt"])
        let all = report.files.map(\.text).joined(separator: "\n")
        for privateText in ["nettop", "john", "andrew", "Johns-MacBook", "ghp_"] {
            #expect(!all.contains(privateText), "found \(privateText)")
        }
        #expect(all.contains("~/hosts.json"))
        #expect(all.contains("10.0.0.5"))
        #expect(report.summary.contains("- Apple Container (Apple container): reachable"))
        #expect(report.summary.contains("- host-2 (Docker over SSH): unreachable, failed: connection refused by host-2"))
        #expect(report.files[2].text.contains("TCP port 22: not reachable"))
    }

    @Test func optionsChangeTheText() {
        let snapshot = Self.snapshot()
        let report = DiagnosticsReport(snapshot: snapshot, options: .init(includeHostNames: true, maskIPAddresses: true))
        let all = report.files.map(\.text).joined(separator: "\n")
        #expect(all.contains("nettop.local"))
        #expect(!all.contains("andrew"))
        #expect(!all.contains("10.0.0.5"))
        #expect(all.contains("<ip>"))
    }

    @Test func keepsTheNewestTwentyOperations() {
        let report = DiagnosticsReport(snapshot: Self.snapshot(operations: 30), options: .init())
        let activity = report.files.last!.text
        #expect(activity.contains("Pull image 29"))
        #expect(activity.contains("Pull image 10"))
        #expect(!activity.contains("Pull image 9\n"))
        #expect(report.summary.components(separatedBy: "\n").count <= DiagnosticsReport.summaryLineLimit)
    }

    @Test func noHosts() {
        let report = DiagnosticsReport(snapshot: Self.snapshot(operations: 0, hosts: []), options: .init())
        #expect(report.summary.contains("- No hosts"))
        #expect(report.files.last!.text.contains("No finished operations."))
    }

    @Test func issueURLHoldsTheSummaryAndStaysShort() throws {
        let report = DiagnosticsReport(snapshot: Self.snapshot(), options: .init())
        let url = report.issueURL()
        #expect(url.absoluteString.hasPrefix("https://github.com/getgantry/gantry/issues/new?body="))
        let body = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value)
        #expect(body.contains(report.summary))
        let long = DiagnosticsReport(snapshot: Self.snapshot(operations: 30), options: .init())
        var big = long
        big.summary = String(repeating: "- a very long line of the summary that does not fit\n", count: 400)
        #expect(big.issueURL().absoluteString.count <= DiagnosticsReport.issueURLLimit)
    }

    @Test func zipIsValid() throws {
        let report = DiagnosticsReport(snapshot: Self.snapshot(), options: .init())
        #expect(report.fileName.hasPrefix("Gantry-Diagnostics-") && report.fileName.hasSuffix(".zip"))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let zip = folder.appendingPathComponent("r.zip")
        try report.zipData().write(to: zip)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-q", zip.path, "-d", folder.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        let base = (report.fileName as NSString).deletingPathExtension
        for file in report.files {
            let text = try String(contentsOf: folder.appendingPathComponent("\(base)/\(file.name)"), encoding: .utf8)
            #expect(text == file.text)
        }
    }

    @Test func crc32MatchesTheKnownValue() {
        #expect(StoredZip.crc32(Data("123456789".utf8)) == 0xCBF4_3926)
    }
}

@Suite struct DiagnosticsCollectorTests {
    struct FakeProbes: DiagnosticsProbes {
        var logFails = false
        func system() async -> DiagnosticsSnapshot.System {
            .init(macOS: "26.2", hardwareModel: "Mac16,1", architecture: "arm64", userName: "john", computerNames: [])
        }
        func appleSections(cliOverride: String?) async -> [DiagnosticsSnapshot.Section] {
            [.init("container --version", "1.7.1 \(cliOverride ?? "default")")]
        }
        func checkPort(host: String, port: Int, timeout: Duration) async -> String { port == 22 ? "open" : "not reachable" }
        func logEntries(since: Date) async throws -> [DiagnosticsSnapshot.LogEntry] {
            if logFails { throw OperationFailure("no store") }
            return [.init(date: since, level: "info", category: "AppModel", message: "hello")]
        }
    }

    // The host and log time limits sleep on a test clock: `ManualClock()` never
    // reaches them, `ImmediateClock()` reaches them at once.

    @Test func collectsHostsInOrder() async {
        let docker = DiagnosticsTarget(
            host: .init(name: "local", kind: .localDocker, reachability: .reachable, status: "connected"),
            docker: { DiagnosticsDockerFacts(sections: [.init("GET /info", "{}")]) }
        )
        let apple = DiagnosticsTarget(
            host: .init(name: "Apple Container", kind: .appleContainer, reachability: .reachable, status: "connected"),
            appleCLI: ""
        )
        let ssh = DiagnosticsTarget(
            host: .init(name: "nettop", kind: .sshDocker, reachability: .unreachable, status: "failed", sshHost: "nettop.local"),
            sshPort: 22,
            docker: { DiagnosticsDockerFacts(sections: [.init("GET /version", "{}")], otherNames: ["box"]) }
        )
        let snapshot = await DiagnosticsCollector.collect(
            app: .init(version: "1", build: "2"), targets: [docker, apple, ssh], operations: [],
            probes: FakeProbes(), hostTimeout: .milliseconds(300), clock: ManualClock()
        )
        #expect(snapshot.hosts.map(\.name) == ["local", "Apple Container", "nettop"])
        #expect(snapshot.hosts[0].reachability == .reachable)
        #expect(snapshot.hosts[0].sections.map(\.title) == ["GET /info"])
        #expect(snapshot.hosts[1].sections.first?.body == "1.7.1 default")
        #expect(snapshot.hosts[2].otherNames == ["box"])
        #expect(snapshot.hosts[2].sections.map(\.title) == ["GET /version", "SSH reachability"])
        #expect(snapshot.logEntries.count == 1)
    }

    @Test func aHostThatDoesNotAnswerGetsATimeLimit() async {
        // The host answers only when it is cancelled. Its clock never moves,
        // so only the time limit of the collector can end the wait.
        let silent = DiagnosticsTarget(
            host: .init(name: "slow", kind: .localDocker, reachability: .reachable, status: "connected"),
            docker: {
                try? await ManualClock().sleep(for: .seconds(1))
                return DiagnosticsDockerFacts(sections: [.init("GET /info", "late")])
            }
        )
        let snapshot = await DiagnosticsCollector.collect(
            app: .init(version: "1", build: "2"), targets: [silent], operations: [],
            probes: FakeProbes(), hostTimeout: .milliseconds(300), clock: ImmediateClock()
        )
        #expect(snapshot.hosts.map(\.name) == ["slow"])
        #expect(snapshot.hosts[0].reachability == .unknown)
        #expect(snapshot.hosts[0].sections.map(\.title) == ["Time limit"])
    }

    @Test func reportsALogProblem() async {
        let snapshot = await DiagnosticsCollector.collect(
            app: .init(version: "1", build: "2"), targets: [], operations: [], probes: FakeProbes(logFails: true)
        )
        #expect(snapshot.logProblem == "no store")
        let report = DiagnosticsReport(snapshot: snapshot, options: .init())
        #expect(report.files.first { $0.name == "gantry-log.txt" }?.text.contains("could not be read: no store") == true)
    }

    @Test func parsesLogShowOutput() throws {
        // Lines from `log show --info --style ndjson` (macOS 27.2), shortened.
        let ndjson = """
        {"messageType":"Info","eventType":"logEvent","subsystem":"com.andrewkomkov.Gantry","category":"Automation","processID":40034,"timestamp":"2026-12-02 21:14:17.013623+0100","eventMessage":"automation socket at /var/folders/x/T/gantry-automation-40034.sock"}
        {"messageType":"Error","eventType":"logEvent","category":"AppModel","processID":1,"timestamp":"2026-12-02 21:15:00.000001+0100","eventMessage":"save failed"}
        {"count":2,"finished":1}
        """
        let entries = DiagnosticsLogParser.parse(ndjson: ndjson)
        #expect(entries.count == 2)
        let first = try #require(entries.first)
        #expect(first.level == "info")
        #expect(first.category == "Automation")
        #expect(first.processID == 40034)
        #expect(abs(first.date.timeIntervalSince1970 - 1_796_242_457.013) < 0.01)
        #expect(entries[1].level == "error")
    }

    @Test func describesTheSessionStatus() {
        #expect(DiagnosticsCollector.describe(.failed("refused")).0 == .unreachable)
        #expect(DiagnosticsCollector.describe(.disconnected).0 == .unknown)
    }

    @Test func liveProbesReadThisMac() async {
        let system = await LiveDiagnosticsProbes().system()
        #expect(!system.hardwareModel.isEmpty)
        #expect(["arm64", "x86_64"].contains(system.architecture))
        // `log show` can be refused on a CI runner; only the call path is checked here.
        _ = try? await LiveDiagnosticsProbes().logEntries(since: Date().addingTimeInterval(-60))
    }
}
