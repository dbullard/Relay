import XCTest
@testable import Relay

/// Opening a .relay file, or importing a tab from another Relay, must not change this Mac's
/// devices or connections by itself, and the review must list exactly what each choice does.
@MainActor
final class ImportReviewTests: XCTestCase {

    // MARK: When it asks

    func test_aFileMatchingThisMac_asksNothing() {
        let rack = device("Shure Rack", host: "10.0.0.50")
        let mine = setup([rack], settings())
        XCTAssertNil(review(mine, file: [rack], settings()), "Reopening your own unchanged file must not prompt")
    }

    func test_theSameDeviceUnderAnotherID_asksNothing() {
        XCTAssertNil(review(setup([device("Rack", host: "10.0.0.50")], settings()),
                            file: [device("Rack", host: "10.0.0.50")], settings()))
    }

    func test_whatRelayReadsFromADevice_isNotADifference() {
        var later = device("Rack", host: "10.0.0.50")
        let earlier = later
        later.lastChannelSyncAt = Date()
        later.shureChannelNames = [1: "Pastor"]
        XCTAssertNil(review(setup([later], settings()), file: [earlier], settings()))
    }

    func test_aFileThatSaysNothingAboutAConnection_isNotADifference() {
        var mine = settings()
        mine.proPresenterHost = "10.0.0.20"
        mine.proPresenterProfilesData = proPresenter([("Booth", "10.0.0.21")])
        mine.resolumeProfilesData = ResolumeProfilesStore.data(
            profiles: [.init(name: "Arena", endpoint: .init(host: "10.0.0.30"))], selectedProfileID: nil)
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Booth", "10.0.0.40")])
        XCTAssertNil(review(setup([], mine), file: nil, settings()))
    }

    func test_aFileWithNoDevices_neverRemovesThisMacsDevices() throws {
        var file = settings()
        file.oscEnabled = true
        let rack = device("Rack", host: "10.0.0.50")
        let asked = try XCTUnwrap(review(setup([rack], settings()), file: [], file))
        XCTAssertEqual(asked.result(of: .replace).devices.devices, [rack])
        XCTAssertFalse(asked.changes(for: .replace).devices.contains { $0.action == .remove })
    }

    // MARK: Devices

    func test_replaceListsWhatItRemovesFirst_andRemovesIt() throws {
        let kept = device("FOH", host: "10.0.0.20"), lost = device("Lobby", host: "10.0.0.60")
        let new = device("Stage Left", host: "10.0.0.41")
        let asked = try XCTUnwrap(review(setup([kept, lost], settings()), file: [kept, new], settings()))
        let changes = asked.changes(for: .replace)
        XCTAssertEqual(changes.devices.map(\.action), [.remove, .add])
        XCTAssertEqual(changes.devices.map(\.title), ["Lobby", "Stage Left"])
        XCTAssertEqual(changes.removedCount, 1)
        XCTAssertEqual(asked.result(of: .replace).devices.devices.map(\.name), ["FOH", "Stage Left"])
    }

    func test_mergeAddsAndUpdates_butRemovesNothing() throws {
        let local = device("DiGiCo", host: "10.0.0.20"), only = device("Lobby", host: "10.0.0.60")
        let asked = try XCTUnwrap(review(
            setup([local, only], settings()),
            file: [device("FOH console", host: "10.0.0.20"), device("Stage Left", host: "10.0.0.41")], settings()))
        let changes = asked.changes(for: .merge)
        XCTAssertEqual(changes.devices.map(\.action), [.update, .add, .keep])
        XCTAssertEqual(changes.devices[0].details, ["Name: DiGiCo → FOH console"])
        XCTAssertEqual(changes.removedCount, 0)
        let result = asked.result(of: .merge).devices.devices
        XCTAssertEqual(result.map(\.name), ["FOH console", "Lobby", "Stage Left"])
        XCTAssertEqual(result.first?.id, local.id, "Tiles on this Mac point at this ID")
    }

    func test_mergeKeepsThisMacsAddress_whenTheSameDeviceMoved() throws {
        let moved = device("Rack", host: "10.0.0.60")
        var old = moved
        old.host = "10.0.0.99"
        let asked = try XCTUnwrap(review(setup([moved], settings()), file: [old], settings()))
        XCTAssertEqual(asked.result(of: .merge).devices.devices, [moved], "Not a second device with the same ID")
        let row = try XCTUnwrap(asked.changes(for: .merge).devices.first)
        XCTAssertEqual(row.action, .keep)
        XCTAssertTrue(row.details.joined().contains("10.0.0.99"), "\(row.details)")
        XCTAssertEqual(asked.changes(for: .replace).devices.first?.details,
                       ["Address: 10.0.0.60:2202 → 10.0.0.99:2202"])
    }

    func test_everyDeviceSettingThatChangesIsMentioned_andPasswordsAreNotShown() throws {
        let mine = device("dLive", host: "10.0.0.70")
        var file = mine
        file.isEnabled = false
        file.consoleTLSPassword = "hunter2"
        file.consoleChannelAssignments = ["Pastor": 4]
        let asked = try XCTUnwrap(review(setup([mine], settings()), file: [file], settings()))
        let text = asked.changes(for: .replace).devices.flatMap(\.details).joined(separator: "\n")
        XCTAssertTrue(text.contains("On → Off"), text)
        XCTAssertTrue(text.contains("Password"), text)
        XCTAssertTrue(text.contains("Channel assignments"), text)
        XCTAssertFalse(text.contains("hunter2"), text)
    }

    // MARK: Connections

    func test_mergeKeepsConnectionsAlreadySetUp_andSaysWhatTheFileHad() throws {
        var mine = settings(), file = settings()
        mine.oscEnabled = true
        mine.proPresenterHost = "10.0.0.30"
        file.proPresenterHost = "10.0.0.99"
        file.proPresenterPassword = "hunter2"
        let asked = try XCTUnwrap(review(setup([], mine), file: nil, file))
        let result = asked.result(of: .merge).settings
        XCTAssertTrue(result.oscEnabled)
        XCTAssertEqual(result.proPresenterHost, "10.0.0.30")
        XCTAssertEqual(result.proPresenterPassword, "", "Empty leaves this Mac's password alone")
        let changes = asked.changes(for: .merge)
        XCTAssertEqual(Set(changes.connections.map(\.action)), [.keep])
        XCTAssertTrue(changes.connections.flatMap(\.details).joined().contains("10.0.0.99"))
        XCTAssertFalse(changes.hasChanges)

        let replaced = asked.changes(for: .replace)
        XCTAssertTrue(replaced.connections.contains { $0.details.contains("On, port 8000 → Off") })
        XCTAssertTrue(replaced.connections.contains { $0.details.contains("Address: 10.0.0.30:1025 → 10.0.0.99:1025") })
        XCTAssertFalse(replaced.connections.flatMap(\.details).joined().contains("hunter2"))
    }

    func test_mergeFillsInConnectionsThisMacDoesNotHave() throws {
        var file = settings()
        file.oscEnabled = true
        file.oscPort = 9000
        file.proPresenterHost = "10.0.0.99"
        file.proPresenterProfilesData = proPresenter([("Booth", "10.0.0.21")])
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Stage", "10.0.0.15")])
        let asked = try XCTUnwrap(review(setup([], settings()), file: nil, file))
        let result = asked.result(of: .merge).settings
        XCTAssertTrue(result.oscEnabled)
        XCTAssertEqual(result.oscPort, 9000)
        XCTAssertEqual(result.proPresenterHost, "10.0.0.99")
        XCTAssertEqual(CompanionProfilesStore.profiles(in: result.companionProfilesData)?.map(\.name), ["Stage"])
        XCTAssertEqual(Set(asked.changes(for: .merge).connections.map(\.title)), ["OSC", "ProPresenter", "Booth", "Stage"])
    }

    func test_mergeAddsSavedConnections_besideTheOnesHere() throws {
        var mine = settings(), file = settings()
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Booth", "10.0.0.15")])
        var same = companion("Other name", "10.0.0.15")
        same.watchedValues = [try XCTUnwrap(CompanionVariable(userInput: "$(atem:pgm1_input)"))]
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [same, companion("Stage", "10.0.0.16")])
        let asked = try XCTUnwrap(review(setup([], mine), file: nil, file))
        let merged = try XCTUnwrap(CompanionProfilesStore.profiles(in: asked.result(of: .merge).settings.companionProfilesData))
        XCTAssertEqual(merged.map(\.name), ["Booth", "Stage"])
        XCTAssertEqual(merged[0].watchedValues, same.watchedValues, "The file's tiles show these values")
        let replaced = CompanionProfilesStore.profiles(in: asked.result(of: .replace).settings.companionProfilesData)
        XCTAssertEqual(replaced?.map(\.name), ["Other name", "Stage"])
    }

    func test_mergeNeverChangesWhichProPresenterThisMacUses() {
        var mine = settings(), file = settings()
        mine.proPresenterHost = "10.0.0.30"
        file.proPresenterProfilesData = proPresenter([("Booth", "10.0.0.21")])
        file.proPresenterActiveProfileID = UUID().uuidString
        let asked = review(setup([], mine), file: nil, file)
        XCTAssertNil(asked?.result(of: .merge).settings.proPresenterActiveProfileID)
    }

    // MARK: Tiles keep finding their devices

    func test_importedTilesPointAtThisMacsCopyOfADevice() {
        let local = device("Rack", host: "10.0.0.50"), remote = device("Rack", host: "10.0.0.50")
        let booth = companion("Booth", "10.0.0.15"), boothThere = companion("Booth", "10.0.0.15")
        var mine = settings(), file = settings()
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [booth])
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [boothThere])
        let (aligned, ids) = ImportedSetup(devices: snapshot([remote]), settings: file)
            .aligned(to: setup([local], mine))
        XCTAssertEqual(ids.rewritten([remote.id, boothThere.id]), [local.id, booth.id])
        XCTAssertEqual(ids.rewritten("shure|\(remote.id.uuidString.lowercased())|1"),
                       "shure|\(local.id.uuidString.lowercased())|1")
        XCTAssertEqual(aligned.devices?.devices.map(\.id), [local.id])
    }

    func test_anImportedTabsTilesFollow() {
        let local = device("Rack", host: "10.0.0.50"), remote = device("Rack", host: "10.0.0.50")
        let module = DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: remote.id)), order: 0)
        let tile = DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
        let tab = DashboardTab(name: "Audio", tiles: [tile])
        let (_, ids) = ImportedSetup(devices: snapshot([remote]), settings: nil).aligned(to: setup([local], settings()))
        let opened = ids.rewritten(tab)
        XCTAssertEqual(opened.tiles.first?.modules?.first?.kind,
                       .consoleMeters(ConsoleMetersModuleModel(deviceID: local.id)))
        XCTAssertEqual(opened.id, tab.id)
        XCTAssertEqual(opened.tiles.first?.id, tile.id)
    }

    func test_aLinkedComputersTab_changesOnlyTheConnectionsItSends() throws {
        var mine = settings()
        mine.oscEnabled = true
        let payload = LANSharedTabPayload(shareId: "1", tabName: "Booth", exportedTabJSON: Data(), schemaVersion: 1, hash: "")
        let bundle = LANSharedTabImportBundle(
            payload: payload, externalDevicesJSON: nil, proPresenterSettingsJSON: nil, resolumeSettingsJSON: nil,
            companionSettingsJSON: CompanionProfilesStore.data(profiles: [companion("Stage", "10.0.0.15")]),
            planningCenterServiceJSON: nil)
        let sent = LANSharedTabsService.importedSettings(from: bundle, over: mine)
        let asked = try XCTUnwrap(ImportReview(
            source: .linkedComputer(name: "Booth Mac"), current: setup([], mine),
            incoming: ImportedSetup(devices: nil, settings: sent)))
        XCTAssertEqual(asked.changes(for: .replace).connections.map(\.title), ["Stage"])
        XCTAssertTrue(asked.result(of: .replace).settings.oscEnabled)
    }

    func test_aSharedIDWinsOverASharedAddress() {
        let a = device("A", host: "10.0.0.2"), b = device("B", host: "10.0.0.1")
        var aThere = a
        aThere.host = "10.0.0.1"
        let (_, ids) = ImportedSetup(devices: snapshot([aThere]), settings: nil).aligned(to: setup([a, b], settings()))
        XCTAssertEqual(ids.rewritten([a.id]), [a.id])
    }

    func test_swappedIDsAreRewrittenOnce() {
        let one = UUID(), two = UUID(), three = UUID()
        XCTAssertEqual(ImportedIDs(map: [one: two, two: three]).rewritten([one, two]), [two, three])
    }

    // MARK: Helpers

    private func review(
        _ mine: RelaySetup, file devices: [ExternalDeviceConfig]?, _ settings: DashboardSettingsSnapshot
    ) -> ImportReview? {
        let imported = ImportedSetup(devices: devices.map(snapshot), settings: settings)
        return ImportReview(source: .file(name: "Sunday"), current: mine, incoming: imported.aligned(to: mine).setup)
    }

    private func setup(_ devices: [ExternalDeviceConfig], _ settings: DashboardSettingsSnapshot) -> RelaySetup {
        RelaySetup(devices: snapshot(devices), settings: settings)
    }

    private func snapshot(_ devices: [ExternalDeviceConfig]) -> ExternalDevicesStore.Snapshot {
        .init(devices: devices, shureSelectedChannel: nil)
    }

    private func device(_ name: String, host: String) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: .shureWireless, host: host, port: 2202)
    }

    private func companion(_ name: String, _ host: String) -> CompanionProfile {
        CompanionProfile(name: name, endpoint: CompanionEndpoint(host: host))
    }

    private func proPresenter(_ saved: [(String, String)]) -> Data? {
        try? JSONEncoder().encode(saved.map {
            ProPresenterConnectionProfile(id: UUID(), name: $0.0, host: $0.1, port: 1025, transportRaw: "auto", password: "")
        })
    }

    private func settings() -> DashboardSettingsSnapshot {
        DashboardSettingsSnapshot(
            oscEnabled: false, oscPort: 8000, midiEnabled: false, midiSourceId: -1,
            proPresenterHost: "", proPresenterPort: 1025, proPresenterPassword: "", proPresenterTransport: "auto",
            proPresenterPollInterval: 0.5, proPresenterProfilesData: nil, proPresenterActiveProfileID: nil,
            resolumeProfilesData: nil, ndiPreferredInterfaceID: nil, ndiAllowAutoFallback: nil,
            x32DeviceSettingsByKey: nil
        )
    }
}
