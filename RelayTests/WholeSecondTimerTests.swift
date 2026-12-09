import Combine
import SwiftUI
import XCTest
@testable import Relay

final class WholeSecondTimerTests: XCTestCase {
    func testNextWholeSecondIsStrictlyLater() {
        XCTAssertEqual(
            WholeSecondTimer.nextWholeSecond(after: Date(timeIntervalSinceReferenceDate: 100.25)),
            Date(timeIntervalSinceReferenceDate: 101)
        )
        XCTAssertEqual(
            WholeSecondTimer.nextWholeSecond(after: Date(timeIntervalSinceReferenceDate: 100)),
            Date(timeIntervalSinceReferenceDate: 101)
        )
    }

    func testWholeSecondsTimelineLandsOnWholeSeconds() {
        let start = Date(timeIntervalSinceReferenceDate: 812_345_678.4)
        let schedule: PeriodicTimelineSchedule = .wholeSeconds
        let entries = Array(schedule.entries(from: start, mode: .normal).prefix(3))
        XCTAssertEqual(entries.count, 3)
        for entry in entries {
            let seconds = entry.timeIntervalSinceReferenceDate
            XCTAssertEqual(seconds, seconds.rounded(.down), "\(seconds) is not a whole second")
        }
        // Two timelines started at different moments tick on the same instants.
        let other = Array(schedule.entries(from: start.addingTimeInterval(0.37), mode: .normal).prefix(3))
        XCTAssertEqual(entries, other)
    }

    func testTickerTicksOnTheWholeSecond() {
        // A tick can land late when the full suite loads the machine, but never early, and
        // one late tick doesn't make the next late. So take three ticks and require that at
        // least one lands within 0.15 s of the second. A timer that ignored whole seconds
        // would put all three at the same offset.
        let ticked = expectation(description: "three ticks")
        var fractions: [Double] = []
        let cancellable = WholeSecondTimer.publisher().prefix(3).sink(
            receiveCompletion: { _ in ticked.fulfill() },
            receiveValue: { date in
                fractions.append(date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1))
            }
        )
        wait(for: [ticked], timeout: 4.5)
        cancellable.cancel()
        XCTAssertEqual(fractions.count, 3)
        let best = fractions.min() ?? 0.5
        XCTAssertLessThan(best, 0.15, "ticks at \(fractions) past the second")
    }
}
