import Foundation

/// An error from Docker Model Runner. DMR writes its errors with Go's
/// `http.Error`, so the body is plain text.
public enum ModelRunnerError: Error, LocalizedError, Sendable, Equatable {
    case http(status: Int, message: String)
    /// An `error` line in the pull stream after HTTP 200.
    case pullFailed(String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .http(_, let message), .pullFailed(let message), .invalidResponse(let message): message
        }
    }

    public var status: Int? {
        if case .http(let status, _) = self { return status }
        return nil
    }

    static func from(status: Int, body: Data) -> ModelRunnerError {
        .http(status: status, message: message(from: body, status: status))
    }

    static func message(from body: Data, status: Int) -> String {
        struct OpenAIError: Decodable {
            struct Inner: Decodable { let message: String }
            let error: Inner
        }
        if let decoded = try? JSONDecoder().decode(OpenAIError.self, from: body) {
            return decoded.error.message
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { return DockerError.message(fromBody: Data(text.utf8), fallback: text) }
        return HTTPURLResponse.localizedString(forStatusCode: status)
    }
}

/// The DMR API that Gantry uses: list, pull, remove and one chat completion.
/// Paths from https://docs.docker.com/ai/model-runner/api-reference/.
public struct ModelRunnerClient: Sendable {
    public let transport: ModelRunnerTransport
    /// The most tokens a test prompt asks for.
    public static let testMaxTokens = 256

    public init(transport: ModelRunnerTransport) {
        self.transport = transport
    }

    /// `GET /models`.
    public func listModels() async throws -> [ModelRunnerModel] {
        let response = try await transport.execute(DockerRequest(path: "/models"))
        guard response.status == 200 else { throw ModelRunnerError.from(status: response.status, body: response.body) }
        do {
            return try JSONDecoder().decode([ModelRunnerModel].self, from: response.body)
        } catch {
            throw ModelRunnerError.invalidResponse(error.localizedDescription)
        }
    }

    /// `POST /models/create` with `{"from": reference}`. The stream ends after
    /// the success line; an error line throws ``ModelRunnerError/pullFailed(_:)``.
    public func pullModel(_ reference: String) async throws -> AsyncThrowingStream<ModelPullMessage, Error> {
        let body = try JSONSerialization.data(withJSONObject: ["from": reference])
        let request = DockerRequest(
            method: .post, path: "/models/create",
            headers: ["Content-Type": "application/json", "Accept": "application/json"],
            body: body
        )
        let raw = try await transport.stream(request)
        guard raw.status == 200 else {
            var data = Data()
            for try await chunk in raw.bytes { data.append(chunk) }
            throw ModelRunnerError.from(status: raw.status, body: data)
        }
        return Self.messages(from: raw.bytes)
    }

    /// Splits a byte stream into pull messages.
    static func messages(from bytes: AsyncThrowingStream<Data, Error>) -> AsyncThrowingStream<ModelPullMessage, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var splitter = LineSplitter()
                    for try await chunk in bytes {
                        for line in splitter.ingest(chunk) {
                            try emit(line, to: continuation)
                        }
                    }
                    if let rest = splitter.flush() { try emit(rest, to: continuation) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func emit(_ line: String, to continuation: AsyncThrowingStream<ModelPullMessage, Error>.Continuation) throws {
        guard let message = ModelPullMessage.parse(line) else { return }
        if message.kind == .error { throw ModelRunnerError.pullFailed(message.message) }
        continuation.yield(message)
    }

    /// `DELETE /models/{reference}?force=`.
    @discardableResult
    public func removeModel(_ reference: String, force: Bool = false) async throws -> [ModelDeleteEntry] {
        let request = DockerRequest(
            method: .delete, path: "/models/" + reference,
            query: [URLQueryItem(name: "force", value: force ? "true" : "false")]
        )
        let response = try await transport.execute(request)
        guard response.status == 200 else { throw ModelRunnerError.from(status: response.status, body: response.body) }
        return (try? JSONDecoder().decode([ModelDeleteEntry].self, from: response.body)) ?? []
    }

    /// `POST /engines/v1/chat/completions` with one user message.
    public func chat(model: String, prompt: String, maxTokens: Int = Self.testMaxTokens) async throws -> ModelChatResult {
        let body = try JSONEncoder().encode(ModelChatRequest(
            model: model, messages: [.init(role: "user", content: prompt)], maxTokens: maxTokens
        ))
        let request = DockerRequest(
            method: .post, path: "/engines/v1/chat/completions",
            headers: ["Content-Type": "application/json"], body: body
        )
        let response = try await transport.execute(request)
        guard response.status == 200 else { throw ModelRunnerError.from(status: response.status, body: response.body) }
        return try Self.chatResult(from: response.body)
    }

    static func chatResult(from body: Data) throws -> ModelChatResult {
        let decoded: ModelChatResponse
        do {
            decoded = try JSONDecoder().decode(ModelChatResponse.self, from: body)
        } catch {
            throw ModelRunnerError.invalidResponse(error.localizedDescription)
        }
        let choice = decoded.choices.first
        return ModelChatResult(
            text: (choice?.message?.content ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            finishReason: choice?.finishReason,
            promptTokens: decoded.usage?.promptTokens,
            completionTokens: decoded.usage?.completionTokens
        )
    }
}

/// Buffers bytes and returns complete lines.
struct LineSplitter {
    private var buffer = Data()

    mutating func ingest(_ data: Data) -> [String] {
        buffer.append(data)
        var lines: [String] = []
        while let index = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(String(decoding: buffer[buffer.startIndex ..< index], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex ... index)
        }
        return lines
    }

    mutating func flush() -> String? {
        defer { buffer = Data() }
        return buffer.isEmpty ? nil : String(decoding: buffer, as: UTF8.self)
    }
}

extension DockerClient {
    /// The transport of this client, for the Docker Desktop route of DMR.
    public nonisolated var engineTransport: DockerTransport { transport }

    /// `GET /containers/json?all=false&filters={"label":[…]}`: running
    /// containers that have every label (`key` or `key=value`).
    public func listContainers(labels: [String]) async throws -> [ContainerSummary] {
        let filters = try JSONSerialization.data(withJSONObject: ["label": labels])
        return try await getJSON("/containers/json", query: [
            URLQueryItem(name: "filters", value: String(decoding: filters, as: UTF8.self))
        ])
    }
}
