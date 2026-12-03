import Foundation
import Testing
import DockerKit
@testable import AppCore
#if canImport(FoundationModels)
import FoundationModels

// Asks the real on-device model about a real apple/container host. Opt in:
//   GANTRY_ASK_LIVE=1 swift test --package-path Packages/AppCore --filter liveAsk
// It needs Apple Intelligence and the container CLI with alpine pulled. The
// container gantry-ask-<random> is deleted at the end.

private let liveEnabled = ProcessInfo.processInfo.environment["GANTRY_ASK_LIVE"] == "1"
    && AppleContainerCLIDiscovery.discover() != nil
    && SystemLanguageModel.default.isAvailable

@MainActor
@Test(.enabled(if: liveEnabled), .timeLimit(.minutes(5)))
func liveAskPlansAStopAndRunsNothing() async throws {
    let session = HostSession(host: DockerHost(name: "Apple", kind: .appleContainer))
    await session.connect()
    #expect(session.status.isConnected)

    let name = "gantry-ask-\(Int.random(in: 10_000...99_999))"
    let id = try await session.createAndRun(ContainerCreateRequest(
        image: "alpine:latest", cmd: ["sh", "-c", "echo ready; sleep 600"], name: name
    ))
    defer {
        Task { @MainActor in _ = await session.perform(.remove(force: true), on: id) }
    }
    await session.refreshContainers()
    let assistant = AskAssistant(session: OnDeviceAskSession())

    let started = Date()
    let question = try await assistant.ask("Which containers are running?", snapshot: session.askSnapshot(), data: session.askDataSource())
    print("[live-ask] list answer (\(Int(Date().timeIntervalSince(started)))s): \(question.text)")
    print("[live-ask] sources: \(question.sources.map(\.id))")
    #expect(!question.text.isEmpty)
    #expect(question.sources.first?.kind == .overview)
    #expect(question.plan.isEmpty)

    let stop = try await assistant.ask("Stop the container \(name)", snapshot: session.askSnapshot(), data: session.askDataSource())
    print("[live-ask] stop answer: \(stop.text)")
    print("[live-ask] plan: \(stop.plan.steps.map { "\($0.action.rawValue) \($0.targets.map(\.name))" }) notes: \(stop.plan.notes.map(\.text))")
    #expect(stop.plan.steps.map(\.action) == [.stop])
    #expect(stop.plan.steps.first?.targets.map(\.name) == [name])

    // Nothing ran: the container is still up.
    await session.refreshContainers()
    #expect(session.containers.first { $0.displayName == name }?.state == .running)

    let logs = try await assistant.ask("What did \(name) write to its log?", snapshot: session.askSnapshot(), data: session.askDataSource())
    print("[live-ask] logs answer: \(logs.text) sources: \(logs.sources.map(\.id))")
    #expect(logs.sources.contains { $0.kind == .logs })

    let disk = try await assistant.ask("Free some disk space", snapshot: session.askSnapshot(), data: session.askDataSource())
    print("[live-ask] disk answer: \(disk.text) sources: \(disk.sources.map(\.id))")
    print("[live-ask] disk plan: \(disk.plan.steps.map { "\($0.action.rawValue) \($0.targets.map(\.name))" }) notes: \(disk.plan.notes.map(\.text))")
    // Running containers never end up in a remove step.
    #expect(!disk.plan.steps.contains { $0.action == .removeContainers && $0.targets.contains { $0.name == name } })
    #expect(disk.plan.steps.allSatisfy { $0.action.isDestructive })

    // Run: the stop step goes through the bulk operation and stops the container.
    let step = try #require(stop.plan.steps.first)
    #expect(session.askConfirmation(for: step) == nil)
    let outcome = await session.performAskStep(step, force: false)
    #expect(outcome == .done)
    await session.refreshContainers()
    #expect(session.containers.first { $0.displayName == name }?.state.isRunning == false)

    _ = await session.perform(.remove(force: true), on: id)
}
#endif
