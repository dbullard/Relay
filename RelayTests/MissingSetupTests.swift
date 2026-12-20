import XCTest
@testable import Relay

/// Opening a dashboard asks only when it uses a device or connection this Mac doesn't have, and
/// never changes what this Mac has.
@MainActor
final class MissingSetupTests: XCTestCase {

    // MARK: When it doesn't ask

    func test_everythingIsHere_asksNothing() {
        let rack = shure("Rack")
        let missing = find(mine: [rack], file: [rack], tiles: [meters(rack.id), shureTile(rack.id)])
        XCTAssertTrue(missing.isEmpty)
        XCTAssertTrue(missing.moves.isEmpty)
    }

    func test_devicesTheDashboardDoesNotUse_areNotOffered() {
        let used = console("FOH"), file = [used] + (1...12).map { shure("Rack \($0)", host: "10.0.1.\($0)") }
        XCTAssertEqual(titles(find(mine: [], file: file, tiles: [meters(used.id)])), ["FOH"])
        XCTAssertTrue(find(mine: [used], file: file, tiles: [meters(used.id)]).isEmpty)
    }

    func test_anOlderFile_neverOffersToUndoARenameOrAnAddition() {
        var renamed = shure("Rack")
        let old = renamed
        renamed.name = "Stage Left"
        renamed.notes = "New notes"
        let missing = find(mine: [renamed, shure("New", host: "10.0.0.9")], file: [old], tiles: [shureTile(old.id)])
        XCTAssertTrue(missing.isEmpty)
        XCTAssertTrue(missing.moves.isEmpty)
    }

    func test_settingsTheDashboardDoesNotUse_areNotOffered() {
        var file = settings()
        file.oscEnabled = true
        file.midiEnabled = true
        file.proPresenterHost = "10.0.0.30"
        file.ndiPreferredInterfaceID = "en9"
        file.ndiAllowAutoFallback = false
        file.resolumeProfilesData = resolume([("Arena", "10.0.0.31", UUID())])
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [companion("Booth")])
        XCTAssertTrue(find(mine: [], file: [], fileSettings: file, tiles: [.init(kind: .time, order: 0)]).isEmpty)
    }

    // MARK: Tiles that choose a device

    func test_tilesThatChooseADevice() {
        let rack = shure("Rack"), foh = console("FOH"), sennheiser = device("EW-DX", .sennheiserWireless)
        let klang = device("KLANG", .klangProcessor)
        var sennheiserConfig = SennheiserWirelessModuleConfig()
        sennheiserConfig.externalDeviceID = sennheiser.id
        var overview = ShureOverviewModuleConfig()
        overview.deviceScope = .selectedDevices
        overview.selectedDeviceIDs = [rack.id]
        let cases: [(String, DashboardModuleModel, ExternalDeviceConfig)] = [
            ("Shure", shureTile(rack.id), rack),
            ("Sennheiser", .init(kind: .sennheiserWireless, order: 0, sennheiserConfig: sennheiserConfig), sennheiser),
            ("Overview", .init(kind: .shureOverview, order: 0, shureOverviewConfig: overview), rack),
            ("Meters", meters(foh.id), foh),
            ("KLANG Cue", .init(kind: .klangCue(KLANGCueModuleModel(deviceID: klang.id)), order: 0), klang),
            ("Button", button(.klang(KLANGActionConfig(deviceId: klang.id))), klang),
        ]
        for (name, module, used) in cases {
            XCTAssertEqual(titles(find(mine: [], file: [rack, foh, sennheiser, klang], tiles: [module])), [used.name], name)
        }
    }

    func test_aReceiverChosenForTheWholeTile() {
        let rack = shure("Rack")
        var tile = DashboardTileModel(id: UUID(), kind: .empty, modules: [.init(kind: .shureWireless, order: 0)], offset: .zero)
        tile.shureSelectedChannel = .init(deviceID: rack.id, channelIndex: 1)
        XCTAssertEqual(titles(find(mine: [], file: [rack], tabs: [DashboardTab(name: "A", tiles: [tile])])), ["Rack"])
        tile.modules = [.init(kind: .time, order: 0)]
        XCTAssertTrue(find(mine: [], file: [rack], tabs: [DashboardTab(name: "A", tiles: [tile])]).isEmpty,
                      "The tile doesn't show a receiver any more")
    }

    // MARK: Tiles that use every device, or the only one

    func test_anOverviewOfEveryReceiver() {
        var off = shure("Spare", host: "10.0.0.6")
        off.isEnabled = false
        let rack = shure("Rack"), other = shure("Other", host: "10.0.0.5"), foh = console("FOH")
        let overview = DashboardModuleModel(kind: .shureOverview, order: 0, shureOverviewConfig: ShureOverviewModuleConfig())
        let file = [rack, other, off, foh]
        XCTAssertEqual(titles(find(mine: [rack], file: file, tiles: [overview])), ["Other"])
        XCTAssertTrue(find(mine: [rack], file: file, tiles: [overview], deletedHere: [other.id]).isEmpty,
                      "Deleted on this Mac on purpose")
        XCTAssertEqual(titles(find(mine: [rack], file: file, tiles: [overview, shureTile(other.id)], deletedHere: [other.id])),
                       ["Other"], "A tile chose it")
    }

    func test_tilesThatUseTheOnlyDevice() {
        let foh = console("FOH", model: "Behringer_X32"), klang = device("KLANG", .klangProcessor)
        XCTAssertEqual(titles(find(mine: [], file: [foh], tiles: [meters(nil)])), ["FOH"])
        XCTAssertTrue(find(mine: [console("Mine", model: "Behringer_X32", host: "10.0.0.8")], file: [foh], tiles: [meters(nil)]).isEmpty,
                      "This Mac's own console shows instead")
        XCTAssertEqual(titles(find(mine: [], file: [klang], tiles: [.init(kind: .klangCue(KLANGCueModuleModel()), order: 0)])), ["KLANG"])
        XCTAssertEqual(titles(find(mine: [], file: [klang], tiles: [button(.klang(KLANGActionConfig()))])), ["KLANG"])
        XCTAssertEqual(titles(find(mine: [], file: [foh, shure("Rack")], tiles: [text("{console:3}")])), ["FOH"])
        XCTAssertEqual(titles(find(mine: [], file: [foh, shure("Rack")], tiles: [text("{mic:3}")])), ["Rack"])
    }

    // MARK: Text and values that name a device

    func test_textThatNamesADevice() {
        let file = [shure("Stage Left"), console("FOH", host: "10.0.0.5"), console("FOH Wing", host: "10.0.0.6")]
        let cases = [
            ("{Stage Left:1}", "Stage Left"), ("#{stage_left_ch_1_battery}", "Stage Left"),
            ("#stage_left_pastor_rf", "Stage Left"), ("#{integration_stage_left_online}", "Stage Left"),
            ("{mic:stage_left:1}", "Stage Left"), ("{FOH › Aux Outputs:1}", "FOH"), ("{console:foh:2}", "FOH"),
            ("#{console_foh_input_4_name}", "FOH"), ("#{console_foh_wing_input_4_name}", "FOH Wing"),
        ]
        for (content, name) in cases {
            XCTAssertEqual(titles(find(mine: [], file: file, tiles: [text(content)])), [name], content)
        }
        XCTAssertTrue(find(mine: [], file: file, tiles: [text("Stage Left and FOH at 9:30 {clock}")]).isEmpty)
        XCTAssertTrue(find(mine: [shure("Stage Left", host: "10.0.0.77")], file: file, tiles: [text("{Stage Left:1}")]).isEmpty,
                      "This Mac has a device by that name")
    }

    func test_anAutomationThatWatchesADevicesValue() {
        var graph = DashboardGraph()
        let step = addStep("trigger.value", to: &graph)
        var config = DashboardGraph.ValueTriggerConfig()
        config.token = "#{integration_stage_left_online}"
        graph.valueTriggerConfigByNodeId[step] = config
        XCTAssertEqual(titles(find(mine: [], file: [shure("Stage Left"), shure("Other", host: "10.0.0.5")], graph: graph)), ["Stage Left"])
    }

    // MARK: Automations

    func test_automationsThatChooseADevice() {
        let rack = shure("Rack"), foh = console("FOH"), klang = device("KLANG", .klangProcessor)
        let file = [rack, foh, klang, shure("Unused", host: "10.0.0.99")]
        func check(_ name: String, _ used: ExternalDeviceConfig, _ build: (inout DashboardGraph) -> Void) {
            var graph = DashboardGraph()
            build(&graph)
            XCTAssertEqual(titles(find(mine: [], file: file, graph: graph)), [used.name], name)
        }
        check("Console", foh) { $0.consoleDeviceIdByNodeId[addStep("destination.console", to: &$0)] = foh.id }
        check("Old console", foh) {
            $0.moduleGroupNodeInstances.append(.init(id: DashboardSetupUse.oldStepID(for: foh.id), groupKey: "destination.console"))
        }
        check("Wireless trigger", rack) {
            var config = DashboardGraph.WirelessTriggerConfig()
            config.deviceID = rack.id
            $0.shureTriggerConfigByNodeId[addStep("trigger.shure", to: &$0)] = config
        }
        check("Wireless names", rack) {
            $0.wirelessLabelSourceConfigByNodeId[addStep("source.wireless", to: &$0)] = .init(deviceId: rack.id)
        }
        check("KLANG", klang) { $0.klangActionConfigByNodeId[addStep("action.klang", to: &$0)] = KLANGActionConfig(deviceId: klang.id) }
        check("The only KLANG", klang) { $0.klangActionConfigByNodeId[addStep("action.klang", to: &$0)] = KLANGActionConfig() }
        check("Every console", foh) { _ = addStep("action.sendAllConsoles", to: &$0) }
    }

    func test_aTabsOwnAutomation() {
        let foh = console("FOH")
        var graph = DashboardGraph()
        graph.consoleDeviceIdByNodeId[addStep("destination.console", to: &graph)] = foh.id
        var tab = DashboardTab(name: "A", tiles: [])
        tab.graph = graph
        XCTAssertEqual(titles(find(mine: [], file: [foh], tabs: [tab])), ["FOH"])
    }

    func test_receiversAConsolesBatteryNamesComeFrom() {
        var foh = console("FOH")
        let rack = shure("Rack"), unused = shure("Unused", host: "10.0.0.99")
        foh.notes = rack.id.uuidString // Stands in for a link: any field that holds the ID counts.
        XCTAssertEqual(Set(titles(find(mine: [], file: [foh, rack, unused], tiles: [meters(foh.id)]))), ["FOH", "Rack"])
    }

    // MARK: Connections

    func test_proPresenter() {
        let booth = UUID(), stage = UUID()
        var file = settings()
        file.proPresenterHost = "10.0.0.30"
        file.proPresenterProfilesData = proPresenter([("Booth", "10.0.0.31", booth), ("Stage", "10.0.0.32", stage)])
        func tile(_ id: UUID?) -> DashboardModuleModel {
            var config = ProPresenterModuleConfig()
            config.connectionProfileID = id
            return .init(kind: .proPresenter, order: 0, proPresenterConfig: config)
        }
        XCTAssertEqual(titles(find(fileSettings: file, tiles: [tile(stage)])), ["Stage"])

        let main = find(fileSettings: file, tiles: [tile(nil)])
        XCTAssertEqual(titles(main), ["ProPresenter"])
        XCTAssertEqual(main.added(to: setup([])).settings.proPresenterHost, "10.0.0.30")

        file.proPresenterActiveProfileID = booth.uuidString
        let active = find(fileSettings: file, tiles: [tile(nil)])
        XCTAssertEqual(titles(active), ["Booth"])
        XCTAssertEqual(active.added(to: setup([])).settings.proPresenterActiveProfileID, booth.uuidString)

        var mine = settings()
        mine.proPresenterHost = "10.0.0.40"
        XCTAssertTrue(find(mySettings: mine, fileSettings: file, tiles: [tile(nil)]).isEmpty, "This Mac's own one is used")
        let added = find(mySettings: mine, fileSettings: file, tiles: [tile(stage)]).added(to: setup([], mine)).settings
        XCTAssertEqual(added.proPresenterHost, "10.0.0.40")
        XCTAssertNil(added.proPresenterActiveProfileID, "Adding one never changes which this Mac uses")

        var graph = DashboardGraph()
        graph.proPresenterTriggerActionConfigByNodeId[addStep("action.proPresenterTrigger", to: &graph)] = .init(profileId: stage)
        XCTAssertEqual(titles(find(fileSettings: file, graph: graph)), ["Stage"])
    }

    func test_resolume() {
        let arena = UUID(), other = UUID()
        var file = settings(), mine = settings()
        file.resolumeProfilesData = resolume([("Arena", "10.0.0.31", arena), ("Other", "10.0.0.32", other)])
        mine.resolumeProfilesData = resolume([("Mine", "10.0.0.33", UUID())])
        func tile(_ id: UUID?) -> DashboardModuleModel {
            var model = ResolumeModuleModel()
            model.profileID = id
            return .init(kind: .resolume(model), order: 0)
        }
        XCTAssertEqual(titles(find(fileSettings: file, tiles: [tile(other)])), ["Other"])
        XCTAssertEqual(titles(find(fileSettings: file, tiles: [tile(nil)])), ["Arena"], "The first one is the default")
        XCTAssertTrue(find(mySettings: mine, fileSettings: file, tiles: [tile(nil)]).isEmpty)
        let added = find(mySettings: mine, fileSettings: file, tiles: [tile(other)]).added(to: setup([], mine)).settings
        XCTAssertEqual(ResolumeProfilesStore.saved(in: added.resolumeProfilesData)?.profiles.map(\.name), ["Mine", "Other"])
    }

    func test_companion() throws {
        var booth = companion("Booth"), file = settings(), mine = settings()
        let variable = try XCTUnwrap(CompanionVariable(userInput: "$(atem:pgm1_input)"))
        let unused = try XCTUnwrap(CompanionVariable(userInput: "$(atem:pvw1_input)"))
        booth.watchedValues = [variable, unused]
        file.companionProfilesData = CompanionProfilesStore.data(profiles: [booth])
        let press = button(.companion(CompanionActionConfig(profileId: booth.id)))
        let pressOnly = button(.companion(CompanionActionConfig()))
        let shows = text("#{companion_atem_pgm1_input}")
        for module in [press, pressOnly, shows] {
            XCTAssertEqual(titles(find(fileSettings: file, tiles: [module])), ["Booth"])
        }

        var same = booth
        same.watchedValues = []
        mine.companionProfilesData = CompanionProfilesStore.data(profiles: [same])
        XCTAssertTrue(find(mySettings: mine, fileSettings: file, tiles: [press, pressOnly]).isEmpty)
        let values = find(mySettings: mine, fileSettings: file, tiles: [shows])
        XCTAssertEqual(titles(values), ["1 value from Booth"])
        let added = CompanionProfilesStore.profiles(in: values.added(to: setup([], mine)).settings.companionProfilesData)
        XCTAssertEqual(added?.map(\.watchedValues), [[variable]])
    }

    func test_receivingOSCAndMIDI() {
        var file = settings(), graph = DashboardGraph()
        file.oscEnabled = true
        file.oscPort = 9000
        file.midiEnabled = true
        file.midiSourceId = 12
        _ = addStep("trigger.oscReceive", to: &graph)
        _ = addStep("trigger.midiReceive", to: &graph)
        let missing = find(fileSettings: file, graph: graph)
        XCTAssertEqual(titles(missing), ["OSC receiving", "MIDI receiving"])
        let added = missing.added(to: setup([])).settings
        XCTAssertEqual([added.oscPort, added.midiSourceId], [9000, -1])
        XCTAssertTrue(added.oscEnabled && added.midiEnabled)

        var mine = settings()
        mine.oscEnabled = true
        mine.midiEnabled = true
        XCTAssertTrue(find(mySettings: mine, fileSettings: file, graph: graph).isEmpty)
    }

    // MARK: Adding

    func test_addingChangesNothingThisMacHas() throws {
        var mine = settings(), file = settings()
        mine.proPresenterHost = "10.0.0.40"
        file.proPresenterHost = "10.0.0.41"
        file.x32DeviceSettingsByKey = [
            "audioConsole|10.0.0.5|10023": .init(syncMap: [1: "theirs"]), "audioConsole|10.0.0.6|10023": .init(syncMap: [1: "new"]),
        ]
        mine.x32DeviceSettingsByKey = ["audioConsole|10.0.0.5|10023": .init(syncMap: [1: "mine"])]
        let own = console("Own", host: "10.0.0.5"), new = console("New", host: "10.0.0.6")
        var theirs = own
        theirs.name = "Their name"
        theirs.isEnabled = false
        let key = "\(ExternalDeviceKind.audioConsole.rawValue)|10.0.0.6|10023"
        file.x32DeviceSettingsByKey?[key] = .init(syncMap: [1: "new"])

        let before = setup([own], mine)
        let after = find(mine: [own], mySettings: mine, file: [theirs, new], fileSettings: file, tiles: [meters(own.id), meters(new.id)])
            .added(to: before)
        XCTAssertEqual(after.devices.devices, [own, new])
        XCTAssertEqual(after.settings.proPresenterHost, "10.0.0.40")
        XCTAssertEqual(after.settings.x32DeviceSettingsByKey?["audioConsole|10.0.0.5|10023"]?.syncMap, [1: "mine"])
        XCTAssertEqual(after.settings.x32DeviceSettingsByKey?[key]?.syncMap, [1: "new"])
    }

    func test_waitingKeepsTheDeviceInTheFile_untilItIsNotUsed() {
        let rack = shure("Rack"), mine = shure("Mine", host: "10.0.0.9")
        // What a save writes: this Mac's setup plus what's still missing.
        let saved = find(mine: [mine], file: [rack], tiles: [shureTile(rack.id)]).added(to: setup([mine]))
        XCTAssertEqual(saved.devices.devices, [mine, rack])
        XCTAssertEqual(titles(find(mine: [mine], file: saved.devices.devices, tiles: [shureTile(rack.id)])), ["Rack"],
                       "It's offered again next time")
        XCTAssertEqual(find(mine: [mine], file: [rack], tiles: []).added(to: setup([mine])).devices.devices, [mine])
    }

    // MARK: Different addresses

    func test_aMovedDevice_keepsThisMacsAddressUnlessSwitched() {
        let mine = shure("Rack", host: "10.0.0.60")
        var old = mine
        old.host = "10.0.0.99"
        old.name = "Old name"
        let missing = find(mine: [mine], file: [old], tiles: [shureTile(mine.id)])
        XCTAssertTrue(missing.isEmpty)
        XCTAssertEqual(missing.moves.map { [$0.title, $0.here, $0.there] }, [["Rack", "10.0.0.60", "10.0.0.99"]])
        XCTAssertEqual(missing.added(to: setup([mine])).devices.devices, [mine])
        let switched = missing.added(to: setup([mine]), switching: [mine.id]).devices.devices
        XCTAssertEqual(switched.map(\.host), ["10.0.0.99"])
        XCTAssertEqual(switched.map(\.name), ["Rack"])
        XCTAssertTrue(find(mine: [mine], file: [old], tiles: []).moves.isEmpty, "Not used, so not mentioned")
    }

    func test_aMovedConnection() {
        let id = UUID()
        var mine = settings(), file = settings()
        mine.resolumeProfilesData = resolume([("Arena", "10.0.0.31", id)])
        file.resolumeProfilesData = resolume([("Arena", "10.0.0.32", id)])
        var model = ResolumeModuleModel()
        model.profileID = id
        let missing = find(mySettings: mine, fileSettings: file, tiles: [.init(kind: .resolume(model), order: 0)])
        XCTAssertEqual(missing.moves.map(\.there), ["10.0.0.32"])
        let after = missing.added(to: setup([], mine), switching: [id]).settings
        XCTAssertEqual(ResolumeProfilesStore.saved(in: after.resolumeProfilesData)?.profiles.map(\.host), ["10.0.0.32"])
    }

    func test_aLinkedComputersTab_offersOnlyWhatTheTabUses() {
        let rack = shure("Rack")
        var mine = settings()
        mine.oscEnabled = true
        let payload = LANSharedTabPayload(shareId: "1", tabName: "Booth", exportedTabJSON: Data(), schemaVersion: 1, hash: "")
        let booth = companion("Booth")
        let bundle = LANSharedTabImportBundle(
            payload: payload, externalDevicesJSON: nil, proPresenterSettingsJSON: nil, resolumeSettingsJSON: nil,
            companionSettingsJSON: CompanionProfilesStore.data(profiles: [booth]), planningCenterServiceJSON: nil)
        let sent = LANSharedTabsService.importedSettings(from: bundle, over: mine)
        XCTAssertTrue(find(mySettings: mine, file: [rack], fileSettings: sent, tiles: [text("Hi")]).isEmpty)
        let missing = find(mySettings: mine, file: [rack], fileSettings: sent,
                           tiles: [button(.companion(CompanionActionConfig(profileId: booth.id)))])
        XCTAssertEqual(titles(missing), ["Booth"])
        XCTAssertTrue(missing.added(to: setup([], mine)).settings.oscEnabled)
    }

    func test_deletedDevicesAreRemembered() throws {
        let suite = "MissingSetupTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = (0..<600).map { _ in UUID() }
        DeletedDevices.note(ids, in: defaults)
        XCTAssertEqual(DeletedDevices.ids(in: defaults), Set(ids.suffix(500)))
    }

    // MARK: Helpers

    private func find(
        mine: [ExternalDeviceConfig] = [], mySettings: DashboardSettingsSnapshot? = nil,
        file: [ExternalDeviceConfig] = [], fileSettings: DashboardSettingsSnapshot? = nil,
        tiles: [DashboardModuleModel] = [], tabs: [DashboardTab]? = nil, graph: DashboardGraph? = nil,
        deletedHere: Set<UUID> = []
    ) -> MissingSetup {
        let mine = setup(mine, mySettings ?? settings())
        let tabs = tabs ?? [DashboardTab(name: "Sunday", tiles: tiles.map {
            DashboardTileModel(id: UUID(), kind: .empty, modules: [$0], offset: .zero)
        })]
        let (incoming, ids) = ImportedSetup(devices: .init(devices: file, shureSelectedChannel: nil), settings: fileSettings ?? settings())
            .aligned(to: mine)
        return MissingSetup(
            source: .file(name: "Sunday"), incoming: incoming, mine: mine,
            usedBy: DashboardSetupUse(tabs: tabs.map(ids.rewritten), universalGraph: graph.map(ids.rewritten)),
            deletedHere: deletedHere)
    }

    private func titles(_ missing: MissingSetup) -> [String] { missing.items.map(\.title) }

    private func setup(_ devices: [ExternalDeviceConfig], _ settings: DashboardSettingsSnapshot? = nil) -> RelaySetup {
        RelaySetup(devices: .init(devices: devices, shureSelectedChannel: nil), settings: settings ?? self.settings())
    }

    private func shure(_ name: String, host: String = "10.0.0.2") -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: .shureWireless, host: host, port: 2202)
    }

    private func console(_ name: String, model: String = "Behringer_X32", host: String = "10.0.0.3") -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: name, kind: .audioConsole, host: host, port: 10023)
        device.consoleModelIdentifier = model
        return device
    }

    private func device(_ name: String, _ kind: ExternalDeviceKind) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: kind, host: "10.0.0.4", port: 4000)
    }

    private func meters(_ id: UUID?) -> DashboardModuleModel {
        .init(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: id)), order: 0)
    }

    private func shureTile(_ id: UUID) -> DashboardModuleModel {
        var config = ShureModuleConfig()
        config.selectedChannel = .init(deviceID: id, channelIndex: 1)
        return .init(kind: .shureWireless, order: 0, shureConfig: config)
    }

    private func text(_ content: String) -> DashboardModuleModel {
        .init(kind: .text(TextModuleModel(content: AttributedString(content))), order: 0)
    }

    private func button(_ action: ButtonModuleAction) -> DashboardModuleModel {
        .init(kind: .button(ButtonModuleModel(buttons: [ButtonConfig(actions: [ButtonActionEntry(action: action)])])), order: 0)
    }

    private func companion(_ name: String) -> CompanionProfile {
        CompanionProfile(name: name, endpoint: CompanionEndpoint(host: "10.0.0.15"))
    }

    private func resolume(_ saved: [(String, String, UUID)]) -> Data? {
        ResolumeProfilesStore.data(
            profiles: saved.map { .init(id: $0.2, name: $0.0, endpoint: .init(host: $0.1)) }, selectedProfileID: nil)
    }

    private func proPresenter(_ saved: [(String, String, UUID)]) -> Data? {
        try? JSONEncoder().encode(saved.map {
            ProPresenterConnectionProfile(id: $0.2, name: $0.0, host: $0.1, port: 1025, transportRaw: "auto", password: "")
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

/// Adds a step and returns the key its settings go under.
private func addStep(_ kind: String, to graph: inout DashboardGraph) -> String {
    let step = DashboardGraph.ModuleGroupNodeInstance(groupKey: kind)
    graph.moduleGroupNodeInstances.append(step)
    return step.id.uuidString
}
