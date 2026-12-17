import XCTest
@testable import Relay

@MainActor
final class TileFoldLayoutTests: XCTestCase {
    private let size = CGSize(width: 260, height: 200)

    private func tile(_ collapse: TileCollapse?, name: String = "Stream", modules: [DashboardModuleModel]? = nil) -> DashboardTileModel {
        var tile = DashboardTileModel(name: name, kind: .empty, modules: modules, offset: CGSize(width: 100, height: 50))
        tile.collapse = collapse
        return tile
    }

    private func json(_ tile: DashboardTileModel) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tile)) as? [String: Any])
    }

    private func decoded(_ json: [String: Any]) throws -> DashboardTileModel {
        try JSONDecoder().decode(DashboardTileModel.self, from: JSONSerialization.data(withJSONObject: json))
    }

    // MARK: Saving

    func test_plainTile_savesNoCollapseKey() throws {
        let saved = try json(tile(nil))
        XCTAssertNil(saved["collapse"])
        XCTAssertNil(try decoded(saved).collapse)
    }

    func test_collapse_survivesSaving() throws {
        XCTAssertEqual(try decoded(json(tile(.up))).collapse, .up)
        XCTAssertEqual(try decoded(json(tile(.down))).collapse, .down)
    }

    func test_unknownValue_isDroppedAndTheTileOpens() throws {
        var saved = try json(tile(.down))
        saved["collapse"] = "sideways"
        let opened = try decoded(saved)
        XCTAssertNil(opened.collapse)
        XCTAssertEqual(opened.name, "Stream")
    }

    func test_duplicate_keepsEverythingButItsIdentity() {
        var source = tile(.up)
        source.titleStyle = .standard
        source.border = .standard
        source.glow = TileGlow(strength: .soft, color: TileGlow.standardColor)
        source.showsTitle = true
        let id = UUID()
        let copy = source.duplicated(id: id, modules: [], offset: CGSize(width: 1, height: 2))
        XCTAssertEqual(copy.id, id)
        XCTAssertEqual(copy.offset, CGSize(width: 1, height: 2))
        XCTAssertEqual(copy.modules, [])
        XCTAssertEqual(copy.collapse, .up)
        XCTAssertEqual(copy.titleStyle, .standard)
        XCTAssertEqual(copy.border, source.border)
        XCTAssertEqual(copy.glow, source.glow)
        XCTAssertEqual(copy.name, "Stream")
    }

    // MARK: Sizes

    func test_moduleArea_losesTheBar() {
        var collapsing = tile(.down)
        XCTAssertFalse(collapsing.showsTitle)
        XCTAssertEqual(collapsing.moduleAreaSize(for: size), CGSize(width: 260, height: 156))
        collapsing.showsTitle = true
        XCTAssertEqual(collapsing.moduleAreaSize(for: size).height, 156, "one bar, not a bar and a name row")
    }

    func test_tallNameStyle_growsTheBar() {
        var collapsing = tile(.down)
        var style = TileTitleStyle.standard
        style.fontSize = 32
        collapsing.titleStyle = style
        XCTAssertEqual(collapsing.titleHeaderHeight, 59)
    }

    func test_shownRect() {
        func rect(_ collapse: TileCollapse?, folded: Bool) -> CGRect {
            TileFoldLayout.shownRect(tile: tile(collapse), size: size, isFolded: folded)
        }
        let full = CGRect(origin: .zero, size: size)
        XCTAssertEqual(rect(.down, folded: true), CGRect(x: 0, y: 0, width: 260, height: 44))
        XCTAssertEqual(rect(.up, folded: true), CGRect(x: 0, y: 156, width: 260, height: 44))
        XCTAssertEqual(rect(.down, folded: false), full)
        XCTAssertEqual(rect(.up, folded: false), full)
        XCTAssertEqual(rect(nil, folded: true), full)
    }

    func test_tileShorterThanItsBar_staysInsideItself() {
        let short = CGSize(width: 260, height: 30)
        XCTAssertEqual(
            TileFoldLayout.shownRect(tile: tile(.up), size: short, isFolded: true),
            CGRect(x: 0, y: 0, width: 260, height: 30)
        )
    }

    func test_nameRow() {
        XCTAssertEqual(TileFoldLayout.nameRowRect(tile: tile(.down), size: size), CGRect(x: 0, y: 0, width: 260, height: 44))
        XCTAssertEqual(TileFoldLayout.nameRowRect(tile: tile(.up), size: size), CGRect(x: 0, y: 156, width: 260, height: 44))
        var plain = tile(nil)
        XCTAssertEqual(TileFoldLayout.nameRowRect(tile: plain, size: size).height, 0)
        plain.showsTitle = true
        XCTAssertEqual(TileFoldLayout.nameRowRect(tile: plain, size: size), CGRect(x: 0, y: 0, width: 260, height: 39))
    }

    func test_overlapRect_isTheBarOnly() {
        let offset = CGSize(width: 100, height: 50)
        func rect(_ collapse: TileCollapse?) -> CGRect {
            TileFoldLayout.overlapRect(tile: tile(collapse), size: size, offset: offset)
        }
        XCTAssertEqual(rect(.down), CGRect(x: 100, y: 50, width: 260, height: 44))
        XCTAssertEqual(rect(.up), CGRect(x: 100, y: 206, width: 260, height: 44))
        XCTAssertEqual(rect(nil), CGRect(x: 100, y: 50, width: 260, height: 200))
    }

    func test_needsMoreHeight() {
        func needs(_ collapse: TileCollapse?, _ height: CGFloat) -> Bool {
            TileFoldLayout.needsMoreHeight(tile: tile(collapse), size: CGSize(width: 260, height: height))
        }
        XCTAssertTrue(needs(.down, 80))
        XCTAssertFalse(needs(.down, 88))
        XCTAssertFalse(needs(nil, 80))
    }

    // MARK: Name

    func test_barName() {
        let music = DashboardModuleModel(kind: .musicPlayer(MusicPlayerModuleModel()), order: 1)
        let clock = DashboardModuleModel(kind: .time, order: 0)
        XCTAssertEqual(TileFoldLayout.barName(tile: tile(.down, modules: [music]), index: 0), "Stream")
        XCTAssertEqual(
            TileFoldLayout.barName(tile: tile(.down, name: "  ", modules: [music, clock]), index: 0),
            DashboardTileModuleMetadata.label(for: clock),
            "the first module by order, not by place in the list"
        )
        XCTAssertEqual(TileFoldLayout.barName(tile: tile(.down, name: ""), index: 2), "Tile 3")
    }

    func test_barName_usesTheNameStylesCapitals() {
        var collapsing = tile(.down)
        var style = TileTitleStyle.standard
        style.capitalization = .uppercase
        collapsing.titleStyle = style
        XCTAssertEqual(TileFoldLayout.barName(tile: collapsing, index: 0), "STREAM")
    }
}
