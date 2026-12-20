import XCTest
@testable import Relay

/// Each computer keeps its own gear choices on a shared tab, and the tile says so (finding T2).
@MainActor
final class SharedTabGearTests: XCTestCase {
    private let here = UUID(), elsewhere = UUID()

    private func notice(_ kind: DashboardModuleKind, _ change: (inout DashboardModuleModel) -> Void = { _ in }) -> SharedTabPrompt? {
        var module = DashboardModuleModel(kind: kind, order: 0, id: UUID())
        change(&module)
        let tile = DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
        return SharedTabGear.notSetUpHere(module, in: tile, deviceIDs: [here], audioInputIDs: [here])
    }

    func testATileWhoseGearIsOnlyOnAnotherComputerSaysSo() {
        func shure(_ id: UUID) -> SharedTabPrompt? {
            notice(.shureWireless) { $0.shureConfig = ShureModuleConfig(selectedChannel: .init(deviceID: id, channelIndex: 1)) }
        }
        XCTAssertEqual(shure(elsewhere), SharedTabPrompt(
            title: "Set up on this computer", message: "Choose this computer’s receiver in the tile’s settings."))
        XCTAssertNil(shure(here))

        func sennheiser(_ id: UUID) -> SharedTabPrompt? {
            notice(.sennheiserWireless) { $0.sennheiserConfig = SennheiserWirelessModuleConfig(externalDeviceID: id) }
        }
        XCTAssertNotNil(sennheiser(elsewhere))
        XCTAssertNil(sennheiser(here))

        for (id, isMissing) in [(elsewhere, true), (here, false)] {
            XCTAssertEqual(notice(.consoleMeters(ConsoleMetersModuleModel(deviceID: id))) != nil, isMissing)
            XCTAssertEqual(notice(.klangCue(KLANGCueModuleModel(deviceID: id))) != nil, isMissing)
            XCTAssertEqual(notice(.rta(RTAModuleModel(inputID: id))) != nil, isMissing)
        }
    }

    func testNothingChosenOrADemoIsLeftToTheTile() {
        XCTAssertNil(notice(.shureWireless))
        XCTAssertNil(notice(.sennheiserWireless) { $0.sennheiserConfig = SennheiserWirelessModuleConfig() })
        XCTAssertNil(notice(.rta(RTAModuleModel(inputID: nil))))
        XCTAssertNil(notice(.text(TextModuleModel())))
        XCTAssertNil(notice(.shureWireless) {
            $0.shureConfig = ShureModuleConfig(selectedChannel: .init(deviceID: self.elsewhere, channelIndex: 1))
            $0.shureConfig?.demoEnabled = true
        })
    }

    func testSettingsSayWhatStaysOnThisComputer() {
        XCTAssertEqual(SharedTabGear.settingsNote(for: .shureWireless),
                       "This tab is shared, but the receiver chosen here is for this computer only.")
        for kind in [DashboardModuleKind.sennheiserWireless, .shureOverview, .proPresenter, .resolume(ResolumeModuleModel()), .dawTransport,
                     .rta(RTAModuleModel(inputID: nil)), .consoleMeters(ConsoleMetersModuleModel()), .klangCue(KLANGCueModuleModel())] {
            XCTAssertNotNil(SharedTabGear.settingsNote(for: kind))
        }
        XCTAssertNil(SharedTabGear.settingsNote(for: .text(TextModuleModel())))
        XCTAssertNil(SharedTabGear.settingsNote(for: .rosterTeamAssignments))
    }

    func testTheOverviewSaysItIsntSetUpHere() {
        var module = DashboardModuleModel(kind: .shureWireless, order: 0, id: UUID())
        module.shureConfig = ShureModuleConfig(selectedChannel: .init(deviceID: elsewhere, channelIndex: 1))
        var tab = DashboardTab(name: "Stage", tiles: [DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)])
        XCTAssertEqual(TileOverviewIssues.issues(in: tab, lookup: TileOverviewLookup()).first?.problem, "its receiver was removed")
        tab.syncGroupID = "GROUP"
        XCTAssertEqual(TileOverviewIssues.issues(in: tab, lookup: TileOverviewLookup()).first?.problem, "its receiver isn’t set up on this computer")
    }

    func testAKLANGTileKeepsAProcessorThisComputerHas() {
        func tab(_ device: UUID) -> DashboardTab {
            let module = DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: device)), order: 0, id: here)
            return DashboardTab(name: "Stage", tiles: [DashboardTileModel(id: elsewhere, kind: .empty, modules: [module], offset: .zero)])
        }
        let mine = UUID(), theirs = UUID()
        func result(has: Set<UUID>) -> UUID? {
            let tab = preservingLocalConnectionConfig(incoming: tab(theirs), current: tab(mine)) { has.contains($0) }
            guard case .klangCue(let model) = tab.tiles[0].modules![0].kind else { return nil }
            return model.deviceID
        }
        XCTAssertEqual(result(has: [mine]), mine)
        XCTAssertEqual(result(has: [mine, theirs]), theirs)
    }
}
