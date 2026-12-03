import Foundation
import Testing
@testable import AppCore
@testable import DockerKit

// MARK: - Fixtures

private func container(
    _ name: String, _ state: ContainerState, image: String = "img", imageID: String = "sha256:img",
    project: String? = nil, service: String? = nil, volume: String? = nil, status: String = ""
) -> ContainerSummary {
    var labels: [String: String] = [:]
    if let project { labels["com.docker.compose.project"] = project }
    if let service { labels["com.docker.compose.service"] = service }
    let mounts = volume.map { #"[{"Type":"volume","Name":"\#($0)","Destination":"/data"}]"# } ?? "[]"
    let labelJSON = String(data: try! JSONEncoder().encode(labels), encoding: .utf8)!
    let json = """
    {"Id":"\(hexID(name))","Names":["/\(name)"],"Image":"\(image)","ImageID":"\(imageID)",
     "State":"\(state.rawValue)","Status":"\(status)","Labels":\(labelJSON),"Mounts":\(mounts)}
    """
    return try! JSONDecoder().decode(ContainerSummary.self, from: Data(json.utf8))
}

/// A hex id made from the name, like a real engine id.
private func hexID(_ name: String) -> String {
    let hex = name.utf8.map { String(format: "%02x", $0) }.joined()
    return (hex + String(repeating: "0", count: 64)).prefix(64).description
}

private func image(_ id: String, tags: [String], size: Int64 = 100_000_000) -> ImageSummary {
    let tagJSON = String(data: try! JSONEncoder().encode(tags), encoding: .utf8)!
    let json = #"{"Id":"\#(id)","RepoTags":\#(tagJSON),"Size":\#(size)}"#
    return try! JSONDecoder().decode(ImageSummary.self, from: Data(json.utf8))
}

private func volume(_ name: String) -> Volume {
    try! JSONDecoder().decode(Volume.self, from: Data(#"{"Name":"\#(name)"}"#.utf8))
}

private func snapshot() -> AskSnapshot {
    AskSnapshot(
        hostName: "Local", engine: "Docker",
        containers: [
            container("shop-web-1", .running, image: "shop/web", imageID: "sha256:web", project: "shop", service: "web"),
            container("shop-db-1", .running, image: "postgres", imageID: "sha256:pg", project: "shop", service: "db", volume: "pgdata"),
            container("shop-worker-1", .exited, image: "shop/web", imageID: "sha256:web", project: "shop", service: "worker"),
            container("blog", .restarting, image: "ghost", imageID: "sha256:ghost"),
            container("old", .exited, image: "busybox", imageID: "sha256:busy")
        ],
        images: [
            image("sha256:web", tags: ["shop/web:latest"]),
            image("sha256:pg", tags: ["postgres:16"]),
            image("sha256:ghost", tags: ["ghost:5"]),
            image("sha256:busy", tags: ["busybox:latest"]),
            image("sha256:dangling1", tags: []),
            image("sha256:unusedtag", tags: ["redis:7"])
        ],
        volumes: [volume("pgdata"), volume("cache"), volume("leftover")]
    )
}

/// Records what the tools read.
private final class DataLog: @unchecked Sendable {
    let lock = NSLock()
    var logReads: [(String, Int)] = []
    var inspects: [String] = []
}

private func dataSource(_ log: DataLog = DataLog(), logLines: [String] = ["ok"]) -> AskDataSource {
    AskDataSource(
        logs: { id, tail in
            log.lock.withLock { log.logReads.append((id, tail)) }
            return Array(logLines.suffix(tail))
        },
        inspect: { id in
            log.lock.withLock { log.inspects.append(id) }
            return "State: restarting, exit code 1, restart count 7\nDB_PASSWORD=hunter2secret"
        },
        diskUsage: {
            SystemDiskUsage(layersSize: 0, imagesCount: 6, imagesSize: 3_000_000_000,
                            containersCount: 5, containersSize: 10_000_000, volumesCount: 3, volumesSize: 0)
        },
        redactor: SecretRedactor(environment: ["DB_PASSWORD=hunter2secret"])
    )
}

/// A model stand-in: runs a script of tool calls, then returns its text.
private struct FakeSession: AskModelSession {
    var script: @Sendable (AskToolbox, String) async throws -> String

    func respond(instructions: String, prompt: String, toolbox: AskToolbox) async throws -> String {
        try await script(toolbox, prompt)
    }
}

// MARK: - Tool routing

@Suite struct AskToolRoutingTests {
    @Test func readOnlyToolsRunAndAddSources() async throws {
        let log = DataLog()
        let session = FakeSession { toolbox, _ in
            let list = await toolbox.call(.listContainers(project: "shop", filter: .running))
            #expect(list.contains("shop-web-1"))
            #expect(!list.contains("shop-worker-1"))
            #expect(!list.contains("blog"))
            let logs = await toolbox.call(.readLogs(container: "blog", lines: 120, contains: ""))
            #expect(logs.contains("ok"))
            let settings = await toolbox.call(.inspectContainer(container: "blog"))
            #expect(settings.contains("restart count 7"))
            #expect(!settings.contains("hunter2secret"))
            let disk = await toolbox.call(.readStorage(.diskUsage))
            #expect(disk.contains("Images: 6, 2.8 GB"))
            return "blog restarts because it exits with code 1."
        }
        let answer = try await AskAssistant(session: session).ask("why does blog restart", snapshot: snapshot(), data: dataSource(log))
        #expect(answer.text == "blog restarts because it exits with code 1.")
        #expect(answer.sources.map(\.kind) == [.overview, .containers, .logs, .settings, .diskUsage])
        #expect(answer.sources[2] == AskSource(kind: .logs, subject: "blog", count: 1))
        #expect(answer.plan.isEmpty)
        #expect(log.logReads.map(\.0) == [hexID("blog")])
        #expect(log.logReads.map(\.1) == [120])
        #expect(log.inspects == [hexID("blog")])
    }

    @Test func proposalsBecomeAPlanAndRunNothing() async throws {
        let log = DataLog()
        let session = FakeSession { toolbox, _ in
            let reply = await toolbox.call(.propose(AskProposal(action: .stop, scope: .project, project: "shop")))
            #expect(reply.contains("has not run"))
            return "The plan stops the running containers of shop."
        }
        let answer = try await AskAssistant(session: session).ask("stop all containers of project shop", snapshot: snapshot(), data: dataSource(log))
        #expect(answer.plan.steps.count == 1)
        #expect(answer.plan.steps[0].action == .stop)
        #expect(answer.plan.steps[0].targets.map(\.name) == ["shop-web-1", "shop-db-1"])
        // shop-worker-1 is already stopped: a project scope says so.
        #expect(answer.plan.notes == [AskPlanNote(target: "shop-worker-1", action: .stop, reason: .alreadyInState)])
        #expect(log.logReads.isEmpty && log.inspects.isEmpty)
    }

    @Test func unknownContainerAddsNoSource() async {
        let toolbox = AskToolbox(snapshot: snapshot(), data: dataSource())
        let reply = await toolbox.call(.readLogs(container: "nope", lines: 50, contains: ""))
        #expect(reply.contains("No container named \"nope\""))
        #expect(reply.contains("shop-web-1"))
        #expect(toolbox.sources.map(\.kind) == [.overview])
    }

    @Test func logsAreFilteredRedactedAndCutToTheBudget() async {
        let lines = (1...2000).map { "line \($0) token=hunter2secret request done" } + ["last error: boom"]
        let toolbox = AskToolbox(snapshot: snapshot(), data: dataSource(logLines: lines), limits: AskLimits(toolResultTokens: 200))
        let reply = await toolbox.call(.readLogs(container: "shop-web-1", lines: 5000, contains: ""))
        #expect(reply.hasSuffix("last error: boom"))
        #expect(reply.contains("earlier lines cut"))
        #expect(!reply.contains("hunter2secret"))
        #expect(TokenEstimate.approximate(reply) <= 230)
        let filtered = await toolbox.call(.readLogs(container: "shop-web-1", lines: 100, contains: "BOOM"))
        #expect(filtered == "last error: boom")
    }

    @Test func toolCallsAreLimited() async {
        let toolbox = AskToolbox(snapshot: snapshot(), data: dataSource(), limits: AskLimits(maxToolCalls: 2))
        _ = await toolbox.call(.readStorage(.images))
        _ = await toolbox.call(.readStorage(.volumes))
        let third = await toolbox.call(.readStorage(.diskUsage))
        #expect(third.contains("Tool limit reached"))
        #expect(!toolbox.sources.contains { $0.kind == .diskUsage })
        #expect(toolbox.callLog.count == 3)
    }

    @Test func storageListsShowUse() async {
        let toolbox = AskToolbox(snapshot: snapshot(), data: dataSource())
        let images = await toolbox.call(.readStorage(.images))
        #expect(images.contains("redis:7 | 95 MB | unused"))
        #expect(images.contains("postgres:16 | 95 MB | used"))
        let volumes = await toolbox.call(.readStorage(.volumes))
        #expect(volumes.contains("pgdata | used"))
        #expect(volumes.contains("cache | unused"))
    }

    @Test func contextOverflowRetriesOnceWithSmallerLimits() async throws {
        let attempts = DataLog()
        let session = FakeSession { toolbox, prompt in
            let first = attempts.lock.withLock { () -> Bool in
                attempts.inspects.append(prompt)
                return attempts.inspects.count == 1
            }
            if first {
                #expect(toolbox.limits == .standard)
                throw AskModelError.contextOverflow
            }
            #expect(toolbox.limits == .reduced)
            return "Short answer."
        }
        let answer = try await AskAssistant(session: session).ask("status", snapshot: snapshot(), data: dataSource())
        #expect(answer.usedLessData)
        #expect(attempts.inspects.count == 2)
    }

    @Test func secondOverflowIsThrown() async {
        let session = FakeSession { _, _ in throw AskModelError.contextOverflow }
        await #expect(throws: AskModelError.contextOverflow) {
            _ = try await AskAssistant(session: session).ask("status", snapshot: snapshot(), data: dataSource())
        }
    }
}

// MARK: - Plan building

@Suite struct AskPlanBuilderTests {
    @Test func namedTargetsResolveByNameIDServiceAndProject() {
        let plan = AskPlanBuilder.build([
            AskProposal(action: .restart, targets: ["/blog", String(hexID("shop-web-1").prefix(12)), "db", "nothing-here"]),
            AskProposal(action: .restart, targets: ["shop"])
        ], snapshot: snapshot())
        #expect(plan.steps.count == 1)
        // The hex text is an id prefix of shop-web-1; "db" is a unique service; "shop" is a project.
        #expect(plan.steps[0].targets.map(\.name) == ["blog", "shop-web-1", "shop-db-1"])
        #expect(plan.notes.contains(AskPlanNote(target: "nothing-here", action: .restart, reason: .notFound)))
        #expect(plan.notes.contains(AskPlanNote(target: "shop-worker-1", action: .restart, reason: .alreadyInState)))
    }

    @Test func broadScopesExpandToExactTargets() {
        let plan = AskPlanBuilder.build([
            AskProposal(action: .removeContainers, scope: .stopped),
            AskProposal(action: .removeImages, scope: .dangling),
            AskProposal(action: .removeImages, scope: .unused),
            AskProposal(action: .removeVolumes, scope: .unused)
        ], snapshot: snapshot())
        #expect(plan.steps.map(\.action) == [.removeContainers, .removeImages, .removeVolumes])
        #expect(plan.steps[0].targets.map(\.name) == ["shop-worker-1", "old"])
        // Dangling and unused merge without duplicates; used images stay out.
        #expect(plan.steps[1].targets.map(\.id) == ["sha256:dangling1", "sha256:unusedtag"])
        #expect(plan.steps[2].targets.map(\.name) == ["cache", "leftover"])
        #expect(plan.hasDestructiveSteps)
    }

    @Test func runningContainersAndUsedItemsAreNotRemoved() {
        let plan = AskPlanBuilder.build([
            AskProposal(action: .removeContainers, targets: ["shop-web-1", "old"]),
            AskProposal(action: .removeImages, targets: ["postgres:16", "busybox"]),
            AskProposal(action: .removeVolumes, targets: ["pgdata"])
        ], snapshot: snapshot())
        #expect(plan.steps.count == 1)
        #expect(plan.steps[0].targets.map(\.name) == ["old"])
        #expect(plan.notes.contains(AskPlanNote(target: "shop-web-1", action: .removeContainers, reason: .running)))
        #expect(plan.notes.contains(AskPlanNote(target: "postgres:16", action: .removeImages, reason: .inUse)))
        #expect(plan.notes.contains(AskPlanNote(target: "busybox:latest", action: .removeImages, reason: .inUse)))
        #expect(plan.notes.contains(AskPlanNote(target: "pgdata", action: .removeVolumes, reason: .inUse)))
    }

    @Test func duplicatesAndEmptyScopes() {
        let empty = AskSnapshot(hostName: "h", engine: "Docker")
        let plan = AskPlanBuilder.build([
            AskProposal(action: .start, scope: .stopped)
        ], snapshot: empty)
        #expect(plan.isEmpty)
        #expect(plan.notes.map(\.reason) == [.nothingMatches])

        let twice = AskPlanBuilder.build([
            AskProposal(action: .start, targets: ["old", "old"]),
            AskProposal(action: .start, scope: .stopped)
        ], snapshot: snapshot())
        #expect(twice.steps[0].targets.map(\.name) == ["old", "shop-worker-1"])
    }

    @Test func startSkipsRunningContainersOfAllQuietly() {
        let plan = AskPlanBuilder.build([AskProposal(action: .start, scope: .all)], snapshot: snapshot())
        #expect(plan.steps[0].targets.map(\.name) == ["shop-worker-1", "old"])
        #expect(plan.notes.isEmpty)
    }
}

// MARK: - Prompt and truncation

@Suite struct AskPromptTests {
    @Test func summaryHasCountsProjectsAndProblemContainersFirst() {
        let text = AskPromptBuilder.summary(snapshot(), budget: 2000)
        #expect(text.contains("Host: Local (Docker)"))
        #expect(text.contains("Containers: 5 (2 running, 3 not running)"))
        #expect(text.contains("Images: 6 (1 without a tag, 2 unused)"))
        #expect(text.contains("Volumes: 3 (2 unused)"))
        #expect(text.contains("Compose projects: shop (3, 2 running)"))
        let rows = text.components(separatedBy: "\n").drop { !$0.hasPrefix("Containers (") }.dropFirst()
        #expect(rows.first?.hasPrefix("blog | restarting") == true)
    }

    @Test func largeHostsAreCutToTheBudget() {
        let many = (0..<600).map { container("svc-\($0)", $0 % 3 == 0 ? .exited : .running, image: "registry.example.com/team/service-\($0):1.2.3") }
        let host = AskSnapshot(hostName: "Big", engine: "Docker", containers: many)
        let text = AskPromptBuilder.summary(host, budget: 800)
        #expect(TokenEstimate.approximate(text) <= 800)
        #expect(text.contains("more containers. Call listContainers to see them."))
        #expect(text.contains("Containers: 600 (400 running, 200 not running)"))
    }

    @Test func promptCapsTheQuestion() {
        let long = String(repeating: "why ", count: 500)
        let prompt = AskPromptBuilder.prompt(question: long, snapshot: snapshot(), limits: .reduced)
        let request = prompt.components(separatedBy: "Request: ").last ?? ""
        #expect(request.count == AskLimits.reduced.questionCharacters)
    }

    @Test func fitKeepsAllLinesWhenTheyFit() {
        #expect(AskPromptBuilder.fit(["a", "b"], budget: 100) { "\($0) more" } == "a\nb")
        let cut = AskPromptBuilder.fit((1...100).map { "line number \($0)" }, budget: 30) { "\($0) more" }
        #expect(cut.hasSuffix("more"))
        #expect(TokenEstimate.approximate(cut) <= 30)
    }

    @Test func clipKeepsTheEndOfLogsAndTheStartOfLists() {
        let text = (1...300).map { "row \($0)" }.joined(separator: "\n")
        let end = AskPromptBuilder.clip(text, budget: 50, keepEnd: true)
        #expect(end.hasSuffix("row 300"))
        #expect(end.hasPrefix("…"))
        let start = AskPromptBuilder.clip(text, budget: 50, keepEnd: false)
        #expect(start.hasPrefix("row 1\n"))
    }

    @Test func instructionsSayThatProposalsRunNothing() {
        let text = AskPromptBuilder.instructions(engine: "apple/container", language: "English")
        #expect(text.contains("Actions run nothing"))
        #expect(text.contains("Answer in English"))
    }
}

// MARK: - Controller

@MainActor
private final class FakePerformer: AskActionPerforming {
    var performed: [(AskActionKind, Bool)] = []

    func askConfirmation(for step: AskStep) -> DestructiveAction? {
        step.isDestructive ? DestructiveAction(kind: .removeContainer, targets: step.targets.map(\.id)) : nil
    }

    func performAskStep(_ step: AskStep, force: Bool) async -> AskStepOutcome {
        performed.append((step.action, force))
        return .done
    }
}

@MainActor
@Suite struct AskControllerTests {
    private func controller(
        available: ExplainAvailability = .available(.onDevice),
        performer: FakePerformer,
        script: @escaping @Sendable (AskToolbox, String) async throws -> String
    ) -> AskController {
        let data = dataSource()
        return AskController(
            availability: { available },
            assistant: { AskAssistant(session: FakeSession(script: script)) },
            context: { .init(snapshot: snapshot(), data: data, performer: performer) }
        )
    }

    @Test func unavailableModelDoesNothing() async {
        let performer = FakePerformer()
        let calls = DataLog()
        let ask = controller(available: .unavailable(.appleIntelligenceNotEnabled), performer: performer) { _, prompt in
            calls.lock.withLock { calls.inspects.append(prompt) }
            return ""
        }
        ask.refreshAvailability()
        #expect(ask.phase == .unavailable(.appleIntelligenceNotEnabled))
        ask.question = "stop everything"
        ask.ask()
        await ask.wait()
        #expect(ask.phase == .unavailable(.appleIntelligenceNotEnabled))
        #expect(calls.inspects.isEmpty)
    }

    @Test func planRunsOnlyAfterRun() async {
        let performer = FakePerformer()
        let ask = controller(performer: performer) { toolbox, _ in
            _ = await toolbox.call(.propose(AskProposal(action: .stop, targets: ["blog"])))
            return "Stops blog."
        }
        ask.question = "stop blog"
        ask.ask()
        await ask.wait()
        #expect(ask.phase == .answered)
        #expect(performer.performed.isEmpty)
        #expect(ask.canRun)
        ask.run()
        await ask.wait()
        #expect(ask.phase == .finished)
        #expect(performer.performed.map(\.0) == [.stop])
        #expect(ask.outcomes[.stop] == .done)
    }

    @Test func removeStepsWaitForTheSharedConfirmation() async {
        let performer = FakePerformer()
        let ask = controller(performer: performer) { toolbox, _ in
            _ = await toolbox.call(.propose(AskProposal(action: .stop, targets: ["blog"])))
            _ = await toolbox.call(.propose(AskProposal(action: .removeContainers, scope: .stopped)))
            _ = await toolbox.call(.propose(AskProposal(action: .removeVolumes, scope: .unused)))
            return "Plan."
        }
        ask.question = "clean up"
        ask.ask()
        await ask.wait()
        ask.run()
        let first = ask.pendingConfirmation
        #expect(first != nil)
        #expect(!ask.canRun)
        #expect(performer.performed.isEmpty)
        // The dialog closes (as on Cancel): nothing runs and Run is back.
        ask.pendingConfirmation = nil
        #expect(ask.canRun)
        #expect(performer.performed.isEmpty)

        ask.run()
        ask.confirmed(ask.pendingConfirmation!, force: true)
        #expect(performer.performed.isEmpty)
        let second = ask.pendingConfirmation
        #expect(second != nil)
        ask.confirmed(second!, force: false)
        await ask.wait()
        #expect(performer.performed.map(\.0) == [.stop, .removeContainers, .removeVolumes])
        #expect(performer.performed.map(\.1) == [false, true, false])
    }

    @Test func discardKeepsTheAnswer() async {
        let performer = FakePerformer()
        let ask = controller(performer: performer) { toolbox, _ in
            _ = await toolbox.call(.propose(AskProposal(action: .restart, targets: ["blog"])))
            return "Restart blog."
        }
        ask.question = "restart blog"
        ask.ask()
        await ask.wait()
        ask.discardPlan()
        #expect(ask.answer?.text == "Restart blog.")
        #expect(ask.answer?.plan.isEmpty == true)
        #expect(!ask.canRun)
    }

    @Test func noHostShowsNotConnected() async {
        let ask = AskController(
            availability: { .available(.onDevice) },
            assistant: { AskAssistant(session: FakeSession { _, _ in "" }) },
            context: { nil }
        )
        ask.question = "status"
        ask.ask()
        #expect(ask.phase == .notConnected)
    }
}
