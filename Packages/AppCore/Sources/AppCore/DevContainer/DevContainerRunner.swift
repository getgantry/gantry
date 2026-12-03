import Foundation
import DockerKit

/// What ``DevContainerRunner`` needs from a host. ``HostSession`` conforms;
/// tests use a fake.
@MainActor
public protocol DevContainerEngine: AnyObject {
    var isAppleHost: Bool { get }
    func devContainerHasImage(_ reference: String) async -> Bool
    func devContainerPull(_ reference: String, status: @escaping @MainActor (String) -> Void) async throws
    func devContainerBuild(_ spec: ImageBuildSpec, log: @escaping @MainActor (String) -> Void) async throws
    /// A container whose `devcontainer.local_folder` label is `folder`.
    func devContainerFind(localFolder: String) async -> DevContainerRunner.Existing?
    func devContainerCreateAndStart(_ request: ContainerCreateRequest) async throws -> String
    func devContainerStart(_ id: String) async throws
    /// Runs `argv` without a TTY, sends each output line to `output`, and
    /// returns the exit code (nil when the runtime does not report it).
    func devContainerExec(_ id: String, argv: [String], output: @escaping @MainActor (String) -> Void) async throws -> Int?
}

public enum DevContainerError: Error, Equatable, LocalizedError {
    case commandFailed(step: String, exitCode: Int)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let step, let code):
            String(localized: "\(step) failed with exit code \(code).", bundle: .module)
        }
    }
}

/// Pulls or builds, creates and starts the container, then runs the
/// lifecycle commands. A container from an earlier start of the same folder
/// is started again, never removed.
@MainActor
public enum DevContainerRunner {
    public struct Existing: Sendable, Equatable {
        public var id: String
        public var name: String
        public var running: Bool

        public init(id: String, name: String, running: Bool) {
            self.id = id
            self.name = name
            self.running = running
        }
    }

    public struct Outcome: Sendable, Equatable {
        public var containerID: String
        public var containerName: String
        /// True when an earlier container of the folder was used.
        public var reused: Bool
    }

    public static func run(
        _ plan: DevContainerPlan,
        engine: any DevContainerEngine,
        log: @escaping @MainActor (String) -> Void,
        status: @escaping @MainActor (String) -> Void
    ) async throws -> Outcome {
        if let existing = await engine.devContainerFind(localFolder: plan.localFolder) {
            if !existing.running {
                status(String(localized: "Starting \(existing.name)…", bundle: .module))
                try await engine.devContainerStart(existing.id)
            }
            log(String(localized: "Using the existing container \(existing.name).", bundle: .module))
            try await runSteps(plan.startSteps, containerID: existing.id, engine: engine, log: log, status: status)
            return Outcome(containerID: existing.id, containerName: existing.name, reused: true)
        }

        switch plan.image {
        case .pull(let reference):
            if await engine.devContainerHasImage(reference) {
                log(String(localized: "The image \(reference) is on the host.", bundle: .module))
            } else {
                status(String(localized: "Pulling \(reference)…", bundle: .module))
                log(String(localized: "Pulling \(reference)…", bundle: .module))
                try await engine.devContainerPull(reference, status: status)
            }
        case .build(let spec):
            status(String(localized: "Building \(spec.tag)…", bundle: .module))
            try await engine.devContainerBuild(spec, log: log)
        }
        try Task.checkCancellation()

        status(String(localized: "Creating \(plan.containerName)…", bundle: .module))
        log(String(localized: "Creating \(plan.containerName)…", bundle: .module))
        let id = try await engine.devContainerCreateAndStart(plan.createRequest(isAppleHost: engine.isAppleHost))
        try await runSteps(plan.createSteps + plan.startSteps, containerID: id, engine: engine, log: log, status: status)
        return Outcome(containerID: id, containerName: plan.containerName, reused: false)
    }

    private static func runSteps(
        _ steps: [DevContainerPlan.Step],
        containerID: String,
        engine: any DevContainerEngine,
        log: @escaping @MainActor (String) -> Void,
        status: @escaping @MainActor (String) -> Void
    ) async throws {
        for step in steps {
            try Task.checkCancellation()
            status(String(localized: "Running \(step.title)…", bundle: .module))
            log("$ \(step.display)")
            let code = try await engine.devContainerExec(containerID, argv: step.argv, output: log)
            if let code, code != 0 {
                throw DevContainerError.commandFailed(step: step.title, exitCode: code)
            }
        }
    }
}

/// The `vscode://` link that attaches VS Code (Dev Containers extension) to
/// a running Docker container.
public enum DevContainerLinks {
    public static func vscodeURL(containerName: String, folder: String) -> URL? {
        let name = containerName.hasPrefix("/") ? containerName : "/" + containerName
        let json = "{\"containerName\":\"\(name)\"}"
        let hex = json.utf8.map { String(format: "%02x", $0) }.joined()
        let path = folder.hasPrefix("/") ? folder : "/" + folder
        var components = URLComponents()
        components.scheme = "vscode"
        components.host = "vscode-remote"
        components.path = "/attached-container+\(hex)\(path)"
        return components.url
    }
}

// MARK: - HostSession

extension HostSession: DevContainerEngine {
    public var isAppleHost: Bool { host.isAppleContainer }

    public func devContainerHasImage(_ reference: String) async -> Bool {
        await refreshImages()
        let wanted = Self.normalizedReference(reference)
        return images.contains { image in
            image.repoTags.contains { Self.normalizedReference($0) == wanted }
        }
    }

    /// `ubuntu` → `docker.io/library/ubuntu:latest`, so that the two forms match.
    static func normalizedReference(_ reference: String) -> String {
        var ref = reference
        let lastSlash = ref.lastIndex(of: "/")
        let tagPart = lastSlash.map { ref[ref.index(after: $0)...] } ?? Substring(ref)
        if !tagPart.contains(":"), !ref.contains("@") { ref += ":latest" }
        let first = ref.split(separator: "/").first.map(String.init) ?? ref
        let hasRegistry = ref.contains("/") && (first.contains(".") || first.contains(":") || first == "localhost")
        if !hasRegistry {
            ref = ref.contains("/") ? "docker.io/" + ref : "docker.io/library/" + ref
        }
        return ref
    }

    public func devContainerPull(_ reference: String, status: @escaping @MainActor (String) -> Void) async throws {
        let stream = try await pullImage(reference: reference, platform: pullPlatform)
        for try await update in stream {
            if !update.status.isEmpty { status(update.status) }
        }
        await refreshImages()
    }

    public func devContainerBuild(_ spec: ImageBuildSpec, log: @escaping @MainActor (String) -> Void) async throws {
        for try await line in try buildImageStream(spec) {
            let text = line.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { log(text) }
        }
    }

    public func devContainerFind(localFolder: String) async -> DevContainerRunner.Existing? {
        await refreshContainers()
        guard let match = containers.first(where: {
            $0.labels[DevContainerPlan.localFolderLabel] == localFolder
        }) else { return nil }
        let name = match.names.first.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 } ?? match.id
        return .init(id: match.id, name: name, running: match.state == .running)
    }

    public func devContainerCreateAndStart(_ request: ContainerCreateRequest) async throws -> String {
        try await createAndRun(request)
    }

    public func devContainerStart(_ id: String) async throws {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        try await client.startContainer(id: id)
        await refreshContainers()
    }

    public func devContainerExec(
        _ id: String, argv: [String], output: @escaping @MainActor (String) -> Void
    ) async throws -> Int? {
        guard let client else { throw DockerError.connectionFailed(String(localized: "Not connected", bundle: .module)) }
        let execID = try await client.createExec(containerID: id, command: argv, tty: false)
        let connection = try await client.startExecHijacked(execID: execID, tty: false)
        var demuxer = DockerLogDemuxer(parseTimestamps: false)
        do {
            for try await chunk in connection.bytes {
                for entry in demuxer.ingest(chunk) { output(entry.text) }
            }
        } catch {
            await connection.close()
            throw error
        }
        for entry in demuxer.finish() { output(entry.text) }
        await connection.close()
        return try? await client.inspectExec(execID: execID).exitCode
    }
}
