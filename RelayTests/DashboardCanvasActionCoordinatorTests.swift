import XCTest
@testable import Relay

@MainActor
final class DashboardCanvasActionCoordinatorTests: XCTestCase {

    func testCallingBeforeConfigurationIsANoOp() {
        // A coordinator that hasn't had its closures assigned yet (e.g. the
        // first frame before DashboardRootView.body has run once) must not
        // crash -- every call site should be a safe no-op.
        let coordinator = DashboardCanvasActionCoordinator()
        coordinator.delete(tileID: UUID())
        coordinator.persist(reconcileGraphNodes: false)
        coordinator.primarySelect(tileID: UUID())
        // No assertion needed -- this test passes by not crashing.
    }

    func testForwardsDeleteToTheCurrentlyAssignedClosure() {
        let coordinator = DashboardCanvasActionCoordinator()
        var deletedIDs: [UUID] = []
        coordinator.onDelete = { tileID in deletedIDs.append(tileID) }

        let id = UUID()
        coordinator.delete(tileID: id)

        XCTAssertEqual(deletedIDs, [id])
    }

    func testReassigningAClosureReplacesTheOldOneEntirely() {
        let coordinator = DashboardCanvasActionCoordinator()
        var firstCallCount = 0
        var secondCallCount = 0

        coordinator.onDelete = { _ in firstCallCount += 1 }
        coordinator.delete(tileID: UUID())

        coordinator.onDelete = { _ in secondCallCount += 1 }
        coordinator.delete(tileID: UUID())

        // Simulates what DashboardRootView does every render: reassign the
        // closure. Only the latest assignment should ever fire.
        XCTAssertEqual(firstCallCount, 1)
        XCTAssertEqual(secondCallCount, 1)
    }

    func testSetTileForwardsToTheCurrentlyAssignedClosure() {
        let coordinator = DashboardCanvasActionCoordinator()
        var received: (UUID, UUID, DashboardTileModel)?
        coordinator.onSetTile = { tabID, tileID, tile in received = (tabID, tileID, tile) }

        let tabID = UUID()
        let tileID = UUID()
        let tile = DashboardTileModel.previewDefault
        coordinator.setTile(tabID: tabID, tileID: tileID, to: tile)

        XCTAssertEqual(received?.0, tabID)
        XCTAssertEqual(received?.1, tileID)
        XCTAssertEqual(received?.2, tile)
    }
}

private extension DashboardTileModel {
    // Minimal test fixture: only the initializer's non-defaulted parameters
    // (kind, offset) plus id and size are supplied explicitly; every other
    // field uses its production default.
    static var previewDefault: DashboardTileModel {
        DashboardTileModel(id: UUID(), kind: .empty, offset: .zero, size: CGSize(width: 200, height: 150))
    }
}

/// A screen's coordinator: taps change tiles through the main dashboard, once; nothing on a
/// screen can edit, move, select or delete.
@MainActor
final class ScreenCanvasActionCoordinatorTests: XCTestCase {
    private let main = DashboardCanvasActionCoordinator()

    private func screen(viewOnly: Set<UUID> = []) -> DashboardCanvasActionCoordinator {
        DashboardCanvasActionCoordinator.screen(forwardingTo: main, isViewOnly: { viewOnly.contains($0) })
    }

    func testScreenForwardsTileChangesOnce() {
        var setTiles = 0, persists = 0
        main.onSetTile = { _, _, _ in setTiles += 1 }
        main.onPersist = { _ in persists += 1 }
        let screen = screen()
        screen.setTile(tabID: UUID(), tileID: UUID(), to: DashboardTileModel(name: "Button", kind: .empty, modules: [], offset: .zero))
        screen.persist(reconcileGraphNodes: false)
        XCTAssertEqual(setTiles, 1)
        XCTAssertEqual(persists, 1)
    }

    func testScreenReadsTabsFromTheMainDashboard() {
        let tab = DashboardTab(name: "SPL", tiles: [])
        main.onGetTab = { $0 == tab.id ? tab : nil }
        XCTAssertEqual(screen().currentTab(id: tab.id), tab)
    }

    func testScreenRefusesEdits() {
        var calls = 0
        main.onDelete = { _ in calls += 1 }
        main.onEditRequested = { _, _ in calls += 1 }
        main.onGroupMoveCommit = { _, _ in calls += 1 }
        main.onSnapCommit = { _, _ in calls += 1 }
        main.onDragBegan = { _ in calls += 1 }
        main.onResizeBegan = { calls += 1 }
        main.onExitLiveMode = { calls += 1 }
        main.onPrimarySelect = { _ in calls += 1 }
        main.onContextSelect = { _ in calls += 1 }
        main.onFocusTileForInspector = { _ in calls += 1 }
        let screen = screen()
        let id = UUID()
        screen.delete(tileID: id)
        screen.editRequested(tileID: id, selectFirstModule: false)
        screen.groupMoveCommit(anchorID: id, translation: .zero)
        screen.snapCommit(anchorID: id, region: .full)
        screen.dragBegan(tileID: id)
        screen.resizeBegan()
        screen.exitLiveMode()
        screen.primarySelect(tileID: id)
        screen.contextSelect(tileID: id)
        screen.focusTileForInspector(tileID: id)
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(screen.currentSelectedTileIDs(), [])
    }

    func testScreenWritesNothingWhenViewOnly() {
        var writes = 0
        main.onSetTile = { _, _, _ in writes += 1 }
        main.onReplaceTab = { _ in writes += 1 }
        let tab = DashboardTab(name: "Shared", tiles: [])
        let screen = screen(viewOnly: [tab.id])
        screen.setTile(tabID: tab.id, tileID: UUID(), to: DashboardTileModel(name: "Button", kind: .empty, modules: [], offset: .zero))
        screen.setTab(tab)
        XCTAssertEqual(writes, 0)
    }

    func testScreenTabWriteUsesReplaceTab() {
        var replaced: [UUID] = [], setTabs = 0
        main.onReplaceTab = { replaced.append($0.id) }
        main.onSetTab = { _ in setTabs += 1 }
        let tab = DashboardTab(name: "SPL", tiles: [])
        screen().setTab(tab)
        XCTAssertEqual(replaced, [tab.id])
        XCTAssertEqual(setTabs, 0, "the main window's setTab only writes the tab it is showing")
    }

    func testScreenFollowsTheMainDashboardsLatestClosures() {
        var first = 0, second = 0
        let screen = screen()
        main.onSetTile = { _, _, _ in first += 1 }
        screen.setTile(tabID: UUID(), tileID: UUID(), to: DashboardTileModel(name: "A", kind: .empty, modules: [], offset: .zero))
        main.onSetTile = { _, _, _ in second += 1 }
        screen.setTile(tabID: UUID(), tileID: UUID(), to: DashboardTileModel(name: "B", kind: .empty, modules: [], offset: .zero))
        XCTAssertEqual([first, second], [1, 1])
    }
}
