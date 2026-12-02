import Foundation
import Testing
@testable import AppCore
import SSHKit

/// Starts real dev containers on the local apple/container host. Runs only
/// with `GANTRY_DEVC_LIVE=1` and `GANTRY_DEVC_DIR=<empty folder on the Mac>`.
/// The test removes its containers and images.
@MainActor
@Suite("Live dev containers", .enabled(if: ProcessInfo.processInfo.environment["GANTRY_DEVC_LIVE"] == "1"))
struct LiveDevContainerTests {
    let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GANTRY_DEVC_DIR"] ?? "/nonexistent")

    func project(_ name: String, config: String, dockerfile: String? = nil) throws -> URL {
        let folder = root.appendingPathComponent(name)
        let dev = folder.appendingPathComponent(".devcontainer")
        try FileManager.default.createDirectory(at: dev, withIntermediateDirectories: true)
        try config.write(to: dev.appendingPathComponent("devcontainer.json"), atomically: true, encoding: .utf8)
        if let dockerfile {
            try dockerfile.write(to: dev.appendingPathComponent("Dockerfile"), atomically: true, encoding: .utf8)
        }
        try "hello from the Mac\n".write(to: folder.appendingPathComponent("README.txt"), atomically: true, encoding: .utf8)
        return folder
    }

    func connectedSession() async throws -> HostSession {
        let session = HostSession(host: DockerHost(name: "Apple", kind: .appleContainer))
        await session.connect()
        try #require(session.status.isConnected)
        return session
    }

    func cli(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/local/bin/container")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    @Test func imageExampleRunsLifecycleAndReuses() async throws {
        let folder = try project("devc-image", config: #"""
        // JSONC with a trailing comma
        {
          "name": "Live image",
          "image": "alpine:latest",
          "containerEnv": { "GREETING": "hi there" },
          "remoteEnv": { "FROM_CONTAINER": "${containerEnv:GREETING}!", "QUOTE": "it's $x" },
          "postCreateCommand": "cat README.txt && echo \"$FROM_CONTAINER|$QUOTE\" && pwd",
          "postStartCommand": ["echo", "started"],
          "features": { "ghcr.io/devcontainers/features/git:1": {} },
        }
        """#)
        let session = try await connectedSession()
        let model = DevContainerModel(url: folder)
        guard case .success(let plan)? = model.plan(isAppleHost: true) else { Issue.record("no plan"); return }
        defer { cli(["delete", "--force", plan.containerName]) }

        var log: [String] = []
        let first = try await DevContainerRunner.run(plan, engine: session, log: { log.append($0) }, status: { _ in })
        #expect(!first.reused)
        #expect(log.contains("hello from the Mac"))
        #expect(log.contains("hi there!|it's $x"))
        #expect(log.contains(plan.workspaceFolder))
        #expect(log.contains("started"))

        log = []
        let second = try await DevContainerRunner.run(plan, engine: session, log: { log.append($0) }, status: { _ in })
        #expect(second.reused)
        #expect(second.containerID == first.containerID)
        #expect(!log.contains("hello from the Mac"))
        #expect(log.contains("started"))
    }

    @Test func dockerfileExampleBuilds() async throws {
        let folder = try project("devc-build", config: #"""
        { "build": { "dockerfile": "Dockerfile", "args": { "MSG": "built ok" } },
          "postCreateCommand": "cat /msg" }
        """#, dockerfile: "FROM alpine:latest\nARG MSG\nRUN echo \"$MSG\" > /msg\n")
        let session = try await connectedSession()
        let model = DevContainerModel(url: folder)
        guard case .success(let plan)? = model.plan(isAppleHost: true) else { Issue.record("no plan"); return }
        defer {
            cli(["delete", "--force", plan.containerName])
            cli(["image", "delete", plan.imageReference])
        }
        var log: [String] = []
        _ = try await DevContainerRunner.run(plan, engine: session, log: { log.append($0) }, status: { _ in })
        #expect(log.contains("built ok"))
    }

    @Test func failingCommandReportsExitCode() async throws {
        let folder = try project("devc-fail", config: #"{"image": "alpine:latest", "postCreateCommand": "exit 3"}"#)
        let session = try await connectedSession()
        let model = DevContainerModel(url: folder)
        guard case .success(let plan)? = model.plan(isAppleHost: true) else { Issue.record("no plan"); return }
        defer { cli(["delete", "--force", plan.containerName]) }
        await #expect(throws: DevContainerError.commandFailed(step: "postCreateCommand", exitCode: 3)) {
            _ = try await DevContainerRunner.run(plan, engine: session, log: { _ in }, status: { _ in })
        }
    }
}

/// The Docker path of the runner, against a Docker host over SSH:
///   GANTRY_DEVC_LIVE_DOCKER=user@host swift test --filter LiveDevContainerDocker
/// The project folder is made on that host (the app offers local Docker only,
/// because the folder must be on the engine's machine). The test removes it.
@MainActor
@Suite("Live dev containers on Docker", .enabled(if: ProcessInfo.processInfo.environment["GANTRY_DEVC_LIVE_DOCKER"] != nil))
struct LiveDevContainerDockerTests {
    @Test(.timeLimit(.minutes(5)))
    func imageExampleOnDocker() async throws {
        let target = ProcessInfo.processInfo.environment["GANTRY_DEVC_LIVE_DOCKER"] ?? ""
        let parts = target.split(separator: "@", maxSplits: 1).map(String.init)
        let endpoint = parts.count == 2 ? SSHEndpoint(host: parts[1], username: parts[0]) : SSHEndpoint(host: target)
        let session = HostSession(host: DockerHost(name: "devc-live", kind: .ssh(endpoint)))
        await session.connect()
        try #require(session.status.isConnected)
        let factory = try #require(session.sshClientFactory)
        let folder = "/tmp/gantry-devc-live/proj"
        _ = try await SSHCommand.run("mkdir -p \(folder) && echo from-host > \(folder)/README.txt", makeClient: factory)

        let config = try DevContainerConfig.parse(#"""
        { "image": "alpine:latest", "containerEnv": {"A": "1"}, "remoteEnv": {"B": "${containerEnv:A}2"},
          "postCreateCommand": "cat README.txt; echo $B; exit 0", "postStartCommand": "echo started" }
        """#)
        let location = DevContainerLocator.Location(
            workspace: URL(fileURLWithPath: folder),
            configFile: URL(fileURLWithPath: folder + "/.devcontainer.json"), alternatives: []
        )
        let plan = try DevContainerPlan.make(config: config, location: location, isAppleHost: false, localEnv: [:])
        var log: [String] = []
        do {
            let outcome = try await DevContainerRunner.run(plan, engine: session, log: { log.append($0) }, status: { _ in })
            #expect(!outcome.reused)
            #expect(log.contains("from-host"))
            #expect(log.contains("12"))
            #expect(log.contains("started"))
            let labels = try await SSHCommand.run(
                "docker inspect -f '{{index .Config.Labels \"devcontainer.local_folder\"}}' \(plan.containerName)",
                makeClient: factory
            )
            #expect(labels.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == folder)
            let again = try await DevContainerRunner.run(plan, engine: session, log: { _ in }, status: { _ in })
            #expect(again.reused)
        } catch {
            Issue.record("run failed: \(error)")
        }
        _ = try? await SSHCommand.run("docker rm -f \(plan.containerName); rm -rf /tmp/gantry-devc-live", makeClient: factory)
    }
}
