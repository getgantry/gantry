import Foundation
import Testing
import DockerKit
@testable import AppCore

/// A fixture home folder, removed at the end of the test.
private final class FixtureHome {
    let root: String

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("gantry-migration-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    var env: MigrationEnvironment { .rooted(at: root) }

    func folder(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: root + "/" + path, withIntermediateDirectories: true)
    }

    /// An empty file stands for a socket: detection checks only that it exists.
    func file(_ path: String) throws {
        try folder((path as NSString).deletingLastPathComponent)
        FileManager.default.createFile(atPath: root + "/" + path, contents: Data())
    }

    func link(_ path: String, to target: String) throws {
        try folder((path as NSString).deletingLastPathComponent)
        try FileManager.default.createSymbolicLink(atPath: root + "/" + path, withDestinationPath: target)
    }

    /// A context as `docker context create` writes it.
    func context(_ name: String, host: String) throws {
        let folder = ".docker/contexts/meta/\(UUID().uuidString)"
        try self.folder(folder)
        let json = #"{"Name":"\#(name)","Metadata":{},"Endpoints":{"docker":{"Host":"\#(host)","SkipTLSVerify":false}}}"#
        FileManager.default.createFile(atPath: root + "/" + folder + "/meta.json", contents: Data(json.utf8))
    }
}

struct MigrationDetectorTests {
    @Test func findsNothingInAnEmptyHome() throws {
        let home = try FixtureHome()
        #expect(MigrationDetector.detect(in: home.env).isEmpty)
    }

    @Test func findsAnInstalledToolThatDoesNotRun() throws {
        let home = try FixtureHome()
        try home.folder("Applications/Docker.app/Contents")
        try home.context("desktop-linux", host: "unix://\(home.root)/.docker/run/docker.sock")
        let scan = MigrationDetector.detect(in: home.env)
        let tool = try #require(scan.tools.first)
        #expect(scan.tools.count == 1)
        #expect(tool.tool == .dockerDesktop)
        #expect(!tool.isRunning)
        #expect(tool.evidence.contains(.app(home.root + "/Applications/Docker.app")))
        #expect(tool.evidence.contains(.context("desktop-linux")))
        #expect(tool.candidates.map(\.name) == ["Docker Desktop"])
    }

    @Test func findsOrbStackFromAppSocketAndContext() throws {
        let home = try FixtureHome()
        let socket = home.root + "/.orbstack/run/docker.sock"
        try home.folder("Applications/OrbStack.app")
        try home.file(".orbstack/run/docker.sock")
        try home.context("orbstack", host: "unix://" + socket)
        let tool = try #require(MigrationDetector.detect(in: home.env).tools.first)
        #expect(tool.tool == .orbStack)
        #expect(tool.isRunning)
        #expect(tool.evidence.count == 3)
        // The socket and the context are one engine: one candidate.
        #expect(tool.candidates == [HostCandidate(name: "OrbStack", contextName: "orbstack", endpoint: .socket(socket), tool: .orbStack)])
    }

    @Test func findsASocketWithoutAContext() throws {
        let home = try FixtureHome()
        try home.file(".rd/docker.sock")
        let tool = try #require(MigrationDetector.detect(in: home.env).tools.first)
        #expect(tool.tool == .rancherDesktop)
        #expect(tool.candidates.map(\.endpoint) == [.socket(home.root + "/.rd/docker.sock")])
        #expect(tool.candidates.first?.contextName == nil)
    }

    @Test func findsEachColimaProfile() throws {
        let home = try FixtureHome()
        try home.file("bin/colima")
        try home.file(".colima/default/docker.sock")
        try home.file(".colima/work/docker.sock")
        try home.folder(".colima/_lima")
        try home.context("colima", host: "unix://\(home.root)/.colima/default/docker.sock")
        let tool = try #require(MigrationDetector.detect(in: home.env).tools.first)
        #expect(tool.tool == .colima)
        #expect(tool.evidence.contains(.program(home.root + "/bin/colima")))
        #expect(tool.candidates.map(\.name) == ["Colima", "Colima (work)"])
    }

    @Test func countsTheSystemSocketLinkForItsTool() throws {
        let home = try FixtureHome()
        try home.file(".docker/run/docker.sock")
        try home.link("var/run/docker.sock", to: home.root + "/.docker/run/docker.sock")
        let scan = MigrationDetector.detect(in: home.env)
        let tool = try #require(scan.tools.first)
        #expect(scan.tools.count == 1)
        #expect(tool.evidence.contains(.socket(home.root + "/var/run/docker.sock")))
        #expect(tool.candidates.count == 1)
    }

    @Test func keepsOtherContextsApart() throws {
        let home = try FixtureHome()
        try home.context("default", host: "unix:///var/run/docker.sock")
        try home.context("nas", host: "ssh://admin@nas.local:2222")
        try home.context("ci", host: "tcp://10.0.0.5:2376")
        let scan = MigrationDetector.detect(in: home.env)
        #expect(scan.tools.isEmpty)
        #expect(scan.otherCandidates.map(\.name) == ["ci", "nas"])
        #expect(scan.otherCandidates.last?.endpoint == .ssh(SSHEndpoint(host: "nas.local", port: 2222, username: "admin")))
    }

    @Test func liveEnvironmentHonorsTheSeam() {
        let env = MigrationEnvironment.live(environment: ["GANTRY_MIGRATION_HOME": "/x"])
        #expect(env == .rooted(at: "/x"))
        #expect(MigrationEnvironment.live(environment: [:]).systemSocket == "/var/run/docker.sock")
    }
}

struct MigrationHostPlanTests {
    private let orb = HostCandidate(name: "OrbStack", contextName: "orbstack", endpoint: .socket("/u/.orbstack/run/docker.sock"), tool: .orbStack)

    @Test func newCandidateMakesALocalHostWithTheSocket() throws {
        #expect(MigrationHostPlan.state(of: orb, existing: [], defaultLocalSocket: nil) == .new)
        let host = try #require(MigrationHostPlan.host(for: orb))
        #expect(host.kind == .local)
        #expect(host.socketPathOverride == "/u/.orbstack/run/docker.sock")
        #expect(host.name == "OrbStack")
    }

    @Test func sameSocketIsAlreadyAdded() {
        let existing = [DockerHost(name: "Orb", kind: .local, socketPathOverride: "/u/.orbstack/run/docker.sock")]
        #expect(MigrationHostPlan.state(of: orb, existing: existing, defaultLocalSocket: nil) == .alreadyAdded("Orb"))
    }

    @Test func defaultLocalHostCountsAsItsDiscoveredSocket() {
        let existing = [DockerHost(name: "Local", kind: .local)]
        #expect(MigrationHostPlan.state(of: orb, existing: existing, defaultLocalSocket: "/u/.orbstack/run/docker.sock") == .alreadyAdded("Local"))
        #expect(MigrationHostPlan.state(of: orb, existing: existing, defaultLocalSocket: nil) == .new)
    }

    @Test func socketLinkIsTheSameEngine() throws {
        let home = try FixtureHome()
        try home.file(".docker/run/docker.sock")
        try home.link("var/run/docker.sock", to: home.root + "/.docker/run/docker.sock")
        let candidate = HostCandidate(name: "Docker Desktop", contextName: nil, endpoint: .socket(home.root + "/.docker/run/docker.sock"), tool: .dockerDesktop)
        let existing = [DockerHost(name: "Local", kind: .local, socketPathOverride: home.root + "/var/run/docker.sock")]
        #expect(MigrationHostPlan.state(of: candidate, existing: existing, defaultLocalSocket: nil) == .alreadyAdded("Local"))
    }

    @Test func sshMatchesHostPortAndUser() {
        let candidate = HostCandidate(name: "nas", contextName: "nas", endpoint: .ssh(SSHEndpoint(host: "NAS.local", port: 22, username: "admin")), tool: nil)
        let same = DockerHost(name: "NAS", kind: .ssh(SSHEndpoint(host: "nas.local", port: 22, username: "")))
        let otherPort = DockerHost(name: "NAS 2", kind: .ssh(SSHEndpoint(host: "nas.local", port: 2222, username: "admin")))
        let otherUser = DockerHost(name: "NAS 3", kind: .ssh(SSHEndpoint(host: "nas.local", port: 22, username: "root")))
        #expect(MigrationHostPlan.state(of: candidate, existing: [same], defaultLocalSocket: nil) == .alreadyAdded("NAS"))
        #expect(MigrationHostPlan.state(of: candidate, existing: [otherPort, otherUser], defaultLocalSocket: nil) == .new)
        #expect(MigrationHostPlan.host(for: candidate)?.kind == .ssh(SSHEndpoint(host: "NAS.local", port: 22, username: "admin")))
    }

    @Test func unsupportedEndpointMakesNoHost() {
        let candidate = HostCandidate(name: "ci", contextName: "ci", endpoint: .unsupported("tcp://10.0.0.5:2376"), tool: nil)
        guard case .unsupported(let reason) = MigrationHostPlan.state(of: candidate, existing: [], defaultLocalSocket: nil) else {
            Issue.record("expected unsupported")
            return
        }
        #expect(reason.contains("tcp://10.0.0.5:2376"))
        #expect(MigrationHostPlan.host(for: candidate) == nil)
    }

    @Test func hostsToAddSkipsDuplicatesAlsoWithinTheSelection() {
        let twin = HostCandidate(name: "OrbStack", contextName: nil, endpoint: orb.endpoint, tool: .orbStack)
        let added = MigrationHostPlan.hostsToAdd([orb, twin], existing: [], defaultLocalSocket: nil)
        #expect(added.count == 1)
        #expect(MigrationHostPlan.hostsToAdd([orb], existing: added, defaultLocalSocket: nil).isEmpty)
    }
}

private func image(_ tags: [String], size: Int64 = 100) throws -> ImageSummary {
    let object: [String: Any] = ["Id": "sha256:\(UUID().uuidString)", "RepoTags": tags, "Size": size]
    return try JSONDecoder().decode(ImageSummary.self, from: JSONSerialization.data(withJSONObject: object))
}

private func volume(_ name: String) throws -> Volume {
    try JSONDecoder().decode(Volume.self, from: JSONSerialization.data(withJSONObject: ["Name": name]))
}

private func composeContainer(_ id: String, project: String?, service: String, files: String = "") throws -> ContainerSummary {
    var labels: [String: String] = [ComposeRunner.Label.service: service]
    if let project {
        labels[ComposeRunner.Label.project] = project
        labels[ComposeRunner.Label.workingDir] = "/src/\(project)"
        labels[ComposeRunner.Label.configFiles] = files
    }
    let object: [String: Any] = [
        "Id": id, "Names": ["/\(id)"], "Image": "alpine", "ImageID": "sha256:1", "Command": "sh",
        "Created": 0, "Ports": [], "Labels": labels, "State": "running", "Status": "", "Mounts": []
    ]
    return try JSONDecoder().decode(ContainerSummary.self, from: JSONSerialization.data(withJSONObject: object))
}

struct MigrationCopyPlanTests {
    @Test func listsEachTagOnceAndDropsUntagged() throws {
        let source = [try image(["web:1", "web:latest"], size: 5), try image(["<none>:<none>"]), try image([]), try image(["web:1"])]
        let items = MigrationCopyPlan.images(source: source, target: [])
        #expect(items.map(\.name) == ["web:1", "web:latest"])
        #expect(items.first?.size == 5)
    }

    @Test func matchesTargetTagsByCanonicalReference() throws {
        let source = [try image(["alpine:latest"]), try image(["redis:7"])]
        let target = [try image(["docker.io/library/alpine:latest"])]
        let items = MigrationCopyPlan.images(source: source, target: target)
        #expect(items.first { $0.name == "alpine:latest" }?.isOnTarget == true)
        #expect(items.first { $0.name == "redis:7" }?.isOnTarget == false)
        #expect(MigrationCopyPlan.defaultSelection(items) == ["image:redis:7"])
    }

    @Test func volumesShowTakenNamesAndSizesAndStartOff() throws {
        let items = MigrationCopyPlan.volumes(
            source: [try volume("db"), try volume("cache")], target: [try volume("db")], sizes: ["db": 42]
        )
        #expect(items.map(\.name) == ["cache", "db"])
        #expect(items.last?.isOnTarget == true)
        #expect(items.last?.size == 42)
        #expect(MigrationCopyPlan.defaultSelection(items).isEmpty)
    }
}

extension MigrationCopyPlanTests {
    @Test func emulationOnlyForOtherArchitectures() {
        #expect(MigrationCopyPlan.needsEmulation(sourceArchitecture: "x86_64"))
        #expect(!MigrationCopyPlan.needsEmulation(sourceArchitecture: "aarch64"))
        #expect(!MigrationCopyPlan.needsEmulation(sourceArchitecture: "arm64"))
        #expect(!MigrationCopyPlan.needsEmulation(sourceArchitecture: ""))
    }
}

struct MigrationComposeSummaryTests {
    @Test func groupsContainersByProject() throws {
        let containers = [
            try composeContainer("1", project: "shop", service: "web", files: "/src/shop/compose.yaml, /src/shop/override.yaml"),
            try composeContainer("2", project: "shop", service: "db"),
            try composeContainer("3", project: "shop", service: "web"),
            try composeContainer("4", project: "blog", service: "app", files: "/src/blog/compose.yaml"),
            try composeContainer("5", project: nil, service: "x")
        ]
        let projects = MigrationComposeSummary.projects(in: containers, fileExists: nil)
        #expect(projects.map(\.name) == ["blog", "shop"])
        let shop = try #require(projects.last)
        #expect(shop.services == ["db", "web"])
        #expect(shop.workingDirectory == "/src/shop")
        #expect(shop.configFiles == ["/src/shop/compose.yaml", "/src/shop/override.yaml"])
        #expect(shop.localFile == nil)
    }

    @Test func findsTheFirstLocalComposeFile() throws {
        let containers = [try composeContainer("1", project: "shop", service: "web", files: "/a/compose.yaml,/b/compose.yaml")]
        let projects = MigrationComposeSummary.projects(in: containers, fileExists: { $0 == "/b/compose.yaml" })
        #expect(projects.first?.localFile == "/b/compose.yaml")
    }
}

struct MigrationStreamTests {
    /// A fake `container` CLI that writes stdin to a file, or fails.
    private func fakeCLI(_ body: String) throws -> (cli: String, folder: String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("gantry-cli-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let cli = folder + "/container"
        try ("#!/bin/sh\n" + body + "\n").write(toFile: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli)
        return (cli, folder)
    }

    @Test func imageLoadReadsStdin() {
        #expect(AppleImageLoadWriter.arguments == ["image", "load"])
    }

    @Test func pumpsAByteStreamIntoTheLoader() async throws {
        let (cli, folder) = try fakeCLI(#"[ "$1 $2" = "image load" ] || exit 9; cat > "$(dirname "$0")/out""#)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let chunks = [Data("abc".utf8), Data(repeating: 7, count: 300_000), Data("end".utf8)]
        let bytes = AsyncThrowingStream<Data, Error> { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            continuation.finish()
        }
        let writer = try AppleImageLoadWriter(cli: cli, environment: [:])
        let moved = try await ArchivePump.run(from: ByteStreamArchiveReader(bytes: bytes), to: writer)
        let out = try Data(contentsOf: URL(fileURLWithPath: folder + "/out"))
        #expect(moved == Int64(chunks.map(\.count).reduce(0, +)))
        #expect(out == chunks.reduce(Data(), +))
    }

    @Test func loaderFailureCarriesTheCLIError() async throws {
        let (cli, folder) = try fakeCLI("cat > /dev/null; echo 'Error: invalid archive' >&2; exit 1")
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let bytes = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data("x".utf8))
            continuation.finish()
        }
        let writer = try AppleImageLoadWriter(cli: cli, environment: [:])
        await #expect(throws: MigrationCopyError.self) {
            try await ArchivePump.run(from: ByteStreamArchiveReader(bytes: bytes), to: writer)
        }
    }

    @Test func readerEndsAfterCancel() async throws {
        let bytes = AsyncThrowingStream<Data, Error> { continuation in
            continuation.yield(Data("a".utf8))
        }
        let reader = ByteStreamArchiveReader(bytes: bytes)
        #expect(try await reader.next() == Data("a".utf8))
        await reader.cancel()
        #expect(try await reader.next() == nil)
    }
}
