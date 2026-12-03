import Foundation
import Testing
@testable import AppCore

@Suite struct RelativeTimeTicksTests {
    private let anchor = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func next(_ age: TimeInterval) -> TimeInterval {
        RelativeTimeTicks.next(after: anchor.addingTimeInterval(age), since: anchor).timeIntervalSince(anchor)
    }

    @Test func secondsInTheFirstMinute() {
        #expect(next(0) == 1)
        #expect(next(11.4) == 12)
        #expect(next(59.5) == 60)
    }

    @Test func minutesInTheFirstHour() {
        #expect(next(60) == 120)
        #expect(next(61) == 120)
        #expect(next(3599) == 3600)
    }

    @Test func hoursAfterThat() {
        #expect(next(3600) == 7200)
        #expect(next(5000) == 7200)
    }

    @Test func aDateInTheFutureWaitsOneSecond() {
        #expect(next(-30) == -29)
    }

    @Test func theNextTickIsAlwaysLater() {
        for age in stride(from: -5.0, through: 8000, by: 0.7) {
            #expect(next(age) > age)
        }
    }
}
