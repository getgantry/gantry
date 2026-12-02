import Foundation
import Testing
@testable import AppCore
@testable import DockerKit

extension MockTransport: ModelRunnerTransport {}

/// The controller container of `docker-model-plugin` on Docker Engine: labels from
/// `cmd/cli/pkg/standalone/labels.go`, port bindings from `containers.go`
/// (127.0.0.1 and the bridge gateway).
private let controllerJSON = """
[{"Id":"c0ffee","Names":["/docker-model-runner"],"Image":"docker/model-runner:latest","ImageID":"sha256:1",
"Command":"/app/model-runner","Created":1764700000,"State":"running","Status":"Up 2 hours",
"Ports":[{"IP":"172.17.0.1","PrivatePort":12434,"PublicPort":12434,"Type":"tcp"},
{"IP":"127.0.0.1","PrivatePort":12434,"PublicPort":12435,"Type":"tcp"}],
"Labels":{"com.docker.desktop.service":"model-runner","com.docker.model-runner.role":"controller"},"Mounts":[]}]
"""

private let modelsJSON = #"""
[{"id":"sha256:f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9abaab9e819ca2c8c36dd915944f7cd","tags":["docker.io/ai/smollm2:135M-Q4_0"],"created":1745572126,"config":{"format":"gguf","quantization":"Q4_0","parameters":"134.52 M","architecture":"llama","size":"85.77 MiB"}}]
"""#

private func controllers(_ json: String = controllerJSON) throws -> [ContainerSummary] {
    try JSONDecoder().decode([ContainerSummary].self, from: Data(json.utf8))
}

@Suite("Model Runner route and progress")
struct ModelRunnerRouteTests {
    @Test func desktopWinsFromOperatingSystem() throws {
        #expect(ModelRunnerLocator.route(operatingSystem: "Docker Desktop", controllers: []) == .desktop)
    }

    @Test func engineUsesLoopbackPortOfController() throws {
        let route = ModelRunnerLocator.route(operatingSystem: "Ubuntu 24.04.3 LTS", controllers: try controllers())
        #expect(route == .engine(port: 12435))
    }

    @Test func engineWithoutPublishedPortUsesDefault() throws {
        let json = controllerJSON.replacingOccurrences(of: #""IP":"127.0.0.1""#, with: #""IP":"10.0.0.9""#)
        let route = ModelRunnerLocator.route(operatingSystem: "Debian", controllers: try controllers(json))
        #expect(route == .engine(port: 12434))
    }

    @Test func noControllerMeansNoRoute() throws {
        #expect(ModelRunnerLocator.route(operatingSystem: "Ubuntu", controllers: []) == nil)
        let stopped = controllerJSON.replacingOccurrences(of: #""State":"running""#, with: #""State":"exited""#)
        #expect(ModelRunnerLocator.route(operatingSystem: "Ubuntu", controllers: try controllers(stopped)) == nil)
    }

    @Test func endpointsFollowTheDocs() throws {
        let desktop = ModelRunnerEndpoints(route: .desktop)
        #expect(desktop.host == "http://localhost:12434/engines/v1")
        #expect(desktop.containers == "http://model-runner.docker.internal/engines/v1")
        #expect(desktop.needsDesktopTCP)
        let engine = ModelRunnerEndpoints(route: .engine(port: 12434))
        #expect(engine.host == "http://localhost:12434/engines/v1")
        #expect(engine.containers == "http://172.17.0.1:12434/engines/v1")
        #expect(!engine.needsDesktopTCP)
        let custom = ModelRunnerEndpoints(route: .custom(try #require(URL(string: "http://127.0.0.1:9/"))))
        #expect(custom.host == "http://127.0.0.1:9/engines/v1")
    }

    @Test func pullTrackerSumsLayers() {
        var tracker = ModelPullTracker()
        tracker.apply(.init(kind: .progress, message: "", total: 100, layer: .init(id: "a", size: 10, current: 10)))
        tracker.apply(.init(kind: .progress, message: "", total: 100, layer: .init(id: "b", size: 90, current: 30)))
        tracker.apply(.init(kind: .progress, message: "", total: 100, layer: .init(id: "b", size: 90, current: 20)))
        #expect(tracker.done == 40)
        #expect(tracker.fraction == 0.4)
        #expect(tracker.progress.bytes == .init(done: 40, total: 100))
        tracker.apply(.init(kind: .success, message: "Model pulled successfully"))
        #expect(tracker.note == "Model pulled successfully")
        #expect(tracker.total == 100)
    }

    @Test func pullTrackerWithoutTotalHasNoFraction() {
        var tracker = ModelPullTracker()
        tracker.apply(.init(kind: .success, message: "Using cached model: 85.77 MiB"))
        #expect(tracker.fraction == nil)
        #expect(tracker.progress == .none)
    }

    @Test func removeModelActionOffersForce() throws {
        let model = try #require(try JSONDecoder().decode([ModelRunnerModel].self, from: Data(modelsJSON.utf8)).first)
        let action = DestructiveAction.removeModel(model)
        #expect(action.kind == .removeModel)
        #expect(action.targets == ["docker.io/ai/smollm2:135M-Q4_0"])
        #expect(action.names == ["ai/smollm2:135M-Q4_0"])
        #expect(action.forceAvailable)
        #expect(action.isGated)
    }
}

@MainActor
@Suite("Model Runner session")
struct ModelRunnerSessionTests {
    private func session(kind: DockerHost.Kind = .local, info: String?, controllers: String = "[]") async throws -> (HostSession, MockTransport) {
        let transport = MockTransport()
        transport.on(.get, "/version", json: Fixtures.version)
        if let info { transport.on(.get, "/info", json: info) }
        transport.on(.get, "/containers/json", json: controllers)
        let client = DockerClient(transport: transport)
        let version = try await client.negotiate()
        let session = HostSession(host: DockerHost(name: "Host", kind: kind))
        session._setConnectedClientForTesting(client, version: version)
        return (session, transport)
    }

    @Test func desktopListsModelsThroughEngineSocket() async throws {
        let (session, transport) = try await session(info: #"{"OperatingSystem":"Docker Desktop"}"#)
        transport.on(.get, "/models", json: modelsJSON)
        await session.detectModelRunner()
        #expect(session.modelRunnerStatus == .available(.desktop))
        #expect(session.supportsModels)
        #expect(session.models.map(\.displayName) == ["ai/smollm2:135M-Q4_0"])
        #expect(transport.executed.contains { $0.path == "/exp/vDD4.40/models" })
    }

    @Test func engineWithoutControllerHidesSection() async throws {
        let (session, _) = try await session(info: #"{"OperatingSystem":"Ubuntu 24.04"}"#)
        await session.detectModelRunner()
        #expect(session.modelRunnerStatus == .unavailable)
        #expect(!session.supportsModels)
        #expect(session.lastError == nil)
    }

    @Test func desktopWithDMROffHidesSection() async throws {
        let (session, transport) = try await session(info: #"{"OperatingSystem":"Docker Desktop"}"#)
        transport.on(.get, "/models", status: 404, json: #"{"message":"page not found"}"#)
        await session.detectModelRunner()
        #expect(session.modelRunnerStatus == .unavailable)
    }

    @Test func engineControllerUsesItsPortAndTransport() async throws {
        let (session, _) = try await session(info: #"{"OperatingSystem":"Ubuntu"}"#, controllers: controllerJSON)
        let runner = MockTransport()
        runner.on(.get, "/models", json: modelsJSON)
        var routes: [ModelRunnerRoute] = []
        session.modelRunnerTransportFactory = { route in
            routes.append(route)
            return runner
        }
        await session.detectModelRunner()
        #expect(routes == [.engine(port: 12435)])
        #expect(session.modelRunnerEndpoints?.host == "http://localhost:12435/engines/v1")
        #expect(session.models.count == 1)
    }

    @Test func appleHostNeverShowsModels() async throws {
        let session = HostSession(host: DockerHost(name: "Apple", kind: .appleContainer))
        await session.detectModelRunner()
        #expect(session.modelRunnerStatus == .unavailable)
        #expect(!session.supportsModels)
    }

    @Test func removeRefreshesAndListErrorStays() async throws {
        let (session, _) = try await session(info: #"{"OperatingSystem":"Ubuntu"}"#, controllers: controllerJSON)
        let runner = MockTransport()
        runner.on(.get, "/models", json: modelsJSON)
        session.modelRunnerTransportFactory = { _ in runner }
        await session.detectModelRunner()

        runner.on(.delete, "/models/docker.io/ai/smollm2:135M-Q4_0", json: "[]")
        runner.on(.get, "/models", json: "[]")
        try await session.removeModel(reference: "docker.io/ai/smollm2:135M-Q4_0")
        #expect(session.models.isEmpty)
        let delete = try #require(runner.executed.first { $0.method == .delete })
        #expect(delete.query.first?.value == "false")

        runner.on(.get, "/models", status: 500, json: "engine stopped")
        await session.refreshModels()
        #expect(session.modelListError == "engine stopped")
        #expect(session.supportsModels)
    }

    @Test func promptGoesToChatCompletions() async throws {
        let (session, _) = try await session(info: #"{"OperatingSystem":"Ubuntu"}"#, controllers: controllerJSON)
        let runner = MockTransport()
        runner.on(.get, "/models", json: modelsJSON)
        runner.on(.post, "/engines/v1/chat/completions", json: #"{"choices":[{"finish_reason":"stop","message":{"content":" Hi there "}}]}"#)
        session.modelRunnerTransportFactory = { _ in runner }
        await session.detectModelRunner()
        let result = try await session.runModelPrompt(model: "ai/smollm2:135M-Q4_0", prompt: "Hi")
        #expect(result.text == "Hi there")
    }

    @Test func disconnectForgetsModelRunner() async throws {
        let (session, transport) = try await session(info: #"{"OperatingSystem":"Docker Desktop"}"#)
        transport.on(.get, "/models", json: modelsJSON)
        await session.detectModelRunner()
        await session.disconnect()
        #expect(session.modelRunnerStatus == .unknown)
        #expect(session.models.isEmpty)
    }

    @Test func pullWithoutModelRunnerFails() async throws {
        let (session, _) = try await session(info: #"{"OperatingSystem":"Ubuntu"}"#)
        await #expect(throws: OperationFailure.self) {
            _ = try await session.pullModel(reference: "ai/smollm2")
        }
    }
}
