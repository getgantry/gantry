import Foundation

/// A Docker tool that a user can move away from.
public enum DockerTool: String, CaseIterable, Sendable, Hashable, Codable {
    case dockerDesktop
    case orbStack
    case colima
    case rancherDesktop

    /// The product name. Product names are not translated.
    public var displayName: String {
        switch self {
        case .dockerDesktop: "Docker Desktop"
        case .orbStack: "OrbStack"
        case .colima: "Colima"
        case .rancherDesktop: "Rancher Desktop"
        }
    }

    var appBundle: String? {
        switch self {
        case .dockerDesktop: "Docker.app"
        case .orbStack: "OrbStack.app"
        case .colima: nil
        case .rancherDesktop: "Rancher Desktop.app"
        }
    }

    var program: String? { self == .colima ? "colima" : nil }

    /// The context that the tool makes for its default engine.
    var primaryContext: String {
        switch self {
        case .dockerDesktop: "desktop-linux"
        case .orbStack: "orbstack"
        case .colima: "colima"
        case .rancherDesktop: "rancher-desktop"
        }
    }

    /// The folder below the home folder that holds the sockets of the tool.
    var stateFolder: String {
        switch self {
        case .dockerDesktop: ".docker/run"
        case .orbStack: ".orbstack"
        case .colima: ".colima"
        case .rancherDesktop: ".rd"
        }
    }

    func ownsContext(_ name: String) -> Bool {
        name == primaryContext || (self == .colima && name.hasPrefix("colima-"))
    }
}

/// Where Gantry looks for Docker tools. Tests use a fixture folder.
public struct MigrationEnvironment: Sendable, Equatable {
    public var home: String
    public var applicationFolders: [String]
    public var programFolders: [String]
    /// The system socket, often a link to the socket of one tool.
    public var systemSocket: String

    public init(home: String, applicationFolders: [String], programFolders: [String], systemSocket: String) {
        self.home = home
        self.applicationFolders = applicationFolders
        self.programFolders = programFolders
        self.systemSocket = systemSocket
    }

    /// All paths below `root`, as if it were `/` and the home folder.
    public static func rooted(at root: String) -> MigrationEnvironment {
        MigrationEnvironment(
            home: root,
            applicationFolders: [root + "/Applications"],
            programFolders: [root + "/bin"],
            systemSocket: root + "/var/run/docker.sock"
        )
    }

    /// The real Mac. TEST SEAM: `GANTRY_MIGRATION_HOME` puts every path
    /// below that folder, so a Debug build can show a fixture.
    public static func live(environment: [String: String] = ProcessInfo.processInfo.environment) -> MigrationEnvironment {
        if let root = environment["GANTRY_MIGRATION_HOME"], !root.isEmpty { return rooted(at: root) }
        let home = NSHomeDirectory()
        return MigrationEnvironment(
            home: home,
            applicationFolders: ["/Applications", home + "/Applications"],
            programFolders: ["/opt/homebrew/bin", "/usr/local/bin"],
            systemSocket: "/var/run/docker.sock"
        )
    }

    var contextsDirectory: URL {
        URL(fileURLWithPath: home).appendingPathComponent(".docker/contexts/meta", isDirectory: true)
    }
}

/// Why Gantry thinks that a tool is on this Mac.
public enum MigrationEvidence: Hashable, Sendable {
    case app(String)
    case program(String)
    case socket(String)
    case context(String)
}

/// A context or a socket that Gantry can add as a host.
public struct HostCandidate: Identifiable, Hashable, Sendable {
    public enum Endpoint: Hashable, Sendable {
        case socket(String)
        case ssh(SSHEndpoint)
        case unsupported(String)
    }

    public var name: String
    /// The Docker context, or nil for a socket without a context.
    public var contextName: String?
    public var endpoint: Endpoint
    public var tool: DockerTool?

    public var id: String { contextName.map { "context:" + $0 } ?? "socket:\(endpoint)" }

    public init(name: String, contextName: String?, endpoint: Endpoint, tool: DockerTool?) {
        self.name = name
        self.contextName = contextName
        self.endpoint = endpoint
        self.tool = tool
    }
}

/// One tool that Gantry found, with what it found.
public struct DetectedTool: Identifiable, Hashable, Sendable {
    public var tool: DockerTool
    public var evidence: [MigrationEvidence]
    /// A socket file of the tool is there. The tool can still be stopped
    /// with a stale socket; then its host shows the connection error.
    public var isRunning: Bool
    public var candidates: [HostCandidate]

    public var id: DockerTool { tool }
}

/// The result of one look at the Mac.
public struct MigrationScan: Hashable, Sendable {
    public var tools: [DetectedTool]
    /// Contexts that belong to no known tool, for example `ssh://` ones.
    public var otherCandidates: [HostCandidate]

    public var isEmpty: Bool { tools.isEmpty && otherCandidates.isEmpty }
    public var allCandidates: [HostCandidate] { tools.flatMap(\.candidates) + otherCandidates }
}

/// Finds Docker Desktop, OrbStack, Colima and Rancher Desktop from their
/// apps, sockets and Docker contexts. It reads files only; it starts nothing.
public enum MigrationDetector {
    public static func detect(in env: MigrationEnvironment = .live()) -> MigrationScan {
        let contexts = DockerContextStore.list(contextsDirectory: env.contextsDirectory)
        var used: Set<String> = []
        var tools: [DetectedTool] = []
        let systemTarget = MigrationPaths.linkTarget(env.systemSocket)
        for tool in DockerTool.allCases {
            var found = detect(tool, env: env, contexts: contexts, used: &used)
            if let systemTarget, MigrationPaths.isBelow(systemTarget, folder: env.home + "/" + tool.stateFolder) {
                found.evidence.append(.socket(env.systemSocket))
            }
            if !found.evidence.isEmpty { tools.append(found) }
        }
        let others = contexts.filter { !used.contains($0.name) }.map {
            HostCandidate(name: $0.name, contextName: $0.name, endpoint: endpoint(for: $0.host), tool: nil)
        }
        return MigrationScan(tools: tools, otherCandidates: others)
    }

    private static func detect(
        _ tool: DockerTool, env: MigrationEnvironment, contexts: [DockerContextStore.Entry], used: inout Set<String>
    ) -> DetectedTool {
        let fm = FileManager.default
        var evidence: [MigrationEvidence] = []
        if let bundle = tool.appBundle {
            for folder in env.applicationFolders where fm.fileExists(atPath: folder + "/" + bundle) {
                evidence.append(.app(folder + "/" + bundle))
            }
        }
        if let program = tool.program {
            for folder in env.programFolders where fm.fileExists(atPath: folder + "/" + program) {
                evidence.append(.program(folder + "/" + program))
            }
        }
        let sockets = socketPaths(of: tool, home: env.home).filter { fm.fileExists(atPath: $0) }
        evidence += sockets.map(MigrationEvidence.socket)

        let stateFolder = env.home + "/" + tool.stateFolder
        var candidates: [HostCandidate] = []
        for context in contexts {
            let target = endpoint(for: context.host)
            let ownsSocket: Bool = if case .socket(let path) = target {
                MigrationPaths.isBelow(path, folder: stateFolder)
            } else { false }
            guard tool.ownsContext(context.name) || ownsSocket else { continue }
            used.insert(context.name)
            evidence.append(.context(context.name))
            let name = context.name == tool.primaryContext ? tool.displayName : "\(tool.displayName) (\(context.name))"
            candidates.append(HostCandidate(name: name, contextName: context.name, endpoint: target, tool: tool))
        }
        // A socket without a context still makes a host.
        for socket in sockets where !candidates.contains(where: { $0.endpoint.socketPath.map { MigrationPaths.same($0, socket) } ?? false }) {
            candidates.append(HostCandidate(
                name: socketName(tool: tool, socket: socket, home: env.home), contextName: nil, endpoint: .socket(socket), tool: tool
            ))
        }
        return DetectedTool(tool: tool, evidence: evidence, isRunning: !sockets.isEmpty, candidates: candidates)
    }

    /// The socket paths of a tool. Colima has one for each profile folder.
    static func socketPaths(of tool: DockerTool, home: String) -> [String] {
        switch tool {
        case .dockerDesktop: [home + "/.docker/run/docker.sock"]
        case .orbStack: [home + "/.orbstack/run/docker.sock"]
        case .rancherDesktop: [home + "/.rd/docker.sock"]
        case .colima:
            ((try? FileManager.default.contentsOfDirectory(atPath: home + "/.colima")) ?? [])
                .filter { !$0.hasPrefix("_") && !$0.hasPrefix(".") }
                .sorted()
                .map { home + "/.colima/\($0)/docker.sock" }
        }
    }

    static func socketName(tool: DockerTool, socket: String, home: String) -> String {
        guard tool == .colima else { return tool.displayName }
        let profile = URL(fileURLWithPath: socket).deletingLastPathComponent().lastPathComponent
        return profile == "default" ? tool.displayName : "\(tool.displayName) (\(profile))"
    }

    static func endpoint(for host: String) -> HostCandidate.Endpoint {
        switch DockerContextStore.endpoint(for: host) {
        case .unixSocket(let path): .socket(path)
        case .ssh(let host, let port, let user): .ssh(SSHEndpoint(host: host, port: port, username: user))
        case .unsupported(let text): .unsupported(text)
        }
    }
}

extension HostCandidate.Endpoint {
    var socketPath: String? {
        if case .socket(let path) = self { return path }
        return nil
    }
}

/// Path checks that see through `~` and symbolic links.
enum MigrationPaths {
    static func resolved(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).resolvingSymlinksInPath().standardizedFileURL.path
    }

    static func same(_ a: String, _ b: String) -> Bool {
        a == b || resolved(a) == resolved(b)
    }

    static func isBelow(_ path: String, folder: String) -> Bool {
        let check = { (p: String, f: String) in p.hasPrefix(f.hasSuffix("/") ? f : f + "/") }
        return check(path, folder) || check(resolved(path), resolved(folder))
    }

    /// The target of a symbolic link, or nil when `path` is not a link.
    static func linkTarget(_ path: String) -> String? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { return nil }
        if target.hasPrefix("/") { return target }
        return ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(target)
    }
}
