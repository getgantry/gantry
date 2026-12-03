import Foundation
import Synchronization
import Testing
@testable import AppCore
@testable import DockerKit

/// A clock that moves only when a test calls `advance(by:)`.
final class ManualClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (a: Instant, b: Instant) -> Bool { a.offset < b.offset }
    }

    private struct Sleeper {
        let id: UUID
        let deadline: Instant
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now = Instant(offset: .zero)
        var sleepers: [Sleeper] = []
    }

    private let state = Mutex(State())

    var now: Instant { state.withLock { $0.now } }
    var minimumResolution: Duration { .zero }
    var sleeperCount: Int { state.withLock { $0.sleepers.count } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let resumeNow: Bool = state.withLock { state in
                    if deadline <= state.now || Task.isCancelled { return true }
                    state.sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                    return false
                }
                if resumeNow {
                    if Task.isCancelled { continuation.resume(throwing: CancellationError()) } else { continuation.resume() }
                }
            }
        } onCancel: {
            let sleeper: Sleeper? = state.withLock { state in
                guard let index = state.sleepers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.sleepers.remove(at: index)
            }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due: [Sleeper] = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let now = state.now
            let due = state.sleepers.filter { $0.deadline <= now }
            state.sleepers.removeAll { $0.deadline <= now }
            return due
        }
        for sleeper in due { sleeper.continuation.resume() }
    }
}

/// Lets the main actor run the tasks that a clock step woke up.
@MainActor
private func settle() async {
    for _ in 0..<20 { await Task.yield() }
}

@MainActor
@Suite struct PendingRemovalTests {
    private let host = UUID()
    private let items = [BulkItem(id: "c1", name: "web-1")]

    /// Waits until the queue's timers sleep on the clock.
    private func waitForSleepers(_ clock: ManualClock, _ count: Int) async {
        for _ in 0..<200 where clock.sleeperCount < count { await Task.yield() }
    }

    @Test func removeRunsWhenTheDelayEnds() async {
        let clock = ManualClock()
        let queue = PendingRemovalQueue(delay: .seconds(6), clock: clock)
        var ran: [[String]] = []
        var cancelled = true
        queue.schedule(hostID: host, resource: .containers, items: items) {
            ran.append($0.items.map(\.id))
            // The work runs in the timer task; a cancel there drops the request.
            cancelled = Task.isCancelled
        }
        #expect(queue.hiddenIDs(hostID: host, resource: .containers) == ["c1"])
        #expect(queue.latest?.subject == "web-1")
        await waitForSleepers(clock, 1)
        clock.advance(by: .seconds(5))
        await settle()
        #expect(ran.isEmpty)
        clock.advance(by: .seconds(1))
        await settle()
        #expect(ran == [["c1"]])
        #expect(!cancelled)
        #expect(!queue.hasEntries)
        #expect(queue.hiddenIDs(hostID: host, resource: .containers).isEmpty)
    }

    @Test func cancelStopsTheRemoveAndShowsTheItemAgain() async {
        let clock = ManualClock()
        let queue = PendingRemovalQueue(clock: clock)
        var ran = 0
        let id = queue.schedule(hostID: host, resource: .images, items: items) { _ in ran += 1 }
        await waitForSleepers(clock, 1)
        #expect(queue.cancel(id))
        #expect(!queue.cancel(id))
        clock.advance(by: .seconds(10))
        await settle()
        #expect(ran == 0)
        #expect(queue.hiddenIDs(hostID: host, resource: .images).isEmpty)
        #expect(queue.latest == nil)
    }

    @Test func runningRemoveCannotBeCancelledAndStaysHidden() async {
        let queue = PendingRemovalQueue(clock: ManualClock())
        var release: CheckedContinuation<Void, Never>?
        let id = queue.schedule(hostID: host, resource: .volumes, items: items) { _ in
            await withCheckedContinuation { release = $0 }
        }
        let commit = Task { await queue.commit(id) }
        await settle()
        #expect(queue.entries.first?.state == .running)
        #expect(!queue.cancel(id))
        #expect(queue.hiddenIDs(hostID: host, resource: .volumes) == ["c1"])
        #expect(queue.latest == nil)
        release?.resume()
        await commit.value
        #expect(!queue.hasEntries)
    }

    @Test func hiddenIDsAreSeparatePerHostAndResource() {
        let queue = PendingRemovalQueue(clock: ManualClock())
        let other = UUID()
        queue.schedule(hostID: host, resource: .containers, items: items) { _ in }
        queue.schedule(hostID: other, resource: .containers, items: [BulkItem(id: "c2", name: "db")]) { _ in }
        queue.schedule(hostID: host, resource: .networks, items: [BulkItem(id: "n1", name: "lan")]) { _ in }
        #expect(queue.hiddenIDs(hostID: host, resource: .containers) == ["c1"])
        #expect(queue.hiddenIDs(hostID: other, resource: .containers) == ["c2"])
        #expect(queue.hiddenIDs(hostID: host, resource: .networks) == ["n1"])
        #expect(queue.latest?.subject == "lan")
    }

    @Test func bulkSubjectIsTheCount() {
        let queue = PendingRemovalQueue(clock: ManualClock())
        let three = (1...3).map { BulkItem(id: "c\($0)", name: "c\($0)") }
        queue.schedule(hostID: host, resource: .containers, items: three) { _ in }
        #expect(queue.latest?.subject == BulkResource.containers.countText(3))
    }

    @Test func commitAllRunsEveryWaitingRemoveAtOnce() async {
        let clock = ManualClock()
        let queue = PendingRemovalQueue(clock: clock)
        var ran: Set<String> = []
        queue.schedule(hostID: host, resource: .containers, items: items) { ran.formUnion($0.items.map(\.id)) }
        queue.schedule(hostID: host, resource: .images, items: [BulkItem(id: "i1", name: "nginx")]) {
            ran.formUnion($0.items.map(\.id))
        }
        await queue.commitAll()
        #expect(ran == ["c1", "i1"])
        #expect(!queue.hasEntries)
        // The timers are gone: a later clock step runs nothing twice.
        clock.advance(by: .seconds(10))
        await settle()
        #expect(ran.count == 2)
    }

    @Test func commitAllWithTimeoutReportsASlowRemove() async {
        let clock = ManualClock()
        let queue = PendingRemovalQueue(delay: .seconds(6), clock: clock)
        queue.schedule(hostID: host, resource: .containers, items: items) { _ in
            // A remove that never ends until it is cancelled.
            try? await Task.sleep(for: .seconds(3600))
        }
        await waitForSleepers(clock, 1)
        let result = Task { await queue.commitAll(timeout: .seconds(10)) }
        await settle()
        #expect(queue.entries.first?.state == .running)
        clock.advance(by: .seconds(10))
        #expect(await result.value == false)
    }

    @Test func commitAllWithTimeoutIsTrueWhenAllEnd() async {
        let queue = PendingRemovalQueue(clock: ManualClock())
        var ran = 0
        queue.schedule(hostID: host, resource: .containers, items: items) { _ in ran += 1 }
        #expect(await queue.commitAll(timeout: .seconds(10)))
        #expect(ran == 1)
    }

    @Test func settingIsOnWhenNotSet() {
        let defaults = UserDefaults(suiteName: "PendingRemovalTests-\(UUID())")!
        #expect(PendingRemovalQueue.isEnabled(defaults))
        defaults.set(false, forKey: PendingRemovalQueue.preferenceKey)
        #expect(!PendingRemovalQueue.isEnabled(defaults))
    }
}

@MainActor
@Suite struct PendingRemovalPolicyTests {
    private func container(_ id: String, _ state: ContainerState, image: String = "", volume: String? = nil) -> ContainerSummary {
        let mounts = volume.map { #"[{"Type":"volume","Name":"\#($0)","Destination":"/d"}]"# } ?? "[]"
        let json = #"{"Id":"\#(id)","Names":["/\#(id)"],"State":"\#(state.rawValue)","ImageID":"\#(image)","Mounts":\#(mounts)}"#
        return try! JSONDecoder().decode(ContainerSummary.self, from: Data(json.utf8))
    }

    private func image(_ id: String, tags: [String], containers: Int = 0) -> ImageSummary {
        let list = tags.map { "\"\($0)\"" }.joined(separator: ",")
        let json = #"{"Id":"\#(id)","RepoTags":[\#(list)],"Containers":\#(containers)}"#
        return try! JSONDecoder().decode(ImageSummary.self, from: Data(json.utf8))
    }

    @Test func stoppedContainersWaitRunningOnesConfirm() {
        let list = [container("a", .exited), container("b", .created), container("c", .running), container("d", .paused)]
        let stopped = DestructiveAction.removeContainers(Array(list[0...1]), engine: .docker)
        #expect(PendingRemovalPolicy.items(for: stopped, containers: list, images: [])?.map(\.id) == ["a", "b"])
        let mixed = DestructiveAction.removeContainers([list[0], list[2]], engine: .docker)
        #expect(PendingRemovalPolicy.items(for: mixed, containers: list, images: []) == nil)
        let paused = DestructiveAction.removeContainers([list[3]], engine: .appleContainer)
        #expect(PendingRemovalPolicy.items(for: paused, containers: list, images: []) == nil)
    }

    @Test func imagesWaitOnlyWhenUnusedWithOneTag() {
        let images = [image("i1", tags: ["nginx:latest"]), image("i2", tags: ["a:1", "b:1"]), image("i3", tags: ["<none>:<none>"])]
        let users = [container("c", .exited, image: "i4")]
        let all = images + [image("i4", tags: ["redis:7"])]
        func wait(_ ids: [String]) -> [String]? {
            let selected = all.filter { ids.contains($0.id) }
            let action = DestructiveAction.removeImages(selected, containers: users, engine: .docker)
            return PendingRemovalPolicy.items(for: action, containers: users, images: all)?.map(\.id)
        }
        #expect(wait(["i1"]) == ["i1"])
        #expect(wait(["i1", "i3"]) == ["i1", "i3"])
        #expect(wait(["i2"]) == nil)
        #expect(wait(["i4"]) == nil)
    }

    @Test func volumesWaitOnlyWhenNoContainerMountsThem() {
        let users = [container("c", .exited, volume: "data")]
        let free = DestructiveAction.removeVolumes(names: ["cache"], containers: users, engine: .docker)
        #expect(PendingRemovalPolicy.items(for: free, containers: users, images: [])?.map(\.id) == ["cache"])
        let used = DestructiveAction.removeVolumes(names: ["cache", "data"], containers: users, engine: .appleContainer)
        #expect(PendingRemovalPolicy.items(for: used, containers: users, images: []) == nil)
    }

    @Test func networksWaitAndOtherKindsDoNot() {
        let network = DestructiveAction(kind: .removeNetwork, targets: ["n1"], names: ["lan"])
        #expect(PendingRemovalPolicy.items(for: network, containers: [], images: []) == [BulkItem(id: "n1", name: "lan")])
        let builtIn = DestructiveAction(kind: .removeNetwork, targets: ["n0"], names: ["bridge"])
        #expect(PendingRemovalPolicy.items(for: builtIn, containers: [], images: []) == nil)
        let machine = DestructiveAction(kind: .deleteMachine, targets: ["m"])
        #expect(PendingRemovalPolicy.items(for: machine, containers: [], images: []) == nil)
    }
}
