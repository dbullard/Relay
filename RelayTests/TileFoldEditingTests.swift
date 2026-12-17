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
}
