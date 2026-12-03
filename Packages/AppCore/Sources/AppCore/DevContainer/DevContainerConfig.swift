import Foundation

/// A lifecycle command of `devcontainer.json`: a shell string, an argument
/// array (no shell), or named commands that the devcontainers CLI runs in
/// parallel. Gantry runs named commands one after the other, by name.
public enum DevContainerCommand: Equatable, Sendable {
    case shell(String)
    case exec([String])
    case named([(name: String, command: DevContainerCommand)])

    public static func == (lhs: DevContainerCommand, rhs: DevContainerCommand) -> Bool {
        switch (lhs, rhs) {
        case let (.shell(a), .shell(b)): a == b
        case let (.exec(a), .exec(b)): a == b
        case let (.named(a), .named(b)):
            a.count == b.count && zip(a, b).allSatisfy { $0.name == $1.name && $0.command == $1.command }
        default: false
        }
    }

    /// Nil for an empty or unknown value.
    init?(json: Any?) {
        switch json {
        case let text as String:
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            self = .shell(text)
        case let array as [Any]:
            let words = array.compactMap { $0 as? String }
            guard !words.isEmpty, words.count == array.count else { return nil }
            self = .exec(words)
        case let object as [String: Any]:
            let entries = object.keys.sorted().compactMap { key in
                DevContainerCommand(json: object[key]).map { (name: key, command: $0) }
            }
            guard !entries.isEmpty else { return nil }
            self = .named(entries)
        default:
            return nil
        }
    }
}

/// One entry of `mounts`: the Docker `--mount` string or an object with
/// `source`, `target` and `type`.
public struct DevContainerMount: Equatable, Sendable {
    public var type: String
    public var source: String
    public var target: String
    public var readOnly: Bool
    /// The text as written, for notes.
    public var raw: String

    public init(type: String = "bind", source: String, target: String, readOnly: Bool = false, raw: String = "") {
        self.type = type
        self.source = source
        self.target = target
        self.readOnly = readOnly
        self.raw = raw
    }

    /// `type=bind,source=/a,target=/b,consistency=cached`. Nil without a target.
    public static func parse(_ text: String) -> DevContainerMount? {
        var mount = DevContainerMount(source: "", target: "", raw: text)
        mount.type = "volume"
        for part in text.split(separator: ",") {
            let pieces = part.split(separator: "=", maxSplits: 1).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            let key = pieces[0].lowercased()
            let value = pieces.count > 1 ? pieces[1] : ""
            switch key {
            case "type": mount.type = value.lowercased()
            case "source", "src": mount.source = value
            case "target", "destination", "dst": mount.target = value
            case "readonly", "ro": mount.readOnly = !["false", "0"].contains(value.lowercased())
            default: break
            }
        }
        return mount.target.isEmpty ? nil : mount
    }

    init?(json: Any?) {
        if let text = json as? String {
            guard let mount = Self.parse(text) else { return nil }
            self = mount
        } else if let object = json as? [String: Any] {
            let target = (object["target"] as? String) ?? ""
            guard !target.isEmpty else { return nil }
            self.init(
                type: ((object["type"] as? String) ?? "bind").lowercased(),
                source: (object["source"] as? String) ?? "",
                target: target,
                readOnly: (object["readonly"] as? Bool) ?? (object["readOnly"] as? Bool) ?? false,
                raw: Self.describe(object)
            )
        } else {
            return nil
        }
    }

    private static func describe(_ object: [String: Any]) -> String {
        ["type", "source", "target"].compactMap { key in
            (object[key] as? String).map { "\(key)=\($0)" }
        }.joined(separator: ",")
    }
}

/// A port of `forwardPorts` or `appPort`: a number, or `"host:port"` that
/// names a Compose service (not usable here).
public enum DevContainerPort: Equatable, Sendable {
    case number(Int)
    /// `"3000:3000"` in `appPort`, or `"db:5432"` in `forwardPorts`.
    case text(String)

    init?(json: Any?) {
        if let number = json as? Int, (1...65535).contains(number) {
            self = .number(number)
        } else if let text = json as? String, !text.isEmpty {
            if let number = Int(text), (1...65535).contains(number) {
                self = .number(number)
            } else {
                self = .text(text)
            }
        } else {
            return nil
        }
    }

    static func list(_ json: Any?) -> [DevContainerPort] {
        if let array = json as? [Any] { return array.compactMap(DevContainerPort.init(json:)) }
        return DevContainerPort(json: json).map { [$0] } ?? []
    }
}

/// The parts of `devcontainer.json` that Gantry reads. Everything else is in
/// ``ignoredKeys`` so that the sheet can list it.
public struct DevContainerConfig: Equatable, Sendable {
    public struct Build: Equatable, Sendable {
        public var dockerfile: String
        public var context: String
        public var args: [String: String]
        public var target: String?
        /// `build.options`: extra `docker build` flags. Not used.
        public var options: [String]
    }

    public var name: String?
    public var image: String?
    public var build: Build?
    public var dockerComposeFile: Bool
    public var forwardPorts: [DevContainerPort]
    public var appPort: [DevContainerPort]
    public var containerEnv: [String: String]
    public var remoteEnv: [String: String]
    public var mounts: [DevContainerMount]
    /// Entries of `mounts` that Gantry cannot read.
    public var invalidMounts: [String]
    public var workspaceFolder: String?
    public var workspaceMount: String?
    public var runArgs: [String]
    public var overrideCommand: Bool?
    public var containerUser: String?
    public var remoteUser: String?
    public var features: [String]
    public var onCreateCommand: DevContainerCommand?
    public var updateContentCommand: DevContainerCommand?
    public var postCreateCommand: DevContainerCommand?
    public var postStartCommand: DevContainerCommand?
    public var postAttachCommand: DevContainerCommand?
    public var initializeCommand: DevContainerCommand?
    /// Keys that are set and that Gantry does not use, sorted.
    public var ignoredKeys: [String]

    /// Keys Gantry reads (or lists on purpose in a note of their own).
    static let knownKeys: Set<String> = [
        "name", "image", "build", "dockerFile", "context", "dockerComposeFile", "service", "runServices",
        "forwardPorts", "appPort", "containerEnv", "remoteEnv", "mounts", "workspaceFolder",
        "workspaceMount", "runArgs", "overrideCommand", "containerUser", "remoteUser", "features",
        "onCreateCommand", "updateContentCommand", "postCreateCommand", "postStartCommand",
        "postAttachCommand", "initializeCommand", "$schema",
    ]

    /// Parses the JSONC text of a configuration file.
    public static func parse(_ text: String) throws(JSONC.ParseError) -> DevContainerConfig {
        DevContainerConfig(json: try JSONC.object(text))
    }

    public init(json: [String: Any]) {
        name = Self.string(json["name"])
        image = Self.string(json["image"])
        build = Self.build(json)
        dockerComposeFile = json["dockerComposeFile"] != nil
        forwardPorts = DevContainerPort.list(json["forwardPorts"])
        appPort = DevContainerPort.list(json["appPort"])
        containerEnv = Self.stringMap(json["containerEnv"])
        remoteEnv = Self.stringMap(json["remoteEnv"])
        let rawMounts = (json["mounts"] as? [Any]) ?? []
        mounts = rawMounts.compactMap(DevContainerMount.init(json:))
        invalidMounts = rawMounts.filter { DevContainerMount(json: $0) == nil }.map { "\($0)" }
        workspaceFolder = Self.string(json["workspaceFolder"])
        workspaceMount = Self.string(json["workspaceMount"])
        runArgs = ((json["runArgs"] as? [Any]) ?? []).compactMap { $0 as? String }
        overrideCommand = json["overrideCommand"] as? Bool
        containerUser = Self.string(json["containerUser"])
        remoteUser = Self.string(json["remoteUser"])
        features = ((json["features"] as? [String: Any]) ?? [:]).keys.sorted()
        onCreateCommand = DevContainerCommand(json: json["onCreateCommand"])
        updateContentCommand = DevContainerCommand(json: json["updateContentCommand"])
        postCreateCommand = DevContainerCommand(json: json["postCreateCommand"])
        postStartCommand = DevContainerCommand(json: json["postStartCommand"])
        postAttachCommand = DevContainerCommand(json: json["postAttachCommand"])
        initializeCommand = DevContainerCommand(json: json["initializeCommand"])
        ignoredKeys = json.keys.filter { !Self.knownKeys.contains($0) }.sorted()
    }

    private static func string(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Values may be strings, numbers or booleans; others are left out.
    private static func stringMap(_ value: Any?) -> [String: String] {
        guard let object = value as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, item) in object {
            switch item {
            case let text as String: result[key] = text
            case let number as NSNumber:
                result[key] = CFGetTypeID(number) == CFBooleanGetTypeID()
                    ? (number.boolValue ? "true" : "false")
                    : number.stringValue
            default: break
            }
        }
        return result
    }

    /// `build`, or the older top-level `dockerFile` and `context`.
    private static func build(_ json: [String: Any]) -> Build? {
        let object = (json["build"] as? [String: Any]) ?? [:]
        let dockerfile = string(object["dockerfile"]) ?? string(object["dockerFile"]) ?? string(json["dockerFile"])
        guard let dockerfile else { return nil }
        return Build(
            dockerfile: dockerfile,
            context: string(object["context"]) ?? string(json["context"]) ?? ".",
            args: stringMap(object["args"]),
            target: string(object["target"]),
            options: ((object["options"] as? [Any]) ?? []).compactMap { $0 as? String }
        )
    }
}
