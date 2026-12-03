import Foundation
import DockerKit

/// Whether a host can make container checkpoints (experimental Docker, CRIU).
public enum CheckpointSupport: Equatable, Sendable {
    /// Not decided yet: no `/info`, or the probe has not run.
    case unknown
    /// The engine has no checkpoints (apple/container).
    case unsupportedHost
    /// A Docker daemon that is not in experimental mode.
    case notExperimental
    /// The daemon serves the checkpoint endpoints.
    case supported

    public var isSupported: Bool { self == .supported }

    /// True when the decision needs the probe of the checkpoint endpoint.
    public static func needsProbe(hostSupports: Bool, experimentalBuild: Bool?) -> Bool {
        hostSupports && experimentalBuild == true
    }

    /// The support from the host capability, `ExperimentalBuild` of `/info`
    /// and the status of the probe. A 404 ("No such container") also means
    /// that the experimental endpoint is live.
    public static func decide(hostSupports: Bool, experimentalBuild: Bool?, probeStatus: Int?) -> CheckpointSupport {
        guard hostSupports else { return .unsupportedHost }
        guard let experimentalBuild else { return .unknown }
        guard experimentalBuild else { return .notExperimental }
        switch probeStatus {
        case 200, 404: return .supported
        case 501: return .notExperimental
        default: return .unknown
        }
    }
}

/// Pure rules for the Checkpoints tab: names, default name and error texts.
public enum ContainerCheckpoints {
    /// Why a name cannot be used; nil when it can.
    public enum NameProblem: Equatable, Sendable {
        case empty
        case invalid
        case inUse

        public var message: String {
            switch self {
            case .empty:
                String(localized: "Type a name for the checkpoint.", bundle: .module)
            case .invalid:
                String(
                    localized: "Use letters, digits, “_”, “.” and “-”. Start with a letter or a digit.",
                    bundle: .module
                )
            case .inUse:
                String(localized: "A checkpoint with this name exists.", bundle: .module)
            }
        }
    }

    /// The rule of the Docker daemon: `^[a-zA-Z0-9][a-zA-Z0-9_.-]*$`.
    public static func isValidName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, isASCIIAlnum(first) else { return false }
        return name.unicodeScalars.allSatisfy { isASCIIAlnum($0) || "_.-".unicodeScalars.contains($0) }
    }

    public static func nameProblem(_ name: String, existing: [ContainerCheckpoint]) -> NameProblem? {
        if name.isEmpty { return .empty }
        if !isValidName(name) { return .invalid }
        if existing.contains(where: { $0.name == name }) { return .inUse }
        return nil
    }

    /// A free default name such as `checkpoint-20261203-1405`.
    public static func defaultName(
        at date: Date,
        existing: [ContainerCheckpoint] = [],
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let stamp = String(
            format: "%04d%02d%02d-%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0
        )
        let base = "checkpoint-\(stamp)"
        let names = Set(existing.map(\.name))
        guard names.contains(base) else { return base }
        var index = 2
        while names.contains("\(base)-\(index)") { index += 1 }
        return "\(base)-\(index)"
    }

    /// The kinds of daemon errors that the tab explains.
    public enum Failure: Equatable, Sendable {
        case notExperimental
        case criuMissing
        case criuFailed
        case containerNotRunning
        case other

        /// A short text for the user; the daemon message goes under it.
        public var explanation: String? {
            switch self {
            case .notExperimental:
                String(
                    localized: "The Docker daemon is not in experimental mode. Checkpoints need experimental mode.",
                    bundle: .module
                )
            case .criuMissing:
                String(
                    localized: "CRIU is not installed on the Docker host. Install the criu package on the host, then try again.",
                    bundle: .module
                )
            case .criuFailed:
                String(localized: "CRIU could not save or restore the container.", bundle: .module)
            case .containerNotRunning:
                String(localized: "Only a running container can be saved to a checkpoint.", bundle: .module)
            case .other:
                nil
            }
        }
    }

    /// Sorts a daemon error by its message (real Docker 28 and 29 replies).
    public static func failure(status: Int?, message: String) -> Failure {
        let text = message.lowercased()
        if status == 501 || text.contains("experimental mode") || text.contains("experimental feature") {
            return .notExperimental
        }
        if text.contains("criu") {
            let missing = ["executable file not found", "not found in $path", "no such file"]
            return missing.contains(where: text.contains) ? .criuMissing : .criuFailed
        }
        if text.contains("is not running") { return .containerNotRunning }
        return .other
    }

    public static func failure(for error: Error) -> Failure {
        if case DockerError.apiError(let status, let message) = error {
            return failure(status: status, message: message)
        }
        return .other
    }

    /// The daemon message of an error, without the "Docker API error" prefix.
    public static func daemonMessage(of error: Error) -> String {
        if case DockerError.apiError(_, let message) = error { return message }
        return error.localizedDescription
    }

    private static func isASCIIAlnum(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9": true
        default: false
        }
    }
}
