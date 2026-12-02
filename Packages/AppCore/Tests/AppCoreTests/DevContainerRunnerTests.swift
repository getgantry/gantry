import Foundation
import Testing
import DockerKit
@testable import AppCore

@MainActor
final class FakeDevContainerEngine: DevContainerEngine {
    var isAppleHost = true
    var images: Set<String> = []
    var existing: DevContainerRunner.Existing?
    var exitCodes: [Int?] = []
    var calls: [String] = []
    var created: [ContainerCreateRequest] = []

    func devContainerHasImage(_ reference: String) async -> Bool { images.contains(reference) }
    func devContainerPull(_ reference: String, status: @escaping @MainActor (String) -> Void) async throws {
        calls.append("pull \(reference)")
    }
    func devContainerBuild(_ spec: ImageBuildSpec, log: @escaping @MainActor (String) -> Void) async throws {
        calls.append("build \(spec.tag)")
        log("#1 done")
    }
    func devContainerFind(localFolder: String) async -> DevContainerRunner.Existing? {
        calls.append("find \(localFolder)")
        return existing
    }
    func devContainerCreateAndStart(_ request: ContainerCreateRequest) async throws -> String {
        calls.append("create \(request.name ?? "")")
        created.append(request)
        return "c1"
    }
    func devContainerStart(_ id: String) async throws { calls.append("start \(id)") }
    func devContainerExec(_ id: String, argv: [String], output: @escaping @MainActor (String) -> Void) async throws -> Int? {
        calls.append("exec \(id)")
        output("out")
        return exitCodes.isEmpty ? 0 : exitCodes.removeFirst()
    }
}

@MainActor
@Suite("Dev container runner")
struct DevContainerRunnerTests {
    static let text = #"{"image": "ubuntu", "postCreateCommand": "make", "postStartCommand": "serve"}"#

    func plan(_ text: String = text) throws -> DevContainerPlan {
        try DevContainerPlan.make(
            config: DevContainerConfig.parse(text), location: DevContainerPlanTests.location(), isAppleHost: true, localEnv: [:]
        )
    }

    @Test func pullsCreatesAndRunsSteps() async throws {
        let engine = FakeDevContainerEngine()
        var log: [String] = []
        let outcome = try await DevContainerRunner.run(try plan(), engine: engine, log: { log.append($0) }, status: { _ in })
        #expect(engine.calls == [
            "find /Users/me/My App", "pull ubuntu", "create my-app-devcontainer", "exec c1", "exec c1",
        ])
        #expect(outcome == .init(containerID: "c1", containerName: "my-app-devcontainer", reused: false))
        #expect(log.contains("$ make"))
        #expect(log.contains("$ serve"))
        #expect(log.filter { $0 == "out" }.count == 2)
    }

    @Test func skipsPullWhenImageIsThere() async throws {
        let engine = FakeDevContainerEngine()
        engine.images = ["ubuntu"]
        _ = try await DevContainerRunner.run(try plan(), engine: engine, log: { _ in }, status: { _ in })
        #expect(!engine.calls.contains("pull ubuntu"))
    }

    @Test func buildsDockerfile() async throws {
        let engine = FakeDevContainerEngine()
        var log: [String] = []
        _ = try await DevContainerRunner.run(
            try plan(#"{"build": {"dockerfile": "Dockerfile"}}"#), engine: engine, log: { log.append($0) }, status: { _ in }
        )
        #expect(engine.calls.contains("build devcontainer-my-app:latest"))
        #expect(log.contains("#1 done"))
        #expect(engine.created.first?.image == "devcontainer-my-app:latest")
    }

    @Test func reusesStoppedContainerAndRunsStartStepsOnly() async throws {
        let engine = FakeDevContainerEngine()
        engine.existing = .init(id: "old", name: "my-app-devcontainer", running: false)
        let outcome = try await DevContainerRunner.run(try plan(), engine: engine, log: { _ in }, status: { _ in })
        #expect(engine.calls == ["find /Users/me/My App", "start old", "exec old"])
        #expect(outcome.reused)
    }

    @Test func failingCommandStopsTheRun() async throws {
        let engine = FakeDevContainerEngine()
        engine.exitCodes = [2]
        await #expect(throws: DevContainerError.commandFailed(step: "postCreateCommand", exitCode: 2)) {
            _ = try await DevContainerRunner.run(try plan(), engine: engine, log: { _ in }, status: { _ in })
        }
        #expect(engine.calls.filter { $0.hasPrefix("exec") }.count == 1)
    }

    @Test func vscodeURL() {
        let url = DevContainerLinks.vscodeURL(containerName: "app-devcontainer", folder: "/workspaces/My App")
        let hex = Data(#"{"containerName":"/app-devcontainer"}"#.utf8).map { String(format: "%02x", $0) }.joined()
        #expect(url?.absoluteString == "vscode://vscode-remote/attached-container+\(hex)/workspaces/My%20App")
    }

    @Test func referenceNormalization() {
        #expect(HostSession.normalizedReference("ubuntu") == "docker.io/library/ubuntu:latest")
        #expect(HostSession.normalizedReference("docker.io/library/ubuntu:latest") == "docker.io/library/ubuntu:latest")
        #expect(HostSession.normalizedReference("me/app:1") == "docker.io/me/app:1")
        #expect(HostSession.normalizedReference("localhost:5000/app") == "localhost:5000/app:latest")
        #expect(HostSession.normalizedReference("mcr.microsoft.com/devcontainers/base:latest")
            == "mcr.microsoft.com/devcontainers/base:latest")
    }
}
