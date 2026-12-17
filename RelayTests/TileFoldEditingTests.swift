import SwiftUI
import XCTest
@testable import Relay

/// Arranging collapsing tiles in Edit mode with Allow Tile Overlap off.
@MainActor
final class TileFoldEditingTests: XCTestCase {
    private let size = CGSize(width: 260, height: 200)

    private func tile(_ collapse: TileCollapse?, y: CGFloat = 0, x: CGFloat = 0) -> DashboardTileModel {
        var tile = DashboardTileModel(name: "Stream", kind: .empty, offset: CGSize(width: x, height: y), size: size)
        tile.collapse = collapse
        return tile
    }

    private func overlaps(_ a: DashboardTileModel, _ b: DashboardTileModel) -> Bool {
        TileFoldLayout.overlapRect(tile: a, size: size, offset: a.offset)
            .intersects(TileFoldLayout.overlapRect(tile: b, size: size, offset: b.offset))
    }

    func test_overlapOff_tileCanSitUnderAFoldedTile() {
        XCTAssertFalse(overlaps(tile(.down), tile(nil, y: 60)))
        XCTAssertFalse(overlaps(tile(nil, y: 60), tile(.down)))
        XCTAssertFalse(overlaps(tile(.up, y: 100), tile(nil, y: 40)))
    }

    func test_overlapOff_tileCantSitOnTheBar() {
        XCTAssertTrue(overlaps(tile(.down), tile(nil, y: 20)))
        XCTAssertTrue(overlaps(tile(.up), tile(nil, y: 160)))
    }

    func test_resizingAnOpenTile_isOnlyStoppedByTilesBesideItsBar() {
        let collapsing = tile(.down)
        let besideBar = tile(nil, x: 300)
        let underneath = tile(nil, y: 60)
        let obstacles = TileFoldLayout.resizeObstacles(
            for: collapsing, size: size, others: [besideBar, underneath].map { ($0, size) }
        )
        XCTAssertEqual(obstacles, [CGRect(x: 300, y: 0, width: 260, height: 200)])
    }

    func test_resizingAPlainTile_isStoppedByABarButNotTheSpaceUnderIt() {
        let obstacles = TileFoldLayout.resizeObstacles(
            for: tile(nil, y: 300), size: size, others: [(tile(.down), size)]
        )
        XCTAssertEqual(obstacles, [CGRect(x: 0, y: 0, width: 260, height: 44)])
    }

    func test_renameRow_followsTheBar() {
        let up = tile(.up, y: 100)
        XCTAssertTrue(TileFoldLayout.isInNameRow(tapY: 270, tile: up, size: size, tileTopY: 100))
        XCTAssertFalse(TileFoldLayout.isInNameRow(tapY: 110, tile: up, size: size, tileTopY: 100))
        let down = tile(.down, y: 100)
        XCTAssertTrue(TileFoldLayout.isInNameRow(tapY: 110, tile: down, size: size, tileTopY: 100))
        XCTAssertFalse(TileFoldLayout.isInNameRow(tapY: 110, tile: tile(nil, y: 100), size: size, tileTopY: 100))
    }

    // MARK: - Resize handles and the arrow

    private func arrowCentre(_ collapse: TileCollapse) -> CGPoint {
        CGPoint(x: size.width - 22, y: collapse == .down ? 22 : size.height - 22)
    }

    func test_resizeHandles_leaveTheArrowClear() throws {
        let layout = DashboardTileResizeHandleLayout(size: size)
        for collapse in TileCollapse.allCases {
            let arrow = try XCTUnwrap(TileFoldLayout.arrowRect(tile: tile(collapse), size: size))
            XCTAssertNotNil(layout.closestHandle(to: arrowCentre(collapse), within: 30))
            XCTAssertNil(layout.closestHandle(to: arrowCentre(collapse), within: 30, keepClear: arrow))
        }
        XCTAssertNil(TileFoldLayout.arrowRect(tile: tile(nil), size: size))
    }

    func test_cornerBesideTheArrow_stillResizes() {
        let layout = DashboardTileResizeHandleLayout(size: size)
        let down = TileFoldLayout.arrowRect(tile: tile(.down), size: size)
        let up = TileFoldLayout.arrowRect(tile: tile(.up), size: size)
        XCTAssertEqual(layout.closestHandle(to: layout.topRight, within: 22, keepClear: down)?.orientation, .diagonalTopRight)
        XCTAssertEqual(layout.closestHandle(to: layout.bottomRight, within: 22, keepClear: up)?.orientation, .diagonal)
    }

    /// iPad handles take touches anywhere in a square around their knob.
    func test_iPadHandleTouchArea_leavesTheArrowClear() {
        let layout = DashboardTileResizeHandleLayout(size: size)
        let touch = layout.touchArea(
            for: .diagonalTopRight, radius: 22, keepClear: TileFoldLayout.arrowRect(tile: tile(.down), size: size)
        )
        // In the handle's own space, whose centre is the knob.
        func inHandle(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - layout.topRight.x + 22, y: point.y - layout.topRight.y + 22)
        }
        XCTAssertFalse(touch.contains(inHandle(arrowCentre(.down))))
        XCTAssertTrue(touch.contains(inHandle(layout.topRight)))
        XCTAssertTrue(touch.contains(inHandle(CGPoint(x: size.width + 10, y: -10))))
        XCTAssertTrue(layout.touchArea(for: .diagonalTopRight, radius: 22, keepClear: nil).contains(inHandle(arrowCentre(.down))))
    }

    // MARK: Selection box

    func test_selectionBox_picksUpAFoldedTileOnlyByItsBar() {
        let size = CGSize(width: 260, height: 200)
        func touched(_ collapse: TileCollapse?, open: Bool = false, boxY: CGFloat) -> Bool {
            var tile = DashboardTileModel(name: "Lights", kind: .empty, offset: CGSize(width: 100, height: 100), size: size)
            tile.collapse = collapse
            let box = CGRect(x: 120, y: boxY, width: 50, height: 20)
            return TileFoldLayout.tileIDs(
                touching: box, in: [tile], openTileIDs: open ? [tile.id] : [], size: { _ in size }
            ) == [tile.id]
        }
        XCTAssertTrue(touched(.down, boxY: 110), "the bar")
        XCTAssertFalse(touched(.down, boxY: 200), "the space it leaves")
        XCTAssertTrue(touched(.up, boxY: 270), "the bar")
        XCTAssertFalse(touched(.up, boxY: 110), "the space it leaves")
        XCTAssertTrue(touched(.down, open: true, boxY: 200), "an open tile counts everywhere")
        XCTAssertTrue(touched(nil, boxY: 200), "a tile that doesn't collapse is never folded")
    }

    // MARK: Renaming

    /// The field lies on the bar, so it must line up with the name and hide it.
    func test_renameField_linesUpWithTheBarAndCoversIt() {
        var tile = DashboardTileModel(name: "Lights", kind: .empty, offset: .zero)
        var style = TileTitleStyle.standard
        style.alignment = .center
        tile.titleStyle = style
        let plain = TileRenameFieldLook(tile: tile)
        XCTAssertEqual(plain.alignment, .center)
        XCTAssertFalse(plain.coversBar)

        tile.collapse = .down
        let onBar = TileRenameFieldLook(tile: tile)
        XCTAssertEqual(onBar.inset, TileFoldBarFace.leadingInset)
        XCTAssertEqual(onBar.alignment, .leading)
        XCTAssertTrue(onBar.coversBar)
    }
}
