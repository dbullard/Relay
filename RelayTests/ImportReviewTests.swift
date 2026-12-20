import XCTest
@testable import Relay

/// "Copy Setup from a Dashboard File" must list exactly what it changes, and opening a file or
/// importing a tab must leave its tiles pointing at this Mac's devices.
@MainActor
final class ImportReviewTests: XCTestCase {

    // MARK: What the list says

    func test_aFileMatchingThisMac_changesNothing() {
        let rack = device("Shure Rack", host: "10.0.0.50")
        XCTAssertFalse(review(setup([rack], settings()), file: [rack], settings()).changes.hasChanges)
    }

    func test_theSameDeviceUnderAnotherID_isNotADifference() {
        XCTAssertFalse(review(setup([device("Rack", host: "10.0.0.50")], settings()),
                              file: [device("Rack", host: "10.0.0.50")], settings()).changes.hasChanges)
    }

    func test_whatRelayReadsFromADevice_isNotADifference() {
        var later = device("Rack", host: "10.0.0.50")
        let earlier = later
        later.lastChannelSyncAt = Date()
        later.shureChannelNames = [1: "Pastor"]
        XCTAssertFalse(review(setup([later], settings()), file: [earlier], settings()).changes.hasChanges)
    }

    func test_aFileThatSaysNothingAboutAConnection_keepsIt() {
        var mine = settings()
        mine.proPresenterHost = "10.0.0.20"
        mine.proPresenterProfilesData = proPresenter([("Booth", "10.0.0.21")])
        mine.resolumeProfilesData = ResolumeProfilesStore.data(
            profiles: [.init(name: "Arena", endpoint: .init(host: "10.0.0.30"))], selectedProfileID: nil)
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Booth", "10.0.0.40")])
        let copy = review(setup([], mine), file: nil, settings())
        XCTAssertFalse(copy.changes.hasChanges)
        XCTAssertEqual(copy.result().settings, mine)
    }

    func test_aFileWithNoDevices_neverRemovesThisMacsDevices() {
        let rack = device("Rack", host: "10.0.0.50")
        let copy = review(setup([rack], settings()), file: [], settings())
        XCTAssertEqual(copy.result().devices.devices, [rack])
        XCTAssertFalse(copy.changes.hasChanges)
    }

    func test_anotherMacsMIDIInputAndNetwork_areNotCopied() {
        var mine = settings(), file = settings()
        mine.midiSourceId = 7
        mine.ndiPreferredInterfaceID = "en0"
        file.midiSourceId = 3
        file.ndiPreferredInterfaceID = "en9"
        file.ndiAllowAutoFallback = false
        XCTAssertEqual(review(setup([], mine), file: nil, file).result().settings, mine)
    }

    func test_itListsWhatItRemovesFirst_andRemovesIt() {
        let kept = device("FOH", host: "10.0.0.20"), lost = device("Lobby", host: "10.0.0.60")
        let copy = review(setup([kept, lost], settings()), file: [kept, device("Stage Left", host: "10.0.0.41")], settings())
        XCTAssertEqual(copy.changes.devices.map(\.action), [.remove, .add])
        XCTAssertEqual(copy.changes.devices.map(\.title), ["Lobby", "Stage Left"])
        XCTAssertEqual(copy.changes.removedCount, 1)
        XCTAssertEqual(copy.result().devices.devices.map(\.name), ["FOH", "Stage Left"])
    }

    func test_everyDeviceSettingThatChangesIsMentioned_andPasswordsAreNotShown() {
        let mine = device("dLive", host: "10.0.0.70")
        var file = mine
        file.host = "10.0.0.71"
        file.isEnabled = false
        file.consoleTLSPassword = "hunter2"
        file.consoleChannelAssignments = ["Pastor": 4]
        let text = review(setup([mine], settings()), file: [file], settings()).changes.devices
            .flatMap(\.details).joined(separator: "\n")
        XCTAssertTrue(text.contains("10.0.0.70:2202 → 10.0.0.71:2202"), text)
        XCTAssertTrue(text.contains("On → Off"), text)
        XCTAssertTrue(text.contains("Password"), text)
        XCTAssertTrue(text.contains("Channel assignments"), text)
        XCTAssertFalse(text.contains("hunter2"), text)
    }

    func test_connectionsThatChangeAreListed() {
        var mine = settings(), file = settings()
        mine.oscEnabled = true
        mine.proPresenterHost = "10.0.0.30"
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Booth", "10.0.0.15")])
        file.proPresenterHost = "10.0.0.99"
        file.proPresenterPassword = "hunter2"
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Stage", "10.0.0.16")])
        let changes = review(setup([], mine), file: nil, file).changes.connections
        let text = changes.flatMap(\.details).joined(separator: "\n")
        XCTAssertTrue(text.contains("On, port 8000 → Off"), text)
        XCTAssertTrue(text.contains("Address: 10.0.0.30:1025 → 10.0.0.99:1025"), text)
        XCTAssertFalse(text.contains("hunter2"), text)
        XCTAssertEqual(changes.first.map(\.title), "Booth", "Removed connections come first")
        XCTAssertEqual(changes.last.map(\.title), "Stage")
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

    func test_anOldConsoleStepFollowsItsConsole() {
        let local = device("FOH", host: "10.0.0.20"), remote = device("FOH", host: "10.0.0.20")
        let (_, ids) = ImportedSetup(devices: snapshot([remote]), settings: nil).aligned(to: setup([local], settings()))
        XCTAssertEqual(ids.rewritten([DashboardSetupUse.oldStepID(for: remote.id)]),
                       [DashboardSetupUse.oldStepID(for: local.id)])
    }

    func test_textFollowsThisMacsNameForADevice() {
        let local = device("Left Rack", host: "10.0.0.41")
        var remote = local
        remote.name = "Stage Left"
        func opened(_ text: String, values: Set<String>) -> String {
            ImportedNames(theirs: [remote], mine: [local], valuesHere: values).rewritten([text])[0]
        }
        XCTAssertEqual(opened("On {Stage Left:1} now", values: []), "On {Left Rack:1} now")
        XCTAssertEqual(opened("{mic:stage_left:1}", values: []), "{mic:left_rack:1}")
        XCTAssertEqual(opened("#{stage_left_ch_1_battery}", values: ["left_rack_ch_1_battery"]), "#{left_rack_ch_1_battery}")
        XCTAssertEqual(opened("integration_stage_left_online", values: ["integration_left_rack_online"]),
                       "integration_left_rack_online")
    }

    func test_textThatAlreadyWorksHere_isLeftAlone() {
        let local = device("Left Rack", host: "10.0.0.41")
        var remote = local
        remote.name = "Stage Left"
        // Renaming a device doesn't rename the values made from it.
        let here: Set<String> = ["stage_left_ch_1_battery", "left_rack_ch_1_battery"]
        let names = ImportedNames(theirs: [remote], mine: [local], valuesHere: here)
        XCTAssertEqual(names.rewritten(["#{stage_left_ch_1_battery}"]), ["#{stage_left_ch_1_battery}"])
        XCTAssertEqual(names.rewritten(["#{stage_left_ch_2_battery}"]), ["#{stage_left_ch_2_battery}"], "No such value here")
        // Another device here has that name, so the text finds one.
        let other = device("Stage Left", host: "10.0.0.50")
        let taken = ImportedNames(theirs: [remote], mine: [local, other], valuesHere: [])
        XCTAssertEqual(taken.rewritten(["{Stage Left:1}"]), ["{Stage Left:1}"])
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
    ) -> ImportReview {
        let imported = ImportedSetup(devices: devices.map(snapshot), settings: settings)
        return ImportReview(fileName: "Sunday", current: mine, incoming: imported.aligned(to: mine).setup)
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
