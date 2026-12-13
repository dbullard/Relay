import XCTest
@testable import Relay

/// Bugs found reviewing tile resize and Distribute (2026-12-12).
@MainActor
final class DashboardResizeDistributeFixTests: XCTestCase {

    // MARK: - Resize starts from the size the tile is drawn at

    #if os(macOS)
    private func autoSizedHandle(
        _ orientation: ResizeHandleOrientation,
        onChange: @escaping (CGSize, CGFloat?, CGFloat?) -> Void
    ) -> ResizeHandle {
        ResizeHandle(
            size: nil,
            defaultSize: CGSize(width: 260, height: 200),
            onResizeEnded: {},
            orientation: orientation,
            tileOffset: CGSize(width: 100, height: 100),
            guides: [],
            canvasSize: CGSize(width: 2000, height: 2000),
            showGuidesEnabled: false,
            interactionSession: DashboardTileInteractionSession(),
            onResizeChanged: onChange,
            dragState: ResizeHandleDragState(),
            hitTestTileSize: CGSize(width: 260, height: 340)
        )
    }

    /// A tile with no stored size is drawn at its modules' height (an Image tile is
    /// 340pt tall), but the resize used to start from the plain default size, so
    /// widening it by its right edge collapsed it to 200pt tall.
    func testWideningAnAutoSizedTileKeepsItsDrawnHeight() {
        var reported: CGSize?
        let controller = autoSizedHandle(.horizontal) { size, _, _ in reported = size }.controller
        controller.onDragBegan()
        controller.onDragChanged(CGPoint(x: 40, y: 0))

        XCTAssertEqual(reported?.width ?? 0, 300, accuracy: 0.001)
        XCTAssertEqual(reported?.height ?? 0, 340, accuracy: 0.001, "the tile's height must not change when only its width is dragged")
    }

    /// Same tile, top edge: the bottom edge must stay where it is drawn (100 + 340),
    /// not where the default height would put it (100 + 200).
    func testTopEdgeOfAnAutoSizedTileKeepsItsDrawnBottomEdge() {
        var reportedSize: CGSize?
        var reportedTop: CGFloat?
        let controller = autoSizedHandle(.verticalTop) { size, top, _ in
            reportedSize = size
            reportedTop = top
        }.controller
        controller.onDragBegan()
        controller.onDragChanged(CGPoint(x: 0, y: -20))

        XCTAssertEqual(reportedSize?.height ?? 0, 360, accuracy: 0.001)
        XCTAssertEqual(reportedTop ?? 0, 80, accuracy: 0.001)
    }
    #endif

    // MARK: - Grid snap puts the dragged edge on the grid

    private func resize(
        _ orientation: ResizeHandleOrientation,
        offset: CGSize,
        size: CGSize,
        drag: CGPoint
    ) -> DashboardResizeSnappingHelper.ResizeResult {
        DashboardResizeSnappingHelper.computeResize(
            baseSize: size,
            startLocation: .zero,
            currentLocation: drag,
            orientation: orientation,
            tileOffset: offset,
            guides: [],
            canvasSize: CGSize(width: 1000, height: 800),
            showGuidesEnabled: true,
            snapToGrid: true,
            gridSize: 20,
            isShiftDown: false,
            dragStartBottom: offset.height + size.height,
            dragStartRight: offset.width + size.width
        )
    }

    /// A tile off the grid (x = 13) used to get a grid-multiple width, so its right
    /// edge landed between grid lines (13 + 240 = 253) with Snap to Grid on.
    func testRightEdgeSnapsToAGridLineForATileOffTheGrid() {
        let result = resize(.horizontal, offset: CGSize(width: 13, height: 100), size: CGSize(width: 200, height: 100), drag: CGPoint(x: 30, y: 0))
        XCTAssertEqual(13 + result.size.width, 240, accuracy: 0.001)
    }

    /// After Distribute a tile can be 171.43pt wide. Its left edge must land on the
    /// grid while its right edge stays put.
    func testLeftEdgeSnapsToAGridLineForATileWithAnOddWidth() {
        let right: CGFloat = 271.43
        let result = resize(.horizontalLeft, offset: CGSize(width: 100, height: 100), size: CGSize(width: 171.43, height: 100), drag: CGPoint(x: -33, y: 0))
        XCTAssertEqual(result.newOffsetX ?? -1, 60, accuracy: 0.001)
        XCTAssertEqual((result.newOffsetX ?? 0) + result.size.width, right, accuracy: 0.001)
    }

    func testBottomAndTopEdgesSnapToGridLines() {
        let bottom = resize(.vertical, offset: CGSize(width: 100, height: 7), size: CGSize(width: 200, height: 100), drag: CGPoint(x: 0, y: 30))
        XCTAssertEqual(7 + bottom.size.height, 140, accuracy: 0.001)

        let top = resize(.verticalTop, offset: CGSize(width: 100, height: 107), size: CGSize(width: 200, height: 100), drag: CGPoint(x: 0, y: -30))
        XCTAssertEqual(top.newOffsetY ?? -1, 80, accuracy: 0.001)
        XCTAssertEqual((top.newOffsetY ?? 0) + top.size.height, 207, accuracy: 0.001)
    }

    // MARK: - Distribute keeps the order you can see

    /// A tile drawn 200x150 at (x, y).
    private func tile(_ x: CGFloat, _ y: CGFloat) -> DistributableTile {
        DistributableTile(id: UUID(), offset: CGSize(width: x, height: y), size: CGSize(width: 200, height: 150))
    }

    /// Three tiles side by side, not perfectly level. Distribute Horizontally used to
    /// order them by height first, so the lowest one (the leftmost) went to the right.
    func testHorizontalStripKeepsLeftToRightOrderWhenTilesAreNotLevel() {
        let a = tile(0, 10), b = tile(300, 0), c = tile(600, 5)
        let result = TileDistribution.distribute(tiles: [a, b, c], axis: .horizontal, canvasSize: CGSize(width: 900, height: 600))
        XCTAssertEqual(result[a.id]?.minX, 0)
        XCTAssertEqual(result[b.id]?.minX, 300)
        XCTAssertEqual(result[c.id]?.minX, 600)
    }

    /// A column of tiles, a few points out of line, still becomes a row top-to-bottom = left-to-right.
    func testHorizontalDistributeOfAColumnKeepsTopToBottomOrder() {
        let a = tile(10, 0), b = tile(0, 200), c = tile(5, 400)
        let result = TileDistribution.distribute(tiles: [c, a, b], axis: .horizontal, canvasSize: CGSize(width: 900, height: 600))
        XCTAssertEqual(result[a.id]?.minX, 0)
        XCTAssertEqual(result[b.id]?.minX, 300)
        XCTAssertEqual(result[c.id]?.minX, 600)
    }

    func testVerticalStripKeepsTopToBottomOrderWhenTilesAreNotAligned() {
        let a = tile(10, 0), b = tile(0, 300), c = tile(5, 600)
        let result = TileDistribution.distribute(tiles: [a, b, c], axis: .vertical, canvasSize: CGSize(width: 600, height: 900))
        XCTAssertEqual(result[a.id]?.minY, 0)
        XCTAssertEqual(result[b.id]?.minY, 300)
        XCTAssertEqual(result[c.id]?.minY, 600)
    }

    /// Two rows of three with a few points of jitter: each row keeps its left-to-right order.
    func testGridKeepsReadingOrderWhenRowsAreNotLevel() {
        let row1 = [tile(0, 8), tile(300, 0), tile(600, 4)]
        let row2 = [tile(0, 412), tile(300, 400), tile(600, 405)]
        let result = TileDistribution.distribute(tiles: row1 + row2, axis: .horizontal, canvasSize: CGSize(width: 900, height: 600))

        XCTAssertEqual(row1.map { result[$0.id]?.minX }, [0, 300, 600])
        XCTAssertEqual(row1.map { result[$0.id]?.minY }, [0, 0, 0])
        XCTAssertEqual(row2.map { result[$0.id]?.minX }, [0, 300, 600])
        XCTAssertEqual(row2.map { result[$0.id]?.minY }, [300, 300, 300])
    }

    // MARK: - Distribute lands on whole points with no seams

    /// 7 tiles on a 1000-wide canvas used to get 333.33pt panes at fractional origins.
    func testDistributedPanesAreWholePointsAndMeetEdgeToEdge() {
        let tiles = (0..<7).map { tile(CGFloat($0) * 10, 0) }
        let canvas = CGSize(width: 1000, height: 700)
        let result = TileDistribution.distribute(tiles: tiles, axis: .horizontal, canvasSize: canvas)
        XCTAssertEqual(result.count, 7)

        for rect in result.values {
            XCTAssertEqual(rect.minX, rect.minX.rounded(), "x \(rect.minX) is not a whole point")
            XCTAssertEqual(rect.minY, rect.minY.rounded(), "y \(rect.minY) is not a whole point")
            XCTAssertEqual(rect.width, rect.width.rounded(), "width \(rect.width) is not a whole point")
            XCTAssertEqual(rect.height, rect.height.rounded(), "height \(rect.height) is not a whole point")
        }

        // Each row's panes meet edge to edge and span the canvas exactly.
        let rows = Dictionary(grouping: result.values, by: \.minY)
        for (_, row) in rows {
            let sorted = row.sorted { $0.minX < $1.minX }
            XCTAssertEqual(sorted.first?.minX, 0)
            XCTAssertEqual(sorted.last?.maxX, canvas.width)
            for (lhs, rhs) in zip(sorted, sorted.dropFirst()) {
                XCTAssertEqual(lhs.maxX, rhs.minX)
            }
        }
        let rowTops = rows.keys.sorted()
        XCTAssertEqual(rowTops.first, 0)
        XCTAssertEqual(rows[rowTops.last!]?.first?.maxY, canvas.height)
        for (upper, lower) in zip(rowTops, rowTops.dropFirst()) {
            XCTAssertEqual(rows[upper]?.first?.maxY, lower)
        }
    }
}
