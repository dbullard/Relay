import XCTest
import CoreGraphics
@testable import Relay

/// The Live Mode bar's ⋯ button and Live pill sit side by side on touch monitors and iPads.
/// A finger aimed at ⋯ must never exit Live Mode.
final class LiveModeChromeLayoutTests: XCTestCase {

    func testControlsAreFingerSized() {
        XCTAssertGreaterThanOrEqual(LiveModeChromeLayout.controlSize, 44)
    }

    func testMoreAndLiveHitAreasAreAtLeast44Points() {
        // Worst case: a Live label narrower than a finger still gets a 44 pt target.
        let rects = LiveModeChromeLayout.trailingHitRects(liveWidth: 20)
        for rect in [rects.more, rects.live] {
            XCTAssertGreaterThanOrEqual(rect.width, 44)
            XCTAssertGreaterThanOrEqual(rect.height, 44)
        }
    }

    func testMoreAndLiveHitAreasDoNotOverlap() {
        let rects = LiveModeChromeLayout.trailingHitRects(originX: 300, liveWidth: 70)
        XCTAssertFalse(rects.more.intersects(rects.live))
    }

    func testThereIsClearSpaceBetweenMoreAndLive() {
        let rects = LiveModeChromeLayout.trailingHitRects(liveWidth: 70)
        let gap = rects.live.minX - rects.more.maxX
        XCTAssertGreaterThanOrEqual(gap, 16)
        // Wider than the gap between the other bar controls: exiting Live Mode by accident
        // is the costly mistake.
        XCTAssertGreaterThan(LiveModeChromeLayout.moreToLiveGap, LiveModeChromeLayout.controlSpacing)
    }
}
