import Foundation

/// The file-system reads that ``DevContainerLocator`` needs.
public protocol DevContainerFileSystem: Sendable {
    func isFile(_ url: URL) -> Bool
    func isDirectory(_ url: URL) -> Bool
    func directories(in url: URL) -> [URL]
    func read(_ url: URL) throws -> String
}

public struct LocalDevContainerFileSystem: DevContainerFileSystem {
    public init() {}

    public func isFile(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && !dir.boolValue
    }

    public func isDirectory(_ url: URL) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue
    }

    public func directories(in url: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return items.filter(isDirectory)
    }

    public func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }
}

/// Finds the `devcontainer.json` of a project folder.
public enum DevContainerLocator {
    public struct Location: Equatable, Sendable {
        /// The project folder (`${localWorkspaceFolder}`).
        public var workspace: URL
        /// The configuration file.
        public var configFile: URL
        /// Other configurations in `.devcontainer/<name>/`, when one was chosen
        /// from several.
        public var alternatives: [URL]

        /// The folder of the configuration file; `build` paths are relative to it.
        public var configFolder: URL { configFile.deletingLastPathComponent() }
    }

    /// The configuration for `url`: a project folder, or a configuration file
    /// itself. Order: `.devcontainer/devcontainer.json`, `.devcontainer.json`,
    /// then `.devcontainer/<name>/devcontainer.json` by name.
    public static func locate(_ url: URL, fileSystem: any DevContainerFileSystem = LocalDevContainerFileSystem()) -> Location? {
        let url = url.standardizedFileURL
        if fileSystem.isFile(url) { return location(forFile: url) }
        guard fileSystem.isDirectory(url) else { return nil }
        let folder = url.appendingPathComponent(".devcontainer", isDirectory: true)
        let main = folder.appendingPathComponent("devcontainer.json")
        if fileSystem.isFile(main) { return Location(workspace: url, configFile: main, alternatives: []) }
        let root = url.appendingPathComponent(".devcontainer.json")
        if fileSystem.isFile(root) { return Location(workspace: url, configFile: root, alternatives: []) }
        let nested = fileSystem.directories(in: folder)
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { $0.appendingPathComponent("devcontainer.json") }
            .filter(fileSystem.isFile)
        guard let first = nested.first else { return nil }
        return Location(workspace: url, configFile: first, alternatives: Array(nested.dropFirst()))
    }

    /// A configuration file chosen directly: the project folder is the parent
    /// of `.devcontainer`, or the folder of a `.devcontainer.json`.
    static func location(forFile file: URL) -> Location? {
        let name = file.lastPathComponent
        guard name == "devcontainer.json" || name == ".devcontainer.json" else { return nil }
        var folder = file.deletingLastPathComponent()
        if name == "devcontainer.json" {
            while folder.lastPathComponent != ".devcontainer", folder.pathComponents.count > 1 {
                folder.deleteLastPathComponent()
            }
            guard folder.lastPathComponent == ".devcontainer" else { return nil }
            folder.deleteLastPathComponent()
        }
        return Location(workspace: folder, configFile: file, alternatives: [])
    }
}
