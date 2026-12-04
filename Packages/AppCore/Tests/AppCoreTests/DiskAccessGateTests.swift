import Foundation
import Testing
import DockerKit
@testable import AppCore

/// A probe that answers at once (or fails) and counts calls.
private final class FakeProbe: DiskAccessProbing, @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    let error: Error?

    init(error: Error? = nil) {
        self.error = error
    }

    var callCount: Int { lock.withLock { calls } }

    func probe(_ path: String) throws {
        lock.withLock { calls += 1 }
        if let error { throw error }
    }
}

/// A probe that blocks until `release()`, like a disk while macOS asks for
/// access. It has no time limit of its own: the gate's time limit is the
/// only thing that can end the wait, so the result does not depend on when
/// a busy runner schedules a thread. Release it in a `defer`.
private final class GatedProbe: DiskAccessProbing, @unchecked Sendable {
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var finished = false
    /// Fires when the probe starts to block.
    let started = OneShot<Void>()

    func release() { gate.signal() }
    var isBlocked: Bool { lock.withLock { !finished } }

    func probe(_ path: String) throws {
        started.fire(())
        gate.wait()
        lock.withLock { finished = true }
    }
}

private struct ProbeError: Error {}

/// Collects the waits that the gate reports as slow.
private final class WaitLog: @unchecked Sendable {
    private let lock = NSLock()
    private var slow: [DiskAccessWait] = []
    private var done: [UUID] = []
    func addSlow(_ wait: DiskAccessWait) { lock.withLock { slow.append(wait) } }
    func addDone(_ wait: DiskAccessWait) { lock.withLock { done.append(wait.id) } }
    var slowWaits: [DiskAccessWait] { lock.withLock { slow } }
    var doneIDs: [UUID] { lock.withLock { done } }
}

struct DiskAccessGateTests {
    // A gate on `ManualClock()` never reaches its time limit; a gate on
    // `ImmediateClock()` reaches it as soon as the timer task runs.

    @Test func bootDiskPathsNeedNoProbe() async throws {
        let probe = FakeProbe()
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ImmediateClock())
        #expect(!gate.needsProbe("/Users/me/data"))
        #expect(await gate.check("/Users/me/data") == .accessible)
        try await gate.waitForAccess(["/Users/me/data"], onSlow: { _ in Issue.record("no wait expected") })
        #expect(probe.callCount == 0)
    }

    @Test func fastAccessPassesAndIsRemembered() async throws {
        let probe = FakeProbe()
        let gate = DiskAccessGate(probe: probe, timeout: .seconds(2), clock: ManualClock())
        #expect(await gate.check("/Volumes/Fast/a") == .accessible)
        #expect(!gate.needsProbe("/Volumes/Fast/other"))
        try await gate.waitForAccess(["/Volumes/Fast/b"], onSlow: { _ in Issue.record("no wait expected") })
        #expect(probe.callCount == 1)
        #expect(gate.needsProbe("/Volumes/Other/x"))
    }

    @Test func slowCheckReportsThePermissionPrompt() async {
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(30), clock: ImmediateClock())
        let state = await gate.check("/Volumes/My Disk/data")
        #expect(state == .waitingForPermission(diskName: "My Disk"))
        #expect(probe.isBlocked, "the check must not wait for the probe")
        #expect(gate.needsProbe("/Volumes/My Disk/data"))
    }

    @Test func failedCheckGivesTheError() async {
        let gate = DiskAccessGate(probe: FakeProbe(error: ProbeError()), timeout: .seconds(2), clock: ManualClock())
        if case .failed = await gate.check("/Volumes/Fast/a") {} else { Issue.record("expected a failure") }
    }

    @Test func slowWaitShowsAHintThenFinishes() async throws {
        let probe = GatedProbe()
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(30), clock: ImmediateClock())
        let log = WaitLog()
        try await gate.waitForAccess(
            ["/Volumes/Fast/a", "/Volumes/Fast/b"],
            onSlow: { log.addSlow($0); probe.release() },
            onDone: { log.addDone($0) }
        )
        #expect(log.slowWaits.count == 1, "one hint per disk")
        #expect(log.slowWaits.first?.diskName == "Fast")
        #expect(log.slowWaits.first?.message.contains("Fast") == true)
        #expect(!gate.needsProbe("/Volumes/Fast/c"))
        // `waitForAccess` calls `onDone` before it returns.
        #expect(log.doneIDs == log.slowWaits.map(\.id))
    }

    @Test func cancelEndsTheWaitAtOnce() async throws {
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ImmediateClock())
        await #expect(throws: CancellationError.self) {
            try await gate.waitForAccess(["/Volumes/Slow/a"], onSlow: { wait in wait.cancel() })
        }
        #expect(probe.isBlocked, "the cancel must not wait for the probe")
        #expect(gate.needsProbe("/Volumes/Slow/a"))
    }

    @Test func cancelOfTheTaskEndsTheWait() async throws {
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ManualClock())
        let task = Task { try await gate.waitForAccess(["/Volumes/Slow/a"], onSlow: { _ in }) }
        await probe.started.wait()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.isBlocked)
    }

    @Test func failedWaitThrowsTheProbeError() async {
        let gate = DiskAccessGate(probe: FakeProbe(error: ProbeError()), timeout: .seconds(2), clock: ManualClock())
        await #expect(throws: ProbeError.self) {
            try await gate.waitForAccess(["/Volumes/Fast/a"], onSlow: { _ in })
        }
    }

    @Test func folderCheckShowsTheHintWhenTheProbeIsSlow() async {
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ImmediateClock())
        let check = await StorageCheckLoader.folderVolume(path: "/Volumes/Slow/vols", gate: gate)
        #expect(check.issues == [.waitingForPermission("Slow")])
        #expect(!check.isAllowed)
        #expect(StorageIssue.waitingForPermission("Slow").message.contains("Files and Folders"))
        #expect(DiskAccessSettings.filesAndFoldersURL.scheme == "x-apple.systempreferences")
    }

    @Test func bindCheckShowsTheHintWhenTheProbeIsSlow() async {
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ImmediateClock())
        let findings = await StorageCheckLoader.bindMounts(
            paths: ["/Volumes/Slow/a", "/Users/me/b"], presence: DiskPresence(mounted: ["/Volumes/Slow"]), gate: gate
        )
        #expect(findings.map(\.path) == ["/Volumes/Slow/a"])
        #expect(findings.first?.check.issues == [.waitingForPermission("Slow")])
    }

    @Test func overviewSkipsTheScanWhileMacOSAsks() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("gstore-\(UUID().uuidString)/root.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = AppleDataRootStore(fileURL: url)
        try store.save(AppleDataRoot(path: "/Volumes/Slow/com.apple.container"))
        let probe = GatedProbe()
        defer { probe.release() }
        let gate = DiskAccessGate(probe: probe, timeout: .milliseconds(20), clock: ImmediateClock())
        let overview = await StorageOverview.load(serviceRoot: nil, store: store, gate: gate)
        #expect(overview.permissionPending == "Slow")
        #expect(overview.usage == nil && overview.disk == nil)
    }
}
