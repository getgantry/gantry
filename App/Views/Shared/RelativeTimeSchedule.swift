import SwiftUI
import AppCore

/// A `TimelineView` schedule for a label relative to `anchor`, so that
/// "Created 11 seconds ago" stays true while a detail stays open.
struct RelativeTimeSchedule: TimelineSchedule {
    let anchor: Date

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var current = startDate
        var first = true
        return AnyIterator {
            if first {
                first = false
                return current
            }
            current = RelativeTimeTicks.next(after: current, since: anchor)
            return current
        }
    }
}
