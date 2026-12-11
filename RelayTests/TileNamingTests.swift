import XCTest
@testable import Relay

/// New tiles get a real "Tile N" name that doesn't change when tiles move or are deleted.
final class TileNamingTests: XCTestCase {
    private func tiles(_ names: [String]) -> [DashboardTileModel] {
        names.map { name in
            var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
            tile.name = name
            return tile
        }
    }

    func test_firstTile_isTile1() {
        XCTAssertEqual(TileEditorCopy.nextTileName(in: []), "Tile 1")
    }

    func test_skipsPastHighestNumber() {
        XCTAssertEqual(TileEditorCopy.nextTileName(in: tiles(["Tile 2", "Stage", "Tile 7"])), "Tile 8")
    }

    func test_countWinsWhenNamesAreCustom() {
        XCTAssertEqual(TileEditorCopy.nextTileName(in: tiles(["A", "B"])), "Tile 3")
    }

    func test_ignoresLookalikes() {
        XCTAssertEqual(TileEditorCopy.nextTileName(in: tiles(["Tile 9b", "tile 12"])), "Tile 3")
    }

    /// Unnamed tiles still count towards the total, so a new tile never takes the
    /// "Tile 2" an unnamed second tile already shows.
    func test_unnamedTilesCount() {
        XCTAssertEqual(TileEditorCopy.nextTileName(in: tiles(["", ""])), "Tile 3")
    }
}
