import Foundation

/// How Gantry reaches Docker Model Runner. Paths are DMR paths, for example
/// `/models` or `/engines/v1/chat/completions`.
public protocol ModelRunnerTransport: Sendable {
    func execute(_ request: DockerRequest) async throws -> DockerResponse
    func stream(_ request: DockerRequest) async throws -> DockerByteStream
    func shutdown() async
}

public extension ModelRunnerTransport {
    func shutdown() async {}
}

/// Docker Desktop: the Engine socket forwards `/exp/vDD4.40/…` to DMR
/// (`inference.ExperimentalEndpointsPrefix` in docker/model-runner).
public struct PrefixedModelRunnerTransport: ModelRunnerTransport {
    public static let desktopPrefix = "/exp/vDD4.40"

    let base: DockerTransport
    let prefix: String

    public init(base: DockerTransport, prefix: String = Self.desktopPrefix) {
        self.base = base
        self.prefix = prefix
    }

    public func execute(_ request: DockerRequest) async throws -> DockerResponse {
        try await base.execute(prefixed(request))
    }

    public func stream(_ request: DockerRequest) async throws -> DockerByteStream {
        try await base.stream(prefixed(request))
    }

    func prefixed(_ request: DockerRequest) -> DockerRequest {
        var copy = request
        copy.path = prefix + request.path
        return copy
    }
}

/// Docker Engine: plain HTTP to the port of the controller container, on this
/// Mac or at the local end of an SSH tunnel. No cookies, no cache.
public struct HTTPModelRunnerTransport: ModelRunnerTransport {
    public let baseURL: URL
    let session: URLSession

    public init(baseURL: URL, timeout: TimeInterval = 300) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.connectionProxyDictionary = [:]
        self.session = URLSession(configuration: configuration)
    }

    public func execute(_ request: DockerRequest) async throws -> DockerResponse {
        let (data, response) = try await session.data(for: urlRequest(request))
        return DockerResponse(status: Self.status(response), headers: Self.headers(response), body: data)
    }

    public func stream(_ request: DockerRequest) async throws -> DockerByteStream {
        let (bytes, response) = try await session.bytes(for: urlRequest(request))
        let status = Self.status(response)
        let stream = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        continuation.yield(Data((line + "\n").utf8))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return DockerByteStream(status: status, headers: Self.headers(response), bytes: stream)
    }

    public func shutdown() async {
        session.invalidateAndCancel()
    }

    func urlRequest(_ request: DockerRequest) -> URLRequest {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        components.percentEncodedPath = baseURL.path.trimmingSuffix("/") + request.path
        if !request.query.isEmpty { components.queryItems = request.query }
        var urlRequest = URLRequest(url: components.url ?? baseURL)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        for (name, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: name)
        }
        return urlRequest
    }

    static func status(_ response: URLResponse) -> Int {
        (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    static func headers(_ response: URLResponse) -> [String: String] {
        guard let http = response as? HTTPURLResponse else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            result[String(describing: key)] = String(describing: value)
        }
        return result
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }
}
