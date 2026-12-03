import Testing
@testable import AppCore

@Suite struct TabOverflowTests {
    private let nine = ["overview", "logs", "stats", "terminal", "files", "changes", "processes", "checkpoints", "inspect"]

    @Test func keepsTheFirstTabsAndMovesTheRestToMore() {
        let split = TabOverflow(nine, keep: 7)
        #expect(split.shown == Array(nine.prefix(7)))
        #expect(split.more == ["checkpoints", "inspect"])
    }

    @Test func allTabsFitMakesNoMenu() {
        let split = TabOverflow(Array(nine.prefix(7)), keep: 7)
        #expect(split.shown.count == 7)
        #expect(split.more.isEmpty)
    }

    @Test func oneTabLeftOverStaysInTheBar() {
        let split = TabOverflow(Array(nine.prefix(8)), keep: 7)
        #expect(split.shown.count == 8)
        #expect(split.more.isEmpty)
    }

    @Test func keepsAtLeastOneTab() {
        let split = TabOverflow(nine, keep: 0)
        #expect(split.shown == ["overview"])
        #expect(split.more.count == 8)
    }

    @Test func selectionInTheMenuClearsTheBar() {
        let split = TabOverflow(nine, keep: 4)
        #expect(split.barSelection("logs") == "logs")
        #expect(split.selectedInMore("logs") == nil)
        #expect(split.barSelection("checkpoints") == nil)
        #expect(split.selectedInMore("checkpoints") == "checkpoints")
    }
}
