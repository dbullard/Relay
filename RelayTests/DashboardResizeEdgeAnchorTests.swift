import XCTest
@testable import Relay

/// Left- and top-side handles must keep the opposite edge where it was, and
/// Shift-snapping must measure from where the dragged edge started.
@MainActor
final class DashboardResizeEdgeAnchorTests: XCTestCase {
    private let canvas = CGSize(width: 1000, height: 800)

    private func resize(
        _ orientation: ResizeHandleOrientation,
        base: CGSize = CGSize(width: 200, height: 100),
        startOffset: CGSize,
        currentOffset: CGSize? = nil,
        drag: CGPoint,
        guides: [CanvasGuide] = [],
        shift: Bool = false
    ) -> DashboardResizeSnappingHelper.ResizeResult {
        DashboardResizeSnappingHelper.computeResize(
            baseSize: base,
            startLocation: .zero,
            currentLocation: drag,
            orientation: orientation,
            tileOffset: currentOffset ?? startOffset,
            guides: guides,
            canvasSize: canvas,
            showGuidesEnabled: true,
            snapToGrid: false,
            gridSize: 0,
            isShiftDown: shift,
            dragStartBottom: startOffset.height + base.height,
            dragStartRight: startOffset.width + base.width
        )
    }

    func testLeftHandleDraggedPastCanvasEdgeKeepsRightEdgeFixed() {
        // Tile spans x 50...250. Dragging the left handle 120pt left would put
        // the left edge at -70; it should stop at 0 with the right edge still at 250.
        let result = resize(.horizontalLeft, startOffset: CGSize(width: 50, height: 300), drag: CGPoint(x: -120, y: 0))
        XCTAssertEqual(result.newOffsetX ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(result.size.width, 250, accuracy: 0.001)
    }

    func testTopHandleDraggedPastCanvasEdgeKeepsBottomEdgeFixed() {
        // Tile spans y 30...130.
        let result = resize(.verticalTop, startOffset: CGSize(width: 300, height: 30), drag: CGPoint(x: 0, y: -100))
        XCTAssertEqual(result.newOffsetY ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 130, accuracy: 0.001)
    }

    func testTopLeftCornerDraggedPastCanvasKeepsBottomRightFixed() {
        let result = resize(.diagonalTopLeft, startOffset: CGSize(width: 50, height: 30), drag: CGPoint(x: -200, y: -200))
        XCTAssertEqual(result.newOffsetX ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(result.newOffsetY ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(result.size.width, 250, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 130, accuracy: 0.001)
    }

    func testLeftHandleShiftSnapMeasuresFromStartingEdge() {
        // Left edge starts at 400, so a -50 drag proposes 350, right by the guide.
        // The tile has already moved live to 360 during the drag; that must not
        // shift the proposal to 310 and miss the guide.
        let guide = CanvasGuide(orientation: .vertical, position: 352)
        let result = resize(
            .horizontalLeft,
            startOffset: CGSize(width: 400, height: 300),
            currentOffset: CGSize(width: 360, height: 300),
            drag: CGPoint(x: -50, y: 0),
            guides: [guide],
            shift: true
        )
        XCTAssertEqual(result.newOffsetX ?? -1, 352, accuracy: 0.001)
        XCTAssertEqual(result.size.width, 600 - 352, accuracy: 0.001)
    }

    func testTopHandleShiftSnapMeasuresFromStartingEdge() {
        let guide = CanvasGuide(orientation: .horizontal, position: 252)
        let result = resize(
            .verticalTop,
            startOffset: CGSize(width: 300, height: 300),
            currentOffset: CGSize(width: 300, height: 260),
            drag: CGPoint(x: 0, y: -50),
            guides: [guide],
            shift: true
        )
        XCTAssertEqual(result.newOffsetY ?? -1, 252, accuracy: 0.001)
        XCTAssertEqual(result.size.height, 400 - 252, accuracy: 0.001)
    }
}
