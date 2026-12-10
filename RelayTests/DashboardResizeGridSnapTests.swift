import XCTest
@testable import Relay

/// Snap to Grid must snap a resize on its own. On the Mac, resizing used to snap
/// only while Shift was held, so a touchscreen (no Shift key) never snapped.
@MainActor
final class DashboardResizeGridSnapTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 800)

    private func resize(
        _ orientation: ResizeHandleOrientation,
        drag: CGPoint,
        snapToGrid: Bool,
        shift: Bool
    ) -> DashboardResizeSnappingHelper.ResizeResult {
        DashboardResizeSnappingHelper.computeResize(
            baseSize: CGSize(width: 200, height: 100),
            startLocation: .zero,
            currentLocation: drag,
            orientation: orientation,
            tileOffset: CGSize(width: 100, height: 100),
            guides: [],
            canvasSize: canvas,
            showGuidesEnabled: true,
            snapToGrid: snapToGrid,
            gridSize: 20,
            isShiftDown: shift,
            dragStartBottom: 200,
            dragStartRight: 300
        )
    }

    func testSnapToGridSnapsResizeWithoutShift() {
        // 200x100 dragged by (+33, +47) is 233x147: the nearest 20pt grid sizes are 240x140.
        let result = resize(.diagonal, drag: CGPoint(x: 33, y: 47), snapToGrid: true, shift: false)
        XCTAssertEqual(result.size.width, 240, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 140, accuracy: 0.001)
    }

    func testSnapToGridSnapsLeftHandleWithoutShift() {
        // Left edge starts at 100, dragged -33: width 233 snaps to 240, right edge stays at 300.
        let result = resize(.horizontalLeft, drag: CGPoint(x: -33, y: 0), snapToGrid: true, shift: false)
        XCTAssertEqual(result.size.width, 240, accuracy: 0.001)
        XCTAssertEqual(result.newOffsetX ?? -1, 60, accuracy: 0.001)
    }

    func testResizeIsFreeWithSnapOffAndNoShift() {
        let result = resize(.diagonal, drag: CGPoint(x: 33, y: 47), snapToGrid: false, shift: false)
        XCTAssertEqual(result.size.width, 233, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 147, accuracy: 0.001)
    }

    func testShiftStillSnapsWithSnapOff() {
        // Existing mouse behaviour: Shift snaps a resize to the grid even with the setting off.
        let result = resize(.diagonal, drag: CGPoint(x: 33, y: 47), snapToGrid: false, shift: true)
        XCTAssertEqual(result.size.width, 240, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 140, accuracy: 0.001)
    }
}
