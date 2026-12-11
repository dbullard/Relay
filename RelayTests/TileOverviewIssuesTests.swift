import XCTest
@testable import Relay

/// Needs Attention in the Tile Overview: which modules can't work as they're set up, the
/// fuller module details, and the search count.
final class TileOverviewIssuesTests: XCTestCase {
    private let receiverID = UUID()
    private let consoleID = UUID()
    private let processorID = UUID()
    private let profileID = UUID()

    private var lookup: TileOverviewLookup {
        TileOverviewLookup(
            deviceNames: [receiverID: "ULXD4Q Stage", consoleID: "Main Console", processorID: "KLANG Vokal"],
            proPresenterProfileNames: [profileID: "Lyrics Mac"]
        )
    }

    private func tile(_ modules: [DashboardModuleModel]) -> DashboardTileModel {
        tile("Tile", modules)
    }

    private func tile(_ name: String, _ modules: [DashboardModuleModel], hidden: Bool = false) -> DashboardTileModel {
        var tile = DashboardTileModel(name: name, kind: .empty, modules: modules, offset: .zero)
        tile.isHidden = hidden
        return tile
    }

    private func problem(_ module: DashboardModuleModel, in tile: DashboardTileModel? = nil) -> String? {
        TileOverviewIssues.problem(for: module, in: tile ?? self.tile([module]), lookup: lookup)
    }

    private func shure(_ channel: ExternalDevicesStore.ShureSelectedChannel?, order: Int = 0) -> DashboardModuleModel {
        var module = DashboardModuleModel(kind: .shureWireless, order: order)
        var config = ShureModuleConfig()
        config.selectedChannel = channel
        module.shureConfig = config
        return module
    }

    // MARK: - Problems

    func testShureNeedsAChannelOnAReceiverThatStillExists() {
        XCTAssertEqual(problem(shure(nil)), "no channel chosen")
        XCTAssertEqual(problem(shure(.init(deviceID: UUID(), channelIndex: 3))), "its receiver was removed")
        XCTAssertNil(problem(shure(.init(deviceID: receiverID, channelIndex: 2))))
    }

    func testShureWithoutItsOwnChannelUsesTheTilesOlderOne() {
        let module = shure(nil)
        var withTileChannel = tile([module])
        withTileChannel.shureSelectedChannel = .init(deviceID: receiverID, channelIndex: 1)
        XCTAssertNil(problem(module, in: withTileChannel))

        withTileChannel.shureSelectedChannel = .init(deviceID: UUID(), channelIndex: 1)
        XCTAssertEqual(problem(module, in: withTileChannel), "its receiver was removed")
    }

    func testSennheiser() {
        var module = DashboardModuleModel(kind: .sennheiserWireless, order: 0)
        XCTAssertEqual(problem(module), "no channel chosen")
        var config = SennheiserWirelessModuleConfig()
        config.externalDeviceID = UUID()
        module.sennheiserConfig = config
        XCTAssertEqual(problem(module), "its receiver was removed")
        config.externalDeviceID = receiverID
        module.sennheiserConfig = config
        XCTAssertNil(problem(module))
    }

    func testConsoleMetersAndKLANGCueNeedTheirDevice() {
        XCTAssertEqual(problem(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel()), order: 0)), "no console chosen")
        XCTAssertEqual(problem(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: UUID())), order: 0)), "its console was removed")
        XCTAssertNil(problem(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: consoleID)), order: 0)))

        XCTAssertEqual(problem(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel()), order: 0)), "no processor chosen")
        XCTAssertEqual(problem(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: UUID())), order: 0)), "its processor was removed")
        XCTAssertNil(problem(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: processorID)), order: 0)))
    }

    func testProPresenterNeedsAConnectionThatStillExists() {
        var module = DashboardModuleModel(kind: .proPresenter, order: 0)
        XCTAssertEqual(problem(module), "no connection chosen")
        module.proPresenterConfig = ProPresenterModuleConfig()
        XCTAssertEqual(problem(module), "no connection chosen")
        module.proPresenterConfig?.connectionProfileID = UUID()
        XCTAssertEqual(problem(module), "its connection was removed")
        module.proPresenterConfig?.connectionProfileID = profileID
        XCTAssertNil(problem(module))
    }

    func testWebpageImageAndDocumentNeedSomethingToShow() {
        var page = WebpageModuleModel()
        page.urlString = "   "
        XCTAssertEqual(problem(DashboardModuleModel(kind: .webpage(page), order: 0)), "no address")
        page.urlString = "example.com/stream"
        XCTAssertNil(problem(DashboardModuleModel(kind: .webpage(page), order: 0)))

        var image = ImageModuleModel()
        XCTAssertEqual(problem(DashboardModuleModel(kind: .image(image), order: 0)), "no image chosen")
        image.relayFileHash = "abc"
        XCTAssertNil(problem(DashboardModuleModel(kind: .image(image), order: 0)))

        var document = DocumentModuleModel()
        XCTAssertEqual(problem(DashboardModuleModel(kind: .document(document), order: 0)), "no file chosen")
        document.filePath = "/tmp/run-sheet.pdf"
        XCTAssertNil(problem(DashboardModuleModel(kind: .document(document), order: 0)))
    }

    func testModulesWithNothingToSetUpHaveNoProblem() {
        XCTAssertNil(problem(DashboardModuleModel(kind: .time, order: 0)))
        XCTAssertNil(problem(DashboardModuleModel(kind: .separator(SeparatorModuleModel()), order: 0)))
        XCTAssertNotNil(problem(DashboardModuleModel(kind: .unsupported(UnsupportedModulePayload(rawModule: .object([:]))), order: 0)))
    }

    // MARK: - Needs Attention list

    func testIssuesFollowListOrderAndSkipHiddenTiles() {
        let removed = shure(.init(deviceID: UUID(), channelIndex: 3), order: 1)
        let fine = shure(.init(deviceID: receiverID, channelIndex: 2), order: 0)
        let vocals = tile("Vocal Mics", [removed, fine])
        let stream = tile("Stream", [DashboardModuleModel(kind: .webpage(WebpageModuleModel()), order: 0)])
        let hidden = tile("Spare", [DashboardModuleModel(kind: .webpage(WebpageModuleModel()), order: 0)], hidden: true)
        let tab = DashboardTab(name: "Main", tiles: [vocals, hidden, stream])

        let issues = TileOverviewIssues.issues(in: tab, lookup: lookup)
        XCTAssertEqual(issues.map(\.moduleID), [removed.id, stream.modules!.first!.id])
        XCTAssertEqual(issues.map(\.tileID), [vocals.id, stream.id])
        XCTAssertEqual(issues.first?.summary, "Shure Wireless: its receiver was removed")
        XCTAssertEqual(issues.last?.summary, "Webpage: no address")
    }

    func testListItemsCarryTitleModulesAndProblemFlag() {
        let unnamed = tile("", [shure(.init(deviceID: receiverID, channelIndex: 2))])
        let broken = tile("Lyrics", [DashboardModuleModel(kind: .proPresenter, order: 0)])
        let items = TileOverviewListItem.items(in: DashboardTab(name: "Main", tiles: [unnamed, broken]), lookup: lookup)

        XCTAssertEqual(items.map(\.index), [0, 1])
        XCTAssertEqual(items.map(\.title), ["Tile 1", "Lyrics"])
        XCTAssertEqual(items[0].modules.first?.detail, "ULXD4Q Stage · channel 2")
        XCTAssertFalse(items[0].hasProblem)
        XCTAssertTrue(items[1].hasProblem)
        XCTAssertEqual(items[1].modules.first?.detail, "No connection chosen")
        XCTAssertEqual(items[1].modules.first?.problem, "no connection chosen")
    }

    // MARK: - Search

    func testSearchMatchesNamesKindsAndTheFullerDetails() {
        let vocals = tile("Vocal Mics", [shure(.init(deviceID: receiverID, channelIndex: 2))])
        let walkIn = tile("Walk-in", [DashboardModuleModel(kind: .time, order: 0)])
        let tab = DashboardTab(name: "Main", tiles: [vocals, walkIn])
        let items = TileOverviewListItem.items(in: tab, lookup: lookup)

        XCTAssertEqual(TileOverviewListItem.filter(items, query: "  ", in: tab).count, 2)
        XCTAssertEqual(TileOverviewListItem.filter(items, query: "STAGE", in: tab).map(\.title), ["Vocal Mics"])
        XCTAssertEqual(TileOverviewListItem.filter(items, query: "walk", in: tab).map(\.title), ["Walk-in"])
        XCTAssertEqual(TileOverviewListItem.filter(items, query: "shure", in: tab).map(\.title), ["Vocal Mics"])
        XCTAssertTrue(TileOverviewListItem.filter(items, query: "choir", in: tab).isEmpty)
    }

    func testCountTextShowsMatchesWhileSearching() {
        XCTAssertEqual(TileOverviewListItem.countText(shown: 5, total: 5, isSearching: false), "5")
        XCTAssertEqual(TileOverviewListItem.countText(shown: 1, total: 5, isSearching: true), "1 of 5")
        XCTAssertEqual(TileOverviewListItem.countText(shown: 0, total: 5, isSearching: true), "0 of 5")
    }

    // MARK: - Fuller details

    func testConsoleKLANGAndProPresenterDetails() {
        func detail(_ module: DashboardModuleModel) -> String? {
            TileOverviewModules.detail(
                for: module,
                deviceName: lookup.deviceName,
                proPresenterProfileName: lookup.proPresenterProfileName
            )
        }
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: consoleID, firstChannel: 1, channelCount: 12)), order: 0)),
                       "Main Console · channels 1\u{2013}12")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: UUID())), order: 0)),
                       "Missing console · channels 1\u{2013}16")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel()), order: 0)), "No console chosen")

        XCTAssertEqual(detail(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: processorID)), order: 0)), "KLANG Vokal")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: UUID())), order: 0)), "Missing processor")

        var pro = DashboardModuleModel(kind: .proPresenter, order: 0)
        pro.proPresenterConfig = ProPresenterModuleConfig()
        pro.proPresenterConfig?.connectionProfileID = profileID
        XCTAssertEqual(detail(pro), "Lyrics Mac")
        pro.proPresenterConfig?.connectionProfileID = UUID()
        XCTAssertEqual(detail(pro), "Missing connection")
    }

    func testChannelsText() {
        XCTAssertNil(TileOverviewModules.channelsText([]))
        XCTAssertEqual(TileOverviewModules.channelsText([3]), "channel 3")
        XCTAssertEqual(TileOverviewModules.channelsText([4, 2, 3]), "channels 2\u{2013}4")
        XCTAssertEqual(TileOverviewModules.channelsText([1, 5, 9]), "3 channels")
    }
}
