import Foundation

/// The tabs of a segmented bar that is too narrow for all of them: the first
/// tabs stay in the bar, the rest go to a More menu after it.
public struct TabOverflow<Tab: Hashable>: Equatable {
    public let shown: [Tab]
    public let more: [Tab]

    /// A menu for one tab saves no space, so that tab stays in the bar.
    public init(_ tabs: [Tab], keep: Int) {
        let count = max(1, keep)
        if tabs.count <= count + 1 {
            shown = tabs
            more = []
        } else {
            shown = Array(tabs.prefix(count))
            more = Array(tabs.dropFirst(count))
        }
    }

    /// Nil when the selected tab is in the menu, so no segment looks selected.
    public func barSelection(_ selected: Tab) -> Tab? {
        shown.contains(selected) ? selected : nil
    }

    public func selectedInMore(_ selected: Tab) -> Tab? {
        more.contains(selected) ? selected : nil
    }
}
