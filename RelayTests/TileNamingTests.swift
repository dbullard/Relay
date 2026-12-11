import XCTest
import SwiftUI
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

    // MARK: - Rename

    func test_rename_trimsAndApplies() throws {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "Tile 1"
        let tab = DashboardTab(name: "Main", tiles: [tile])

        let renamed = try XCTUnwrap(DashboardTabIdentityMutation.renamedTile(tile.id, tabID: tab.id, to: "  Pastor Mic ", in: [tab]))

        XCTAssertEqual(renamed.name, "Pastor Mic")
        XCTAssertEqual(renamed.id, tile.id)
    }

    /// Committing the name unchanged (focus leaving the field) is not an edit, so it adds
    /// no undo step; nor is a tile that's gone.
    func test_rename_unchangedNameIsNotAnEdit() {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "Stage"
        let tab = DashboardTab(name: "Main", tiles: [tile])

        XCTAssertNil(DashboardTabIdentityMutation.renamedTile(tile.id, tabID: tab.id, to: "Stage ", in: [tab]))
        XCTAssertNil(DashboardTabIdentityMutation.renamedTile(UUID(), tabID: tab.id, to: "Other", in: [tab]))
    }

    @MainActor
    func test_renameUndo_restoresName() throws {
        final class Doc {
            var tabs: [DashboardTab] = []
            var selected = 0
            var graph: DashboardGraph? = DashboardGraph()
            var unsaved = false
        }
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "Tile 1"
        let tab = DashboardTab(name: "Main", tiles: [tile])
        let doc = Doc()
        doc.tabs = [tab]
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let bridge = DashboardCanvasUndoBridge()
        bridge.bind(
            tabs: Binding(get: { doc.tabs }, set: { doc.tabs = $0 }),
            selectedTabIndex: Binding(get: { doc.selected }, set: { doc.selected = $0 }),
            universalGraph: Binding(get: { doc.graph }, set: { doc.graph = $0 }),
            hasUnsavedChanges: Binding(get: { doc.unsaved }, set: { doc.unsaved = $0 })
        )

        undoManager.beginUndoGrouping()
        let renamed = try XCTUnwrap(DashboardTabIdentityMutation.renamedTile(tile.id, tabID: tab.id, to: "Pastor Mic", in: doc.tabs))
        bridge.registerUndo(actionName: "Rename Tile", undoManager: undoManager)
        DashboardTabIdentityMutation.replaceTile(renamed, tabID: tab.id, tileID: tile.id, in: &doc.tabs)
        undoManager.endUndoGrouping()
        XCTAssertEqual(doc.tabs[0].tiles[0].name, "Pastor Mic")
        XCTAssertEqual(undoManager.undoActionName, "Rename Tile")

        undoManager.undo()
        XCTAssertEqual(doc.tabs[0].tiles[0].name, "Tile 1")
    }
}
