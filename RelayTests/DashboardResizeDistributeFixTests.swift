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

/// The four smaller resize and Distribute bugs from the same review (2026-12-12).
@MainActor
final class DashboardResizeDistributeFollowUpTests: XCTestCase {

    // MARK: - The selection toolbar stays clear of the main toolbar

    /// A selection 100pt below the canvas top has room for the toolbar above it (it
    /// needs 60pt), but the main toolbar covers the top 80pt, so it must flip below.
    func testSelectionToolbarFlipsBelowWhenTheMainToolbarCoversTheSpaceAbove() {
        let rect = CGRect(x: 0, y: 100, width: 100, height: 50)
        XCTAssertFalse(SelectionToolbarPlacement.shouldFlipBelow(selectionRect: rect, viewportZoom: 1, viewportPanY: 0))
        XCTAssertTrue(SelectionToolbarPlacement.shouldFlipBelow(selectionRect: rect, viewportZoom: 1, viewportPanY: 0, topInset: 80))
    }

    func testSelectionToolbarStaysAboveWhenThereIsRoomBelowTheMainToolbar() {
        let rect = CGRect(x: 0, y: 200, width: 100, height: 50)
        XCTAssertFalse(SelectionToolbarPlacement.shouldFlipBelow(selectionRect: rect, viewportZoom: 1, viewportPanY: 0, topInset: 80))
    }

    /// The inset is how far the main toolbar reaches into the canvas.
    func testTopInsetIsHowFarTheMainToolbarReachesIntoTheCanvas() {
        let toolbar = CGRect(x: 100, y: 38, width: 900, height: 48) // bottom at 86 in the window
        XCTAssertEqual(SelectionToolbarPlacement.topInset(mainToolbarFrame: toolbar, canvasMinY: 28), 58)
        XCTAssertEqual(SelectionToolbarPlacement.topInset(mainToolbarFrame: toolbar, canvasMinY: 100), 0, "a toolbar above the canvas covers none of it")
        XCTAssertEqual(SelectionToolbarPlacement.topInset(mainToolbarFrame: .null, canvasMinY: 0), 0, "a hidden toolbar covers nothing")
    }

    // MARK: - The Distribute icon shows the real layout

    private func rowCounts(_ panes: [CGRect]) -> [Int] {
        Dictionary(grouping: panes) { ($0.minY * 1000).rounded() }
            .sorted { $0.key < $1.key }
            .map(\.value.count)
    }

    /// 7 tiles are laid out 3 + 3 + 1 with the last one full width, but the icon drew
    /// a 3 × 2 grid (it capped the count at 6).
    func testDistributeIconForSevenTilesShowsThreeRowsWithAFullWidthLastPane() {
        let panes = TileDistribution.previewPanes(count: 7, axis: .horizontal, canvasSize: CGSize(width: 1000, height: 700))
        XCTAssertEqual(panes.count, 7)
        XCTAssertEqual(rowCounts(panes), [3, 3, 1])
        XCTAssertEqual(panes.last?.width ?? 0, 1, accuracy: 0.0001)
    }

    /// Whatever the count, the icon's panes are Distribute's own panes, scaled to fit.
    func testDistributeIconMatchesWhatDistributeDoes() {
        let canvas = CGSize(width: 1000, height: 700)
        for axis in [DistributeAxis.horizontal, .vertical] {
            for count in 2...16 {
                let tiles = (0..<count).map { DistributableTile(id: UUID(), offset: CGSize(width: CGFloat($0) * 30, height: 0)) }
                let frames = TileDistribution.distribute(tiles: tiles, axis: axis, canvasSize: canvas)
                let expected = frames.values
                    .map { CGRect(x: $0.minX / canvas.width, y: $0.minY / canvas.height, width: $0.width / canvas.width, height: $0.height / canvas.height) }
                    .sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
                let panes = TileDistribution.previewPanes(count: count, axis: axis, canvasSize: canvas)
                    .sorted { ($0.minY, $0.minX) < ($1.minY, $1.minX) }
                XCTAssertEqual(panes.count, expected.count, "\(count) tiles \(axis)")
                for (pane, frame) in zip(panes, expected) {
                    XCTAssertEqual(pane.minX, frame.minX, accuracy: 0.002, "\(count) tiles \(axis)")
                    XCTAssertEqual(pane.minY, frame.minY, accuracy: 0.002, "\(count) tiles \(axis)")
                    XCTAssertEqual(pane.width, frame.width, accuracy: 0.002, "\(count) tiles \(axis)")
                    XCTAssertEqual(pane.height, frame.height, accuracy: 0.002, "\(count) tiles \(axis)")
                }
            }
        }
    }

    // MARK: - Resize respects "Allow Tile Overlap" when it is off

    private let start = CGRect(x: 100, y: 100, width: 200, height: 100)

    /// Dragging the right edge 150pt into a neighbour that starts at x 340 stops at 340.
    func testRightEdgeStopsAtANeighbour() {
        let neighbour = CGRect(x: 340, y: 120, width: 200, height: 100)
        let proposed = CGRect(x: 100, y: 100, width: 350, height: 100)
        let kept = DashboardResizeSnappingHelper.keepClear(of: [neighbour], startRect: start, proposedRect: proposed)
        XCTAssertEqual(kept, CGRect(x: 100, y: 100, width: 240, height: 100))
    }

    func testLeftAndTopEdgesStopAtNeighbours() {
        let left = CGRect(x: 0, y: 100, width: 60, height: 100)
        let above = CGRect(x: 150, y: 0, width: 100, height: 70)
        let proposed = CGRect(x: 20, y: 30, width: 280, height: 170) // left edge to 20, top edge to 30
        let kept = DashboardResizeSnappingHelper.keepClear(of: [left, above], startRect: start, proposedRect: proposed)
        XCTAssertEqual(kept, CGRect(x: 60, y: 70, width: 240, height: 130))
    }

    /// A corner drag into a tile below and to the right must not end overlapping it.
    func testCornerDragNeverEndsOverlappingANeighbour() {
        let diagonal = CGRect(x: 350, y: 250, width: 100, height: 100)
        let proposed = CGRect(x: 100, y: 100, width: 300, height: 200)
        let kept = DashboardResizeSnappingHelper.keepClear(of: [diagonal], startRect: start, proposedRect: proposed)
        XCTAssertFalse(kept.insetBy(dx: 0.01, dy: 0.01).intersects(diagonal))
        XCTAssertGreaterThanOrEqual(kept.width, start.width)
        XCTAssertGreaterThanOrEqual(kept.height, start.height)
    }

    /// Tiles beside the dragged edge but not in its way, and tiles that already
    /// overlapped before the drag, don't stop it.
    func testTilesOutOfTheWayOrAlreadyOverlappingDontStopTheResize() {
        let besideBelow = CGRect(x: 340, y: 260, width: 100, height: 100) // right of it, but lower
        let alreadyOverlapping = CGRect(x: 250, y: 150, width: 100, height: 100)
        let proposed = CGRect(x: 100, y: 100, width: 350, height: 100)
        let kept = DashboardResizeSnappingHelper.keepClear(of: [besideBelow, alreadyOverlapping], startRect: start, proposedRect: proposed)
        XCTAssertEqual(kept, proposed)
    }

    #if os(macOS)
    /// End to end through a real handle: overlap off stops the edge; overlap on doesn't.
    func testResizeHandleStopsAtANeighbourOnlyWhenOverlapIsOff() {
        func widen(allowOverlap: Bool) -> CGFloat? {
            var width: CGFloat?
            let handle = ResizeHandle(
                size: CGSize(width: 200, height: 100),
                defaultSize: CGSize(width: 260, height: 200),
                onResizeEnded: {},
                orientation: .horizontal,
                tileOffset: CGSize(width: 100, height: 100),
                guides: [],
                canvasSize: CGSize(width: 2000, height: 2000),
                showGuidesEnabled: false,
                otherTileRects: [CGRect(x: 340, y: 120, width: 200, height: 100)],
                allowTileOverlap: allowOverlap,
                interactionSession: DashboardTileInteractionSession(),
                onResizeChanged: { size, _, _ in width = size.width },
                dragState: ResizeHandleDragState(),
                hitTestTileSize: CGSize(width: 200, height: 100)
            )
            let controller = handle.controller
            controller.onDragBegan()
            controller.onDragChanged(CGPoint(x: 150, y: 0))
            return width
        }
        XCTAssertEqual(widen(allowOverlap: false) ?? 0, 240, accuracy: 0.001)
        XCTAssertEqual(widen(allowOverlap: true) ?? 0, 350, accuracy: 0.001)
    }
    #endif

    #if os(macOS)
    /// A resize of one tile left its pink snap lines on the canvas after release:
    /// only a group resize reset the session that holds them.
    func testResizeClearsSnapLinesWhenItEnds() {
        let session = DashboardTileInteractionSession()
        var didEnd = false
        let controller = ResizeHandle(
            size: CGSize(width: 200, height: 100),
            defaultSize: CGSize(width: 260, height: 200),
            onResizeEnded: { didEnd = true },
            orientation: .horizontal,
            tileOffset: CGSize(width: 100, height: 100),
            guides: [],
            canvasSize: CGSize(width: 2000, height: 2000),
            showGuidesEnabled: true,
            otherTileRects: [],
            interactionSession: session,
            dragState: ResizeHandleDragState(),
            hitTestTileSize: CGSize(width: 200, height: 100)
        ).controller
        controller.onDragBegan()
        controller.onDragChanged(CGPoint(x: 40, y: 0))
        // Snapping needs Shift held, which a test can't do, so stand in for its result.
        session.activeSmartGuides = [SmartGuideLine(orientation: .vertical, position: 340)]
        controller.onDragEnded()

        XCTAssertTrue(didEnd)
        XCTAssertTrue(session.activeSmartGuides.isEmpty)
    }
    #endif

    // MARK: - Hidden tiles stay out of Distribute

    func testHiddenSelectedTilesAreNotDistributed() {
        let shown = [
            DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: 0, height: 0)),
            DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: 300, height: 0)),
        ]
        var hidden = DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: 600, height: 0))
        hidden.isHidden = true
        let unselected = DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: 900, height: 0))
        let selected = Set((shown + [hidden]).map(\.id))

        let tiles = TileDistribution.distributableTiles(
            in: shown + [hidden, unselected],
            selectedTileIDs: selected,
            size: { _ in CGSize(width: 200, height: 150) }
        )
        XCTAssertEqual(Set(tiles.map(\.id)), Set(shown.map(\.id)))
        XCTAssertEqual(tiles.first?.size, CGSize(width: 200, height: 150))
    }

    /// One shown tile plus one hidden one is a single tile: Option-drag sizes it alone.
    func testOneShownTileAndOneHiddenTileIsNotAMultiTileSelection() {
        let shown = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        var hidden = DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: 300, height: 0))
        hidden.isHidden = true
        let tiles = TileDistribution.distributableTiles(
            in: [shown, hidden],
            selectedTileIDs: [shown.id, hidden.id],
            size: { _ in CGSize(width: 200, height: 150) }
        )
        XCTAssertFalse(TileDistribution.isMultiTileSelection(anchorID: shown.id, distributable: tiles))
    }
}

/// Fill arranges the selection inside the space it covers, with gaps; Distribute
/// spaces tiles evenly and keeps their sizes (2026-12-12).
@MainActor
final class DashboardFillAndSpacingTests: XCTestCase {

    private func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 200, _ h: CGFloat = 150) -> DistributableTile {
        DistributableTile(id: UUID(), offset: CGSize(width: x, height: y), size: CGSize(width: w, height: h))
    }

    // MARK: - Fill stays inside the selection

    /// Three tiles in a row covering x 100…900, y 100…270: Fill keeps them inside that
    /// box (it used to stretch them across the whole canvas, over other tiles).
    func testFillStaysInsideTheBoxTheSelectionCovers() {
        let a = tile(100, 100), b = tile(400, 120), c = tile(700, 110)
        let frames = TileDistribution.fill(tiles: [a, b, c], axis: .horizontal)
        let bounds = CGRect(x: 100, y: 100, width: 800, height: 170)

        XCTAssertEqual(frames.count, 3)
        for frame in frames.values {
            XCTAssertTrue(bounds.contains(frame), "\(frame) is outside \(bounds)")
            XCTAssertEqual(frame.minY, 100)
            XCTAssertEqual(frame.height, 170)
        }
        XCTAssertEqual(frames[a.id]?.minX, 100)
        XCTAssertEqual(frames[c.id]?.maxX, 900)
    }

    /// Neighbouring panes are 20pt apart, the gap Add Tile leaves, on whole points.
    func testFillLeavesTheNewTileGapBetweenTiles() {
        let a = tile(100, 100), b = tile(400, 120), c = tile(700, 110)
        let frames = TileDistribution.fill(tiles: [a, b, c], axis: .horizontal)
        let row = [a, b, c].compactMap { frames[$0.id] }
        XCTAssertEqual(row.count, 3)
        for (left, right) in zip(row, row.dropFirst()) {
            XCTAssertEqual(right.minX - left.maxX, DashboardTilePlacement.gap, accuracy: 1)
        }
        for frame in row {
            XCTAssertEqual(frame.minX, frame.minX.rounded())
            XCTAssertEqual(frame.maxX, frame.maxX.rounded())
        }
        // Equal widths, give or take the rounding.
        let widths = row.map(\.width)
        XCTAssertLessThanOrEqual((widths.max() ?? 0) - (widths.min() ?? 0), 1)
    }

    /// Seven tiles in a grid: gaps between columns and between rows, none at the edges.
    func testFillGridHasGapsBetweenRowsAndColumns() {
        let tiles = [tile(0, 0), tile(300, 0), tile(600, 0), tile(900, 0),
                     tile(0, 300), tile(300, 300), tile(600, 300)]
        let frames = TileDistribution.fill(tiles: tiles, axis: .horizontal)
        XCTAssertEqual(frames.count, 7)
        let bounds = TileDistribution.bounds(of: tiles)
        let rows = Dictionary(grouping: frames.values, by: \.minY).sorted { $0.key < $1.key }.map { $0.value.sorted { $0.minX < $1.minX } }
        XCTAssertEqual(rows.first?.first?.minX, bounds.minX)
        XCTAssertEqual(rows.first?.last?.maxX, bounds.maxX)
        XCTAssertEqual(rows.first?.first?.minY, bounds.minY)
        XCTAssertEqual(rows.last?.first?.maxY, bounds.maxY)
        for row in rows {
            for (left, right) in zip(row, row.dropFirst()) {
                XCTAssertEqual(right.minX - left.maxX, 20, accuracy: 1)
            }
        }
        for (upper, lower) in zip(rows, rows.dropFirst()) {
            XCTAssertEqual((lower.first?.minY ?? 0) - (upper.first?.maxY ?? 0), 20, accuracy: 1)
        }
    }

    /// A selection too small for this many tiles at the minimum size can't be filled,
    /// and the toolbar knows it before you click.
    func testFillRefusesASelectionTooSmallForTheTiles() {
        let tiles = [tile(0, 0, 50, 50), tile(60, 0, 50, 50), tile(120, 0, 50, 50)] // 170 x 50
        XCTAssertTrue(TileDistribution.fill(tiles: tiles, axis: .horizontal).isEmpty)
        let size = TileDistribution.bounds(of: tiles).size
        XCTAssertFalse(TileDistribution.canDistribute(count: 3, axis: .horizontal, canvasSize: size, gap: DashboardTilePlacement.gap))
    }

    /// The Fill icon draws the same panes Fill makes, gaps included.
    func testFillIconMatchesFill() {
        let tiles = [tile(100, 100), tile(400, 120), tile(700, 110)]
        let bounds = TileDistribution.bounds(of: tiles)
        let frames = TileDistribution.fill(tiles: tiles, axis: .horizontal).values.sorted { $0.minX < $1.minX }
        let panes = TileDistribution.previewPanes(count: 3, axis: .horizontal, canvasSize: bounds.size, gap: DashboardTilePlacement.gap)
            .sorted { $0.minX < $1.minX }
        XCTAssertEqual(panes.count, frames.count)
        for (pane, frame) in zip(panes, frames) {
            XCTAssertEqual(pane.minX, (frame.minX - bounds.minX) / bounds.width, accuracy: 0.002)
            XCTAssertEqual(pane.width, frame.width / bounds.width, accuracy: 0.002)
        }
    }

    /// Option-drag into a canvas region leaves the same gap between the tiles.
    func testOptionDragRegionLeavesTheGapBetweenTiles() {
        let tiles = [tile(0, 0), tile(300, 0)]
        let frames = TileDistribution.distribute(tiles: tiles, into: CGRect(x: 0, y: 0, width: 500, height: 700), gap: 20)
        let sorted = frames?.values.sorted { $0.minY < $1.minY } ?? []
        XCTAssertEqual(sorted.count, 2)
        XCTAssertEqual(sorted.first?.minY, 0)
        XCTAssertEqual(sorted.last?.maxY, 700)
        XCTAssertEqual((sorted.last?.minY ?? 0) - (sorted.first?.maxY ?? 0), 20, accuracy: 1)
    }

    // MARK: - Distribute spaces tiles evenly and keeps their sizes

    /// Uneven gaps (A–B 20, B–C 180) become equal; the end tiles stay put; sizes don't change.
    func testDistributeEvensTheGapsAndKeepsSizes() {
        let a = tile(0, 0, 200, 150), b = tile(220, 40, 100, 80), c = tile(500, 10, 300, 200)
        let moved = TileDistribution.spaced(tiles: [a, b, c], axis: .horizontal)
        XCTAssertNil(moved[a.id], "the first tile stays put")
        XCTAssertNil(moved[c.id], "the last tile stays put")
        let newB = moved[b.id]
        XCTAssertEqual(newB?.size, CGSize(width: 100, height: 80))
        XCTAssertEqual(newB?.minY, 40, "only the distributed axis changes")
        // Gaps: 200…newB.minX and newB.maxX…500 are equal (100 each).
        XCTAssertEqual(newB?.minX ?? 0, 300, accuracy: 0.5)
    }

    /// Tiles crowded closer than the new-tile gap are pushed apart to it.
    func testDistributePushesCrowdedTilesApartToTheGap() {
        let a = tile(0, 0), b = tile(150, 0), c = tile(300, 0) // overlapping 200-wide tiles
        let moved = TileDistribution.spaced(tiles: [a, b, c], axis: .horizontal)
        XCTAssertEqual(moved[b.id]?.minX ?? 0, 220, accuracy: 0.5)
        XCTAssertEqual(moved[c.id]?.minX ?? 0, 440, accuracy: 0.5)
    }
}
