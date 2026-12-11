import XCTest
@testable import Relay

/// Edit ▸ Copy Style / Paste Style: a tile's look moves to other tiles, and nothing else.
final class TileStyleTests: XCTestCase {
    private func styledTile() -> DashboardTileModel {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.backgroundStyle = .purple
        tile.backgroundOpacity = 0.6
        tile.cornerRadius = 30
        tile.backgroundCustomColor = CodableColor(red: 0.2, green: 0.3, blue: 0.9)
        tile.backgroundGradient = TileGradientBackground(
            startColor: CodableColor(red: 1, green: 0, blue: 0),
            endColor: CodableColor(red: 0, green: 0, blue: 1)
        )
        tile.showsTitle = true
        tile.contentPadding = 20
        tile.moduleSpacing = 4
        tile.textFontSize = 40
        tile.textFontWeight = .black
        tile.textColor = CodableColor(red: 1, green: 1, blue: 0)
        tile.textCapitalization = .uppercase
        tile.textJustification = .center
        tile.textVerticalAlignment = .bottom
        return tile
    }

    private func plainTile() -> DashboardTileModel {
        var tile = DashboardTileModel(
            id: UUID(),
            kind: .empty,
            modules: [DashboardModuleModel.newModule(kind: .time, order: 0)],
            offset: CGSize(width: 100, height: 200)
        )
        tile.name = "Stage clock"
        tile.size = CGSize(width: 300, height: 180)
        tile.moduleLayout = .horizontal
        tile.textColor = CodableColor(red: 0, green: 1, blue: 0)
        return tile
    }

    func test_pastingAStyle_givesTheTargetEveryFormattingValue() {
        let source = styledTile()
        var target = plainTile()

        TileStyle(tile: source).apply(to: &target)

        XCTAssertEqual(TileStyle(tile: target), TileStyle(tile: source))
        XCTAssertEqual(target.cornerRadius, 30)
        XCTAssertEqual(target.textCapitalization, .uppercase)
        XCTAssertEqual(target.backgroundGradient, source.backgroundGradient)
        XCTAssertTrue(target.showsTitle)
    }

    func test_pastingAStyle_keepsTheTargetsContentPlaceAndSize() {
        var target = plainTile()
        let before = target

        TileStyle(tile: styledTile()).apply(to: &target)

        XCTAssertEqual(target.id, before.id)
        XCTAssertEqual(target.name, before.name)
        XCTAssertEqual(target.offset, before.offset)
        XCTAssertEqual(target.size, before.size)
        XCTAssertEqual(target.modules, before.modules)
        XCTAssertEqual(target.moduleLayout, before.moduleLayout)
        XCTAssertEqual(target.isHidden, before.isHidden)
    }

    /// A default (nil) in the copied tile is part of its look: it replaces the target's own value.
    func test_aDefaultInTheCopiedStyle_replacesTheTargetsValue() {
        var source = styledTile()
        source.textColor = nil
        var target = plainTile()

        TileStyle(tile: source).apply(to: &target)

        XCTAssertNil(target.textColor)
    }

    func test_style_survivesTheClipboardEncoding() throws {
        let style = TileStyle(tile: styledTile())
        let data = try JSONEncoder().encode(style)
        XCTAssertEqual(try JSONDecoder().decode(TileStyle.self, from: data), style)
    }

    // MARK: Reset Style

    func test_resetStyle_givesANewTilesLook_andKeepsSizeLayoutAndModules() {
        var tile = styledTile()
        tile.size = CGSize(width: 400, height: 300)
        tile.moduleLayout = .horizontal
        tile.name = "Stage Left"

        TileStyle.standard.apply(to: &tile)

        let fresh = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        XCTAssertEqual(TileStyle(tile: tile), TileStyle(tile: fresh))
        XCTAssertEqual(tile.backgroundOpacity, 1)
        XCTAssertEqual(tile.cornerRadius, 12)
        XCTAssertNil(tile.backgroundCustomColor)
        XCTAssertNil(tile.backgroundGradient)
        XCTAssertFalse(tile.showsTitle)
        XCTAssertNil(tile.textFontSize)
        XCTAssertNil(tile.textColor)
        XCTAssertEqual(tile.size, CGSize(width: 400, height: 300))
        XCTAssertEqual(tile.moduleLayout, .horizontal)
        XCTAssertEqual(tile.name, "Stage Left")
    }

    func test_newTile_alreadyHasTheStandardLook() {
        XCTAssertEqual(TileStyle(tile: DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)), .standard)
        XCTAssertNotEqual(TileStyle(tile: styledTile()), .standard)
    }
}
