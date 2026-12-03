import SwiftUI

/// Liquid Glass for the custom chrome that floats over content: status
/// capsules, badges and hints. Content itself keeps `cardBackground()`.
/// The system draws the glass opaque under Reduce Transparency.
extension View {
    func floatingGlass(in shape: some Shape) -> some View {
        glassEffect(.regular, in: shape)
    }
}

/// How long a toolbar item stays visible when the window gets narrow.
enum ToolbarPriority {
    /// The primary action of a section: it goes to the overflow menu last.
    case high
    /// Refresh, filters and More menus: they go to the overflow menu first.
    case low
}

extension ToolbarContent {
    /// `visibilityPriority` is macOS 26.1; on 26.0 the item keeps the
    /// system order.
    @ToolbarContentBuilder
    func toolbarPriority(_ priority: ToolbarPriority) -> some ToolbarContent {
        if #available(macOS 26.1, *) {
            visibilityPriority(priority == .high ? .high : .low)
        } else {
            self
        }
    }
}
