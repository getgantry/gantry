import Foundation

/// Replaces the `${…}` variables of `devcontainer.json`. Unknown variables
/// stay as written. `${containerEnv:NAME}` can only be read in the container;
/// ``containerEnvReferences(in:)`` finds it for the shell.
public struct DevContainerVariables: Sendable {
    public var localWorkspaceFolder: String
    public var containerWorkspaceFolder: String
    public var localEnv: [String: String]

    public init(localWorkspaceFolder: String, containerWorkspaceFolder: String, localEnv: [String: String]) {
        self.localWorkspaceFolder = localWorkspaceFolder
        self.containerWorkspaceFolder = containerWorkspaceFolder
        self.localEnv = localEnv
    }

    public func substitute(_ text: String) -> String {
        guard text.contains("${") else { return text }
        var result = ""
        var rest = Substring(text)
        while let start = rest.range(of: "${") {
            result += rest[..<start.lowerBound]
            guard let end = rest[start.upperBound...].firstIndex(of: "}") else {
                result += rest[start.lowerBound...]
                return result
            }
            let name = String(rest[start.upperBound..<end])
            result += value(for: name) ?? "${\(name)}"
            rest = rest[rest.index(after: end)...]
        }
        return result + rest
    }

    func value(for name: String) -> String? {
        switch name {
        case "localWorkspaceFolder": return localWorkspaceFolder
        case "localWorkspaceFolderBasename": return Self.basename(localWorkspaceFolder)
        case "containerWorkspaceFolder": return containerWorkspaceFolder
        case "containerWorkspaceFolderBasename": return Self.basename(containerWorkspaceFolder)
        default: break
        }
        let parts = name.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        if parts.count >= 2, parts[0] == "localEnv" || parts[0] == "env" {
            return localEnv[parts[1]] ?? (parts.count == 3 ? parts[2] : "")
        }
        return nil
    }

    static func basename(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    /// Splits `text` into literal parts and `${containerEnv:NAME}` references.
    public enum Piece: Equatable, Sendable {
        case literal(String)
        /// The variable name and an optional default.
        case containerEnv(String, String?)
    }

    public static func containerEnvPieces(_ text: String) -> [Piece] {
        var pieces: [Piece] = []
        var rest = Substring(text)
        let marker = "${containerEnv:"
        while let start = rest.range(of: marker),
              let end = rest[start.upperBound...].firstIndex(of: "}") {
            if start.lowerBound > rest.startIndex { pieces.append(.literal(String(rest[..<start.lowerBound]))) }
            let parts = rest[start.upperBound..<end].split(separator: ":", maxSplits: 1).map(String.init)
            pieces.append(.containerEnv(parts.first ?? "", parts.count > 1 ? parts[1] : nil))
            rest = rest[rest.index(after: end)...]
        }
        if !rest.isEmpty { pieces.append(.literal(String(rest))) }
        return pieces
    }
}
