import XCTest
@testable import Relay

/// Interval timers are checked on a once-a-second tick. A tick that lands a few milliseconds
/// short of the interval must still count, or a 1-second timer fires every 2 seconds.
final class IntervalTimerToleranceTests: XCTestCase {

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func timerGraph(interval: Double) -> (DashboardGraph, String) {
        var graph = DashboardGraph()
        let id = UUID().uuidString
        graph.timeTriggerConfigByNodeId[id] = DashboardGraph.TimeTriggerConfig(mode: .interval, intervalSeconds: interval)
        return (graph, id)
    }

    /// Seconds after `t0` at which the timer fired.
    private func fires(interval: Double, ticks: [TimeInterval]) -> [TimeInterval] {
        let (graph, _) = timerGraph(interval: interval)
        return ticks.filter { tick in
            !GraphTriggerPoller.poll(graph: graph, now: t0.addingTimeInterval(tick)).events
                .filter { $0.kind == "time.interval" }.isEmpty
        }
    }

    func testAOneSecondTimerFiresOnEveryTickEvenWhenTicksArriveEarly() {
        let ticks: [TimeInterval] = [0, 0.998, 1.997, 3.001, 3.999, 4.996]
        XCTAssertEqual(fires(interval: 1, ticks: ticks), ticks)
    }

    func testATenSecondTimerFiresOnTheTenthTickNotTheEleventh() {
        let ticks: [TimeInterval] = (0...11).map { Double($0) - (Double($0) * 0.001) }
        XCTAssertEqual(fires(interval: 10, ticks: ticks), [ticks[0], ticks[10]])
    }

    func testATimerStillWaitsForMostOfItsInterval() {
        XCTAssertEqual(fires(interval: 10, ticks: [0, 9, 9.5]), [0], "nine and a half seconds is too early")
    }
}
