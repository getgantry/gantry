import Foundation

/// When a relative time label ("11 seconds ago") must be drawn again: each
/// second in the first minute, each minute in the first hour, then each hour.
public enum RelativeTimeTicks {
    public static func next(after now: Date, since anchor: Date) -> Date {
        let age = now.timeIntervalSince(anchor)
        let step: TimeInterval = age < 60 ? 1 : age < 3600 ? 60 : 3600
        guard age >= 0 else { return now.addingTimeInterval(1) }
        let passed = (age / step).rounded(.down) + 1
        return anchor.addingTimeInterval(passed * step)
    }
}
