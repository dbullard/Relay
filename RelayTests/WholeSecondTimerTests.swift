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
        let ticked = expectation(description: "tick")
        var tickDate: Date?
        let cancellable = WholeSecondTimer.publisher().first().sink { date in
            tickDate = date
            ticked.fulfill()
        }
        wait(for: [ticked], timeout: 2.5)
        cancellable.cancel()
        let fraction = (tickDate?.timeIntervalSinceReferenceDate ?? 0.5).truncatingRemainder(dividingBy: 1)
        // Timers fire slightly late, never early; allow for a loaded test machine.
        XCTAssertLessThan(fraction, 0.15, "tick at \(fraction) past the second")
    }
}
