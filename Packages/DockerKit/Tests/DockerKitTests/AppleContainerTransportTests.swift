import Foundation
import Testing
@testable import DockerKit

// MARK: - Scripted CLI runner

/// Test double for the `container` CLI: returns scripted results matched by
/// argument prefix and records every invocation for argv assertions.
private final class ScriptedCLIRunner: AppleContainerCLIRunning, @unchecked Sendable {
    struct Stub {
        var prefix: [String]
        var result: AppleCLIResult
    }

    private let lock = NSLock()
    private var stubs: [Stub] = []
    private(set) var calls: [[String]] = []
    private(set) var environments: [[String: String]] = []
    var streamChunks: [Data] = []
    var streamError: Error?
    var interactiveFactory: (@Sendable ([String], Bool) -> any AppleCLIInteractiveProcess)?

    func stub(_ prefix: [String], stdout: String = "", stderr: String = "", exitCode: Int = 0) {
        lock.lock(); defer { lock.unlock() }
        stubs.append(Stub(prefix: prefix, result: AppleCLIResult(
            exitCode: exitCode, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8)
        )))
    }

    func recordedCalls() -> [[String]] {
        lock.lock(); defer { lock.unlock() }
        return calls
    }

    func run(_ arguments: [String]) async throws -> AppleCLIResult {
        lock.withLock {
            calls.append(arguments)
            // Later stubs win, so tests can override earlier setup.
            for stub in stubs.reversed() where arguments.starts(with: stub.prefix) {
                return stub.result
            }
            return AppleCLIResult(
                exitCode: 64,
                stdout: Data(),
                stderr: Data("Error: unstubbed invocation: \(arguments.joined(separator: " "))".utf8)
            )
        }
    }

    func run(_ arguments: [String], environment: [String: String]) async throws -> AppleCLIResult {
        lock.withLock { environments.append(environment) }
        return try await run(arguments)
    }

    func recordedEnvironments() -> [[String: String]] {
        lock.lock(); defer { lock.unlock() }
        return environments
    }

    func stream(_ arguments: [String]) -> AsyncThrowingStream<Data, Error> {
        lock.lock()
        calls.append(arguments)
        let chunks = streamChunks
        let error = streamError
        lock.unlock()
        return AsyncThrowingStream { continuation in
            for chunk in chunks { continuation.yield(chunk) }
            if let error {
                continuation.finish(throwing: error)
            } else {
                continuation.finish()
            }
        }
    }

    func interactive(_ arguments: [String], tty: Bool) throws -> any AppleCLIInteractiveProcess {
        lock.lock()
        calls.append(arguments)
        let factory = interactiveFactory
        lock.unlock()
        guard let factory else {
            throw DockerError.connectionFailed("no interactive factory stubbed")
        }
        return factory(arguments, tty)
    }
}

/// Scripted interactive process: replays chunks, records writes/resizes.
/// With `holdExit: true` the process "stays running" until `releaseExit()`,
/// so tests can interact with it before the transport marks it finished.
private final class ScriptedInteractiveProcess: AppleCLIInteractiveProcess, @unchecked Sendable {
    let output: AsyncStream<AppleCLIOutputChunk>
    let exitCode: Int
    private let lock = NSLock()
    private(set) var written: [Data] = []
    private(set) var resizes: [(Int, Int)] = []
    private let exitGate: AsyncStream<Void>
    private let exitGateContinuation: AsyncStream<Void>.Continuation

    init(chunks: [AppleCLIOutputChunk], exitCode: Int = 0, holdExit: Bool = false) {
        self.exitCode = exitCode
        let (stream, continuation) = AsyncStream<AppleCLIOutputChunk>.makeStream()
        output = stream
        for chunk in chunks { continuation.yield(chunk) }
        continuation.finish()

        (exitGate, exitGateContinuation) = AsyncStream<Void>.makeStream()
        if !holdExit { exitGateContinuation.finish() }
    }

    func releaseExit() {
        exitGateContinuation.finish()
    }

    func write(_ data: Data) async throws {
        lock.withLock { written.append(data) }
    }

    private(set) var stdinClosed = false
    func closeStdin() async {
        lock.withLock { stdinClosed = true }
    }

    func resize(columns: Int, rows: Int) {
        lock.withLock { resizes.append((columns, rows)) }
    }

    func waitForExit() async -> Int {
        for await _ in exitGate {}
        return exitCode
    }

    func close() async {}
}

private let statusRunningJSON = """
{"apiServerVersion":"container-apiserver version 0.12.3 (build: release, commit: unspeci)","status":"running","apiServerAppName":"container-apiserver"}
"""

private let smokeInspectJSON = """
[{"status":"running","startedDate":802450114.5,"networks":[{"ipv4Address":"192.168.64.2/24","hostname":"gantry-smoke","network":"default"}],"configuration":{"id":"gantry-smoke","image":{"reference":"docker.io/library/alpine:latest","descriptor":{"digest":"sha256:5b10","size":1,"mediaType":"x"}},"labels":{},"publishedPorts":[],"initProcess":{"terminal":false,"executable":"sleep","arguments":["600"],"environment":[],"workingDirectory":"/"},"mounts":[],"resources":{"cpus":4,"memoryInBytes":1073741824},"networks":[{"network":"default"}]}}]
"""

/// A connected client/runner pair: negotiate() already performed.
private func makeConnectedClient() async throws -> (DockerClient, ScriptedCLIRunner) {
    let runner = ScriptedCLIRunner()
    runner.stub(["system", "status"], stdout: statusRunningJSON)
    let client = DockerClient(transport: AppleContainerTransport(runner: runner))
    let version = try await client.negotiate()
    #expect(version.version == "0.12.3")
    #expect(version.platformName == "apple/container")
    return (client, runner)
}

// MARK: - Handshake

@Test func appleTransportNegotiateAndPing() async throws {
    let (client, runner) = try await makeConnectedClient()
    try await client.ping()
    #expect(runner.recordedCalls().allSatisfy { $0.starts(with: ["system", "status"]) })
}

@Test func appleTransportStartsStoppedServicesOnConnect() async throws {
    let runner = ScriptedCLIRunner()
    // First status: stopped. After a `system start`, status flips to running.
    runner.stub(["system", "status"], stdout: #"{"status":"stopped","apiServerVersion":""}"#)
    runner.stub(["system", "start"])
    let client = DockerClient(transport: AppleContainerTransport(runner: runner))

    // The transport re-reads status after starting; restub before that read
    // is impossible with a static script, so flip the stub inside `system
    // start` handling: stub order means the LAST matching stub wins — add the
    // running stub after the call happens. Instead, exercise the failure path
    // here (services stay down) and the success path implicitly in
    // `makeConnectedClient` (already running, no start needed).
    await #expect(throws: Error.self) {
        try await client.negotiate()
    }
    let calls = runner.recordedCalls()
    // 1.0 would block on the interactive kernel prompt with stdin closed, so
    // the transport must start with --disable-kernel-install.
    #expect(calls.contains(["system", "start", "--disable-kernel-install"]))
}

// MARK: - Containers

@Test func appleTransportListsContainers() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["list"], stdout: smokeInspectJSON)
    let containers = try await client.listContainers(all: true)
    #expect(containers.map(\.id) == ["gantry-smoke"])
    #expect(runner.recordedCalls().contains(["list", "--all", "--format", "json"]))
}

@Test func appleTransportContainerLifecycleArgv() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["start"])
    runner.stub(["stop"])
    runner.stub(["kill"])
    runner.stub(["delete"])

    try await client.startContainer(id: "c1")
    try await client.stopContainer(id: "c1", timeout: 10)
    try await client.restartContainer(id: "c1")
    try await client.killContainer(id: "c1", signal: "SIGTERM")
    try await client.removeContainer(id: "c1", force: true)

    let calls = runner.recordedCalls()
    #expect(calls.contains(["start", "c1"]))
    #expect(calls.contains(["stop", "--time", "10", "c1"]))
    // restart = stop + start
    #expect(calls.contains(["stop", "c1"]))
    #expect(calls.filter { $0 == ["start", "c1"] }.count == 2)
    #expect(calls.contains(["kill", "--signal", "SIGTERM", "c1"]))
    #expect(calls.contains(["delete", "--force", "c1"]))
}

@Test func appleTransportInspectContainer() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["inspect", "gantry-smoke"], stdout: smokeInspectJSON)
    let details = try await client.inspectContainer(id: "gantry-smoke")
    #expect(details.displayName == "gantry-smoke")
    #expect(details.state.running)
}

@Test func appleTransportUnsupportedEndpointsThrow501() async throws {
    let (client, _) = try await makeConnectedClient()

    for operation: (DockerClient) async throws -> Void in [
        { try await $0.pauseContainer(id: "c") },
        { try await $0.unpauseContainer(id: "c") },
        { try await $0.renameContainer(id: "c", to: "x") },
        { try await $0.updateRestartPolicy(id: "c", policy: "always") },
        { _ = try await $0.imageHistory(id: "i") },
        { try await $0.connectContainer(networkID: "n", containerID: "c") },
        { _ = try await $0.pruneBuildCache() },
        { _ = try await $0.containerChanges(id: "c") },
        { _ = try await $0.listCheckpoints(containerID: "c") },
        { try await $0.createCheckpoint(containerID: "c", name: "c1") },
        { try await $0.deleteCheckpoint(containerID: "c", name: "c1") },
        { try await $0.startContainer(id: "c", fromCheckpoint: "c1") }
    ] {
        do {
            try await operation(client)
            Issue.record("expected an unsupported-operation error")
        } catch let DockerError.apiError(status, message) {
            #expect(status == 501)
            #expect(message.contains(AppleContainerTransport.unsupportedMessage))
        }
    }
}

@Test func appleTransportUploadArchiveStreamsTarOverExec() async throws {
    let (client, runner) = try await makeConnectedClient()
    let process = ScriptedInteractiveProcess(chunks: [], exitCode: 0)
    runner.interactiveFactory = { _, _ in process }

    let tar = TarWriter.singleFile(name: "hello.txt", contents: Data("hi".utf8))
    try await client.uploadArchive(containerID: "c", path: "/root", tar: tar)

    // The CLI was invoked as a stdin-fed tar extraction into the target path.
    let execCall = runner.recordedCalls().first { $0.contains("tar") }
    #expect(execCall == ["exec", "--interactive", "c", "tar", "-xpf", "-", "-C", "/root"])
    // The whole archive was written to the child's stdin, then EOF sent.
    #expect(process.written.reduce(Data(), +) == tar)
    #expect(process.stdinClosed)
}

@Test func appleTransportUploadArchiveSurfacesTarFailure() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.interactiveFactory = { _, _ in ScriptedInteractiveProcess(chunks: [], exitCode: 2) }

    do {
        try await client.uploadArchive(containerID: "c", path: "/root", tar: Data())
        Issue.record("expected a failure when tar exits non-zero")
    } catch let DockerError.apiError(status, message) {
        #expect(status == 500)
        #expect(message.contains("tar"))
    }
}

@Test func appleTransportNotFoundMapsTo404() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["start", "ghost"], stderr: "Error: get failed: container ghost not found", exitCode: 1)
    do {
        try await client.startContainer(id: "ghost")
        Issue.record("expected a 404")
    } catch let DockerError.apiError(status, message) {
        #expect(status == 404)
        #expect(message.contains("ghost not found"))
        #expect(!message.hasPrefix("Error:"))
    }
}

@Test func appleTransportCreateContainerBuildsArgv() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "fetching...\nweb-1\n")

    let config = ContainerCreateRequest(
        image: "nginx:latest",
        cmd: ["nginx", "-g", "daemon off;"],
        env: ["MODE=prod"],
        ports: ["80/tcp": "8080"],
        binds: ["/tmp/data:/data"],
        restartPolicy: "no",
        tty: true,
        labels: ["app": "web"],
        autoRemove: false,
        name: "web-1"
    )
    let id = try await client.createContainer(config: config, name: "web-1")
    #expect(id == "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    #expect(create.contains("--name") && create.contains("web-1"))
    #expect(create.contains("--env") && create.contains("MODE=prod"))
    #expect(create.contains("--label") && create.contains("app=web"))
    #expect(create.contains("--tty"))
    #expect(create.contains("--publish") && create.contains("8080:80/tcp"))
    #expect(create.contains("--volume") && create.contains("/tmp/data:/data"))
    // image followed by the command
    let imageIndex = try #require(create.firstIndex(of: "nginx:latest"))
    #expect(Array(create[(imageIndex + 1)...]) == ["nginx", "-g", "daemon off;"])
}

@Test func appleTransportCreateContainerKeepsSecretValuesOutOfArgv() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "db-1\n")
    let secret = "s3cr3t-Value with space"
    var config = ContainerCreateRequest(
        image: "postgres",
        env: ["MODE=prod", "POSTGRES_PASSWORD=\(secret)"],
        labels: [SecretEnvLabel.key: "POSTGRES_PASSWORD:db-password"],
        name: "db-1"
    )
    config.appleOptions = .init(secretEnvKeys: ["POSTGRES_PASSWORD"])
    _ = try await client.createContainer(config: config, name: "db-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    #expect(!create.joined(separator: " ").contains(secret))
    let envIndex = try #require(create.lastIndex(of: "--env"))
    #expect(create[envIndex + 1] == "POSTGRES_PASSWORD")
    #expect(create.contains("MODE=prod"))
    #expect(runner.recordedEnvironments() == [["POSTGRES_PASSWORD": secret]])
}

@Test func appleTransportRejectsSecretInReservedVariable() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "x\n")
    var config = ContainerCreateRequest(image: "alpine", env: ["HOME=hidden-value"], name: "x")
    config.appleOptions = .init(secretEnvKeys: ["HOME"])
    await #expect(throws: DockerError.self) {
        _ = try await client.createContainer(config: config, name: "x")
    }
    #expect(runner.recordedCalls().allSatisfy { $0.first != "create" })
}

@Test func appleTransportCreateContainerPassesUserAndInteractive() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "web-1\n")

    var config = ContainerCreateRequest(image: "alpine", name: "web-1")
    config.user = "1000:1000"
    config.openStdin = true
    _ = try await client.createContainer(config: config, name: "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let userIndex = try #require(create.firstIndex(of: "--user"))
    #expect(create[userIndex + 1] == "1000:1000")
    #expect(create.contains("--interactive"))
}

@Test func appleTransportCreateContainerMapsDomainToDNSDomain() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "web-1\n")

    let config = ContainerCreateRequest(
        image: "nginx:latest",
        domainname: "test",
        name: "web-1"
    )
    _ = try await client.createContainer(config: config, name: "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let idx = try #require(create.firstIndex(of: "--dns-domain"))
    #expect(create[idx + 1] == "test")
}

@Test func appleTransportCreateContainerMapsKernelOptions() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "web-1\n")

    let config = ContainerCreateRequest(
        image: "nginx:latest",
        appleOptions: .init(
            kernel: "/kernels/custom-bzImage",
            kernelArgs: ["lsm=lockdown,capability,bpf", "oops=continue"]
        ),
        name: "web-1"
    )
    _ = try await client.createContainer(config: config, name: "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let kernelIndex = try #require(create.firstIndex(of: "--kernel"))
    #expect(create[kernelIndex + 1] == "/kernels/custom-bzImage")
    // `--kernel-arg` is repeatable and order matters: the CLI appends the
    // arguments to the command line in the order they are given.
    let args = zip(create, create.dropFirst())
        .filter { $0.0 == "--kernel-arg" }
        .map(\.1)
    #expect(args == ["lsm=lockdown,capability,bpf", "oops=continue"])
}

@Test func appleTransportCreateContainerOmitsEmptyKernelOptions() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "web-1\n")

    // An options object with nothing set must not leak an empty flag.
    let config = ContainerCreateRequest(
        image: "nginx:latest",
        appleOptions: .init(kernel: "", kernelArgs: [""]),
        name: "web-1"
    )
    _ = try await client.createContainer(config: config, name: "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    #expect(!create.contains("--kernel"))
    #expect(!create.contains("--kernel-arg"))
}

@Test func appleTransportCreateContainerEscapesLabelValuesWithEquals() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "web-1\n")

    let config = ContainerCreateRequest(
        image: "nginx:latest",
        labels: ["origin": "a=b", "com.docker.compose.project": "shop"],
        name: "web-1"
    )
    _ = try await client.createContainer(config: config, name: "web-1")

    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    #expect(create.contains("origin=a%3Db"))
    #expect(create.contains("com.docker.compose.project=shop"))
    #expect(create.contains("\(AppleLabelEscaping.markerKey)=\(AppleLabelEscaping.markerValue)"))
    #expect(!create.contains("origin=a=b"))
}

@Test func appleTransportVolumeAndNetworkLabelsAreNotEscaped() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["volume", "create"])
    runner.stub(["volume", "inspect", "data"], stdout: "[]")
    runner.stub(["network", "create"])

    _ = try await client.createVolume(name: "data", driver: "local", labels: ["origin": "a=b"])
    _ = try await client.createNetwork(name: "backend", driver: "bridge", labels: ["origin": "a=b"])
    #expect(runner.recordedCalls().contains(["volume", "create", "--label", "origin=a=b", "data"]))
    #expect(runner.recordedCalls().contains(["network", "create", "--label", "origin=a=b", "backend"]))
}

@Test func appleOptionsRoundTripThroughLabels() {
    // Recreate rebuilds its request from labels, since inspect reports no
    // kernel fields at all — so what is stamped has to come back verbatim.
    let options = ContainerCreateRequest.AppleOptions(
        kernel: "/kernels/custom-bzImage",
        kernelArgs: ["lsm=lockdown,capability,bpf", #"foo="a b""#, "pct=100%", "literal=%3D"]
    )
    let restored = ContainerCreateRequest.AppleOptions(labels: options.labels)
    #expect(restored == options)
    // apple/container rejects a label whose value contains `=`, so none may
    // survive the escaping — see AppleOptions.escape(_:).
    #expect(options.labels.values.allSatisfy { !$0.contains("=") })
}

@Test func appleOptionsFromLabelsWithoutMarkersAreEmpty() {
    let restored = ContainerCreateRequest.AppleOptions(labels: ["app": "web"])
    #expect(restored.isEmpty)
    #expect(restored.kernel == nil)
    #expect(restored.kernelArgs.isEmpty)
}

@Test func appleTransportBuildImageArgv() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["build"], stdout: "step 1/3\n", stderr: "")

    let spec = ImageBuildSpec(
        contextPath: "/tmp/myproj/api",
        dockerfile: "Dockerfile.prod",
        tag: "myproj-api:latest",
        buildArgs: ["VERSION": "1.2"],
        target: "runtime",
        labels: ["com.docker.compose.project": "myproj"],
        noCache: true
    )
    _ = try await client.buildImage(spec)

    let build = try #require(runner.recordedCalls().first { $0.first == "build" })
    #expect(build.contains("--tag") && build.contains("myproj-api:latest"))
    // A relative Dockerfile is resolved against the context, not the process directory.
    #expect(build.contains("--file") && build.contains("/tmp/myproj/api/Dockerfile.prod"))
    #expect(build.contains("--build-arg") && build.contains("VERSION=1.2"))
    #expect(build.contains("--target") && build.contains("runtime"))
    #expect(build.contains("--label") && build.contains("com.docker.compose.project=myproj"))
    #expect(build.contains("--no-cache"))
    // The context directory is the trailing positional argument.
    #expect(build.last == "/tmp/myproj/api")
}

@Test func appleBuildKeepsAnAbsoluteDockerfile() {
    #expect(AppleContainerTransport.dockerfilePath("/src/Dockerfile", context: "/ctx") == "/src/Dockerfile")
    #expect(AppleContainerTransport.dockerfilePath("docker/Dockerfile", context: "/ctx") == "/ctx/docker/Dockerfile")
}

@Test func appleTransportCreateContainerRejectsRestartPolicy() async throws {
    let (client, _) = try await makeConnectedClient()
    let config = ContainerCreateRequest(image: "alpine", restartPolicy: "always")
    do {
        _ = try await client.createContainer(config: config, name: nil)
        Issue.record("expected a 501 for restart policies")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 501)
    }
}

@Test func appleTransportTopRunsPSInContainer() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(
        ["exec", "c1"],
        stdout: "PID   USER     TIME  COMMAND\n    1 root      0:00 sleep 600\n"
    )
    let top = try await client.containerProcesses(id: "c1")
    #expect(top.titles == ["PID", "USER", "TIME", "COMMAND"])
    #expect(top.processes == [["1", "root", "0:00", "sleep 600"]])
    #expect(runner.recordedCalls().contains(["exec", "c1", "/bin/sh", "-c", "ps aux 2>/dev/null || ps"]))
}

// MARK: - Images

@Test func appleTransportImageDeleteResolvesDigest() async throws {
    let (client, runner) = try await makeConnectedClient()
    let imagesJSON = """
    [{"fullSize":"4,2 MB","reference":"docker.io/library/alpine:latest","descriptor":{"digest":"sha256:abc","size":1,"mediaType":"x"}}]
    """
    runner.stub(["image", "list"], stdout: imagesJSON)
    runner.stub(["image", "delete"])

    // The digest comes from a prior list (the UI flow), resolved lazily here.
    try await client.removeImage(id: "sha256:abc", force: true)
    #expect(runner.recordedCalls().contains(
        ["image", "delete", "--force", "docker.io/library/alpine:latest"]
    ))
}

@Test func appleTransportImagePruneVariants() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["image", "prune"], stdout: "sha256:dead\n")

    let dangling = try await client.pruneImages(dangling: true)
    #expect(dangling.deletedCount == 1)
    #expect(runner.recordedCalls().contains(["image", "prune"]))

    _ = try await client.pruneImages(dangling: false)
    #expect(runner.recordedCalls().contains(["image", "prune", "--all"]))
}

@Test func appleTransportTagImage() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["image", "tag"])
    try await client.tagImage(id: "alpine:latest", repo: "mine/alpine", tag: "v1")
    #expect(runner.recordedCalls().contains(["image", "tag", "alpine:latest", "mine/alpine:v1"]))
}

// MARK: - Volumes & networks

@Test func appleTransportVolumeLifecycle() async throws {
    let (client, runner) = try await makeConnectedClient()
    let volumeJSON = """
    [{"name":"data","driver":"local","createdAt":"2026-06-06T14:54:52Z","labels":{},"source":"/x/volume.img","sizeInBytes":1024}]
    """
    runner.stub(["volume", "create"])
    runner.stub(["volume", "inspect", "data"], stdout: volumeJSON)
    runner.stub(["volume", "delete"])
    runner.stub(["volume", "list"], stdout: volumeJSON)
    runner.stub(["volume", "prune"], stdout: "old-vol\n")

    let created = try await client.createVolume(name: "data", driver: "local", labels: ["k": "v"])
    #expect(created.name == "data")
    #expect(runner.recordedCalls().contains(["volume", "create", "--label", "k=v", "data"]))

    let listed = try await client.listVolumes()
    #expect(listed.map(\.name) == ["data"])

    try await client.removeVolume(name: "data")
    #expect(runner.recordedCalls().contains(["volume", "delete", "data"]))

    let pruned = try await client.pruneVolumes()
    #expect(pruned.deletedCount == 1)
}

@Test func appleTransportNetworkLifecycle() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["network", "create"])
    runner.stub(["network", "delete"])
    runner.stub(["network", "list"], stdout: "[]")
    runner.stub(["network", "prune"], stdout: "")

    let id = try await client.createNetwork(name: "backend", driver: "bridge", labels: [:])
    #expect(id == "backend")
    #expect(runner.recordedCalls().contains(["network", "create", "backend"]))

    try await client.removeNetwork(id: "backend")
    #expect(runner.recordedCalls().contains(["network", "delete", "backend"]))

    _ = try await client.pruneNetworks()
    #expect(runner.recordedCalls().contains(["network", "prune"]))
}

// MARK: - Stats

@Test func appleTransportStatsOnceAndDeltas() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(
        ["stats"],
        stdout: #"[{"id":"c1","memoryUsageBytes":1000,"memoryLimitBytes":2000,"cpuUsageUsec":5000,"numProcesses":2,"networkRxBytes":1,"networkTxBytes":2,"blockReadBytes":3,"blockWriteBytes":4}]"#
    )

    let first = try await client.containerStatsOnce(id: "c1")
    #expect(first.memoryUsageBytes == 1000)
    #expect(first.pids == 2)
    #expect(first.cpuPercent == 0)  // no baseline yet

    // The second sample carries precpu from the first; with an unchanged CPU
    // counter the percent stays zero (and is finite, not NaN).
    let second = try await client.containerStatsOnce(id: "c1")
    #expect(second.cpuPercent == 0)
    #expect(second.cpuTotalUsage == 5_000_000)
}

@Test func appleTransportStatsUnknownContainer404() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["stats"], stdout: "[]")
    do {
        _ = try await client.containerStatsOnce(id: "ghost")
        Issue.record("expected 404")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 404)
    }
}

// MARK: - Logs

@Test func appleTransportLogsAreFramedForNonTTY() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["inspect", "gantry-smoke"], stdout: smokeInspectJSON)
    runner.streamChunks = [Data("line one\nline two\n".utf8)]

    let stream = try await client.containerLogs(
        id: "gantry-smoke", tty: false, follow: true, tail: 100
    )
    var lines: [String] = []
    for try await entry in stream {
        lines.append(entry.text)
    }
    #expect(lines == ["line one", "line two"])
    #expect(runner.recordedCalls().contains(["logs", "-n", "100", "--follow", "gantry-smoke"]))
}

// MARK: - Events

@Test func appleTransportEventsUnsupported() async throws {
    let (client, _) = try await makeConnectedClient()
    do {
        _ = try await client.events()
        Issue.record("expected events to be unsupported")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 501)
    }
}

// MARK: - Pull

@Test func appleTransportPullTranslatesProgress() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.streamChunks = [
        Data("[1/2] Fetching image [0s]\r[1/2] Fetching image 50% (...) [1s]\n".utf8),
        Data("[2/2] Unpacking image\n".utf8)
    ]

    let stream = try await client.pullImage(reference: "alpine:3.19")
    var statuses: [String] = []
    var sawPercent = false
    for try await progress in stream {
        statuses.append(progress.status)
        if progress.current == 50 { sawPercent = true }
    }
    #expect(statuses.first == "[1/2] Fetching image [0s]")
    #expect(statuses.last == "Pull complete")
    #expect(sawPercent)
    #expect(runner.recordedCalls().contains(
        ["image", "pull", "alpine:3.19", "--progress", "plain"]
    ))
}

@Test func appleTransportPullPassesPlatform() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.streamChunks = [Data("[1/2] Fetching image [0s]\n".utf8)]
    for try await _ in try await client.pullImage(reference: "alpine:3.22", platform: "linux/arm64") {}
    #expect(runner.recordedCalls().contains(
        ["image", "pull", "alpine:3.22", "--progress", "plain", "--platform", "linux/arm64"]
    ))
}

@Test func appleTransportPullFailureSurfacesAsError() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.streamError = DockerError.apiError(status: 500, message: "manifest unknown")

    let stream = try await client.pullImage(reference: "ghost:404")
    do {
        for try await _ in stream {}
        Issue.record("expected the pull stream to throw")
    } catch let DockerError.apiError(_, message) {
        #expect(message.contains("manifest unknown"))
    }
}

// MARK: - Exec

@Test func appleTransportExecFlow() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.interactiveFactory = { _, tty in
        ScriptedInteractiveProcess(
            chunks: tty
                ? [.stdout(Data("shell$ ".utf8))]
                : [.stdout(Data("out\n".utf8)), .stderr(Data("err\n".utf8))],
            exitCode: 0
        )
    }

    // Non-TTY exec: output must arrive in Docker's multiplexed framing.
    let execID = try await client.createExec(
        containerID: "gantry-smoke", command: ["/bin/sh", "-c", "echo out; echo err >&2"], tty: false
    )
    let connection = try await client.startExecHijacked(execID: execID, tty: false)
    let output = try await DockerClient.collectExecLines(from: connection.bytes)
    #expect(output.stdout == "out")
    #expect(output.stderr == "err")

    let inspect = try await client.inspectExec(execID: execID)
    #expect(inspect.running == false)
    #expect(inspect.exitCode == 0)

    let execCall = try #require(runner.recordedCalls().first { $0.first == "exec" })
    #expect(execCall.starts(with: ["exec", "--interactive", "gantry-smoke"]))
    #expect(Array(execCall.suffix(3)) == ["/bin/sh", "-c", "echo out; echo err >&2"])
}

@Test func appleTransportExecTTYPassthroughAndResize() async throws {
    let (client, runner) = try await makeConnectedClient()
    // Hold the exit so the exec is still "running" while the test writes and
    // resizes (a finished exec drops its process and resize becomes a no-op).
    let process = ScriptedInteractiveProcess(chunks: [.stdout(Data("shell$ ".utf8))], holdExit: true)
    runner.interactiveFactory = { _, _ in process }

    let execID = try await client.createExec(
        containerID: "gantry-smoke", command: ["/bin/sh"], tty: true
    )
    let connection = try await client.startExecHijacked(execID: execID, tty: true)

    try await connection.write(Data("ls\n".utf8))
    #expect(process.written == [Data("ls\n".utf8)])

    try await client.resizeExec(execID: execID, width: 120, height: 40)
    #expect(process.resizes.contains { $0 == (120, 40) })

    process.releaseExit()
    var received = Data()
    for try await chunk in connection.bytes {
        received.append(chunk)
    }
    // TTY output is raw — no stdcopy headers.
    #expect(String(decoding: received, as: UTF8.self) == "shell$ ")

    let execCall = try #require(runner.recordedCalls().first { $0.first == "exec" })
    #expect(execCall.contains("--tty"))
}

@Test func appleTransportExecUnknownIDThrows() async throws {
    let (client, _) = try await makeConnectedClient()
    do {
        _ = try await client.startExecHijacked(execID: "ghost", tty: false)
        Issue.record("expected a 404 for the unknown exec id")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 404)
    }
    do {
        _ = try await client.inspectExec(execID: "ghost")
        Issue.record("expected a 404 for the unknown exec id")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 404)
    }
}

// MARK: - System df

@Test func appleTransportSystemDF() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(
        ["system", "df"],
        stdout: #"{"containers":{"active":1,"reclaimable":0,"sizeInBytes":100,"total":1},"images":{"active":1,"reclaimable":50,"sizeInBytes":200,"total":2},"volumes":{"active":0,"reclaimable":0,"sizeInBytes":0,"total":0}}"#
    )
    let usage = try await client.systemDF()
    #expect(usage.imagesCount == 2)
    #expect(usage.imagesSize == 200)
    #expect(usage.containersCount == 1)
    #expect(usage.containersSize == 100)
    #expect(runner.recordedCalls().contains(["system", "df", "--format", "json"]))
}

// MARK: - Info

@Test func appleTransportSystemInfo() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["list"], stdout: smokeInspectJSON)
    runner.stub(["image", "list"], stdout: "[]")
    let info = try await client.systemInfo()
    #expect(info.containers == 1)
    #expect(info.containersRunning == 1)
    #expect(info.serverVersion == "0.12.3")
    #expect(info.ncpu > 0)
    #expect(info.memTotal > 0)
}

// MARK: - CLI discovery

@Test func appleCLIDiscoveryHonorsOverrideAndEnv() {
    // Explicit override wins when it exists, fails hard when it does not.
    #expect(AppleContainerCLIDiscovery.discover(
        override: "/custom/container", environment: [:], fileExists: { $0 == "/custom/container" }
    ) == "/custom/container")
    #expect(AppleContainerCLIDiscovery.discover(
        override: "/missing/container", environment: [:], fileExists: { _ in false }
    ) == nil)

    // Environment variable comes next.
    #expect(AppleContainerCLIDiscovery.discover(
        environment: ["GANTRY_APPLE_CONTAINER_CLI": "/env/container"],
        fileExists: { $0 == "/env/container" }
    ) == "/env/container")

    // Standard locations last.
    #expect(AppleContainerCLIDiscovery.discover(
        environment: [:], fileExists: { $0 == "/usr/local/bin/container" }
    ) == "/usr/local/bin/container")
    #expect(AppleContainerCLIDiscovery.discover(environment: [:], fileExists: { _ in false }) == nil)
}

@Test func appleCLIErrorMapping() {
    let notFound = AppleContainerCLIError.fromStderr("Error: container x not found", exitCode: 1)
    if case let .apiError(status, message) = notFound {
        #expect(status == 404)
        #expect(message == "container x not found")
    } else {
        Issue.record("expected apiError")
    }

    let generic = AppleContainerCLIError.fromStderr("", exitCode: 7)
    if case let .apiError(status, message) = generic {
        #expect(status == 500)
        #expect(message.contains("status 7"))
    } else {
        Issue.record("expected apiError")
    }
}

// MARK: - apple/container 1.6

/// `system status --format json` as 1.4+ prints it: the version moved under
/// `server.version`.
private let statusRunning16JSON = """
{"client":{"appName":"container","build":"release","commit":"unspecified","version":"1.6.1"},\
"host":{"architecture":"arm64","cpus":8,"operatingSystem":"Version 27.2 (Build 26B123)"},\
"resources":{"containersRunning":0,"containersTotal":0,"images":2},\
"server":{"appName":"container-apiserver","build":"release","commit":"unspecified","version":"1.6.1"},\
"status":"running"}
"""

private func makeConnected16Client() async throws -> (DockerClient, ScriptedCLIRunner) {
    let runner = ScriptedCLIRunner()
    runner.stub(["system", "status"], stdout: statusRunning16JSON)
    let client = DockerClient(transport: AppleContainerTransport(runner: runner))
    let version = try await client.negotiate()
    #expect(version.version == "1.6.1")
    return (client, runner)
}

@Test func appleJSONReadsServerVersionFromBothStatusShapes() throws {
    let new = try #require(try AppleContainerJSON.decode(Data(statusRunning16JSON.utf8)) as? [String: Any])
    #expect(AppleContainerJSON.serverVersion(fromStatus: new) == "1.6.1")
    let old: [String: Any] = ["apiServerVersion": "container-apiserver version 1.2.0 (build: release)"]
    #expect(AppleContainerJSON.extractVersionNumber(from: AppleContainerJSON.serverVersion(fromStatus: old)) == "1.2.0")
}

@Test func appleJSONVersionComparison() {
    #expect(AppleContainerJSON.isVersion("1.6.1", atLeast: "1.6.0"))
    #expect(AppleContainerJSON.isVersion("1.10.0", atLeast: "1.6.0"))
    #expect(AppleContainerJSON.isVersion("1.6", atLeast: "1.6.0"))
    #expect(!AppleContainerJSON.isVersion("1.5.9", atLeast: "1.6.0"))
    #expect(!AppleContainerJSON.isVersion("0.12.3", atLeast: "1.0.0"))
}

@Test func appleTransportInfoReportsNewStatusServerVersion() async throws {
    let (client, runner) = try await makeConnected16Client()
    runner.stub(["list", "--all"], stdout: "[]")
    runner.stub(["image", "list"], stdout: "[]")
    let info = try await client.systemInfo()
    #expect(info.serverVersion == "1.6.1")
}

@Test func appleTransportCommitRunsCLIAndReturnsImageID() async throws {
    let (client, runner) = try await makeConnected16Client()
    runner.stub(["commit"], stdout: "docker.io/local/app:snap\n")
    runner.stub(["image", "inspect", "local/app:snap"], stdout: #"[{"id":"abc123","configuration":{},"variants":[]}]"#)
    let id = try await client.commitContainer(id: "web", repo: "local/app", tag: "snap", comment: "ignored")
    #expect(id == "sha256:abc123")
    #expect(runner.recordedCalls().contains(["commit", "web", "local/app:snap"]))
}

@Test func appleTransportCommitWithoutRepoIsRejected() async throws {
    let (client, runner) = try await makeConnected16Client()
    await #expect(throws: DockerError.self) {
        _ = try await client.commitContainer(id: "web", repo: "", tag: "")
    }
    #expect(!runner.recordedCalls().contains { $0.first == "commit" })
}

@Test func appleTransportCommitOnOldCLIIsUnsupported() async throws {
    let (client, runner) = try await makeConnectedClient()
    do {
        _ = try await client.commitContainer(id: "web", repo: "local/app", tag: "snap")
        Issue.record("expected an unsupported-operation error")
    } catch let DockerError.apiError(status, message) {
        #expect(status == 501)
        #expect(message.contains(AppleContainerTransport.commitMinimumVersion))
    }
    #expect(!runner.recordedCalls().contains { $0.first == "commit" })
}

@Test func appleTransportQualifiedAliasesFilter() {
    let aliases = AppleContainerTransport.qualifiedAliases(
        ["web", "web.example.test", "api.local", "web.example.test", "bad..name", "x,y.test", "a=b.test", ".lead"]
    )
    #expect(aliases == ["web.example.test", "api.local"])
}

private func aliasRequest(_ aliases: [String]) -> ContainerCreateRequest {
    ContainerCreateRequest(
        image: "alpine:latest",
        networkingConfig: .init(endpointsConfig: ["backend": .init(aliases: aliases)]),
        name: "svc"
    )
}

@Test func appleTransportCreatePassesQualifiedAliasesOn16() async throws {
    let (client, runner) = try await makeConnected16Client()
    runner.stub(["create"], stdout: "svc\n")
    _ = try await client.createContainer(config: aliasRequest(["svc", "svc.app.test"]), name: "svc")
    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let index = try #require(create.firstIndex(of: "--network"))
    #expect(create[index + 1] == "backend,alias=svc.app.test")
}

@Test func appleTransportCreateOmitsAliasesBefore16() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["create"], stdout: "svc\n")
    _ = try await client.createContainer(config: aliasRequest(["svc.app.test"]), name: "svc")
    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let index = try #require(create.firstIndex(of: "--network"))
    #expect(create[index + 1] == "backend")
}

@Test func appleArchiveEntryNameFollowsDocker() {
    #expect(AppleContainerTransport.archiveEntryName(for: "/etc/hosts") == "hosts")
    #expect(AppleContainerTransport.archiveEntryName(for: "/var/log/") == "log")
    #expect(AppleContainerTransport.archiveEntryName(for: "/") == "root")
    #expect(AppleContainerTransport.archiveEntryName(for: "relative/dir//") == "dir")
}

@Test func appleTransportArchiveDownloadUsesContainerCopy() async throws {
    let (client, runner) = try await makeConnected16Client()
    // The scripted copy succeeds without staging a file, so the transport
    // reports the path as missing instead of streaming an empty archive.
    runner.stub(["copy"])
    do {
        _ = try await client.downloadArchive(containerID: "web", path: "/etc/hosts")
        Issue.record("expected a missing-path error")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 404)
    }
    let copy = try #require(runner.recordedCalls().first { $0.first == "copy" })
    #expect(copy[1] == "web:/etc/hosts")
    #expect(copy[2].hasSuffix("/hosts"))
}

@Test func appleSubtreeAliasesNeedTheirExactAlias() {
    let noDomain = AppleContainerTransport.qualifiedAliases(
        [".gw.example.test", "gw.example.test", ".other.example.test", ".gw"]
    )
    #expect(noDomain == ["gw.example.test", ".gw.example.test"])
    let withDomain = AppleContainerTransport.qualifiedAliases(["web", ".gateway", "a,b"], hasDefaultDomain: true)
    #expect(withDomain == ["web", ".gateway"])
}

@Test func appleParsesDefaultDNSDomainFromProperties() {
    let set = "[build]\ncpus = 2\n\n[dns]\ndomain = \"test\"\n\n[kernel]\nbinaryPath = \"x\"\n"
    #expect(AppleContainerTransport.parseDNSDomain(fromProperties: set) == "test")
    let unset = "[dns]\n\n[kernel]\ndomain = \"nope\"\n"
    #expect(AppleContainerTransport.parseDNSDomain(fromProperties: unset).isEmpty)
}

@Test func appleTransportCreatePassesShortAliasesWithDefaultDomain() async throws {
    let (client, runner) = try await makeConnected16Client()
    runner.stub(["system", "property", "ls"], stdout: "[dns]\ndomain = \"test\"\n")
    runner.stub(["create"], stdout: "svc\n")
    _ = try await client.createContainer(config: aliasRequest(["svc", ".svc"]), name: "svc")
    let create = try #require(runner.recordedCalls().first { $0.first == "create" })
    let index = try #require(create.firstIndex(of: "--network"))
    #expect(create[index + 1] == "backend,alias=svc,alias=.svc")
}

// MARK: - Files and image platform

@Test func appleListDirectoryRefusesTheArchiveFallback() async throws {
    let (client, runner) = try await makeConnectedClient()
    #expect(!client.supportsArchiveListing)
    await #expect(throws: ExecListError.self) {
        try await client.listDirectory(containerID: "c1", path: "/")
    }
    do {
        _ = try await client.listDirectoryFallback(after: .shellUnavailable, containerID: "c1", path: "/")
        Issue.record("expected shellRequired")
    } catch ExecListError.shellRequired {
    }
    do {
        _ = try await client.listDirectoryFallback(after: .commandFailed(exitCode: 2), containerID: "c1", path: "/x")
        Issue.record("expected commandFailed")
    } catch ExecListError.commandFailed(let code) {
        #expect(code == 2)
    }
    #expect(!runner.recordedCalls().contains { $0.first == "copy" })
}

private let multiVariantImageJSON = """
[{"configuration":{"creationDate":"2026-06-02T15:21:29Z","descriptor":{"digest":"sha256:be26","mediaType":"application/vnd.oci.image.index.v1+json","size":9},"name":"docker.io/library/alpine:latest"},"id":"be26","variants":[{"platform":{"architecture":"amd64","os":"linux"},"size":10,"config":{"config":{"Env":["A=1"]}}},{"platform":{"architecture":"unknown","os":"unknown"},"size":1},{"platform":{"architecture":"arm64","os":"linux","variant":"v8"},"size":20,"config":{"config":{"Env":["B=2"],"WorkingDir":"/w"}}}]}]
"""

@Test func appleImagesListCarriesThePlatform() throws {
    let body = try AppleContainerJSON.imagesListBody(fromAppleList: Data(multiVariantImageJSON.utf8))
    let image = try #require(try JSONDecoder().decode([ImageSummary].self, from: body).first)
    #if arch(arm64)
    #expect(image.architecture == "arm64")
    #else
    #expect(image.architecture == "amd64")
    #endif
    #expect(image.os == "linux")
}

@Test func appleImageWithOnlyAttestationsHasNoPlatform() {
    let element: [String: Any] = ["variants": [["platform": ["architecture": "unknown", "os": "unknown"]]]]
    #expect(AppleContainerJSON.imagePlatform(element) == nil)
}

@Test func appleTransportInspectsAnImage() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["image", "list"], stdout: multiVariantImageJSON)
    runner.stub(["image", "inspect", "docker.io/library/alpine:latest"], stdout: multiVariantImageJSON)
    _ = try await client.listImages()
    let data = try await client.rawInspectImage(id: "sha256:be26")
    let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(body["Os"] as? String == "linux")
    #expect(body["RepoTags"] as? [String] == ["alpine:latest"])
    #expect((body["Architecture"] as? String)?.isEmpty == false)
    // listImages has the platform from the list, so it needs no inspect.
    let inspects = runner.recordedCalls().filter { $0.starts(with: ["image", "inspect"]) }
    #expect(inspects.count == 1)
}

// MARK: - Stats on apple/container 1.7.1

@Test func appleStatsIgnoreClusterNodeRows() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["stats"], stdout: liveStats171JSON)
    // A listed container that has no stats row is a 404, not a node's row.
    do {
        _ = try await client.containerStatsOnce(id: "web")
        Issue.record("expected 404")
    } catch let DockerError.apiError(status, _) {
        #expect(status == 404)
    }
    let node = try await client.containerStatsOnce(id: "gtest-worker-1")
    #expect(abs(node.cpuPercent - 2.8161277675011816) < 0.0001)
}

// MARK: - Data root and volume options

@Test func appleTransportStartsServicesOnTheStoredDataRoot() async throws {
    let runner = ScriptedCLIRunner()
    runner.stub(["system", "status"], stdout: #"{"status":"stopped"}"#)
    runner.stub(["system", "start"])
    let root = AppleDataRoot(path: "/Volumes/Fast/com.apple.container")
    let client = DockerClient(transport: AppleContainerTransport(runner: runner, dataRoot: { root }))
    await #expect(throws: Error.self) { try await client.negotiate() }
    #expect(runner.recordedCalls().contains([
        "system", "start", "--disable-kernel-install", "--app-root", "/Volumes/Fast/com.apple.container"
    ]))
}

@Test func appleVolumeCreatePassesDriverOptions() async throws {
    let (client, runner) = try await makeConnectedClient()
    runner.stub(["volume", "create"])
    runner.stub(["volume", "inspect"], stdout: #"[{"name":"data","driver":"local"}]"#)
    _ = try await client.createVolume(name: "data", driverOptions: ["size": "2G"])
    #expect(runner.recordedCalls().contains(["volume", "create", "--opt", "size=2G", "data"]))
}
