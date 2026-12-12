import XCTest
import CoreGraphics
@testable import Relay

/// New-tile placement, Edit ▸ Arrange ▸ Align / Match Size, and node spacing.
final class DashboardEditingEfficiencyTests: XCTestCase {

    private let defaultSize = CGSize(width: 200, height: 100)

    private func tile(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> DashboardTileModel {
        DashboardTileModel(id: UUID(), kind: .empty, offset: CGSize(width: x, height: y), size: CGSize(width: w, height: h))
    }

    // MARK: - Placement

    func testNewTileCentersOnTheClickWhenThatSpotIsFree() {
        let offset = DashboardTilePlacement.freeOffset(
            centeredOn: CGPoint(x: 500, y: 400),
            tileSize: defaultSize,
            existingRects: [],
            canvasSize: CGSize(width: 2000, height: 1000)
        )
        XCTAssertEqual(offset, CGSize(width: 400, height: 350))
    }

    func testNewTileStaysInsideTheCanvasNearAnEdge() {
        let offset = DashboardTilePlacement.freeOffset(
            centeredOn: CGPoint(x: 10, y: 990),
            tileSize: defaultSize,
            existingRects: [],
            canvasSize: CGSize(width: 2000, height: 1000)
        )
        XCTAssertEqual(offset, CGSize(width: 0, height: 900))
    }

    func testNewTilePrefersAFreeSpotInTheVisibleAreaOverANearerOneUnderTheToolbar() {
        // The spot at the aim is taken and so is the one below it; the nearest free spot
        // after those is above, which is under the toolbar (outside the visible area).
        let aimed = CGRect(x: 400, y: 350, width: 200, height: 100)
        let below = CGRect(x: 400, y: 470, width: 200, height: 100)
        let visible = CGRect(x: 0, y: 300, width: 2000, height: 700)
        let offset = DashboardTilePlacement.freeOffset(
            centeredOn: CGPoint(x: 500, y: 400),
            tileSize: defaultSize,
            existingRects: [aimed, below],
            canvasSize: CGSize(width: 2000, height: 1000),
            visibleRect: visible
        )
        let placed = CGRect(origin: CGPoint(x: offset.width, y: offset.height), size: defaultSize)
        XCTAssertTrue(visible.contains(placed))
        XCTAssertFalse(placed.intersects(aimed))
        XCTAssertFalse(placed.intersects(below))
        // Beside the aim (right before left on a tie), not up under the toolbar.
        XCTAssertEqual(placed.midY, 400)
    }

    func testNewTileFallsBackToTheWholeCanvasWhenTheVisibleAreaIsFull() {
        let visible = CGRect(x: 400, y: 350, width: 200, height: 100)
        let offset = DashboardTilePlacement.freeOffset(
            centeredOn: CGPoint(x: 500, y: 400),
            tileSize: defaultSize,
            existingRects: [visible],
            canvasSize: CGSize(width: 2000, height: 1000),
            visibleRect: visible
        )
        let placed = CGRect(origin: CGPoint(x: offset.width, y: offset.height), size: defaultSize)
        XCTAssertFalse(placed.intersects(visible))
    }

    func testVisibleCanvasRectTakesOffTheInsetsAndFollowsPanAndZoom() {
        let rect = DashboardTilePlacement.visibleCanvasRect(
            viewportSize: CGSize(width: 1000, height: 800),
            insets: (top: 80, leading: 0, bottom: 40, trailing: 400),
            pan: CGSize(width: 100, height: 0),
            zoom: 2
        )
        XCTAssertEqual(rect, CGRect(x: -50, y: 40, width: 300, height: 340))
        XCTAssertNil(DashboardTilePlacement.visibleCanvasRect(
            viewportSize: CGSize(width: 300, height: 800),
            insets: (top: 0, leading: 0, bottom: 0, trailing: 400),
            pan: .zero,
            zoom: 1
        ))
    }

    func testNewTileMovesNextToATileAlreadyUnderTheClick() {
        let occupied = CGRect(x: 400, y: 350, width: 200, height: 100)
        let offset = DashboardTilePlacement.freeOffset(
            centeredOn: CGPoint(x: 500, y: 400),
            tileSize: defaultSize,
            existingRects: [occupied],
            canvasSize: CGSize(width: 2000, height: 1000)
        )
        let placed = CGRect(origin: CGPoint(x: offset.width, y: offset.height), size: defaultSize)
        XCTAssertFalse(placed.intersects(occupied))
        // Right beside it (below, the closest spot in the first ring), not diagonal or far away.
        XCTAssertEqual(placed.midX, 500)
        XCTAssertEqual(placed.midY, 400 + defaultSize.height + 20)
    }

    func testViewportPointConvertsThroughPanAndZoom() {
        let point = DashboardTilePlacement.canvasPoint(
            fromViewport: CGPoint(x: 300, y: 200),
            pan: CGSize(width: 100, height: -50),
            zoom: 2
        )
        XCTAssertEqual(point, CGPoint(x: 100, y: 125))
    }

    // MARK: - Align

    func testAlignLeftLinesUpOnTheLeftmostEdge() throws {
        let a = tile(100, 0, 200, 100), b = tile(300, 200, 100, 100)
        let result = try XCTUnwrap(DashboardTileArrangeOperations.aligned(
            [a, b], selectedIDs: [a.id, b.id], to: .left, defaultTileSize: defaultSize
        ))
        XCTAssertEqual(result.map(\.offset.width), [100, 100])
        XCTAssertEqual(result.map(\.offset.height), [0, 200], "Align Left doesn't move tiles vertically")
    }

    func testAlignRightAndBottomUseEachTilesOwnSize() throws {
        let a = tile(100, 0, 200, 100), b = tile(300, 200, 100, 50)
        let right = try XCTUnwrap(DashboardTileArrangeOperations.aligned(
            [a, b], selectedIDs: [a.id, b.id], to: .right, defaultTileSize: defaultSize
        ))
        // Bounding box right edge is 400.
        XCTAssertEqual(right.map(\.offset.width), [200, 300])

        let bottom = try XCTUnwrap(DashboardTileArrangeOperations.aligned(
            [a, b], selectedIDs: [a.id, b.id], to: .bottom, defaultTileSize: defaultSize
        ))
        // Bounding box bottom edge is 250.
        XCTAssertEqual(bottom.map(\.offset.height), [150, 200])
    }

    func testAlignCentersUseTheSelectionBounds() throws {
        let a = tile(0, 0, 200, 100), b = tile(400, 300, 100, 100)
        let result = try XCTUnwrap(DashboardTileArrangeOperations.aligned(
            [a, b], selectedIDs: [a.id, b.id], to: .centerHorizontally, defaultTileSize: defaultSize
        ))
        // Bounds span 0...500, so the centre line is x = 250.
        XCTAssertEqual(result.map(\.offset.width), [150, 200])
    }

    func testAlignLeavesUnselectedAndHiddenTilesAlone() throws {
        let a = tile(100, 0, 100, 100), b = tile(300, 0, 100, 100), c = tile(50, 0, 100, 100)
        var hidden = tile(0, 0, 100, 100)
        hidden.isHidden = true
        let result = try XCTUnwrap(DashboardTileArrangeOperations.aligned(
            [a, b, c, hidden], selectedIDs: [a.id, b.id, hidden.id], to: .left, defaultTileSize: defaultSize
        ))
        XCTAssertEqual(result.map(\.offset.width), [100, 100, 50, 0])
    }

    func testAlignNeedsTwoTilesAndReportsNoChange() {
        let a = tile(100, 0, 100, 100), b = tile(100, 200, 100, 100)
        XCTAssertNil(DashboardTileArrangeOperations.aligned([a, b], selectedIDs: [a.id], to: .left, defaultTileSize: defaultSize))
        XCTAssertNil(DashboardTileArrangeOperations.aligned([a, b], selectedIDs: [a.id, b.id], to: .left, defaultTileSize: defaultSize))
    }

    // MARK: - Match Size

    func testMatchWidthUsesTheWidestAndKeepsHeights() throws {
        let a = tile(0, 0, 300, 100), b = tile(0, 200, 100, 150)
        let result = try XCTUnwrap(DashboardTileArrangeOperations.matchedSize(
            [a, b], selectedIDs: [a.id, b.id], dimension: .width,
            defaultTileSize: defaultSize, canvasSize: CGSize(width: 2000, height: 1000)
        ))
        XCTAssertEqual(result.map(\.size), [CGSize(width: 300, height: 100), CGSize(width: 300, height: 150)])
    }

    func testMatchBothUsesTheLargestOfEach() throws {
        let a = tile(0, 0, 300, 100), b = tile(0, 200, 100, 150)
        let result = try XCTUnwrap(DashboardTileArrangeOperations.matchedSize(
            [a, b], selectedIDs: [a.id, b.id], dimension: .both,
            defaultTileSize: defaultSize, canvasSize: CGSize(width: 2000, height: 1000)
        ))
        XCTAssertEqual(result.map(\.size), [CGSize(width: 300, height: 150), CGSize(width: 300, height: 150)])
    }

    func testMatchSizeMovesATileBackInsideTheCanvas() throws {
        let a = tile(0, 0, 400, 100), b = tile(1800, 0, 100, 100)
        let result = try XCTUnwrap(DashboardTileArrangeOperations.matchedSize(
            [a, b], selectedIDs: [a.id, b.id], dimension: .width,
            defaultTileSize: defaultSize, canvasSize: CGSize(width: 2000, height: 1000)
        ))
        XCTAssertEqual(result[1].offset.width, 1600)
        XCTAssertEqual(result[1].size?.width, 400)
    }

    // MARK: - Even spacing (nodes)

    func testEvenSpacingKeepsTheEndsAndEqualisesGaps() {
        let rects: [String: CGRect] = [
            "a": CGRect(x: 0, y: 0, width: 100, height: 50),
            "b": CGRect(x: 120, y: 0, width: 100, height: 50),
            "c": CGRect(x: 500, y: 0, width: 100, height: 50)
        ]
        let moved = RectArrangement.evenlySpaced(rects, axis: .horizontal)
        // Span 0...600 holding 300 of width leaves two 150 gaps.
        XCTAssertEqual(moved.keys.sorted(), ["b"])
        XCTAssertEqual(moved["b"]?.minX, 250)
    }

    func testEvenSpacingGrowsWhenTheGapWouldBeTooSmall() {
        let rects: [String: CGRect] = [
            "a": CGRect(x: 0, y: 0, width: 100, height: 50),
            "b": CGRect(x: 0, y: 40, width: 100, height: 50)
        ]
        let moved = RectArrangement.evenlySpaced(rects, axis: .vertical, minimumGap: 40)
        XCTAssertEqual(moved["b"]?.minY, 90)
        XCTAssertNil(moved["a"])
    }

    // MARK: - Tidy Up

    func testTidyUpPutsLinkedNodesInColumnsByDepth() {
        let size = CGSize(width: 100, height: 50)
        let sizes: [String: CGSize] = ["trigger": size, "condition": size, "action": size]
        let centers = GraphTidyLayout.layout(
            sizes: sizes,
            currentCenters: ["trigger": CGPoint(x: 900, y: 0), "condition": CGPoint(x: 0, y: 500), "action": CGPoint(x: 300, y: 200)],
            links: [(from: "trigger", to: "condition"), (from: "condition", to: "action")],
            origin: .zero
        )
        XCTAssertEqual(centers["trigger"], CGPoint(x: 50, y: 25))
        XCTAssertEqual(centers["condition"], CGPoint(x: 250, y: 25))
        XCTAssertEqual(centers["action"], CGPoint(x: 450, y: 25))
    }

    func testTidyUpUsesTheLongestPathAndKeepsOrderInAColumn() {
        let size = CGSize(width: 100, height: 50)
        let sizes: [String: CGSize] = ["a": size, "b": size, "c": size, "d": size]
        // a feeds b and d; b feeds d, so d is two columns right of a. c (below b) also hangs off a.
        let centers = GraphTidyLayout.layout(
            sizes: sizes,
            currentCenters: ["a": .zero, "b": CGPoint(x: 0, y: 100), "c": CGPoint(x: 0, y: 300), "d": .zero],
            links: [(from: "a", to: "b"), (from: "a", to: "c"), (from: "b", to: "d"), (from: "a", to: "d")],
            origin: .zero
        )
        XCTAssertEqual(centers["d"]?.x, 450)
        XCTAssertEqual(centers["b"]?.y, 25, "b was above c, so it stays above")
        XCTAssertEqual(centers["c"]?.y, 115)
    }

    func testTidyUpSurvivesALoopAndGridsUnlinkedNodesBelow() {
        let size = CGSize(width: 100, height: 50)
        let sizes: [String: CGSize] = ["a": size, "b": size, "loose": size]
        let centers = GraphTidyLayout.layout(
            sizes: sizes,
            currentCenters: [:],
            links: [(from: "a", to: "b"), (from: "b", to: "a")],
            origin: CGPoint(x: 10, y: 10)
        )
        XCTAssertEqual(centers.count, 3)
        XCTAssertNotNil(centers["a"])
        XCTAssertNotNil(centers["b"])
        // Below the linked block (which ends at y = 10 + 50 + 40 + 50 at most).
        XCTAssertGreaterThan(centers["loose"]!.y, 60)
        XCTAssertEqual(centers["loose"]?.x, 60)
    }

    // MARK: - Paste placement

    func testPasteSteppsOffTheOriginalsWhileTheSpotIsTaken() {
        let rects = [CGRect(x: 100, y: 100, width: 50, height: 50)]
        let taken: Set<DashboardClipboard.CGPointKey> = [.init(CGPoint(x: 100, y: 100)), .init(CGPoint(x: 130, y: 130))]
        let delta = DashboardClipboard.pasteDelta(for: rects, existingOrigins: taken, anchor: nil, step: 30)
        XCTAssertEqual(delta, CGSize(width: 60, height: 60))
    }

    func testPasteCentresTheGroupOnThePointer() {
        let rects = [CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 200, y: 0, width: 100, height: 100)]
        let delta = DashboardClipboard.pasteDelta(for: rects, existingOrigins: [], anchor: CGPoint(x: 500, y: 500), step: 30)
        XCTAssertEqual(delta, CGSize(width: 350, height: 450))
    }

    // MARK: - Duplicate / paste group placement

    func testDuplicateGroupGoesBesideTheOriginalsKeepingItsShape() throws {
        let originals = [CGRect(x: 100, y: 100, width: 300, height: 100), CGRect(x: 100, y: 220, width: 300, height: 100)]
        let delta = try XCTUnwrap(DashboardTilePlacement.freeGroupDelta(
            for: originals, existingRects: originals, canvasSize: CGSize(width: 2000, height: 1000)
        ))
        // The group is 300×220, so the spot below it (240 down) is nearer than the one to its
        // right (320 across).
        let moved = originals.map { $0.offsetBy(dx: delta.width, dy: delta.height) }
        XCTAssertFalse(moved.contains { m in originals.contains { $0.intersects(m) } })
        XCTAssertTrue(delta.width == 0 || delta.height == 0, "Lined up with the originals, not diagonal")
        XCTAssertEqual(delta, CGSize(width: 0, height: 240))
    }

    func testPasteIntoAnotherTabKeepsTheCopiedPositionWhenItIsFree() {
        let copied = [CGRect(x: 100, y: 100, width: 200, height: 100)]
        let delta = DashboardTilePlacement.freeGroupDelta(
            for: copied, existingRects: [CGRect(x: 600, y: 600, width: 100, height: 100)],
            canvasSize: CGSize(width: 2000, height: 1000)
        )
        XCTAssertEqual(delta, .zero)
    }

    func testGroupDeltaIsNilWhenTheCanvasIsFull() {
        let canvas = CGSize(width: 400, height: 300)
        let filling = [CGRect(x: 0, y: 0, width: 400, height: 300)]
        XCTAssertNil(DashboardTilePlacement.freeGroupDelta(
            for: [CGRect(x: 0, y: 0, width: 100, height: 100)], existingRects: filling, canvasSize: canvas
        ))
    }
}

/// View ▸ Command Palette: search ranking and the recent list.
final class CommandPaletteTests: XCTestCase {

    private func item(_ title: String, keywords: [String] = []) -> CommandPaletteItem {
        CommandPaletteItem(id: title, title: title, section: .commands, systemImage: "circle", keywords: keywords) {}
    }

    func testPrefixBeatsWordPrefixBeatsLettersInOrder() {
        let items = [item("Show Guides"), item("Group Selected Tiles…"), item("Go to Settings")]
        let ranked = CommandPaletteSearch.ranked(items, query: "gro")
        XCTAssertEqual(ranked.map(\.title), ["Group Selected Tiles…"])

        let byWord = CommandPaletteSearch.ranked([item("Show Guides"), item("Guides Panel")], query: "gui")
        XCTAssertEqual(byWord.map(\.title), ["Guides Panel", "Show Guides"])
    }

    func testEveryQueryWordHasToMatch() {
        let items = [item("Align Left Edges"), item("Align Top Edges"), item("Distribute Horizontally")]
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "align top").map(\.title), ["Align Top Edges"])
    }

    func testKeywordsAndInitialsFindItems() {
        let items = [item("Delete Selected Tiles", keywords: ["remove"]), item("Zoom In")]
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "remove").map(\.title), ["Delete Selected Tiles"])
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "zi").map(\.title), ["Zoom In"])
    }

    func testSubtitleIsSearchedButATitleMatchRanksFirst() {
        let inTab = CommandPaletteItem(id: "a", title: "Stage Left", section: .tiles, systemImage: "circle",
                                       subtitle: "RTA · Monitors") {}
        let named = CommandPaletteItem(id: "b", title: "Monitors", section: .tabs, systemImage: "circle") {}
        XCTAssertEqual(CommandPaletteSearch.ranked([inTab, named], query: "monitors").map(\.id), ["b", "a"])
        XCTAssertEqual(CommandPaletteSearch.ranked([inTab, named], query: "rta").map(\.id), ["a"])
    }

    func testLettersInOrderHaveToBeCloseTogether() {
        let items = [item("clock_local_time"), item("planning_center_christmas_week_1")]
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "clk").map(\.title), ["clock_local_time"])
        // The second has a t, an i, an m and an e in order, but spread over 20 letters.
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "time").map(\.title), ["clock_local_time"])
        XCTAssertEqual(CommandPaletteSearch.ranked([item("Resolve Overlaps")], query: "rsov").map(\.title), ["Resolve Overlaps"])
    }

    func testTightestRunIsFoundPastAnEarlierLooseOne() {
        // The first t (in "center") starts a loose run; the one in "time" a tight one.
        XCTAssertEqual(CommandPaletteSearch.tightestRun(of: "tme", in: "center_time")?.length, 4)
        XCTAssertNil(CommandPaletteSearch.tightestRun(of: "tme", in: "t_x_x_m_x_x_e"))
    }

    func testLettersInOrderOnlyCountInTheTitle() {
        let tile = CommandPaletteItem(id: "a", title: "T1-2", section: .tiles, systemImage: "circle",
                                      subtitle: "Timecode · Tab 1") {}
        XCTAssertTrue(CommandPaletteSearch.ranked([tile], query: "tmcd").isEmpty)
        XCTAssertEqual(CommandPaletteSearch.ranked([tile], query: "timecode").map(\.id), ["a"])
    }

    func testNoMatchIsEmptyAndEmptyQueryKeepsOrder() {
        let items = [item("New Tab"), item("Open…")]
        XCTAssertTrue(CommandPaletteSearch.ranked(items, query: "qqq").isEmpty)
        XCTAssertEqual(CommandPaletteSearch.ranked(items, query: "  ").map(\.title), ["New Tab", "Open…"])
    }

    func testRecentsPutTheLatestFirstWithoutDuplicatesUpToTheLimit() {
        var ids = ["a", "b", "c"]
        ids = CommandPaletteRecents.updated(ids, adding: "b")
        XCTAssertEqual(ids, ["b", "a", "c"])
        for id in ["d", "e", "f", "g"] { ids = CommandPaletteRecents.updated(ids, adding: id) }
        XCTAssertEqual(ids, ["g", "f", "e", "d", "b"])
    }
}
