import XCTest
import SwiftUI
@testable import Relay

/// Tiles can have a border and a glow. Tiles without them save exactly as before, and
/// one this version can't read is dropped rather than losing the tile.
final class TileBorderGlowTests: XCTestCase {
    private func tileJSON(_ tile: DashboardTileModel) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tile)) as? [String: Any])
    }

    private func decodeTile(_ json: [String: Any]) throws -> DashboardTileModel {
        try JSONDecoder().decode(DashboardTileModel.self, from: JSONSerialization.data(withJSONObject: json))
    }

    func test_plainTile_savesNoBorderOrGlow() throws {
        let json = try tileJSON(DashboardTileModel(id: UUID(), kind: .empty, offset: .zero))
        XCTAssertNil(json["border"])
        XCTAssertNil(json["glow"])

        let decoded = try decodeTile(json)
        XCTAssertNil(decoded.border)
        XCTAssertNil(decoded.glow)
    }

    func test_borderAndGlow_surviveSaving() throws {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.border = TileBorder(color: CodableColor(red: 1, green: 0, blue: 0), width: 4)
        tile.glow = TileGlow(strength: .strong, color: CodableColor(red: 0, green: 0.5, blue: 1))

        let decoded = try decodeTile(tileJSON(tile))

        XCTAssertEqual(decoded.border, tile.border)
        XCTAssertEqual(decoded.glow, tile.glow)
    }

    func test_unknownGlowStrength_isDroppedAndTheTileOpens() throws {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "Stage"
        tile.border = TileBorder.standard
        var json = try tileJSON(tile)
        json["glow"] = ["strength": "blinding", "color": ["red": 1, "green": 1, "blue": 1, "alpha": 1]]

        let decoded = try decodeTile(json)

        XCTAssertNil(decoded.glow)
        XCTAssertEqual(decoded.border, TileBorder.standard)
        XCTAssertEqual(decoded.name, "Stage")
    }

    func test_borderWidth_isKeptInRange() throws {
        XCTAssertEqual(TileBorder(color: TileBorder.standard.color, width: 40).width, TileBorder.widthRange.upperBound)
        XCTAssertEqual(TileBorder(color: TileBorder.standard.color, width: 0).width, TileBorder.widthRange.lowerBound)

        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.border = TileBorder.standard
        var json = try tileJSON(tile)
        var border = try XCTUnwrap(json["border"] as? [String: Any])
        border["width"] = 99
        json["border"] = border

        XCTAssertEqual(try decodeTile(json).border?.width, TileBorder.widthRange.upperBound)
    }

    func test_copiedStyle_carriesBorderAndGlow() {
        var source = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        source.border = TileBorder(color: CodableColor(red: 0, green: 1, blue: 0), width: 3)
        source.glow = TileGlow(strength: .soft, color: TileGlow.standardColor)
        var target = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)

        TileStyle(tile: source).apply(to: &target)
        XCTAssertEqual(target.border, source.border)
        XCTAssertEqual(target.glow, source.glow)

        TileStyle.standard.apply(to: &target)
        XCTAssertNil(target.border)
        XCTAssertNil(target.glow)
    }

    func test_differentBordersOrGlows_areMixed() {
        var a = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        a.border = TileBorder.standard
        var b = a
        b.glow = TileGlow(strength: .medium, color: TileGlow.standardColor)

        let mixed = TileFormattingMixedState(tiles: [a, b], defaultTileSize: CGSize(width: 260, height: 200))

        XCTAssertFalse(mixed.contains(\DashboardTileModel.border))
        XCTAssertTrue(mixed.contains(\DashboardTileModel.glow))
    }

    /// With several tiles selected, changing the glow leaves each tile's border alone.
    func test_multiTileGlowEdit_keepsEachBorder() {
        var edited = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        edited.glow = TileGlow(strength: .strong, color: TileGlow.standardColor)
        var other = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        other.border = TileBorder(color: CodableColor(red: 0, green: 0, blue: 1), width: 5)

        TileFieldEdit.copy([\DashboardTileModel.glow], from: edited, onto: &other)

        XCTAssertEqual(other.glow?.strength, .strong)
        XCTAssertEqual(other.border?.width, 5)
    }
}
