import Foundation
import Darwin

/// `DockerTransport` backed by the apple/container CLI.
///
/// apple/container exposes no Docker-compatible REST API — its CLI talks XPC
/// to `container-apiserver`. This transport keeps the rest of the app intact
/// by accepting the same `DockerRequest`s the real daemon would receive,
/// invoking the CLI, and synthesizing Docker Engine API responses (via
/// `AppleContainerJSON`). Endpoints the platform genuinely lacks answer
/// `501` with a clear message; the UI additionally hides those features.
public actor AppleContainerTransport: DockerTransport {
    public static let unsupportedMessage = "Not supported by apple/container hosts"

    private let runner: any AppleContainerCLIRunning
    /// The data root to start the services with (see ``AppleDataRoot``).
    private let dataRoot: @Sendable () -> AppleDataRoot

    /// Pending/running exec instances created via `POST /containers/{id}/exec`.
    private struct ExecState {
        var containerID: String
        var command: [String]
        var tty: Bool
        var process: (any AppleCLIInteractiveProcess)?
        var running = false
        var exitCode: Int?
    }

    private var execs: [String: ExecState] = [:]

    /// API server version seen at the connect handshake ("1.6.1"); empty
    /// until then. Gates CLI features that arrived after the 1.0 baseline.
    private var serverVersion = ""

    /// First CLI release with `container commit`.
    public static let commitMinimumVersion = "1.6.0"
    /// First CLI release with `--network <name>,alias=<fqdn>`.
    public static let networkAliasMinimumVersion = "1.6.0"

    /// Cache of the last `image list` JSON, for digest → reference resolution.
    private var lastImagesList: Data?

    /// Per-container previous synthesized CPU counters, so streamed stats
    /// samples carry `precpu_stats` and decode to a meaningful CPU%.
    private var statsBaselines: [String: (cpuTotal: Int64, system: Int64)] = [:]

    public init(
        runner: any AppleContainerCLIRunning,
        dataRoot: @escaping @Sendable () -> AppleDataRoot = { AppleDataRootStore.shared.load() }
    ) {
        self.runner = runner
        self.dataRoot = dataRoot
    }

    /// apple/container builds run through the `container build` CLI, not the
    /// Docker `/build` tar-upload route.
    public nonisolated var usesCLIBuild: Bool { true }

    /// Convenience: discovers the CLI on disk. Returns nil when not installed.
    public init?(cliPathOverride: String? = nil) {
        guard let path = AppleContainerCLIDiscovery.discover(override: cliPathOverride) else {
            return nil
        }
        self.init(runner: AppleContainerProcessRunner(executablePath: path))
    }

    public func shutdown() async {
        for (id, state) in execs {
            if let process = state.process { await process.close() }
            execs[id] = nil
        }
    }

    // MARK: - CLI plumbing

    /// Runs the CLI, mapping a non-zero exit to a Docker-style `apiError`.
    @discardableResult
    private func cli(_ arguments: [String], environment: [String: String] = [:]) async throws -> AppleCLIResult {
        let result = environment.isEmpty
            ? try await runner.run(arguments)
            : try await runner.run(arguments, environment: environment)
        guard result.exitCode == 0 else {
            throw AppleContainerCLIError.fromStderr(result.stderrText, exitCode: result.exitCode)
        }
        return result
    }

    private static func ok(_ body: Data = Data(), status: Int = 200) -> DockerResponse {
        DockerResponse(status: status, headers: [:], body: body)
    }

    private static func unsupported(_ what: String) -> DockerError {
        .apiError(status: 501, message: "\(what): \(unsupportedMessage)")
    }

    /// Strips the `/v1.x` prefix and splits the path into components.
    static func route(for path: String) -> [String] {
        var components = path.split(separator: "/").map(String.init)
        if let first = components.first, first.hasPrefix("v"),
           first.dropFirst().contains(".") {
            components.removeFirst()
        }
        return components
    }

    private static func query(_ request: DockerRequest, _ name: String) -> String? {
        request.query.first { $0.name == name }?.value
    }

    private static func boolQuery(_ request: DockerRequest, _ name: String) -> Bool {
        query(request, name) == "true" || query(request, name) == "1"
    }

    // MARK: - Host facts

    private static func hostCPUCount() -> Int {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        sysctlbyname("hw.ncpu", &value, &size, nil, 0)
        return Int(max(value, 1))
    }

    private static func hostMemoryBytes() -> Int64 {
        var value: Int64 = 0
        var size = MemoryLayout<Int64>.size
        sysctlbyname("hw.memsize", &value, &size, nil, 0)
        return value
    }

    // MARK: - Execute (buffered request/response)

    public func execute(_ request: DockerRequest) async throws -> DockerResponse {
        let route = Self.route(for: request.path)
        // Swift has no array destructuring patterns, so match on
        // (method, component count, first component, last component); the
        // middle component of three-part paths is the resource id.
        let first = route.first ?? ""
        let last = route.last ?? ""
        let id = route.count > 1 ? route[1] : ""

        switch (request.method, route.count, first, last) {
        // Handshake
        case (.get, 1, "version", _):
            return try await version()
        case (.get, 1, "_ping", _):
            return try await ping()
        case (.get, 1, "info", _):
            return try await info()

        // Containers
        case (.get, 2, "containers", "json"):
            let data = try await cli(["list", "--all", "--format", "json"]).stdout
            let all = Self.boolQuery(request, "all")
            return Self.ok(try AppleContainerJSON.containersListBody(fromAppleList: data, all: all))

        case (.get, 3, "containers", "json"):
            return Self.ok(try await inspectContainerBody(id: id))

        case (.post, 2, "containers", "create"):
            return try await createContainer(request)

        case (.post, 3, "containers", "start") where Self.query(request, "checkpoint") != nil:
            throw Self.unsupported("Checkpoints")
        case (.post, 3, "containers", "start"):
            try await cli(["start", id])
            return Self.ok(status: 204)

        case (.post, 3, "containers", "stop"):
            try await cli(stopArguments(id: id, request: request))
            return Self.ok(status: 204)

        case (.post, 3, "containers", "restart"):
            // No `container restart`; a stop (tolerating "already stopped")
            // followed by start is the equivalent.
            _ = try? await cli(stopArguments(id: id, request: request))
            try await cli(["start", id])
            return Self.ok(status: 204)

        case (.post, 3, "containers", "kill"):
            var arguments = ["kill"]
            if let signal = Self.query(request, "signal") {
                arguments += ["--signal", signal]
            }
            arguments.append(id)
            try await cli(arguments)
            return Self.ok(status: 204)

        case (.delete, 2, "containers", _):
            var arguments = ["delete"]
            if Self.boolQuery(request, "force") { arguments.append("--force") }
            arguments.append(id)
            try await cli(arguments)
            return Self.ok(status: 204)

        case (.post, 2, "containers", "prune"):
            let output = try await cli(["prune"]).stdoutText
            return Self.ok(try AppleContainerJSON.pruneBody(
                fromCLIOutput: output, deletedKey: "ContainersDeleted"
            ))

        case (.post, 3, "containers", "wait"):
            return try await waitContainer(id: id)

        case (.post, 3, "containers", "top"), (.get, 3, "containers", "top"):
            return try await topContainer(id: id)

        case (.get, 3, "containers", "stats"):
            return Self.ok(try await statsOnce(id: id))

        // Exec
        case (.post, 3, "containers", "exec"):
            return try createExec(containerID: id, request: request)
        case (.post, 3, "exec", "resize"):
            return resizeExec(id: id, request: request)
        case (.get, 3, "exec", "json"):
            return try inspectExec(id: id)

        // Unsupported container operations
        case (.post, 3, "containers", "pause"),
             (.post, 3, "containers", "unpause"):
            throw Self.unsupported("Pause/unpause")
        case (.post, 3, "containers", "rename"):
            throw Self.unsupported("Renaming containers")
        case (.post, 3, "containers", "update"):
            throw Self.unsupported("Restart policies")
        case (.get, 3, "containers", "changes"):
            throw Self.unsupported("File changes of a container")
        // apple/container has no checkpoint or restore command (1.7.1).
        case (_, 3, "containers", "checkpoints"):
            throw Self.unsupported("Checkpoints")
        case (.delete, 4, "containers", _) where route[2] == "checkpoints":
            throw Self.unsupported("Checkpoints")
        case (.post, 1, "commit", _):
            return try await commitContainer(request)
        case (.put, 3, "containers", "archive"):
            return try await uploadArchive(containerID: id, request: request)
        case (_, 3, "containers", "archive"):
            throw Self.unsupported("Reading files from this container")

        // Images
        case (.get, 2, "images", "json"):
            let data = try await cli(["image", "list", "--format", "json"]).stdout
            lastImagesList = data
            return Self.ok(try AppleContainerJSON.imagesListBody(fromAppleList: data))

        case (.get, 3, "images", "json"):
            let reference = try await imageReference(forID: id)
            let data = try await cli(["image", "inspect", reference]).stdout
            return Self.ok(try AppleContainerJSON.imageInspectBody(fromAppleInspect: data))

        case (.delete, 2, "images", _):
            var arguments = ["image", "delete"]
            if Self.boolQuery(request, "force") { arguments.append("--force") }
            arguments.append(try await imageReference(forID: id))
            try await cli(arguments)
            // Docker answers 200 with a delete report; the client only checks
            // the status, so an empty array suffices.
            return Self.ok(try AppleContainerJSON.encode([[String: String]]()))

        case (.post, 3, "images", "tag"):
            guard let repo = Self.query(request, "repo") else {
                throw DockerError.apiError(status: 400, message: "missing repo")
            }
            let tag = Self.query(request, "tag") ?? "latest"
            let source = try await imageReference(forID: id)
            try await cli(["image", "tag", source, "\(repo):\(tag)"])
            return Self.ok(status: 201)

        case (.post, 2, "images", "prune"):
            // Docker's filter `dangling=false` means "prune all unused".
            let filters = Self.query(request, "filters") ?? ""
            let danglingOnly = filters.contains("\"dangling\":[\"true\"]")
            var arguments = ["image", "prune"]
            if !danglingOnly { arguments.append("--all") }
            let output = try await cli(arguments).stdoutText
            return Self.ok(try AppleContainerJSON.pruneBody(
                fromCLIOutput: output, deletedKey: "ImagesDeleted"
            ))

        case (.get, 3, "images", "history"):
            throw Self.unsupported("Image layer history")

        // Volumes
        case (.get, 1, "volumes", _):
            let data = try await cli(["volume", "list", "--format", "json"]).stdout
            return Self.ok(try AppleContainerJSON.volumesListBody(fromAppleList: data))

        case (.post, 2, "volumes", "create"):
            return try await createVolume(request)

        case (.delete, 2, "volumes", _):
            try await cli(["volume", "delete", id])
            return Self.ok(status: 204)

        case (.post, 2, "volumes", "prune"):
            let output = try await cli(["volume", "prune"]).stdoutText
            return Self.ok(try AppleContainerJSON.pruneBody(
                fromCLIOutput: output, deletedKey: "VolumesDeleted"
            ))

        // Networks
        case (.get, 1, "networks", _):
            let data = try await cli(["network", "list", "--format", "json"]).stdout
            return Self.ok(try AppleContainerJSON.networksListBody(fromAppleList: data))

        case (.post, 2, "networks", "create"):
            return try await createNetwork(request)

        case (.post, 2, "networks", "prune"):
            let output = try await cli(["network", "prune"]).stdoutText
            return Self.ok(try AppleContainerJSON.pruneBody(
                fromCLIOutput: output, deletedKey: "NetworksDeleted"
            ))

        case (.get, 2, "networks", _):
            return try await inspectNetwork(id: id)

        case (.delete, 2, "networks", _):
            try await cli(["network", "delete", id])
            return Self.ok(status: 204)

        case (.post, 3, "networks", "connect"),
             (.post, 3, "networks", "disconnect"):
            throw Self.unsupported("Attaching running containers to networks")

        // System
        case (.get, 2, "system", "df"):
            let data = try await cli(["system", "df", "--format", "json"]).stdout
            return Self.ok(try AppleContainerJSON.dfBody(fromAppleDF: data))

        case (.post, 2, "build", "prune"):
            throw Self.unsupported("Build cache pruning")

        // Build from a local context (Gantry-internal; used by Compose). The
        // body is an `ImageBuildSpec`, not Docker's multipart tar upload.
        case (.post, 1, "build", _):
            return try await buildImage(request)

        default:
            throw DockerError.apiError(
                status: 501,
                message: "\(request.method.rawValue) \(request.path): \(Self.unsupportedMessage)"
            )
        }
    }

    // MARK: - Handshake endpoints

    private func systemStatusJSON() async throws -> [String: Any] {
        let result = try await cli(["system", "status", "--format", "json"])
        return AppleContainerJSON.object(try AppleContainerJSON.decode(result.stdout))
    }

    private static func isRunning(_ status: [String: Any]) -> Bool {
        AppleContainerJSON.string(status["status"]).lowercased() == "running"
    }

    /// `GET /version` backs `negotiate()` — the connect handshake. When the
    /// apple/container services are down, start them once and re-check, so
    /// connecting a host brings the engine up the way the local Docker socket
    /// implies a running daemon.
    private func version() async throws -> DockerResponse {
        var status = (try? await systemStatusJSON()) ?? [:]
        if !Self.isRunning(status) {
            // `--disable-kernel-install` is essential on 1.0: a bare
            // `system start` prompts for the kernel download and, with stdin
            // closed, blocks forever. Skipping the install still brings the API
            // server up (the kernel only matters when running a container); its
            // exit status is not authoritative, so re-check.
            _ = try? await runner.run(dataRoot().startArguments)
            status = try await systemStatusJSON()
        }
        guard Self.isRunning(status) else {
            throw DockerError.connectionFailed(
                "apple/container services are not running (try `container system start`)"
            )
        }
        let versionText = AppleContainerJSON.serverVersion(fromStatus: status)
        serverVersion = AppleContainerJSON.extractVersionNumber(from: versionText)
        return Self.ok(try AppleContainerJSON.versionBody(appServerVersion: versionText))
    }

    private func ping() async throws -> DockerResponse {
        let status = try await systemStatusJSON()
        guard AppleContainerJSON.string(status["status"]).lowercased() == "running" else {
            throw DockerError.connectionFailed("apple/container services are not running")
        }
        return Self.ok(Data("OK".utf8))
    }

    private func info() async throws -> DockerResponse {
        let containersData = try await cli(["list", "--all", "--format", "json"]).stdout
        let imagesData = try await cli(["image", "list", "--format", "json"]).stdout
        let status = try await systemStatusJSON()

        let containers = AppleContainerJSON.array(try AppleContainerJSON.decode(containersData))
        let images = AppleContainerJSON.array(try AppleContainerJSON.decode(imagesData))
        let running = containers.filter {
            AppleContainerJSON.runtimeState($0).state.lowercased() == "running"
        }.count

        let body = try AppleContainerJSON.infoBody(
            containersTotal: containers.count,
            containersRunning: running,
            imagesCount: images.count,
            serverVersion: AppleContainerJSON.serverVersion(fromStatus: status),
            ncpu: Self.hostCPUCount(),
            memTotal: Self.hostMemoryBytes(),
            hostName: ProcessInfo.processInfo.hostName
        )
        return Self.ok(body)
    }

    // MARK: - Containers

    private func stopArguments(id: String, request: DockerRequest) -> [String] {
        var arguments = ["stop"]
        if let timeout = Self.query(request, "t") {
            arguments += ["--time", timeout]
        }
        arguments.append(id)
        return arguments
    }

    /// Fetches one container's CLI inspect object, or throws 404.
    private func appleInspect(id: String) async throws -> [String: Any] {
        let data = try await cli(["inspect", id]).stdout
        guard let element = AppleContainerJSON.array(try AppleContainerJSON.decode(data)).first else {
            throw DockerError.apiError(status: 404, message: "No such container: \(id)")
        }
        return element
    }

    private func inspectContainerBody(id: String) async throws -> Data {
        try AppleContainerJSON.containerInspectBody(fromAppleInspect: try await appleInspect(id: id))
    }

    /// Whether the connected API server is at least `minimum`. Read once from
    /// `system status` when the handshake has not recorded it yet; an unknown
    /// version is treated as too old, so a feature never breaks an old CLI.
    private func supports(_ minimum: String) async -> Bool {
        if serverVersion.isEmpty, let status = try? await systemStatusJSON() {
            serverVersion = AppleContainerJSON.extractVersionNumber(
                from: AppleContainerJSON.serverVersion(fromStatus: status)
            )
        }
        return !serverVersion.isEmpty
            && AppleContainerJSON.isVersion(serverVersion, atLeast: minimum)
    }

    /// Aliases the CLI accepts; one bad alias fails the whole `create`.
    /// Without a default DNS domain only FQDNs pass, and a subtree alias
    /// (".gw.example.test") needs the same name as an exact alias.
    static func qualifiedAliases(_ any: Any?, hasDefaultDomain: Bool = false) -> [String] {
        func labels(_ name: Substring) -> [Substring]? {
            let parts = name.split(separator: ".", omittingEmptySubsequences: false)
            guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }),
                  !name.contains(","), !name.contains("=") else { return nil }
            return parts
        }
        let aliases = (any as? [String]) ?? []
        var exact: [String] = []
        for alias in aliases where !alias.hasPrefix(".") {
            guard let parts = labels(Substring(alias)), hasDefaultDomain || parts.count >= 2,
                  !exact.contains(alias) else { continue }
            exact.append(alias)
        }
        var subtree: [String] = []
        for alias in aliases where alias.hasPrefix(".") {
            let base = alias.dropFirst()
            guard labels(base) != nil, !subtree.contains(alias),
                  hasDefaultDomain || exact.contains(String(base)) else { continue }
            subtree.append(alias)
        }
        return exact + subtree
    }

    /// Default DNS domain from `system property ls` (TOML, `[dns] domain`),
    /// read once per transport. Empty when unset or unreadable.
    private var defaultDNSDomain: String?

    private func dnsDomain() async -> String {
        if let defaultDNSDomain { return defaultDNSDomain }
        let text = (try? await cli(["system", "property", "ls"]))?.stdoutText ?? ""
        let domain = Self.parseDNSDomain(fromProperties: text)
        defaultDNSDomain = domain
        return domain
    }

    static func parseDNSDomain(fromProperties toml: String) -> String {
        var inDNS = false
        for raw in toml.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                inDNS = line == "[dns]"
                continue
            }
            guard inDNS, line.hasPrefix("domain") else { continue }
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "domain" else { continue }
            return parts[1].trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        }
        return ""
    }

    /// `POST /commit?container=&repo=&tag=` → `container commit <id> <ref>`
    /// (CLI 1.6+). The CLI needs a reference, so an untagged commit is
    /// rejected; `comment`, `author`, `changes` and `pause` have no CLI
    /// equivalent and are ignored. The image id comes from `image inspect`.
    private func commitContainer(_ request: DockerRequest) async throws -> DockerResponse {
        guard await supports(Self.commitMinimumVersion) else {
            throw Self.unsupported(
                "Committing containers needs apple/container \(Self.commitMinimumVersion) or newer"
            )
        }
        guard let container = Self.query(request, "container"), !container.isEmpty else {
            throw DockerError.apiError(status: 400, message: "commit needs a container")
        }
        let repo = Self.query(request, "repo") ?? ""
        guard !repo.isEmpty else {
            throw DockerError.apiError(
                status: 400,
                message: "apple/container hosts need a repository name to commit a container"
            )
        }
        let tag = Self.query(request, "tag") ?? ""
        let reference = tag.isEmpty ? repo : "\(repo):\(tag)"
        try await cli(["commit", container, reference])

        var imageID = reference
        if let data = try? await cli(["image", "inspect", reference]).stdout,
           let decoded = try? AppleContainerJSON.decode(data) {
            let image = (decoded as? [Any])?.first ?? decoded
            let id = AppleContainerJSON.string(AppleContainerJSON.object(image)["id"])
            if !id.isEmpty { imageID = id.hasPrefix("sha256:") ? id : "sha256:\(id)" }
        }
        lastImagesList = nil
        return Self.ok(try AppleContainerJSON.encode(["Id": imageID]), status: 201)
    }

    /// Translates the Docker create body into `container create` arguments.
    private func createContainer(_ request: DockerRequest) async throws -> DockerResponse {
        guard let body = request.body,
              let json = try? AppleContainerJSON.decode(body) as? [String: Any] else {
            throw DockerError.apiError(status: 400, message: "invalid create request body")
        }

        var arguments = ["create"]
        if let name = Self.query(request, "name") {
            arguments += ["--name", name]
        }
        let appleOptions = AppleContainerJSON.object(json["GantryAppleOptions"])
        let secretKeys = Set((appleOptions["SecretEnvKeys"] as? [String]) ?? [])
        let (envArguments, secretEnvironment) = try Self.envArguments(
            (json["Env"] as? [String]) ?? [], secretKeys: secretKeys
        )
        arguments += envArguments
        let labels = AppleLabelEscaping.encodeForCreate((json["Labels"] as? [String: String]) ?? [:])
        for (key, value) in labels.sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        if (json["Tty"] as? Bool) == true {
            arguments.append("--tty")
        }
        if let workingDir = json["WorkingDir"] as? String, !workingDir.isEmpty {
            arguments += ["--workdir", workingDir]
        }
        if let user = json["User"] as? String, !user.isEmpty {
            arguments += ["--user", user]
        }
        if (json["OpenStdin"] as? Bool) == true {
            arguments.append("--interactive")
        }
        // A DNS domain makes the container resolvable as `<name>.<domain>` once
        // that local domain exists (`container system dns create`).
        if let domain = json["Domainname"] as? String, !domain.isEmpty {
            arguments += ["--dns-domain", domain]
        }

        let hostConfig = AppleContainerJSON.object(json["HostConfig"])
        for bind in (hostConfig["Binds"] as? [String]) ?? [] {
            arguments += ["--volume", bind]
        }
        if let bindings = hostConfig["PortBindings"] as? [String: Any] {
            for (containerPort, value) in bindings.sorted(by: { $0.key < $1.key }) {
                // "80/tcp" → port + protocol; each {HostIp, HostPort} entry
                // becomes one --publish spec.
                let parts = containerPort.split(separator: "/")
                let port = parts.first.map(String.init) ?? containerPort
                let proto = parts.count > 1 ? String(parts[1]) : "tcp"
                for binding in AppleContainerJSON.array(value) {
                    let hostPort = AppleContainerJSON.string(binding["HostPort"])
                    let hostIP = AppleContainerJSON.string(binding["HostIp"])
                    guard !hostPort.isEmpty else { continue }
                    let prefix = hostIP.isEmpty ? "" : "\(hostIP):"
                    arguments += ["--publish", "\(prefix)\(hostPort):\(port)/\(proto)"]
                }
            }
        }
        if AppleContainerJSON.object(hostConfig["RestartPolicy"]).isEmpty == false {
            let policy = AppleContainerJSON.string(
                AppleContainerJSON.object(hostConfig["RestartPolicy"])["Name"]
            )
            if !policy.isEmpty, policy != "no" {
                throw Self.unsupported("Restart policies")
            }
        }
        if (hostConfig["AutoRemove"] as? Bool) == true {
            arguments.append("--rm")
        }
        if let memory = hostConfig["Memory"] as? Int64, memory > 0 {
            arguments += ["--memory", "\(max(memory / 1_048_576, 1))M"]
        }
        if let nanoCPUs = hostConfig["NanoCpus"] as? Int64, nanoCPUs > 0 {
            arguments += ["--cpus", String(max(Int(nanoCPUs / 1_000_000_000), 1))]
        }

        // Gantry's own extension key: kernel knobs the Docker schema has no
        // place for. `--kernel` works on every supported CLI; `--kernel-arg`
        // arrived in 1.2, and the create sheet only offers it when the detected
        // CLI is new enough, so an older CLI never sees it here.
        let kernel = AppleContainerJSON.string(appleOptions["Kernel"])
        if !kernel.isEmpty {
            arguments += ["--kernel", kernel]
        }
        for arg in (appleOptions["KernelArgs"] as? [String]) ?? [] where !arg.isEmpty {
            arguments += ["--kernel-arg", arg]
        }

        let networking = AppleContainerJSON.object(json["NetworkingConfig"])
        let endpoints = AppleContainerJSON.object(networking["EndpointsConfig"])
        let aliasesSupported = await supports(Self.networkAliasMinimumVersion)
        var hasDefaultDomain = false
        if aliasesSupported, !endpoints.isEmpty {
            hasDefaultDomain = !(await dnsDomain()).isEmpty
        }
        for network in endpoints.keys.sorted() {
            let aliases = aliasesSupported
                ? Self.qualifiedAliases(
                    AppleContainerJSON.object(endpoints[network])["Aliases"],
                    hasDefaultDomain: hasDefaultDomain
                )
                : []
            arguments += ["--network", ([network] + aliases.map { "alias=\($0)" }).joined(separator: ",")]
        }

        // Entrypoint: the CLI takes a single override command; extra
        // entrypoint elements lead the argument list.
        var trailing: [String] = []
        let entrypoint = (json["Entrypoint"] as? [String]) ?? []
        if let first = entrypoint.first {
            arguments += ["--entrypoint", first]
            trailing += entrypoint.dropFirst()
        }
        trailing += (json["Cmd"] as? [String]) ?? []

        guard let image = json["Image"] as? String, !image.isEmpty else {
            throw DockerError.apiError(status: 400, message: "missing image")
        }
        arguments.append(image)
        arguments += trailing

        let output = try await cli(arguments, environment: secretEnvironment).stdoutText
        // The CLI prints the new container's ID on the last non-empty line
        // (progress lines may precede it when the image needs fetching).
        let id = output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty } ?? Self.query(request, "name") ?? ""
        let responseBody = try AppleContainerJSON.encode(["Id": id, "Warnings": []])
        return Self.ok(responseBody, status: 201)
    }

    /// `--env` arguments for a create. A plain variable is `--env KEY=value`.
    /// A secret variable is `--env KEY` and its value goes into the returned
    /// environment of the CLI process: the CLI reads a bare KEY from its own
    /// environment (since 1.0.0), so the value is never in the arguments,
    /// which every user on the Mac can read. Errors name the key only.
    static func envArguments(
        _ env: [String], secretKeys: Set<String>
    ) throws -> (arguments: [String], environment: [String: String]) {
        var arguments: [String] = []
        var environment: [String: String] = [:]
        for entry in env {
            let eq = entry.firstIndex(of: "=")
            let key = eq.map { String(entry[..<$0]) } ?? entry
            guard secretKeys.contains(key) else {
                arguments += ["--env", entry]
                continue
            }
            guard let eq else {
                throw DockerError.apiError(status: 400, message: "The secret variable \(key) has no value")
            }
            guard !SecretEnvRedaction.isReservedForCLI(key) else {
                throw DockerError.apiError(
                    status: 400,
                    message: "The variable \(key) cannot hold a Keychain secret on apple/container hosts"
                )
            }
            environment[key] = String(entry[entry.index(after: eq)...])
            arguments += ["--env", key]
        }
        return (arguments, environment)
    }

    /// Builds an image from a local directory via `container build`. Returns
    /// the build log in the response body so the caller can surface it.
    private func buildImage(_ request: DockerRequest) async throws -> DockerResponse {
        guard let body = request.body else {
            throw DockerError.apiError(status: 400, message: "invalid build request body")
        }
        let spec: ImageBuildSpec
        do {
            spec = try JSONDecoder().decode(ImageBuildSpec.self, from: body)
        } catch {
            throw DockerError.apiError(status: 400, message: "invalid build request body")
        }
        var arguments = ["build", "--tag", spec.tag]
        if let dockerfile = spec.dockerfile, !dockerfile.isEmpty {
            arguments += ["--file", Self.dockerfilePath(dockerfile, context: spec.contextPath)]
        }
        for (key, value) in spec.buildArgs.sorted(by: { $0.key < $1.key }) {
            arguments += ["--build-arg", "\(key)=\(value)"]
        }
        if let target = spec.target, !target.isEmpty {
            arguments += ["--target", target]
        }
        for (key, value) in spec.labels.sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        if spec.noCache { arguments.append("--no-cache") }
        arguments += ["--progress", "plain", spec.contextPath]

        let result = try await cli(arguments)
        return Self.ok(Data((result.stdoutText + result.stderrText).utf8))
    }

    /// `container build --file` resolves a relative path against the working
    /// directory of the process, not the context, so make it absolute.
    static func dockerfilePath(_ dockerfile: String, context: String) -> String {
        guard !dockerfile.hasPrefix("/") else { return dockerfile }
        return URL(fileURLWithPath: context, isDirectory: true).appendingPathComponent(dockerfile).path
    }

    private func waitContainer(id: String) async throws -> DockerResponse {
        // No CLI equivalent; poll until the container leaves "running".
        while true {
            let element = try await appleInspect(id: id)
            let status = AppleContainerJSON.runtimeState(element).state.lowercased()
            if status != "running" {
                return Self.ok(try AppleContainerJSON.encode(["StatusCode": 0]))
            }
            try await Task.sleep(for: .seconds(1))
        }
    }

    /// Emulates `docker top` by running `ps aux` (falling back to plain `ps`)
    /// inside the container.
    private func topContainer(id: String) async throws -> DockerResponse {
        let result = try await runner.run(["exec", id, "/bin/sh", "-c", "ps aux 2>/dev/null || ps"])
        guard result.exitCode == 0, !result.stdout.isEmpty else {
            throw Self.unsupported("Process listing needs a shell with ps in the container")
        }
        return Self.ok(try AppleContainerJSON.topBody(fromPSOutput: result.stdoutText))
    }

    // MARK: - Stats

    private func statsOnce(id: String) async throws -> Data {
        let data = try await cli(["stats", "--no-stream", "--format", "json"]).stdout
        guard let entry = try AppleContainerJSON.statsEntry(forID: id, inAppleStats: data) else {
            throw DockerError.apiError(status: 404, message: "No stats for container: \(id)")
        }
        return try synthesizeStats(entry: entry, id: id)
    }

    private func synthesizeStats(entry: [String: Any], id: String) throws -> Data {
        let cpus = Self.hostCPUCount()
        let now = DispatchTime.now().uptimeNanoseconds
        let body = try AppleContainerJSON.statsBody(
            fromAppleStats: entry,
            onlineCPUs: cpus,
            monotonicNanoseconds: now,
            previous: statsBaselines[id]
        )
        statsBaselines[id] = (
            cpuTotal: AppleContainerJSON.int64(entry["cpuUsageUsec"]) * 1_000,
            system: Int64(clamping: now).multipliedReportingOverflow(by: Int64(cpus)).partialValue
        )
        return body
    }

    // MARK: - Archive upload

    /// Emulates `PUT /containers/{id}/archive` (which apple/container has no
    /// daemon endpoint for) by streaming the tar into `tar -xpf -` running in
    /// the container via `container exec --interactive`. The full lifecycle is
    /// owned here — write the body, send EOF on stdin, then await the child's
    /// exit — so the extraction is never cut short. Requires `tar` in the
    /// container's PATH; a missing tar surfaces as the child's non-zero exit.
    private func uploadArchive(containerID: String, request: DockerRequest) async throws -> DockerResponse {
        guard let path = Self.query(request, "path"), !path.isEmpty else {
            throw DockerError.apiError(status: 400, message: "archive upload requires a path")
        }
        let tar = request.body ?? Data()
        let process = try runner.interactive(
            ["exec", "--interactive", containerID, "tar", "-xpf", "-", "-C", path],
            tty: false
        )
        // Drain output so a chatty tar (e.g. warnings) cannot wedge on a full
        // pipe while we feed it stdin.
        let drain = Task { for await _ in process.output {} }
        defer { drain.cancel() }

        do {
            try await process.write(tar)
        } catch {
            await process.closeStdin()
            _ = await process.waitForExit()
            throw DockerError.apiError(
                status: 500,
                message: "Failed to stream archive into \(path): \(error.localizedDescription)"
            )
        }
        await process.closeStdin()
        let exitCode = await process.waitForExit()
        guard exitCode == 0 else {
            throw DockerError.apiError(
                status: 500,
                message: "Extracting into \(path) failed (tar exit \(exitCode)); the container needs a working `tar`."
            )
        }
        return Self.ok(status: 200)
    }

    // MARK: - Exec

    private func createExec(containerID: String, request: DockerRequest) throws -> DockerResponse {
        guard let body = request.body,
              let json = try? AppleContainerJSON.decode(body) as? [String: Any],
              let command = json["Cmd"] as? [String], !command.isEmpty else {
            throw DockerError.apiError(status: 400, message: "invalid exec request body")
        }
        let id = UUID().uuidString
        execs[id] = ExecState(
            containerID: containerID,
            command: command,
            tty: (json["Tty"] as? Bool) ?? false
        )
        return Self.ok(try AppleContainerJSON.encode(["Id": id]))
    }

    private func resizeExec(id: String, request: DockerRequest) -> DockerResponse {
        if let process = execs[id]?.process,
           let w = Self.query(request, "w").flatMap(Int.init),
           let h = Self.query(request, "h").flatMap(Int.init) {
            process.resize(columns: w, rows: h)
        }
        return Self.ok()
    }

    private func inspectExec(id: String) throws -> DockerResponse {
        guard let state = execs[id] else {
            throw DockerError.apiError(status: 404, message: "No such exec instance: \(id)")
        }
        var body: [String: Any] = ["Running": state.running]
        if let exitCode = state.exitCode { body["ExitCode"] = exitCode }
        return Self.ok(try AppleContainerJSON.encode(body))
    }

    private func markExecFinished(id: String, exitCode: Int) {
        execs[id]?.running = false
        execs[id]?.exitCode = exitCode
        execs[id]?.process = nil
    }

    public func hijack(_ request: DockerRequest) async throws -> DockerHijackedConnection {
        let route = Self.route(for: request.path)
        guard request.method == .post, route.count == 3,
              route[0] == "exec", route[2] == "start",
              var state = execs[route[1]] else {
            throw DockerError.apiError(status: 404, message: "Unsupported hijack: \(request.path)")
        }
        let execID = route[1]

        var arguments = ["exec", "--interactive"]
        if state.tty { arguments.append("--tty") }
        arguments.append(state.containerID)
        arguments += state.command

        let process = try runner.interactive(arguments, tty: state.tty)
        state.process = process
        state.running = true
        execs[execID] = state

        // Bridge the process into the hijacked-connection shape. Non-TTY
        // output is framed into Docker's stdcopy format because that is what
        // the exec consumers demultiplex; TTY output passes through raw.
        let tty = state.tty
        let (bytes, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task { [weak self] in
            for await chunk in process.output {
                switch chunk {
                case .stdout(let data):
                    continuation.yield(tty ? data : Self.frame(data, stream: 1))
                case .stderr(let data):
                    continuation.yield(tty ? data : Self.frame(data, stream: 2))
                }
            }
            let exitCode = await process.waitForExit()
            await self?.markExecFinished(id: execID, exitCode: exitCode)
            continuation.finish()
        }
        continuation.onTermination = { _ in pump.cancel() }

        return DockerHijackedConnection(
            status: 101,
            headers: [:],
            bytes: bytes,
            write: { data in try await process.write(data) },
            close: { await process.close() }
        )
    }

    /// Wraps a payload into one Docker stdcopy frame:
    /// `[streamType, 0, 0, 0, UInt32 big-endian length]` + payload.
    static func frame(_ payload: Data, stream: UInt8) -> Data {
        var data = Data(capacity: payload.count + 8)
        data.append(stream)
        data.append(contentsOf: [0, 0, 0])
        let length = UInt32(payload.count)
        data.append(UInt8((length >> 24) & 0xFF))
        data.append(UInt8((length >> 16) & 0xFF))
        data.append(UInt8((length >> 8) & 0xFF))
        data.append(UInt8(length & 0xFF))
        data.append(payload)
        return data
    }

    // MARK: - Streaming endpoints

    public func stream(_ request: DockerRequest) async throws -> DockerByteStream {
        let route = Self.route(for: request.path)
        let first = route.first ?? ""
        let last = route.last ?? ""
        let id = route.count > 1 ? route[1] : ""

        switch (request.method, route.count, first, last) {
        case (.get, 1, "events", _):
            // No event stream; HostSession falls back to polling on this.
            throw Self.unsupported("Event streaming")

        case (.get, 3, "containers", "logs"):
            return try await logsStream(id: id, request: request)

        case (.get, 3, "containers", "stats"):
            return statsStream(id: id)

        case (.get, 3, "containers", "archive"):
            return try await archiveStream(id: id, request: request)

        case (.get, 3, "containers", "export"):
            return DockerByteStream(
                status: 200,
                headers: [:],
                bytes: runner.stream(["export", id, "--output", "-"])
            )

        case (.post, 2, "images", "create"):
            return try pullStream(request)

        default:
            throw DockerError.apiError(
                status: 501,
                message: "\(request.method.rawValue) \(request.path) (stream): \(Self.unsupportedMessage)"
            )
        }
    }

    /// Emulates `GET /containers/{id}/archive?path=`: `container copy` stages
    /// the path in a temporary folder, and the local `tar` streams it back in
    /// the shape Docker returns (one entry named after the path's last
    /// component). `copy` reads through the VM agent, so it needs no `tar`
    /// in the image, but it needs a running container.
    private func archiveStream(id: String, request: DockerRequest) async throws -> DockerByteStream {
        guard let path = Self.query(request, "path"), !path.isEmpty else {
            throw DockerError.apiError(status: 400, message: "archive download requires a path")
        }
        let name = Self.archiveEntryName(for: path)
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("gantry-copy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        do {
            try await cli(["copy", "\(id):\(path)", staging.appendingPathComponent(name).path])
            guard FileManager.default.fileExists(atPath: staging.appendingPathComponent(name).path) else {
                throw DockerError.apiError(status: 404, message: "Could not find the file \(path) in container \(id)")
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
        return DockerByteStream(status: 200, headers: [:], bytes: Self.tarStream(of: name, in: staging))
    }

    /// Docker names the archive's top entry after the last path component;
    /// `/` has none, so it becomes `root`.
    static func archiveEntryName(for path: String) -> String {
        var trimmed = path
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        let name = (trimmed as NSString).lastPathComponent
        return (name.isEmpty || name == "/" || name == "." || name == "..") ? "root" : name
    }

    /// Streams `tar -cf - -C <folder> <name>` and removes `folder` when the
    /// stream ends or the consumer stops reading. macOS tar adds AppleDouble
    /// `._name` entries for extended attributes (`com.apple.provenance` on
    /// every copied file); `COPYFILE_DISABLE` and the flags keep them out.
    static func tarStream(of name: String, in folder: URL) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let child = ChildProcess(
                executable: "/usr/bin/tar",
                arguments: ["--no-mac-metadata", "--no-xattrs", "-cf", "-", "-C", folder.path, name],
                environment: ["COPYFILE_DISABLE": "1"]
            )
            let errors = StderrBuffer()
            let cleanup: @Sendable () -> Void = { try? FileManager.default.removeItem(at: folder) }
            continuation.onTermination = { _ in child.terminate() }
            do {
                try child.start(output: { chunk in
                    switch chunk {
                    case .stdout(let data): continuation.yield(data)
                    case .stderr(let data): errors.append(data)
                    }
                }, completion: { exit in
                    cleanup()
                    if exit.succeeded {
                        continuation.finish()
                    } else {
                        let message = errors.text.trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.finish(throwing: DockerError.apiError(
                            status: 500,
                            message: "tar failed (\(exit.summary)): \(message)"
                        ))
                    }
                })
            } catch {
                cleanup()
                continuation.finish(throwing: error)
            }
        }
    }

    /// `container logs` bridged to Docker's log wire format. The consumer
    /// picks its parser from the container's TTY flag, so non-TTY output is
    /// framed and TTY output passes through raw — same contract as Docker.
    private func logsStream(id: String, request: DockerRequest) async throws -> DockerByteStream {
        let element = try await appleInspect(id: id)
        let initProcess = AppleContainerJSON.object(
            AppleContainerJSON.object(element["configuration"])["initProcess"]
        )
        let tty = (initProcess["terminal"] as? Bool) ?? false

        var arguments = ["logs"]
        if let tail = Self.query(request, "tail"), tail != "all", Int(tail) != nil {
            arguments += ["-n", tail]
        }
        if Self.boolQuery(request, "follow") {
            arguments.append("--follow")
        }
        arguments.append(id)

        let raw = runner.stream(arguments)
        if tty {
            return DockerByteStream(status: 200, headers: [:], bytes: raw)
        }

        let (framed, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            do {
                for try await chunk in raw {
                    continuation.yield(Self.frame(chunk, stream: 1))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return DockerByteStream(status: 200, headers: [:], bytes: framed)
    }

    /// Streamed stats: polls the CLI and emits one synthesized Docker stats
    /// JSON line every interval, with `precpu_stats` from the prior sample so
    /// the decoder's CPU% math works.
    private func statsStream(id: String) -> DockerByteStream {
        let (bytes, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    guard let self else { break }
                    var line = try await self.statsOnce(id: id)
                    line.append(UInt8(ascii: "\n"))
                    continuation.yield(line)
                    try await Task.sleep(for: .seconds(2))
                }
                continuation.finish()
            } catch is CancellationError {
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return DockerByteStream(status: 200, headers: [:], bytes: bytes)
    }

    /// `container image pull` progress translated into Docker's JSON-lines
    /// pull stream.
    private func pullStream(_ request: DockerRequest) throws -> DockerByteStream {
        guard let fromImage = Self.query(request, "fromImage") else {
            throw DockerError.apiError(status: 400, message: "missing fromImage")
        }
        let reference: String
        if let tag = Self.query(request, "tag"), !tag.isEmpty {
            reference = "\(fromImage):\(tag)"
        } else {
            reference = fromImage
        }

        var arguments = ["image", "pull", reference, "--progress", "plain"]
        if let platform = Self.query(request, "platform"), !platform.isEmpty {
            arguments += ["--platform", platform]
        }
        let raw = runner.stream(arguments)
        let (bytes, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
        let pump = Task {
            var buffer = Data()
            func emit(_ lineData: Data) {
                let line = String(decoding: lineData, as: UTF8.self)
                guard let json = AppleContainerJSON.pullProgressJSON(fromCLILine: line),
                      let encoded = try? AppleContainerJSON.encode(json) else { return }
                var out = encoded
                out.append(UInt8(ascii: "\n"))
                continuation.yield(out)
            }
            do {
                for try await chunk in raw {
                    buffer.append(chunk)
                    // The CLI redraws progress with \r and ends lines with \n;
                    // both delimit a progress line.
                    while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
                        emit(Data(buffer[buffer.startIndex ..< index]))
                        buffer.removeSubrange(buffer.startIndex ... index)
                    }
                }
                if !buffer.isEmpty { emit(buffer) }
                let done = try AppleContainerJSON.encode(["status": "Pull complete"])
                continuation.yield(done + Data([UInt8(ascii: "\n")]))
                continuation.finish()
            } catch {
                // Docker reports pull failures as an `error` JSON line.
                let message = (error as? DockerError)?.errorDescription ?? error.localizedDescription
                if let line = try? AppleContainerJSON.encode(["error": message]) {
                    continuation.yield(line + Data([UInt8(ascii: "\n")]))
                }
                continuation.finish()
            }
        }
        continuation.onTermination = { _ in pump.cancel() }
        return DockerByteStream(status: 200, headers: [:], bytes: bytes)
    }

    // MARK: - Images / volumes / networks helpers

    /// Resolves a `sha256:` image ID back to a CLI reference via the cached
    /// image list (refreshing it once on a miss).
    private func imageReference(forID id: String) async throws -> String {
        let resolved = AppleContainerJSON.imageReference(forID: id, inAppleList: lastImagesList)
        if resolved != id || !id.hasPrefix("sha256:") {
            return resolved
        }
        lastImagesList = try await cli(["image", "list", "--format", "json"]).stdout
        return AppleContainerJSON.imageReference(forID: id, inAppleList: lastImagesList)
    }

    private func createVolume(_ request: DockerRequest) async throws -> DockerResponse {
        guard let body = request.body,
              let json = try? AppleContainerJSON.decode(body) as? [String: Any],
              let name = json["Name"] as? String, !name.isEmpty else {
            throw DockerError.apiError(status: 400, message: "invalid volume create body")
        }
        var arguments = ["volume", "create"]
        for (key, value) in ((json["Labels"] as? [String: String]) ?? [:]).sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        // apple/container knows the `size` and `journal` options.
        for (key, value) in ((json["DriverOpts"] as? [String: String]) ?? [:]).sorted(by: { $0.key < $1.key }) {
            arguments += ["--opt", "\(key)=\(value)"]
        }
        arguments.append(name)
        try await cli(arguments)

        // Docker answers with the created volume object.
        let inspected = try await cli(["volume", "inspect", name]).stdout
        let element = AppleContainerJSON.array(try AppleContainerJSON.decode(inspected)).first ?? ["name": name]
        let volume = AppleContainerJSON.volumeJSON(fromAppleVolume: element)
        return Self.ok(try AppleContainerJSON.encode(volume), status: 201)
    }

    private func createNetwork(_ request: DockerRequest) async throws -> DockerResponse {
        guard let body = request.body,
              let json = try? AppleContainerJSON.decode(body) as? [String: Any],
              let name = json["Name"] as? String, !name.isEmpty else {
            throw DockerError.apiError(status: 400, message: "invalid network create body")
        }
        var arguments = ["network", "create"]
        for (key, value) in ((json["Labels"] as? [String: String]) ?? [:]).sorted(by: { $0.key < $1.key }) {
            arguments += ["--label", "\(key)=\(value)"]
        }
        arguments.append(name)
        try await cli(arguments)
        return Self.ok(try AppleContainerJSON.encode(["Id": name, "Warning": ""]), status: 201)
    }

    /// Raw network inspect: the CLI object is passed through (plus the fields
    /// `NetworkDetailView` reads), since this only feeds the raw Inspect tab
    /// and the attachments list (always empty here — apple/container does not
    /// report per-network container attachments).
    private func inspectNetwork(id: String) async throws -> DockerResponse {
        let data = try await cli(["network", "inspect", id]).stdout
        guard let element = AppleContainerJSON.array(try AppleContainerJSON.decode(data)).first else {
            throw DockerError.apiError(status: 404, message: "No such network: \(id)")
        }
        var body = element
        body["Name"] = id
        body["Containers"] = [String: Any]()
        return Self.ok(try AppleContainerJSON.encode(body))
    }
}
