import Foundation
import Observation
import DockerKit

/// A remove that waits before Gantry sends it to the host, so that the user
/// can undo it (spec 023).
public struct PendingRemoval: Identifiable, Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The timer runs; an undo is still possible.
        case waiting
        /// The real remove runs; the items stay hidden until it ends.
        case running
    }

    public let id: UUID
    public let hostID: UUID
    public let resource: BulkResource
    public let items: [BulkItem]
    public internal(set) var state: State

    /// The text after "Removed": the name of one item, or "3 containers".
    public var subject: String {
        items.count == 1 ? items[0].name : resource.countText(items.count)
    }
}

/// The removes that wait for their delay. Each one has a timer on the
/// injected clock; when it ends, the queue runs the work of the remove.
@MainActor
@Observable
public final class PendingRemovalQueue {
    /// The work of one remove; it runs when the delay ends or on a commit.
    public typealias Work = @MainActor (PendingRemoval) async -> Void

    /// The `UserDefaults` key of the setting; a missing value means on.
    public static let preferenceKey = "undoableRemovals"
    public static let defaultDelay: Duration = .seconds(6)

    /// Whether the setting allows the wait (default on).
    public static func isEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: preferenceKey) as? Bool ?? true
    }

    public private(set) var entries: [PendingRemoval] = []
    public let delay: Duration

    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private var timers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var work: [UUID: Work] = [:]

    public init(delay: Duration = defaultDelay, clock: some Clock<Duration> = ContinuousClock()) {
        self.delay = delay
        self.sleep = { try await clock.sleep(for: $0) }
    }

    /// The newest remove that can still be undone, for the toast.
    public var latest: PendingRemoval? {
        entries.last { $0.state == .waiting }
    }

    public var hasEntries: Bool { !entries.isEmpty }

    /// The ids that the list of `resource` on `hostID` must hide.
    public func hiddenIDs(hostID: UUID, resource: BulkResource) -> Set<String> {
        var ids = Set<String>()
        for entry in entries where entry.hostID == hostID && entry.resource == resource {
            ids.formUnion(entry.items.map(\.id))
        }
        return ids
    }

    /// `values` without the items that wait for a remove.
    public func visible<T>(_ values: [T], hostID: UUID, resource: BulkResource, id: (T) -> String) -> [T] {
        let hidden = hiddenIDs(hostID: hostID, resource: resource)
        return hidden.isEmpty ? values : values.filter { !hidden.contains(id($0)) }
    }

    /// Adds a remove and starts its timer. Returns its id.
    @discardableResult
    public func schedule(
        hostID: UUID, resource: BulkResource, items: [BulkItem], work: @escaping Work
    ) -> UUID {
        let entry = PendingRemoval(id: UUID(), hostID: hostID, resource: resource, items: items, state: .waiting)
        entries.append(entry)
        self.work[entry.id] = work
        let sleep = self.sleep
        let delay = self.delay
        timers[entry.id] = Task { [weak self] in
            do { try await sleep(delay) } catch { return }
            await self?.commit(entry.id, fromTimer: true)
        }
        return entry.id
    }

    /// Undoes a waiting remove. False when it already runs or is gone.
    @discardableResult
    public func cancel(_ id: UUID) -> Bool {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .waiting else {
            return false
        }
        entries.remove(at: index)
        timers.removeValue(forKey: id)?.cancel()
        work.removeValue(forKey: id)
        return true
    }

    /// Runs a waiting remove now and returns when its work ends.
    public func commit(_ id: UUID) async {
        await commit(id, fromTimer: false)
    }

    /// The timer must not cancel itself: its task runs the work.
    private func commit(_ id: UUID, fromTimer: Bool) async {
        guard let index = entries.firstIndex(where: { $0.id == id }), entries[index].state == .waiting,
              let work = work.removeValue(forKey: id) else { return }
        entries[index].state = .running
        let timer = timers.removeValue(forKey: id)
        if !fromTimer { timer?.cancel() }
        let entry = entries[index]
        await work(entry)
        entries.removeAll { $0.id == id }
    }

    /// Runs every waiting remove now, at the same time, and returns when all end.
    public func commitAll() async {
        let ids = entries.filter { $0.state == .waiting }.map(\.id)
        let tasks = ids.map { id in Task { @MainActor in await self.commit(id) } }
        await withTaskCancellationHandler {
            for task in tasks { await task.value }
        } onCancel: {
            for task in tasks { task.cancel() }
        }
    }

    /// ``commitAll()`` for the quit: waits `timeout` at most on the injected
    /// clock. True when every remove ended in time.
    public func commitAll(timeout: Duration) async -> Bool {
        let sleep = self.sleep
        let all = Task { @MainActor [weak self] in await self?.commitAll() }
        // Not a task group: a group waits for a remove that ignores the cancel.
        let race = Race()
        let finished = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            race.continuation = continuation
            race.timer = Task { @MainActor in
                try? await sleep(timeout)
                race.finish(false)
            }
            Task { @MainActor in
                await all.value
                race.finish(true)
            }
        }
        if !finished { all.cancel() }
        return finished
    }
}

/// The first of two tasks that finishes resumes the continuation.
@MainActor
private final class Race {
    var continuation: CheckedContinuation<Bool, Never>?
    var timer: Task<Void, Never>?

    func finish(_ value: Bool) {
        guard let continuation else { return }
        self.continuation = nil
        timer?.cancel()
        continuation.resume(returning: value)
    }
}
