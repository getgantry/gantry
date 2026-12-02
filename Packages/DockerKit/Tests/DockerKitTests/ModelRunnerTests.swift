import Foundation
import Testing
@testable import DockerKit

/// A canned DMR: records the requests and returns one reply for each path.
private actor StubModelRunner: ModelRunnerTransport {
    struct Reply {
        var status: Int
        var body: String
        var chunks: [String]? = nil
    }

    var replies: [String: Reply]
    private(set) var requests: [DockerRequest] = []

    init(_ replies: [String: Reply]) {
        self.replies = replies
    }

    func execute(_ request: DockerRequest) async throws -> DockerResponse {
        requests.append(request)
        let reply = replies[request.path] ?? Reply(status: 404, body: "not found")
        return DockerResponse(status: reply.status, headers: [:], body: Data(reply.body.utf8))
    }

    func stream(_ request: DockerRequest) async throws -> DockerByteStream {
        requests.append(request)
        let reply = replies[request.path] ?? Reply(status: 404, body: "not found")
        let chunks = reply.chunks ?? [reply.body]
        let bytes = AsyncThrowingStream<Data, Error> { continuation in
            for chunk in chunks { continuation.yield(Data(chunk.utf8)) }
            continuation.finish()
        }
        return DockerByteStream(status: reply.status, headers: [:], bytes: bytes)
    }
}

@Suite("Model Runner")
struct ModelRunnerTests {
    @Test func decodesLiveModelList() async throws {
        let stub = StubModelRunner(["/models": .init(status: 200, body: ModelRunnerFixtures.models)])
        let models = try await ModelRunnerClient(transport: stub).listModels()
        let model = try #require(models.first)
        #expect(models.count == 1)
        #expect(model.reference == "docker.io/ai/smollm2:135M-Q4_0")
        #expect(model.displayName == "ai/smollm2:135M-Q4_0")
        #expect(model.config?.format == "gguf")
        #expect(model.config?.quantization == "Q4_0")
        #expect(model.config?.parameters == "134.52 M")
        #expect(model.config?.architecture == "llama")
        #expect(model.config?.size == "85.77 MiB")
        #expect(model.created == Date(timeIntervalSince1970: 1_745_572_126))
    }

    @Test func modelWithoutTagsUsesShortID() throws {
        let json = #"{"id":"sha256:f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9","created":0,"config":null}"#
        let model = try JSONDecoder().decode(ModelRunnerModel.self, from: Data(json.utf8))
        #expect(model.displayName == "f7e2fcce3b78")
        #expect(model.reference == "sha256:f7e2fcce3b781f7d3e7aa6d29b1d9aaaa9")
        #expect(model.created == nil)
        #expect(model.config == nil)
    }

    @Test func pullParsesJSONLinesAcrossChunks() async throws {
        let text = ModelRunnerFixtures.pullJSON + "\n"
        let middle = text.index(text.startIndex, offsetBy: 150)
        let stub = StubModelRunner(["/models/create": .init(
            status: 200, body: "", chunks: [String(text[..<middle]), String(text[middle...])]
        )])
        var messages: [ModelPullMessage] = []
        for try await message in try await ModelRunnerClient(transport: stub).pullModel("ai/smollm2:135M-Q4_0") {
            messages.append(message)
        }
        #expect(messages.count == 10)
        #expect(messages.first?.total == 91_739_856)
        #expect(messages.dropLast().last?.layer?.current == 91_727_232)
        #expect(messages.last?.kind == .success)

        let request = try #require(await stub.requests.first)
        #expect(request.method == .post)
        #expect(request.headers["Accept"] == "application/json")
        let body = try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: String]
        #expect(body == ["from": "ai/smollm2:135M-Q4_0"])
    }

    @Test func pullReadsHTMLEscapedLines() throws {
        let messages = ModelRunnerFixtures.pullEscaped.split(separator: "\n").compactMap {
            ModelPullMessage.parse(String($0))
        }
        #expect(messages.count == 11)
        #expect(messages.first?.layer?.id == "sha256:609e2cb599f84aaa41d8ef29d8fdb04d164fab22e8d9292ca34a599d0f56a338")
        #expect(messages.last == ModelPullMessage(
            kind: .success, message: "Model pulled successfully", total: 0,
            layer: .init(id: nil, size: 0, current: 0)
        ))
    }

    @Test func pullOfCachedModelEndsWithMessage() throws {
        let message = try #require(ModelPullMessage.parse(ModelRunnerFixtures.pullCached))
        #expect(message.kind == .success)
        #expect(message.message == "Using cached model: 85.77 MiB")
    }

    @Test func pullErrorStatusThrowsPlainText() async throws {
        let stub = StubModelRunner(["/models/create": .init(status: 500, body: ModelRunnerFixtures.pullNotFound + "\n")])
        await #expect(throws: ModelRunnerError.http(status: 500, message: ModelRunnerFixtures.pullNotFound)) {
            _ = try await ModelRunnerClient(transport: stub).pullModel("ai/does-not-exist-g31")
        }
    }

    @Test func pullErrorLineThrows() async throws {
        let lines = #"{"type":"progress","message":"","total":10,"layer":{"id":"a","size":10,"current":5},"mode":"pull"}"#
            + "\n" + #"{"type":"error","message":"disk full","total":0,"layer":{"size":0,"current":0},"mode":"pull"}"# + "\n"
        let stub = StubModelRunner(["/models/create": .init(status: 200, body: lines)])
        var count = 0
        await #expect(throws: ModelRunnerError.pullFailed("disk full")) {
            for try await _ in try await ModelRunnerClient(transport: stub).pullModel("x") { count += 1 }
        }
        #expect(count == 1)
    }

    @Test func removeSendsTagAndForce() async throws {
        let path = "/models/docker.io/ai/smollm2:135M-Q4_0"
        let stub = StubModelRunner([path: .init(status: 200, body: ModelRunnerFixtures.delete)])
        let entries = try await ModelRunnerClient(transport: stub).removeModel("docker.io/ai/smollm2:135M-Q4_0", force: true)
        #expect(entries.first?.untagged == "docker.io/ai/smollm2:135M-Q4_0")
        #expect(entries.last?.deleted?.hasPrefix("sha256:") == true)
        let request = try #require(await stub.requests.first)
        #expect(request.method == .delete)
        #expect(request.query == [URLQueryItem(name: "force", value: "true")])
    }

    @Test func removeNotFoundThrows() async throws {
        let stub = StubModelRunner(["/models/ai/nope": .init(status: 404, body: ModelRunnerFixtures.deleteNotFound + "\n")])
        await #expect(throws: ModelRunnerError.http(status: 404, message: "error while deleting model: model not found")) {
            try await ModelRunnerClient(transport: stub).removeModel("ai/nope")
        }
    }

    @Test func chatSendsOneMessageAndReadsFirstChoice() async throws {
        let stub = StubModelRunner(["/engines/v1/chat/completions": .init(status: 200, body: ModelRunnerFixtures.chat)])
        let result = try await ModelRunnerClient(transport: stub).chat(model: "ai/smollm2:135M-Q4_0", prompt: "Say hello.")
        #expect(result.text == "Hello, welcome to Hugging Face!")
        #expect(result.finishReason == "stop")
        #expect(result.promptTokens == 36)
        #expect(result.completionTokens == 9)

        let request = try #require(await stub.requests.first)
        let body = try #require(try JSONSerialization.jsonObject(with: request.body ?? Data()) as? [String: Any])
        #expect(body["model"] as? String == "ai/smollm2:135M-Q4_0")
        #expect(body["max_tokens"] as? Int == 256)
        #expect(body["stream"] as? Bool == false)
        let messages = try #require(body["messages"] as? [[String: String]])
        #expect(messages == [["role": "user", "content": "Say hello."]])
    }

    @Test func chatReadsOpenAIErrorBody() {
        let body = Data(#"{"error":{"message":"model not loaded","type":"x"}}"#.utf8)
        #expect(ModelRunnerError.from(status: 503, body: body) == .http(status: 503, message: "model not loaded"))
        #expect(ModelRunnerError.from(status: 502, body: Data()).errorDescription?.isEmpty == false)
    }

    @Test func desktopTransportAddsPrefix() {
        let transport = PrefixedModelRunnerTransport(base: NoTransport())
        #expect(transport.prefixed(DockerRequest(path: "/models")).path == "/exp/vDD4.40/models")
    }

    @Test func httpTransportBuildsURL() throws {
        let transport = HTTPModelRunnerTransport(baseURL: try #require(URL(string: "http://127.0.0.1:12434")))
        let request = transport.urlRequest(DockerRequest(
            method: .delete, path: "/models/docker.io/ai/smollm2:135M-Q4_0",
            query: [URLQueryItem(name: "force", value: "false")]
        ))
        #expect(request.url?.absoluteString == "http://127.0.0.1:12434/models/docker.io/ai/smollm2:135M-Q4_0?force=false")
        #expect(request.httpMethod == "DELETE")
    }

    @Test func controllerFilterQuery() async throws {
        let mock = RecordingTransport()
        let client = DockerClient(transport: mock)
        _ = try await client.listContainers(labels: ["com.docker.model-runner.role=controller"])
        let request = try #require(await mock.last)
        #expect(request.path.hasSuffix("/containers/json"))
        #expect(request.query.first?.value == #"{"label":["com.docker.model-runner.role=controller"]}"#)
    }
}

private struct NoTransport: DockerTransport {
    func execute(_ request: DockerRequest) async throws -> DockerResponse { throw DockerError.cancelled }
    func stream(_ request: DockerRequest) async throws -> DockerByteStream { throw DockerError.cancelled }
    func hijack(_ request: DockerRequest) async throws -> DockerHijackedConnection { throw DockerError.cancelled }
    func shutdown() async {}
}

private actor RecordingTransport: DockerTransport {
    var last: DockerRequest?
    func execute(_ request: DockerRequest) async throws -> DockerResponse {
        last = request
        return DockerResponse(status: 200, headers: [:], body: Data("[]".utf8))
    }
    func stream(_ request: DockerRequest) async throws -> DockerByteStream { throw DockerError.cancelled }
    func hijack(_ request: DockerRequest) async throws -> DockerHijackedConnection { throw DockerError.cancelled }
    func shutdown() async {}
}

// Live check against a real DMR server, for example the image
// docker/model-runner:latest under Apple container:
//   container run -d --name g31-dmr -p 127.0.0.1:12434:12434 docker/model-runner:latest
//   GANTRY_DMR_LIVE_URL=http://127.0.0.1:12434 swift test --filter liveModelRunner
private let liveURL = ProcessInfo.processInfo.environment["GANTRY_DMR_LIVE_URL"].flatMap(URL.init(string:))

@Test(.enabled(if: liveURL != nil), .timeLimit(.minutes(10)))
func liveModelRunnerPullListChatRemove() async throws {
    let transport = HTTPModelRunnerTransport(baseURL: try #require(liveURL))
    let client = ModelRunnerClient(transport: transport)
    let reference = "ai/smollm2:135M-Q4_0"

    var messages: [ModelPullMessage] = []
    for try await message in try await client.pullModel(reference) { messages.append(message) }
    #expect(messages.last?.kind == .success)

    let models = try await client.listModels()
    let model = try #require(models.first { $0.displayName == reference })
    #expect(model.config?.quantization == "Q4_0")

    let answer = try await client.chat(model: reference, prompt: "Say hello in three words.", maxTokens: 16)
    #expect(!answer.text.isEmpty)

    let removed = try await client.removeModel(model.reference)
    #expect(removed.contains { $0.untagged == model.reference })
    #expect(try await client.listModels().contains { $0.id == model.id } == false)
    await transport.shutdown()
}
