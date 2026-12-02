import Foundation
import DockerKit

/// What Gantry does for one dev container folder on one kind of host: the
/// image to pull or build, the container to create, the lifecycle commands
/// and the notes about settings it does not use.
public struct DevContainerPlan: Sendable, Equatable {
    public enum ImageSource: Sendable, Equatable {
        case pull(String)
        case build(ImageBuildSpec)
    }

    /// One lifecycle command, ready to exec.
    public struct Step: Sendable, Equatable {
        /// `postCreateCommand`, or `postCreateCommand (name)` for a named command.
        public var title: String
        /// The command as written, for the log.
        public var display: String
        /// What Gantry execs: `/bin/sh -c <script>`.
        public var argv: [String]
    }

    public enum PlanError: Error, Equatable, LocalizedError {
        case compose
        case noImage
        case dockerfileOutsideContext(dockerfile: String, context: String)
        case invalidRunArgs(String)

        public var errorDescription: String? {
            switch self {
            case .compose:
                String(localized: "Gantry does not support dev containers that use Docker Compose.", bundle: .module)
            case .noImage:
                String(localized: "The configuration has no image and no Dockerfile.", bundle: .module)
            case .dockerfileOutsideContext(let dockerfile, let context):
                String(localized: "The Dockerfile “\(dockerfile)” is not in the build context “\(context)”.", bundle: .module)
            case .invalidRunArgs(let message):
                String(localized: "Gantry cannot read runArgs: \(message)", bundle: .module)
            }
        }
    }

    /// Labels that the devcontainers CLI and VS Code also set.
    public static let localFolderLabel = "devcontainer.local_folder"
    public static let configFileLabel = "devcontainer.config_file"
    /// Keeps a container running when the image command would exit; the same
    /// script as the devcontainers CLI.
    static let keepAliveScript = "echo Container started; trap \"exit 0\" 15; while sleep 1 & wait $!; do :; done"

    public var displayName: String
    public var image: ImageSource
    public var recipe: ContainerRecipe
    public var containerName: String
    public var workspaceFolder: String
    public var localFolder: String
    /// onCreate, updateContent and postCreate commands: only for a new container.
    public var createSteps: [Step]
    /// postStart commands: after each start.
    public var startSteps: [Step]
    public var forwardedPorts: [Int]
    public var notes: [String]

    /// The reference the container uses: the pulled image or the build tag.
    public var imageReference: String {
        switch image {
        case .pull(let reference): reference
        case .build(let spec): spec.tag
        }
    }

    // MARK: - Making a plan

    public static func make(
        config: DevContainerConfig,
        location: DevContainerLocator.Location,
        isAppleHost: Bool,
        localEnv: [String: String] = ProcessInfo.processInfo.environment
    ) throws(PlanError) -> DevContainerPlan {
        if config.dockerComposeFile { throw .compose }
        let localFolder = location.workspace.standardizedFileURL.path
        let slug = slug(location.workspace.lastPathComponent)
        var variables = DevContainerVariables(
            localWorkspaceFolder: localFolder, containerWorkspaceFolder: "", localEnv: localEnv
        )
        let workspaceFolder = config.workspaceFolder.map(variables.substitute)
            ?? "/workspaces/\(location.workspace.lastPathComponent)"
        variables.containerWorkspaceFolder = workspaceFolder

        var notes: [String] = []
        let image = try imageSource(config, location: location, slug: slug, variables: variables, notes: &notes)
        var recipe = ContainerRecipe(image: "")
        switch image {
        case .pull(let reference): recipe.image = reference
        case .build(let spec): recipe.image = spec.tag
        }
        recipe.workdir = workspaceFolder
        recipe.user = config.containerUser.map(variables.substitute) ?? ""
        recipe.labels = [
            .init(key: localFolderLabel, value: localFolder),
            .init(key: configFileLabel, value: location.configFile.standardizedFileURL.path),
        ]
        if config.overrideCommand != false {
            recipe.entrypoint = "/bin/sh"
            recipe.command = ["-c", keepAliveScript]
        }
        addWorkspaceMount(config, localFolder: localFolder, workspaceFolder: workspaceFolder,
                          variables: variables, to: &recipe, notes: &notes)
        addMounts(config, slug: slug, variables: variables, to: &recipe, notes: &notes)
        let forwarded = addPorts(config, to: &recipe, notes: &notes)
        for key in config.containerEnv.keys.sorted() {
            recipe.env.append(.init(key: key, value: variables.substitute(config.containerEnv[key] ?? "")))
        }
        var containerName = "\(slug)-devcontainer"
        try applyRunArgs(config.runArgs.map(variables.substitute), to: &recipe, name: &containerName, notes: &notes)
        notes += unusedNotes(config, location: location)
        notes += recipe.hostWarnings(isAppleHost: isAppleHost)

        let prelude = shellPrelude(workspaceFolder: workspaceFolder, remoteEnv: config.remoteEnv, variables: variables)
        var createSteps: [Step] = []
        for (key, command) in [
            ("onCreateCommand", config.onCreateCommand),
            ("updateContentCommand", config.updateContentCommand),
            ("postCreateCommand", config.postCreateCommand),
        ] {
            createSteps += steps(key, command, prelude: prelude)
        }
        return DevContainerPlan(
            displayName: config.name ?? location.workspace.lastPathComponent,
            image: image,
            recipe: recipe,
            containerName: containerName,
            workspaceFolder: workspaceFolder,
            localFolder: localFolder,
            createSteps: createSteps,
            startSteps: steps("postStartCommand", config.postStartCommand, prelude: prelude),
            forwardedPorts: forwarded,
            notes: notes
        )
    }

    /// The create request for the plan's container.
    public func createRequest(isAppleHost: Bool) -> ContainerCreateRequest {
        recipe.createRequest(name: containerName, isAppleHost: isAppleHost)
    }

    // MARK: - Image

    private static func imageSource(
        _ config: DevContainerConfig,
        location: DevContainerLocator.Location,
        slug: String,
        variables: DevContainerVariables,
        notes: inout [String]
    ) throws(PlanError) -> ImageSource {
        if let build = config.build {
            let base = location.configFolder.standardizedFileURL
            let context = URL(fileURLWithPath: variables.substitute(build.context), relativeTo: base).standardizedFileURL
            let dockerfile = URL(fileURLWithPath: variables.substitute(build.dockerfile), relativeTo: base).standardizedFileURL
            guard let relative = relativePath(of: dockerfile, in: context) else {
                throw .dockerfileOutsideContext(dockerfile: dockerfile.path, context: context.path)
            }
            if !build.options.isEmpty {
                let options = build.options.joined(separator: " ")
                notes.append(String(localized: "The build options “\(options)” are not used.", bundle: .module))
            }
            if config.image != nil {
                notes.append(String(localized: "The configuration has an image and a Dockerfile. Gantry builds the Dockerfile.", bundle: .module))
            }
            return .build(ImageBuildSpec(
                contextPath: context.path,
                dockerfile: relative,
                tag: "devcontainer-\(slug):latest",
                buildArgs: build.args.mapValues(variables.substitute),
                target: build.target
            ))
        }
        guard let image = config.image else { throw .noImage }
        return .pull(variables.substitute(image))
    }

    static func relativePath(of file: URL, in folder: URL) -> String? {
        let folderParts = folder.pathComponents
        let fileParts = file.pathComponents
        guard fileParts.count > folderParts.count, Array(fileParts.prefix(folderParts.count)) == folderParts else {
            return nil
        }
        return fileParts.dropFirst(folderParts.count).joined(separator: "/")
    }

    // MARK: - Mounts and ports

    private static func addWorkspaceMount(
        _ config: DevContainerConfig, localFolder: String, workspaceFolder: String,
        variables: DevContainerVariables, to recipe: inout ContainerRecipe, notes: inout [String]
    ) {
        guard let text = config.workspaceMount else {
            recipe.volumes.append(.init(source: localFolder, target: workspaceFolder))
            return
        }
        let raw = variables.substitute(text)
        if let mount = DevContainerMount.parse(raw), !mount.source.isEmpty, ["bind", "volume"].contains(mount.type) {
            recipe.volumes.append(.init(source: mount.source, target: mount.target, readOnly: mount.readOnly))
        } else {
            notes.append(String(localized: "The mount “\(raw)” is not used.", bundle: .module))
        }
    }

    private static func addMounts(
        _ config: DevContainerConfig, slug: String, variables: DevContainerVariables,
        to recipe: inout ContainerRecipe, notes: inout [String]
    ) {
        for mount in config.mounts {
            let source = variables.substitute(mount.source)
            let target = variables.substitute(mount.target)
            switch mount.type {
            case "bind" where !source.isEmpty:
                recipe.volumes.append(.init(source: source, target: target, readOnly: mount.readOnly))
            case "volume":
                // A volume without a source gets a stable name, so a second
                // start finds the same data.
                let name = source.isEmpty ? "\(slug)-\(Self.slug((target as NSString).lastPathComponent))" : source
                recipe.volumes.append(.init(source: name, target: target, readOnly: mount.readOnly))
            default:
                let raw = mount.raw.isEmpty ? "type=\(mount.type),target=\(target)" : variables.substitute(mount.raw)
                notes.append(String(localized: "The mount “\(raw)” is not used.", bundle: .module))
            }
        }
        for raw in config.invalidMounts {
            notes.append(String(localized: "The mount “\(raw)” is not used.", bundle: .module))
        }
    }

    /// Publishes each port number on the same host port. Returns the ports.
    private static func addPorts(
        _ config: DevContainerConfig, to recipe: inout ContainerRecipe, notes: inout [String]
    ) -> [Int] {
        var numbers: [Int] = []
        for port in config.forwardPorts + config.appPort {
            switch port {
            case .number(let number):
                if !numbers.contains(number) {
                    numbers.append(number)
                    recipe.ports.append(.init(host: String(number), container: String(number)))
                }
            case .text(let text):
                let parts = text.split(separator: ":").map(String.init)
                if parts.count == 2, let host = Int(parts[0]), let container = Int(parts[1]) {
                    recipe.ports.append(.init(host: String(host), container: String(container)))
                    numbers.append(host)
                } else {
                    notes.append(String(localized: "The port “\(text)” is not used. Gantry publishes port numbers only.", bundle: .module))
                }
            }
        }
        return numbers
    }

    // MARK: - runArgs

    private static func applyRunArgs(
        _ words: [String], to recipe: inout ContainerRecipe, name: inout String, notes: inout [String]
    ) throws(PlanError) {
        guard !words.isEmpty else { return }
        let parsed: RunCommandParser.Result
        do {
            parsed = try RunCommandParser.parseOptions(words)
        } catch {
            throw .invalidRunArgs(error.errorDescription ?? "")
        }
        let extra = parsed.recipe
        if !extra.name.isEmpty { name = extra.name }
        recipe.ports += extra.ports
        recipe.env += extra.env
        recipe.envFiles += extra.envFiles
        recipe.volumes += extra.volumes
        recipe.labels += extra.labels
        recipe.kernelArgs += extra.kernelArgs
        if !extra.network.isEmpty { recipe.network = extra.network }
        if extra.restartPolicy != "no" { recipe.restartPolicy = extra.restartPolicy }
        if !extra.cpus.isEmpty { recipe.cpus = extra.cpus }
        if !extra.memory.isEmpty { recipe.memory = extra.memory }
        if !extra.user.isEmpty { recipe.user = extra.user }
        if !extra.workdir.isEmpty { recipe.workdir = extra.workdir }
        if !extra.entrypoint.isEmpty { recipe.entrypoint = extra.entrypoint }
        if !extra.dnsDomain.isEmpty { recipe.dnsDomain = extra.dnsDomain }
        if !extra.kernel.isEmpty { recipe.kernel = extra.kernel }
        recipe.autoRemove = recipe.autoRemove || extra.autoRemove
        for item in parsed.unsupported {
            notes.append(String(localized: "The run argument “\(item.raw)” is not used.", bundle: .module))
        }
        notes += parsed.notes
    }

    // MARK: - Notes

    private static func unusedNotes(_ config: DevContainerConfig, location: DevContainerLocator.Location) -> [String] {
        var notes: [String] = []
        if !location.alternatives.isEmpty {
            let used = location.configFile.deletingLastPathComponent().lastPathComponent
            notes.append(String(localized: "The folder has more than one configuration. Gantry uses “\(used)”.", bundle: .module))
        }
        if !config.features.isEmpty {
            let list = config.features.joined(separator: ", ")
            notes.append(String(localized: "Gantry does not install dev container features yet. The container starts without: \(list).", bundle: .module))
        }
        if config.initializeCommand != nil {
            notes.append(String(localized: "Gantry does not run initializeCommand, because it runs on this Mac.", bundle: .module))
        }
        if config.postAttachCommand != nil {
            notes.append(String(localized: "Gantry does not run postAttachCommand.", bundle: .module))
        }
        if let user = config.remoteUser {
            notes.append(String(localized: "Commands and the terminal run as the container user, not as the remote user “\(user)”.", bundle: .module))
        }
        if !config.ignoredKeys.isEmpty {
            let keys = config.ignoredKeys.joined(separator: ", ")
            notes.append(String(localized: "These settings are not used: \(keys).", bundle: .module))
        }
        return notes
    }

    // MARK: - Lifecycle commands

    private static func steps(_ key: String, _ command: DevContainerCommand?, prelude: String) -> [Step] {
        switch command {
        case nil:
            return []
        case .shell(let text):
            return [Step(title: key, display: text, argv: ["/bin/sh", "-c", prelude + text])]
        case .exec(let words):
            let joined = ShellQuoting.join(words)
            return [Step(title: key, display: joined, argv: ["/bin/sh", "-c", prelude + "exec " + joined])]
        case .named(let entries):
            return entries.flatMap { entry in
                steps("\(key) (\(entry.name))", entry.command, prelude: prelude)
            }
        }
    }

    /// `cd` to the workspace and `export` the remote environment. The Apple
    /// exec has no working directory or environment of its own.
    static func shellPrelude(
        workspaceFolder: String, remoteEnv: [String: String], variables: DevContainerVariables
    ) -> String {
        var script = "cd \(singleQuoted(workspaceFolder)) 2>/dev/null || true\n"
        for key in remoteEnv.keys.sorted() where isShellName(key) {
            let value = variables.substitute(remoteEnv[key] ?? "")
            script += "export \(key)=\(shellValue(value))\n"
        }
        return script
    }

    /// Literal parts in single quotes; `${containerEnv:NAME}` reads the
    /// variable in the container.
    static func shellValue(_ value: String) -> String {
        let pieces = DevContainerVariables.containerEnvPieces(value)
        guard !pieces.isEmpty else { return "''" }
        return pieces.map { piece in
            switch piece {
            case .literal(let text): singleQuoted(text)
            case .containerEnv(let name, let fallback) where isShellName(name):
                fallback.map { "\"${\(name):-$(printf %s \(singleQuoted($0)))}\"" } ?? "\"${\(name)}\""
            case .containerEnv: "''"
            }
        }.joined()
    }

    static func singleQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func isShellName(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first, first == "_" || CharacterSet.letters.contains(first) else {
            return false
        }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && CharacterSet.alphanumerics.contains($0)) }
    }

    /// Lowercase `[a-z0-9._-]`, for image tags and container names.
    static func slug(_ text: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789._-")
        var name = String(text.lowercased().map { allowed.contains($0) ? $0 : "-" })
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        return name.isEmpty ? "workspace" : name
    }
}
