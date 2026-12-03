import XCTest
@testable import Relay

/// The canvas hands most tiles a tab without its tiles, a selection count and a
/// placeholder zoom, so editing one tile or changing the selection doesn't re-render
/// every tile. These cover the pieces that decide what each tile gets.
@MainActor
final class DashboardTileContainerInputsTests: XCTestCase {

    private func tile(_ kinds: [DashboardModuleKind]) -> DashboardTileModel {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero, size: nil)
        tile.modules = kinds.enumerated().map { DashboardModuleModel(kind: $0.element, order: $0.offset) }
        return tile
    }

    // MARK: readsOtherTiles

    func testLiveTranscriptionAndSpectrographTilesReadOtherTiles() {
        XCTAssertTrue(DashboardTileContainer.readsOtherTiles(tile([.liveTranscription(LiveTranscriptionModuleModel())])))
        XCTAssertTrue(DashboardTileContainer.readsOtherTiles(tile([.spectrograph(SpectrogramModuleModel())])))
        XCTAssertTrue(DashboardTileContainer.readsOtherTiles(
            tile([.text(TextModuleModel()), .spectrograph(SpectrogramModuleModel())])
        ))
    }

    func testOtherTilesDoNotReadOtherTiles() {
        XCTAssertFalse(DashboardTileContainer.readsOtherTiles(tile([])))
        XCTAssertFalse(DashboardTileContainer.readsOtherTiles(tile([.text(TextModuleModel()), .pcoRundown])))
        XCTAssertFalse(DashboardTileContainer.readsOtherTiles(tile([.rta(RTAModuleModel())])))
    }

    // MARK: withoutTiles

    func testWithoutTilesKeepsTabLevelDataAndDropsTiles() {
        var tab = DashboardTab(name: "Sunday", tiles: [tile([]), tile([.pcoRundown])])
        tab.planID = "plan-1"
        tab.syncGroupID = "group-1"

        let stripped = DashboardTileCanvas.withoutTiles(tab)

        XCTAssertTrue(stripped.tiles.isEmpty)
        XCTAssertEqual(stripped.id, tab.id)
        XCTAssertEqual(stripped.planID, "plan-1")
        XCTAssertEqual(stripped.syncGroupID, "group-1")
    }

    func testEditingATileLeavesTheStrippedTabUnchanged() {
        let tab = DashboardTab(name: "Sunday", tiles: [tile([]), tile([])])
        var edited = tab
        edited.tiles[0].offset = CGSize(width: 40, height: 20)

        // What every unselected tile receives must compare equal across a tile edit.
        XCTAssertEqual(DashboardTileCanvas.withoutTiles(tab), DashboardTileCanvas.withoutTiles(edited))
    }

    // MARK: live accessors

    func testCoordinatorForwardsLiveSelectionAndZoom() {
        let coordinator = DashboardCanvasActionCoordinator()
        XCTAssertNil(coordinator.currentSelectedTileIDs(), "Unconfigured coordinators return nil")
        XCTAssertNil(coordinator.currentViewportZoom())

        var selection: Set<UUID> = [UUID()]
        var zoom: CGFloat = 0.5
        coordinator.onGetSelectedTileIDs = { selection }
        coordinator.onGetViewportZoom = { zoom }
        XCTAssertEqual(coordinator.currentSelectedTileIDs(), selection)
        XCTAssertEqual(coordinator.currentViewportZoom(), 0.5)

        // Reads are live, not captured at configuration time.
        let added = UUID()
        selection.insert(added)
        zoom = 2
        XCTAssertEqual(coordinator.currentSelectedTileIDs()?.contains(added), true)
        XCTAssertEqual(coordinator.currentViewportZoom(), 2)
    }
}
