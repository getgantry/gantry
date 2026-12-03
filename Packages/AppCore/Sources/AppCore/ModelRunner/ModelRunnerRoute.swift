import Foundation
import DockerKit

/// How Gantry reaches Docker Model Runner on a Docker host.
public enum ModelRunnerRoute: Sendable, Hashable {
    /// Docker Desktop: through the Engine socket (`/exp/vDD4.40`).
    case desktop
    /// Docker Engine: the controller container publishes `port` on the
    /// loopback of the host.
    case engine(port: Int)
    /// A DMR server at a fixed URL (the Debug override for UI checks).
    case custom(URL)
}

/// Finds the route from the Engine info and the controller containers.
/// Labels from `cmd/cli/pkg/standalone/labels.go` of docker/model-runner.
public enum ModelRunnerLocator {
    public static let defaultPort = 12434
    public static let controllerLabels = [
        "com.docker.desktop.service",
        "com.docker.model-runner.role=controller"
    ]

    /// Docker Desktop reports "Docker Desktop" as its operating system.
    public static func isDockerDesktop(operatingSystem: String) -> Bool {
        operatingSystem.localizedCaseInsensitiveContains("Docker Desktop")
    }

    /// The route, or nil when no running controller container exists.
    public static func route(operatingSystem: String, controllers: [ContainerSummary]) -> ModelRunnerRoute? {
        if isDockerDesktop(operatingSystem: operatingSystem) { return .desktop }
        guard let controller = controllers.first(where: { $0.state.isRunning && isController($0) }) else { return nil }
        return .engine(port: publishedPort(of: controller) ?? defaultPort)
    }

    static func isController(_ container: ContainerSummary) -> Bool {
        container.labels["com.docker.model-runner.role"] == "controller"
    }

    /// The host port of the controller that the loopback of the host can reach:
    /// a loopback or wildcard bind. The bridge gateway bind is skipped.
    static func publishedPort(of container: ContainerSummary) -> Int? {
        let reachable: Set<String> = ["", "127.0.0.1", "0.0.0.0", "::", "::1"]
        let tcp = container.ports.filter { $0.type == "tcp" && ($0.publicPort ?? 0) > 0 }
        let candidates = tcp.filter { reachable.contains($0.ip ?? "") }
        let preferred = candidates.first { $0.privatePort == defaultPort } ?? candidates.first
        return preferred?.publicPort
    }
}

/// The OpenAI-compatible base URLs that the endpoint box shows. From
/// "Determine the base URL" of https://docs.docker.com/ai/model-runner/api-reference/.
public struct ModelRunnerEndpoints: Sendable, Equatable {
    /// For programs on the host (on the remote host for an SSH host).
    public var host: String
    /// For containers on the same Engine.
    public var containers: String
    /// Docker Desktop serves the host URL only when its TCP option is on.
    public var needsDesktopTCP: Bool

    public init(route: ModelRunnerRoute) {
        switch route {
        case .desktop:
            host = "http://localhost:\(ModelRunnerLocator.defaultPort)/engines/v1"
            containers = "http://model-runner.docker.internal/engines/v1"
            needsDesktopTCP = true
        case .engine(let port):
            host = "http://localhost:\(port)/engines/v1"
            containers = "http://172.17.0.1:\(port)/engines/v1"
            needsDesktopTCP = false
        case .custom(let url):
            let base = url.absoluteString.hasSuffix("/") ? String(url.absoluteString.dropLast()) : url.absoluteString
            host = base + "/engines/v1"
            containers = base + "/engines/v1"
            needsDesktopTCP = false
        }
    }
}

/// Sums the bytes of the layers of a model pull.
public struct ModelPullTracker: Sendable, Equatable {
    private var layers: [String: (size: Int64, current: Int64)] = [:]
    private var order: [String] = []
    public private(set) var total: Int64 = 0
    /// The last message of a success or warning line.
    public private(set) var note: String?

    public init() {}

    public static func == (lhs: ModelPullTracker, rhs: ModelPullTracker) -> Bool {
        lhs.total == rhs.total && lhs.done == rhs.done && lhs.note == rhs.note
    }

    public mutating func apply(_ message: ModelPullMessage) {
        switch message.kind {
        case .progress:
            if message.total > 0 { total = message.total }
            guard let layer = message.layer else { return }
            let key = layer.id ?? "layer-\(order.count)"
            if layers[key] == nil { order.append(key) }
            layers[key] = (layer.size, max(layer.current, layers[key]?.current ?? 0))
        case .success, .warning:
            note = message.message
        case .error, .unknown:
            break
        }
    }

    /// Bytes done of all layers seen so far.
    public var done: Int64 {
        layers.values.reduce(0) { $0 + $1.current }
    }

    public var fraction: Double? {
        total > 0 ? min(Double(done) / Double(total), 1) : nil
    }

    public var progress: OperationProgress {
        total > 0 ? OperationProgress(bytes: .init(done: done, total: total)) : .none
    }
}
