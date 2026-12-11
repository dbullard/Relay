import XCTest
import SwiftUI
@testable import Relay

/// A tile's name can show as a styled header row. Tiles without a title style save
/// exactly as before, and one this version can't read is dropped rather than the tile.
final class TileTitleStyleTests: XCTestCase {
    private func tileJSON(_ tile: DashboardTileModel) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tile)) as? [String: Any])
    }

    private func decodeTile(_ json: [String: Any]) throws -> DashboardTileModel {
        try JSONDecoder().decode(DashboardTileModel.self, from: JSONSerialization.data(withJSONObject: json))
    }

    private var barStyle: TileTitleStyle {
        var style = TileTitleStyle.standard
        style.style = .bar
        style.fontSize = 20
        return style
    }

    func test_plainTile_savesNoTitleStyle() throws {
        let json = try tileJSON(DashboardTileModel(id: UUID(), kind: .empty, offset: .zero))
        XCTAssertNil(json["titleStyle"])
        XCTAssertNil(try decodeTile(json).titleStyle)
    }

    func test_titleStyle_survivesSaving() throws {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.titleStyle = barStyle
        XCTAssertEqual(try decodeTile(tileJSON(tile)).titleStyle, barStyle)
    }

    func test_unknownKind_isDroppedAndTheTileOpens() throws {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "Stage"
        tile.titleStyle = barStyle
        var json = try tileJSON(tile)
        var style = try XCTUnwrap(json["titleStyle"] as? [String: Any])
        style["style"] = "banner"
        json["titleStyle"] = style

        let decoded = try decodeTile(json)

        XCTAssertNil(decoded.titleStyle)
        XCTAssertEqual(decoded.name, "Stage")
    }

    func test_fontSize_isKeptInRange() throws {
        var big = TileTitleStyle.standard
        big.fontSize = 40
        XCTAssertEqual(big.fontSize, 32)
        var small = TileTitleStyle.standard
        small.fontSize = 4
        XCTAssertEqual(small.fontSize, 10)

        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.titleStyle = .standard
        var json = try tileJSON(tile)
        var style = try XCTUnwrap(json["titleStyle"] as? [String: Any])
        style["fontSize"] = 99
        json["titleStyle"] = style
        XCTAssertEqual(try decodeTile(json).titleStyle?.fontSize, 32)
    }

    func test_moduleArea_losesTheHeaderOnlyWhenShown() {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        let size = CGSize(width: 260, height: 200)

        tile.showsTitle = false
        XCTAssertEqual(tile.moduleAreaSize(for: size), size)

        tile.showsTitle = true
        XCTAssertEqual(tile.moduleAreaSize(for: size), CGSize(width: 260, height: 200 - TileTitleStyle.standard.headerHeight))
        XCTAssertGreaterThan(TileTitleStyle.standard.headerHeight, 20)

        tile.titleStyle = barStyle
        XCTAssertEqual(tile.moduleAreaSize(for: size).height, 200 - barStyle.headerHeight)
    }

    func test_copiedStyle_carriesTitleStyle() {
        var source = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        source.titleStyle = barStyle
        var target = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)

        TileStyle(tile: source).apply(to: &target)
        XCTAssertEqual(target.titleStyle, barStyle)

        TileStyle.standard.apply(to: &target)
        XCTAssertNil(target.titleStyle)
    }

    /// A tile showing the default look saves nil, so it reads as unstyled and Reset
    /// Style has nothing to do.
    func test_unstyledTile_matchesStandardStyle() {
        let tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        XCTAssertEqual(TileStyle(tile: tile), TileStyle.standard)
    }

    func test_differentTitleStyles_areMixed_butNilEqualsStandard() {
        var a = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        var b = a
        b.titleStyle = .standard
        let size = CGSize(width: 260, height: 200)

        XCTAssertFalse(TileFormattingMixedState(tiles: [a, b], defaultTileSize: size).contains(\DashboardTileModel.titleStyle))

        a.titleStyle = barStyle
        XCTAssertTrue(TileFormattingMixedState(tiles: [a, b], defaultTileSize: size).contains(\DashboardTileModel.titleStyle))
    }

    func test_multiTileEdit_copiesTitleStyle() {
        var edited = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        edited.titleStyle = barStyle
        var other = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        other.name = "Keep"

        TileFieldEdit.copy([\DashboardTileModel.titleStyle], from: edited, onto: &other)

        XCTAssertEqual(other.titleStyle, barStyle)
        XCTAssertEqual(other.name, "Keep")
    }

    func test_headerText_fallsBackToPosition() {
        XCTAssertEqual(TileTitleHeader.text(name: "  ", index: 2, capitalization: .normal), "Tile 3")
    }

    func test_headerText_appliesCapitalization() {
        XCTAssertEqual(TileTitleHeader.text(name: "Pastor Mic", index: 0, capitalization: .uppercase), "PASTOR MIC")
        XCTAssertEqual(TileTitleHeader.text(name: "Pastor Mic", index: 0, capitalization: .normal), "Pastor Mic")
    }

    // Measured live: a tap 20 pt into the name row of a tile placed at y 337.4
    // arrived with y 357.5, because the tap gesture sits outside the tile's offset.
    func test_tapInNameRow_takesOutTheTilesCanvasOffset() {
        XCTAssertTrue(TileTitleHeader.isInNameRow(tapY: 357.5, tileTopY: 337.4, headerHeight: 39))
        XCTAssertFalse(TileTitleHeader.isInNameRow(tapY: 380, tileTopY: 337.4, headerHeight: 39))
        XCTAssertFalse(TileTitleHeader.isInNameRow(tapY: 330, tileTopY: 337.4, headerHeight: 39))
        XCTAssertFalse(TileTitleHeader.isInNameRow(tapY: 357.5, tileTopY: 337.4, headerHeight: 0))
    }
}
