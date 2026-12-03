import Foundation
import Testing
@testable import AppCore

@Suite struct LocalDomainAddressTrackerTests {
    private let key = LocalDomainContainerKey(hostID: UUID(), containerID: "gui-web")

    @Test func inspectsOnceThenUsesTheCache() {
        var tracker = LocalDomainAddressTracker()
        let first = tracker.resolve(key, created: 100, cachedIP: "192.168.64.54")
        #expect(first.ip == nil)
        #expect(first.inspect)
        let second = tracker.resolve(key, created: 100, cachedIP: "192.168.64.54")
        #expect(second.ip == "192.168.64.54")
        #expect(!second.inspect)
    }

    @Test func sameNameRunAgainDropsTheOldIP() {
        var tracker = LocalDomainAddressTracker()
        _ = tracker.resolve(key, created: 100, cachedIP: nil)
        _ = tracker.resolve(key, created: 100, cachedIP: "192.168.64.54")
        // Removed and run again: same key, new creation time, stale cache.
        let rerun = tracker.resolve(key, created: 160, cachedIP: "192.168.64.54")
        #expect(rerun.ip == nil)
        #expect(rerun.inspect)
        #expect(tracker.resolve(key, created: 160, cachedIP: "192.168.64.55").ip == "192.168.64.55")
    }

    @Test func markInspectedTrustsTheNewCache() {
        var tracker = LocalDomainAddressTracker()
        _ = tracker.resolve(key, created: 100, cachedIP: nil)
        tracker.markInspected(key, created: 100)
        #expect(tracker.resolve(key, created: 100, cachedIP: "192.168.64.55") == ("192.168.64.55", false))
    }

    @Test func stoppedContainersAreForgotten() {
        var tracker = LocalDomainAddressTracker()
        _ = tracker.resolve(key, created: 100, cachedIP: nil)
        tracker.keep(only: [])
        #expect(tracker.resolve(key, created: 100, cachedIP: "192.168.64.54").inspect)
    }
}
