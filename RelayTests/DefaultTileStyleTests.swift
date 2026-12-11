import XCTest
import SwiftUI
@testable import Relay

/// Edit ▸ Set as Default Style: the dashboard keeps a tile look that new tiles start with.
/// It's saved in the dashboard file and is part of an undo step, like the shared graph.
@MainActor
final class DefaultTileStyleTests: XCTestCase {
    private func styledTile() -> DashboardTileModel {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.cornerRadius = 30
        tile.backgroundOpacity = 0.6
        tile.showsTitle = true
        tile.textFontSize = 40
        return tile
    }

    // MARK: File

    func test_defaultStyle_isSavedInTheDashboardFile() throws {
        let style = TileStyle(tile: styledTile())
        let payload = DashboardDocument.Payload(
            tabs: [DashboardTab(name: "Main", tiles: [])],
            selectedTabIndex: 0,
            defaultTileStyle: style
        )

        let data = try JSONEncoder().encode(payload)
        let decoded = try JSONDecoder().decode(DashboardDocument.Payload.self, from: data)

        XCTAssertEqual(decoded.defaultTileStyle, style)
    }

    func test_dashboardWithoutADefault_opensWithNone() throws {
        let payload = DashboardDocument.Payload(tabs: [DashboardTab(name: "Main", tiles: [])], selectedTabIndex: 0)
        let data = try JSONEncoder().encode(payload)

        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("defaultTileStyle"))
        XCTAssertNil(try JSONDecoder().decode(DashboardDocument.Payload.self, from: data).defaultTileStyle)
    }

    /// A style this version can't read (from a newer app, say) must not stop the dashboard
    /// opening: new tiles are plain instead.
    func test_unreadableDefaultStyle_stillOpensTheDashboard() throws {
        let payload = DashboardDocument.Payload(tabs: [DashboardTab(name: "Main", tiles: [])], selectedTabIndex: 0)
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(payload)) as? [String: Any]
        )
        json["defaultTileStyle"] = ["backgroundStyle": "notAStyle"]
        let data = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(DashboardDocument.Payload.self, from: data)

        XCTAssertNil(decoded.defaultTileStyle)
        XCTAssertEqual(decoded.tabs.count, 1)
    }

    // MARK: New tiles

    func test_newTile_takesTheDefaultStyle_butKeepsItsOwnSizeAndModules() {
        let style = TileStyle(tile: styledTile())
        var new = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero, showsTitle: false)
        new.size = CGSize(width: 300, height: 180)

        style.apply(to: &new)

        XCTAssertEqual(TileStyle(tile: new), style)
        XCTAssertEqual(new.size, CGSize(width: 300, height: 180))
    }

    // MARK: Undo

    func test_undo_putsBackThePreviousDefault() {
        var tabs = [DashboardTab(name: "Main", tiles: [])]
        var selectedTabIndex = 0
        var graph: DashboardGraph? = nil
        var defaultStyle: TileStyle? = nil
        var unsaved = false
        let bridge = DashboardCanvasUndoBridge()
        bridge.bind(
            tabs: Binding(get: { tabs }, set: { tabs = $0 }),
            selectedTabIndex: Binding(get: { selectedTabIndex }, set: { selectedTabIndex = $0 }),
            universalGraph: Binding(get: { graph }, set: { graph = $0 }),
            defaultTileStyle: Binding(get: { defaultStyle }, set: { defaultStyle = $0 }),
            hasUnsavedChanges: Binding(get: { unsaved }, set: { unsaved = $0 })
        )
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let style = TileStyle(tile: styledTile())

        undoManager.beginUndoGrouping()
        bridge.registerUndo(actionName: "Set as Default Style", undoManager: undoManager)
        defaultStyle = style
        undoManager.endUndoGrouping()

        undoManager.undo()
        XCTAssertNil(defaultStyle)

        undoManager.redo()
        XCTAssertEqual(defaultStyle, style)
    }
}
