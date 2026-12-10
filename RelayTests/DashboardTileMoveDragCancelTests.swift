import XCTest
@testable import Relay

/// A tile move that SwiftUI cancels skips `onEnded`. That includes the cancel a
/// tile forces when a touchscreen's release never arrives and a new press comes
/// in. Without a cleanup the canvas stays in "dragging tiles" mode,
/// which turns off hit-testing on the top toolbar, so taps on it fall through to
/// the tile underneath. These cover the rule that decides when to clean up.
final class DashboardTileMoveDragCancelTests: XCTestCase {

    func testGestureStoppingMidMoveCountsAsCancelled() {
        XCTAssertTrue(DashboardTileContainer.moveDragWasCancelled(gestureTracking: false, didBeginDrag: true))
    }

    func testGestureStillTrackingIsNotCancelled() {
        XCTAssertFalse(DashboardTileContainer.moveDragWasCancelled(gestureTracking: true, didBeginDrag: true))
    }

    /// After a normal release `onEnded` has already cleared `didBeginDrag`, so the
    /// gesture state's reset must not run the cleanup a second time.
    func testNormalReleaseIsNotCancelled() {
        XCTAssertFalse(DashboardTileContainer.moveDragWasCancelled(gestureTracking: false, didBeginDrag: false))
    }

    /// A press that never moved (a tap) never began a drag.
    func testTapThatNeverMovedIsNotCancelled() {
        XCTAssertFalse(DashboardTileContainer.moveDragWasCancelled(gestureTracking: true, didBeginDrag: false))
    }
}
