import Foundation
import Testing
@testable import AppCore
@testable import DockerKit

/// Daemon replies captured from Docker 29.6.2 on nettop (not experimental) and
/// Docker 28.5.2 `dockerd --experimental` without CRIU (spec 031).
private enum CheckpointReplies {
    static let disabled = "This experimental feature is disabled by default. Start the Docker daemon in experimental mode in order to enable it."
    static let startDisabled = "checkpoint is only supported in experimental mode"
    static let noCRIU = #"Cannot checkpoint container ckpt-counter: runc did not terminate successfully: exit status 1: CRIU version check failed: exec: "criu": executable file not found in $PATH path= /var/run/docker/containerd/daemon/io.containerd.runtime.v2.task/moby/4c4d/criu-dump.log: unknown"#
    static let criuDumpFailed = "Cannot checkpoint container web: runc did not terminate successfully: exit status 1: criu failed: type NOTIFY errno 0 path= /run/criu-dump.log: unknown"
    static let badName = "Invalid checkpoint ID (.bad name), only [a-zA-Z0-9][a-zA-Z0-9_.-] are allowed"
    static let missing = "checkpoint nope does not exist for container ckpt-counter"
    static let notRunning = "Cannot checkpoint container web: container web is not running"
}

@Suite struct CheckpointSupportTests {
    @Test func appleHostIsUnsupportedWithoutProbe() {
        #expect(!CheckpointSupport.needsProbe(hostSupports: false, experimentalBuild: true))
        #expect(CheckpointSupport.decide(hostSupports: false, experimentalBuild: true, probeStatus: 404) == .unsupportedHost)
    }

    @Test func nonExperimentalDaemonNeedsNoProbe() {
        #expect(!CheckpointSupport.needsProbe(hostSupports: true, experimentalBuild: false))
        #expect(CheckpointSupport.decide(hostSupports: true, experimentalBuild: false, probeStatus: nil) == .notExperimental)
        #expect(CheckpointSupport.decide(hostSupports: true, experimentalBuild: nil, probeStatus: nil) == .unknown)
    }

    @Test(arguments: [
        (200, CheckpointSupport.supported),
        (404, .supported),
        (501, .notExperimental),
        (500, .unknown)
    ])
    func experimentalDaemonUsesProbe(status: Int, expected: CheckpointSupport) {
        #expect(CheckpointSupport.needsProbe(hostSupports: true, experimentalBuild: true))
        #expect(CheckpointSupport.decide(hostSupports: true, experimentalBuild: true, probeStatus: status) == expected)
        #expect(CheckpointSupport.decide(hostSupports: true, experimentalBuild: true, probeStatus: nil) == .unknown)
    }

    @Test func capabilitiesGateCheckpoints() {
        #expect(HostCapabilities.docker.checkpoints)
        #expect(!HostCapabilities.appleContainer.checkpoints)
    }
}

@Suite struct ContainerCheckpointsTests {
    @Test(arguments: ["c1", "before-upgrade", "A.b_c-9", "0"])
    func validNames(_ name: String) {
        #expect(ContainerCheckpoints.isValidName(name))
        #expect(ContainerCheckpoints.nameProblem(name, existing: []) == nil)
    }

    @Test(arguments: [".bad", "-x", "_x", "has space", "ümlaut", "a/b", "a:b"])
    func invalidNames(_ name: String) {
        #expect(!ContainerCheckpoints.isValidName(name))
        #expect(ContainerCheckpoints.nameProblem(name, existing: []) == .invalid)
    }

    @Test func emptyAndUsedNames() {
        let existing = [ContainerCheckpoint(name: "c1")]
        #expect(ContainerCheckpoints.nameProblem("", existing: existing) == .empty)
        #expect(ContainerCheckpoints.nameProblem("c1", existing: existing) == .inUse)
        #expect(ContainerCheckpoints.nameProblem("c2", existing: existing) == nil)
        for problem in [ContainerCheckpoints.NameProblem.empty, .invalid, .inUse] {
            #expect(!problem.message.isEmpty)
        }
    }

    @Test func defaultNameIsValidAndFree() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_796_306_700) // 2026-12-03 14:05 UTC
        let name = ContainerCheckpoints.defaultName(at: date, timeZone: utc)
        #expect(name == "checkpoint-20261203-1405")
        #expect(ContainerCheckpoints.isValidName(name))
        let taken = [ContainerCheckpoint(name: name), ContainerCheckpoint(name: name + "-2")]
        #expect(ContainerCheckpoints.defaultName(at: date, existing: taken, timeZone: utc) == name + "-3")
    }

    @Test(arguments: [
        (501, CheckpointReplies.disabled, ContainerCheckpoints.Failure.notExperimental),
        (400, CheckpointReplies.startDisabled, .notExperimental),
        (500, CheckpointReplies.noCRIU, .criuMissing),
        (500, CheckpointReplies.criuDumpFailed, .criuFailed),
        (500, CheckpointReplies.notRunning, .containerNotRunning),
        (500, CheckpointReplies.badName, .other),
        (500, CheckpointReplies.missing, .other)
    ])
    func failuresFromRealReplies(status: Int, message: String, expected: ContainerCheckpoints.Failure) {
        let error = DockerError.apiError(status: status, message: message)
        #expect(ContainerCheckpoints.failure(for: error) == expected)
        #expect(ContainerCheckpoints.daemonMessage(of: error) == message)
        #expect((expected.explanation == nil) == (expected == .other))
    }

    @Test func nonAPIErrorIsOther() {
        #expect(ContainerCheckpoints.failure(for: DockerError.streamClosed) == .other)
    }
}

@MainActor
@Suite struct HostSessionCheckpointTests {
    private func session(
        host: DockerHost = DockerHost(name: "Local", kind: .local),
        info: String,
        configure: (MockTransport) -> Void = { _ in }
    ) async -> (HostSession, MockTransport) {
        let transport = MockTransport()
        transport.on(.get, "/version", json: Fixtures.version)
        transport.on(.get, "/info", json: info)
        configure(transport)
        let client = DockerClient(transport: transport)
        let version = try! await client.negotiate()
        let session = HostSession(host: host)
        session._setConnectedClientForTesting(client, version: version)
        return (session, transport)
    }

    private func probes(_ transport: MockTransport) -> Int {
        transport.executed.filter { $0.path.hasSuffix("/containers/gantry-checkpoint-probe/checkpoints") }.count
    }

    @Test func nonExperimentalDaemonSendsNoProbe() async {
        let (session, transport) = await session(info: #"{"ExperimentalBuild":false}"#)
        await session.refreshAll()
        #expect(session.checkpointSupport == .notExperimental)
        #expect(probes(transport) == 0)
    }

    @Test func experimentalDaemonProbesOnce() async {
        let (session, transport) = await session(info: #"{"ExperimentalBuild":true}"#) { t in
            t.on(.get, "/containers/gantry-checkpoint-probe/checkpoints", status: 404,
                 json: #"{"message":"No such container: gantry-checkpoint-probe"}"#)
        }
        await session.refreshAll()
        #expect(session.checkpointSupport == .supported)
        await session.refreshAll()
        #expect(probes(transport) == 1)
    }

    @Test func createListRestoreDelete() async throws {
        let (session, transport) = await session(info: #"{"ExperimentalBuild":true}"#) { t in
            t.on(.get, "/containers/web/checkpoints", json: #"[{"Name":"c1"}]"#)
            t.on(.post, "/containers/web/checkpoints", status: 201, json: "")
            t.on(.delete, "/containers/web/checkpoints/c1", status: 204, json: "")
            t.on(.post, "/containers/web/start", status: 204, json: "")
            t.on(.get, "/containers/json", json: Fixtures.containers([("web", "exited")]))
        }
        #expect(try await session.checkpoints(containerID: "web") == [ContainerCheckpoint(name: "c1")])
        try await session.createCheckpoint(containerID: "web", name: "c2", leaveRunning: true)
        let create = try #require(transport.executed.last { $0.method == .post && $0.path.hasSuffix("/checkpoints") })
        let sent = try JSONDecoder().decode(CheckpointCreateRequest.self, from: try #require(create.body))
        #expect(sent == CheckpointCreateRequest(checkpointID: "c2", exit: false))
        #expect(session.containers.first?.id == "web")
        try await session.restoreCheckpoint(containerID: "web", name: "c1")
        let start = try #require(transport.executed.last { $0.path.hasSuffix("/containers/web/start") })
        #expect(start.query == [URLQueryItem(name: "checkpoint", value: "c1")])
        try await session.deleteCheckpoint(containerID: "web", name: "c1")
        #expect(transport.executed.last?.method == .delete)
    }

    @Test func disabledReplyHidesTheFeature() async {
        let (session, _) = await session(info: #"{"ExperimentalBuild":true}"#) { t in
            t.on(.get, "/containers/web/checkpoints", status: 501,
                 json: #"{"message":"\#(CheckpointReplies.disabled)"}"#)
        }
        session.checkpointSupport = .supported
        await #expect(throws: DockerError.self) { try await session.checkpoints(containerID: "web") }
        #expect(session.checkpointSupport == .notExperimental)
    }

    @Test func appleHostIsUnsupported() async {
        let host = DockerHost(name: "Apple", kind: .appleContainer)
        let (session, transport) = await session(host: host, info: #"{"ExperimentalBuild":true}"#)
        await session.refreshCheckpointSupport()
        #expect(session.checkpointSupport == .unsupportedHost)
        #expect(probes(transport) == 0)
    }
}
