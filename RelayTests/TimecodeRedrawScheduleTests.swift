import XCTest
@testable import Relay

/// Running counters redraw a quarter frame after each frame edge, never at a fixed phase that
/// could sit on an edge.
final class TimecodeRedrawScheduleTests: XCTestCase {
    private let fps = 30.0

    func testRedrawLandsAQuarterFrameAfterTheNextEdge() {
        // Halfway through frame 100: the edge is half a frame away, plus the quarter-frame lead.
        let delay = TimecodeChannelDriver.delayToNextEdge(position: 100.5, framesPerSecond: fps)
        XCTAssertEqual(delay, 0.75 / fps, accuracy: 1e-9)
        XCTAssertEqual(100.5 + delay * fps, 101.25, accuracy: 1e-9)
    }

    func testRightAfterAnEdgeWaitsForTheNextOne() {
        // Just past an edge: the next redraw is a whole frame (plus the lead) away, so each
        // frame is drawn once.
        let delay = TimecodeChannelDriver.delayToNextEdge(position: 101.01, framesPerSecond: fps)
        XCTAssertEqual(delay * fps, 1.24, accuracy: 1e-9)
    }

    func testEveryPhaseLandsInsideAFrameNotOnItsEdge() {
        for step in 0..<100 {
            let position = 500 + Double(step) / 100
            let landing = position + TimecodeChannelDriver.delayToNextEdge(position: position, framesPerSecond: fps) * fps
            XCTAssertEqual(landing - landing.rounded(.down), 0.25, accuracy: 1e-6, "from \(position)")
        }
    }

    func testWithoutAPositionFallsBackToOneFrame() {
        XCTAssertEqual(TimecodeChannelDriver.delayToNextEdge(position: nil, framesPerSecond: 25), 1 / 25.0, accuracy: 1e-12)
    }
}
