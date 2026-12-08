import XCTest
@testable import Relay

/// Counter, Toggle, Latch, Sequence and variable values a running automation changes are saved
/// within a few seconds, but a busy automation doesn't rewrite the file on every change.
final class AutomationResultSaveThrottleTests: XCTestCase {

    func testTheFirstChangeSchedulesASave() {
        var throttle = AutomationResultSaveThrottle()
        XCTAssertEqual(throttle.resultChanged(), AutomationResultSaveThrottle.interval)
    }

    func testMoreChangesBeforeThatSaveDontScheduleAnother() {
        var throttle = AutomationResultSaveThrottle()
        _ = throttle.resultChanged()
        XCTAssertNil(throttle.resultChanged())
        XCTAssertNil(throttle.resultChanged())
    }

    func testAChangeAfterTheSaveSchedulesTheNextOne() {
        var throttle = AutomationResultSaveThrottle()
        _ = throttle.resultChanged()
        throttle.saveRan()
        XCTAssertEqual(throttle.resultChanged(), AutomationResultSaveThrottle.interval)
    }

    func testABusyAutomationStillSavesEveryFewSeconds() {
        // Unlike the half-second edit debounce, changes don't push the save back.
        XCTAssertLessThanOrEqual(AutomationResultSaveThrottle.interval, 10)
        XCTAssertGreaterThanOrEqual(AutomationResultSaveThrottle.interval, 2)
    }
}
