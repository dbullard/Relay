import XCTest
@testable import Relay

/// Live Transcription, dB Reader and ProPresenter tiles keep running while their tab isn't
/// showing: the dashboard finds them on every tab.
@MainActor
final class OffTabTileKeeperTests: XCTestCase {

    private func tile(_ kind: DashboardModuleKind, hidden: Bool = false) -> DashboardTileModel {
        var module = DashboardModuleModel(kind: kind, order: 0)
        if case .proPresenter = kind { module.proPresenterConfig = ProPresenterModuleConfig() }
        var tile = DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
        tile.isHidden = hidden
        return tile
    }

    func testFindsEachKindOnEveryTab() {
        let transcription = tile(.liveTranscription(LiveTranscriptionModuleModel()))
        let meter = tile(.dbReader(DbReaderModuleModel()))
        let proPresenter = tile(.proPresenter)
        let text = tile(.time)
        let main = DashboardTab(name: "MAIN", tiles: [transcription, text])
        let other = DashboardTab(name: "Tab 2", tiles: [meter, proPresenter])

        let inventory = OffTabTileInventory(tabs: [main, other])

        XCTAssertEqual(inventory.transcription.keys.sorted(), [transcription.id])
        XCTAssertEqual(inventory.transcription[transcription.id]?.tabId, main.id)
        XCTAssertEqual(inventory.dbReaders.keys.sorted(), [meter.modules![0].id])
        XCTAssertEqual(inventory.dbReaders[meter.modules![0].id]?.tileId, meter.id)
        XCTAssertEqual(inventory.proPresenter.keys.sorted(), [proPresenter.modules![0].id])
    }

    func testProPresenterConfigCarriesItsModuleId() {
        let proPresenter = tile(.proPresenter)
        let inventory = OffTabTileInventory(tabs: [DashboardTab(name: "A", tiles: [proPresenter])])

        let moduleId = proPresenter.modules![0].id
        XCTAssertEqual(inventory.proPresenter[moduleId]?.id, moduleId)
    }

    func testHiddenTilesAreLeftAlone() {
        let hidden = tile(.liveTranscription(LiveTranscriptionModuleModel()), hidden: true)
        let inventory = OffTabTileInventory(tabs: [DashboardTab(name: "A", tiles: [hidden])])

        XCTAssertTrue(inventory.transcription.isEmpty)
    }

    func testTabsSyncedFromAnotherComputerAreLeftAlone() {
        var follower = DashboardTab(name: "Synced", tiles: [tile(.liveTranscription(LiveTranscriptionModuleModel()))])
        follower.syncGroupID = "group-a"
        follower.syncIsOwner = false
        var owner = DashboardTab(name: "Mine", tiles: [tile(.liveTranscription(LiveTranscriptionModuleModel()))])
        owner.syncGroupID = "group-b"
        owner.syncIsOwner = true

        let inventory = OffTabTileInventory(tabs: [follower, owner])

        XCTAssertEqual(inventory.transcription.keys.sorted(), [owner.tiles[0].id])
    }

    func testEvictedTranscriptionTileGetsAFreshController() {
        let transcription = tile(.liveTranscription(LiveTranscriptionModuleModel()))
        let tab = DashboardTab(name: "A", tiles: [transcription])
        let first = LiveTranscriptionController.shared(
            tabId: tab.id, tileId: transcription.id, settings: LiveTranscriptionModuleModel(),
            tabSnapshot: tab, transcriptionLocaleIdentifier: nil
        )

        LiveTranscriptionController.evict(tileId: transcription.id)

        let second = LiveTranscriptionController.shared(
            tabId: tab.id, tileId: transcription.id, settings: LiveTranscriptionModuleModel(),
            tabSnapshot: tab, transcriptionLocaleIdentifier: nil
        )
        XCTAssertFalse(first === second)
        LiveTranscriptionController.evict(tileId: transcription.id)
    }
}
