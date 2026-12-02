import Foundation
import DockerKit
import SSHKit

/// Whether a host has Docker Model Runner.
public enum ModelRunnerStatus: Equatable, Sendable {
    /// Not checked yet (or the host is not connected).
    case unknown
    /// An Apple host, or a Docker host without DMR.
    case unavailable
    case available(ModelRunnerRoute)

    public var route: ModelRunnerRoute? {
        if case .available(let route) = self { return route }
        return nil
    }
}

extension HostSession {
    /// The Models section shows only on Docker hosts where DMR answered.
    public var supportsModels: Bool {
        !host.isAppleContainer && modelRunnerStatus.route != nil
    }

    /// The URLs for the endpoint box; nil without DMR.
    public var modelRunnerEndpoints: ModelRunnerEndpoints? {
        modelRunnerStatus.route.map(ModelRunnerEndpoints.init(route:))
    }

    func startModelRunnerDetection() {
        guard !host.isAppleContainer else {
            modelRunnerStatus = .unavailable
            return
        }
        Task { [weak self] in await self?.detectModelRunner() }
    }

    /// Finds DMR and loads the models. A host without DMR is not an error:
    /// the section stays hidden and nothing shows in the banner.
    public func detectModelRunner() async {
        guard !host.isAppleContainer, let client, status.isConnected else {
            modelRunnerStatus = .unavailable
            return
        }
        guard let route = await locateModelRunner(client: client) else {
            modelRunnerStatus = .unavailable
            return
        }
        do {
            let runner = try await modelRunnerClient(for: route)
            models = try await runner.listModels()
            modelListError = nil
            modelRunnerStatus = .available(route)
        } catch {
            await dropModelRunnerClient()
            modelRunnerStatus = .unavailable
        }
    }

    private func locateModelRunner(client: DockerClient) async -> ModelRunnerRoute? {
        if let override = Self.debugModelRunnerURL { return .custom(override) }
        let operatingSystem: String
        if let info {
            operatingSystem = info.operatingSystem
        } else {
            operatingSystem = (try? await client.systemInfo())?.operatingSystem ?? ""
        }
        if ModelRunnerLocator.isDockerDesktop(operatingSystem: operatingSystem) { return .desktop }
        let controllers = (try? await client.listContainers(labels: ModelRunnerLocator.controllerLabels)) ?? []
        return ModelRunnerLocator.route(operatingSystem: operatingSystem, controllers: controllers)
    }

    /// A Debug build can point Docker hosts at a DMR server somewhere else,
    /// for UI checks without DMR on the host.
    static var debugModelRunnerURL: URL? {
        #if DEBUG
        ProcessInfo.processInfo.environment["GANTRY_DEBUG_MODEL_RUNNER_URL"].flatMap(URL.init(string:))
        #else
        nil
        #endif
    }

    /// Loads the model list again. An error stays in ``modelListError``.
    public func refreshModels() async {
        guard let route = modelRunnerStatus.route else {
            await detectModelRunner()
            return
        }
        do {
            models = try await modelRunnerClient(for: route).listModels()
            modelListError = nil
        } catch {
            if OperationCenter.isCancellation(error) { return }
            modelListError = error.localizedDescription
        }
    }

    /// Starts a pull; the caller reads the progress and then refreshes.
    public func pullModel(reference: String) async throws -> AsyncThrowingStream<ModelPullMessage, Error> {
        try await modelRunnerClient(for: try requireModelRoute()).pullModel(reference)
    }

    /// Removes a model by the tag that the list shows, then reloads the list.
    public func removeModel(reference: String, force: Bool = false) async throws {
        try await modelRunnerClient(for: try requireModelRoute()).removeModel(reference, force: force)
        await refreshModels()
    }

    /// Sends one test prompt to a model.
    public func runModelPrompt(model: String, prompt: String) async throws -> ModelChatResult {
        try await modelRunnerClient(for: try requireModelRoute()).chat(model: model, prompt: prompt)
    }

    private func requireModelRoute() throws -> ModelRunnerRoute {
        guard let route = modelRunnerStatus.route else {
            throw OperationFailure(String(localized: "Docker Model Runner is not available on this host.", bundle: .module))
        }
        return route
    }

    func modelRunnerClient(for route: ModelRunnerRoute) async throws -> ModelRunnerClient {
        if let cached = modelRunnerClientCache { return cached }
        let transport = try await makeModelRunnerTransport(for: route)
        let runner = ModelRunnerClient(transport: transport)
        modelRunnerClientCache = runner
        return runner
    }

    private func makeModelRunnerTransport(for route: ModelRunnerRoute) async throws -> ModelRunnerTransport {
        if let factory = modelRunnerTransportFactory { return try await factory(route) }
        switch route {
        case .desktop:
            guard let client else { throw DockerError.connectionFailed("Not connected") }
            return PrefixedModelRunnerTransport(base: client.engineTransport)
        case .custom(let url):
            return HTTPModelRunnerTransport(baseURL: url)
        case .engine(let port):
            let localPort = host.isSSH ? try await startModelRunnerTunnel(remotePort: port) : port
            guard let url = URL(string: "http://127.0.0.1:\(localPort)") else { throw DockerError.connectionFailed("Bad port") }
            return HTTPModelRunnerTransport(baseURL: url)
        }
    }

    /// DMR on an SSH host listens on the loopback of that host: tunnel to it.
    private func startModelRunnerTunnel(remotePort: Int) async throws -> Int {
        guard let factory = sshClientFactory else {
            throw OperationFailure(String(localized: "Port forwarding requires a connected SSH host", bundle: .module))
        }
        guard let localPort = LocalPort.free() else {
            throw OperationFailure(String(localized: "Could not find a free local port", bundle: .module))
        }
        let forward = SSHPortForward(makeClient: factory)
        let bound = try await forward.start(localPort: localPort, remoteHost: "127.0.0.1", remotePort: remotePort)
        modelRunnerForward = forward
        return bound
    }

    private func dropModelRunnerClient() async {
        let runner = modelRunnerClientCache
        let forward = modelRunnerForward
        modelRunnerClientCache = nil
        modelRunnerForward = nil
        await runner?.transport.shutdown()
        await forward?.stop()
    }

    /// Forgets DMR on disconnect; the next connection checks again.
    func resetModelRunner() {
        modelRunnerStatus = .unknown
        models = []
        modelListError = nil
        let runner = modelRunnerClientCache
        let forward = modelRunnerForward
        modelRunnerClientCache = nil
        modelRunnerForward = nil
        guard runner != nil || forward != nil else { return }
        Task {
            await runner?.transport.shutdown()
            await forward?.stop()
        }
    }
}
