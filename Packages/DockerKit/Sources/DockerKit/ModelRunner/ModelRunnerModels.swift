import Foundation

/// One local model of Docker Model Runner (`GET /models`).
/// Shape from `pkg/inference/models/api.go` of docker/model-runner.
public struct ModelRunnerModel: Decodable, Sendable, Hashable, Identifiable {
    /// The details that DMR reads from the model file. Every field can be missing.
    public struct Config: Decodable, Sendable, Hashable {
        public var format: String?
        public var quantization: String?
        public var parameters: String?
        public var architecture: String?
        /// A text from DMR, for example "85.77 MiB".
        public var size: String?
        public var contextSize: Int?

        public init(
            format: String? = nil, quantization: String? = nil, parameters: String? = nil,
            architecture: String? = nil, size: String? = nil, contextSize: Int? = nil
        ) {
            self.format = format
            self.quantization = quantization
            self.parameters = parameters
            self.architecture = architecture
            self.size = size
            self.contextSize = contextSize
        }

        enum CodingKeys: String, CodingKey {
            case format, quantization, parameters, architecture, size
            case contextSize = "context_size"
        }
    }

    /// The content digest, `sha256:…`.
    public var id: String
    public var tags: [String]
    public var created: Date?
    public var config: Config?

    public init(id: String, tags: [String] = [], created: Date? = nil, config: Config? = nil) {
        self.id = id
        self.tags = tags
        self.created = created
        self.config = config
    }

    enum CodingKeys: String, CodingKey {
        case id, tags, created, config
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        let seconds = try c.decodeIfPresent(Int64.self, forKey: .created) ?? 0
        created = seconds > 0 ? Date(timeIntervalSince1970: TimeInterval(seconds)) : nil
        config = try c.decodeIfPresent(Config.self, forKey: .config)
    }

    /// The name that the API and the CLI accept: the first tag, else the id.
    public var reference: String { tags.first ?? id }

    /// The first tag without the `docker.io/` prefix, else the short id.
    public var displayName: String {
        guard let tag = tags.first else { return Self.shortID(id) }
        return tag.hasPrefix("docker.io/") ? String(tag.dropFirst("docker.io/".count)) : tag
    }

    static func shortID(_ id: String) -> String {
        let hex = id.hasPrefix("sha256:") ? String(id.dropFirst(7)) : id
        return String(hex.prefix(12))
    }
}

/// One line of the `POST /models/create` stream (`oci.ProgressMessage`).
public struct ModelPullMessage: Decodable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case progress, success, warning, error, unknown
    }

    public struct Layer: Decodable, Sendable, Equatable {
        public var id: String?
        public var size: Int64
        public var current: Int64

        public init(id: String?, size: Int64, current: Int64) {
            self.id = id
            self.size = size
            self.current = current
        }

        enum CodingKeys: String, CodingKey { case id, size, current }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(String.self, forKey: .id)
            size = try c.decodeIfPresent(Int64.self, forKey: .size) ?? 0
            current = try c.decodeIfPresent(Int64.self, forKey: .current) ?? 0
        }
    }

    public var kind: Kind
    public var message: String
    /// Bytes of the whole model; 0 on success and error lines.
    public var total: Int64
    public var layer: Layer?

    public init(kind: Kind, message: String, total: Int64 = 0, layer: Layer? = nil) {
        self.kind = kind
        self.message = message
        self.total = total
        self.layer = layer
    }

    enum CodingKeys: String, CodingKey { case type, message, total, layer }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = Kind(rawValue: try c.decodeIfPresent(String.self, forKey: .type) ?? "") ?? .unknown
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        total = try c.decodeIfPresent(Int64.self, forKey: .total) ?? 0
        layer = try c.decodeIfPresent(Layer.self, forKey: .layer)
    }

    /// Parses one line. DMR escapes the line as HTML (`&#34;`) when the
    /// request does not ask for JSON, so the line is unescaped first.
    public static func parse(_ line: String) -> ModelPullMessage? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let text = trimmed.hasPrefix("{") && !trimmed.contains("&#") ? trimmed : unescapeHTML(trimmed)
        return try? JSONDecoder().decode(ModelPullMessage.self, from: Data(text.utf8))
    }

    /// Reverses Go's `html.EscapeString`.
    static func unescapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// One entry of the `DELETE /models/{name}` reply.
public struct ModelDeleteEntry: Decodable, Sendable, Equatable {
    public var untagged: String?
    public var deleted: String?

    enum CodingKeys: String, CodingKey {
        case untagged = "Untagged"
        case deleted = "Deleted"
    }
}

/// The result of one test prompt (`POST /engines/v1/chat/completions`).
public struct ModelChatResult: Sendable, Equatable {
    public var text: String
    public var finishReason: String?
    public var promptTokens: Int?
    public var completionTokens: Int?

    public init(text: String, finishReason: String? = nil, promptTokens: Int? = nil, completionTokens: Int? = nil) {
        self.text = text
        self.finishReason = finishReason
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }
}

/// The OpenAI chat completion body that DMR returns (only the fields Gantry reads).
struct ModelChatResponse: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable { let content: String? }
        let message: Message?
        let finishReason: String?
        enum CodingKeys: String, CodingKey {
            case message
            case finishReason = "finish_reason"
        }
    }

    struct Usage: Decodable {
        let promptTokens: Int?
        let completionTokens: Int?
        enum CodingKeys: String, CodingKey {
            case promptTokens = "prompt_tokens"
            case completionTokens = "completion_tokens"
        }
    }

    let choices: [Choice]
    let usage: Usage?
}

/// The OpenAI chat completion request.
struct ModelChatRequest: Encodable {
    struct Message: Encodable {
        let role: String
        let content: String
    }

    let model: String
    let messages: [Message]
    let maxTokens: Int
    let stream = false

    enum CodingKeys: String, CodingKey {
        case model, messages, stream
        case maxTokens = "max_tokens"
    }
}
