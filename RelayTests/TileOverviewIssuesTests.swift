import XCTest
@testable import Relay

/// Needs Attention in the Tile Overview: which modules can't work as they're set up, the
/// fuller module details, and the search count.
final class TileOverviewIssuesTests: XCTestCase {
    private let receiverID = UUID()
    private let consoleID = UUID()
    private let processorID = UUID()
    private let profileID = UUID()

    private func device(_ id: UUID, _ name: String, _ kind: ExternalDeviceKind, model: String? = nil) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: name, kind: kind, host: "192.0.2.30", port: 9000)
        device.id = id
        device.consoleModelIdentifier = model
        return device
    }

    private var devices: [ExternalDeviceConfig] {
        [
            device(receiverID, "ULXD4Q Stage", .shureWireless),
            device(consoleID, "Main Console", .audioConsole, model: "Behringer_X32"),
            device(processorID, "KLANG Vokal", .klangProcessor),
        ]
    }

    private var lookup: TileOverviewLookup {
        TileOverviewLookup(devices: devices, proPresenterProfileNames: [profileID: "Lyrics Mac"])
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
        func meters(_ deviceID: UUID?) -> DashboardModuleModel {
            DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: deviceID)), order: 0)
        }
        func cue(_ deviceID: UUID?) -> DashboardModuleModel {
            DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: deviceID)), order: 0)
        }
        XCTAssertNil(problem(meters(consoleID)))
        XCTAssertEqual(problem(meters(UUID())), "its console was removed")
        // KLANG processors feed meters too, so the X32 and the KLANG are two candidates.
        XCTAssertEqual(problem(meters(nil)), "no console chosen")
        // With none picked and only one candidate, the module reads it, like the tile does.
        let onlyX32 = TileOverviewLookup(devices: [device(consoleID, "Main Console", .audioConsole, model: "Behringer_X32")])
        XCTAssertNil(TileOverviewIssues.problem(for: meters(nil), in: tile([meters(nil)]), lookup: onlyX32))
        XCTAssertNil(problem(cue(processorID)))
        XCTAssertEqual(problem(cue(UUID())), "its processor was removed")
        XCTAssertNil(problem(cue(nil)))
        XCTAssertEqual(problem(cue(consoleID)), "its device isn’t a KLANG processor")

        // Two candidates and none picked: the module can't choose.
        let secondConsole = device(UUID(), "Monitor Console", .audioConsole, model: "Midas_M32")
        let secondProcessor = device(UUID(), "KLANG Two", .klangProcessor)
        let crowded = TileOverviewLookup(devices: devices + [secondConsole, secondProcessor])
        XCTAssertEqual(TileOverviewIssues.problem(for: meters(nil), in: tile([meters(nil)]), lookup: crowded), "no console chosen")
        XCTAssertEqual(TileOverviewIssues.problem(for: cue(nil), in: tile([cue(nil)]), lookup: crowded), "no processor chosen")

        // A console whose model Relay can't meter (no model set, or a Yamaha) reads as unusable.
        let unmetered = device(UUID(), "Yamaha", .audioConsole)
        let withUnmetered = TileOverviewLookup(devices: devices + [unmetered])
        XCTAssertEqual(TileOverviewIssues.problem(for: meters(unmetered.id), in: tile([meters(unmetered.id)]), lookup: withUnmetered),
                       "its console can’t show meters")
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
                proPresenterProfileName: lookup.proPresenterProfileName,
                devices: lookup.devices
            )
        }
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: consoleID, firstChannel: 1, channelCount: 12)), order: 0)),
                       "Main Console · channels 1\u{2013}12")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel(deviceID: UUID())), order: 0)),
                       "Missing console · channels 1\u{2013}16")
        // None picked and two candidates (the X32 and the KLANG): nothing to name.
        XCTAssertEqual(detail(DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel()), order: 0)), "No console chosen")
        // None picked and one candidate: names the console the module reads.
        let onlyX32 = [devices[1]]
        XCTAssertEqual(TileOverviewModules.detail(
            for: DashboardModuleModel(kind: .consoleMeters(ConsoleMetersModuleModel()), order: 0),
            deviceName: { $0 == self.consoleID ? "Main Console" : nil }, devices: onlyX32
        ), "Main Console · channels 1\u{2013}16")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel()), order: 0)), "KLANG Vokal")

        XCTAssertEqual(detail(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: processorID)), order: 0)), "KLANG Vokal")
        XCTAssertEqual(detail(DashboardModuleModel(kind: .klangCue(KLANGCueModuleModel(deviceID: UUID())), order: 0)), "Missing processor")

        var pro = DashboardModuleModel(kind: .proPresenter, order: 0)
        pro.proPresenterConfig = ProPresenterModuleConfig()
        pro.proPresenterConfig?.connectionProfileID = profileID
        XCTAssertEqual(detail(pro), "Lyrics Mac")
        pro.proPresenterConfig?.connectionProfileID = UUID()
        XCTAssertEqual(detail(pro), "Missing connection")
    }

    // MARK: - Audio, transcription, NDI and roster modules

    private func audioLookup(inputs: Set<UUID>?, rosters: [DashboardRoster]? = nil) -> TileOverviewLookup {
        var lookup = TileOverviewLookup()
        lookup.audioInputIDs = inputs
        lookup.rosters = rosters
        return lookup
    }

    private func problem(_ kind: DashboardModuleKind, lookup: TileOverviewLookup) -> String? {
        let module = DashboardModuleModel(kind: kind, order: 0)
        return TileOverviewIssues.problem(for: module, in: tile([module]), lookup: lookup)
    }

    func testAudioModulesNeedAnInputThatStillExists() {
        let input = UUID()
        let known = audioLookup(inputs: [input])
        XCTAssertEqual(problem(.dbReader(DbReaderModuleModel()), lookup: known), "no input chosen")
        XCTAssertNil(problem(.dbReader(DbReaderModuleModel(inputID: input)), lookup: known))
        XCTAssertEqual(problem(.dbReader(DbReaderModuleModel(inputID: UUID())), lookup: known), "its input was removed")
        XCTAssertEqual(problem(.rta(RTAModuleModel()), lookup: known), "no input chosen")
        XCTAssertNil(problem(.rta(RTAModuleModel(additionalInputIDs: [input])), lookup: known), "an overlay alone is a source")
        XCTAssertEqual(problem(.spectrograph(SpectrogramModuleModel()), lookup: known), "no input chosen")
        XCTAssertNil(problem(.spectrograph(SpectrogramModuleModel(linkToRTA: true)), lookup: known), "linked, it reads the RTA's input")
    }

    func testAnInputIsNotCalledRemovedWhenTheInputsAreUnknown() {
        XCTAssertNil(problem(.dbReader(DbReaderModuleModel(inputID: UUID())), lookup: audioLookup(inputs: nil)))
    }

    func testLiveTranscriptionNeedsAnInputTurnedOn() {
        var model = LiveTranscriptionModuleModel()
        XCTAssertNil(problem(.liveTranscription(model), lookup: audioLookup(inputs: nil)))
        for index in model.sources.indices { model.sources[index].isEnabled = false }
        XCTAssertEqual(problem(.liveTranscription(model), lookup: audioLookup(inputs: nil)), "no input turned on")
    }

    func testNDINeedsASource() {
        var model = NDIModuleModel()
        XCTAssertEqual(problem(.ndi(model), lookup: audioLookup(inputs: nil)), "no source chosen")
        model.sourceID = "STUDIO (Camera 1)"
        XCTAssertNil(problem(.ndi(model), lookup: audioLookup(inputs: nil)))
    }

    func testRosterTeamNeedsAPeopleRoster() {
        let general = DashboardRoster(name: "Songs", kind: .general)
        let people = DashboardRoster(name: "Band", kind: .people)
        XCTAssertEqual(problem(.rosterTeamAssignments, lookup: audioLookup(inputs: nil, rosters: [general])), "no People roster")
        XCTAssertNil(problem(.rosterTeamAssignments, lookup: audioLookup(inputs: nil, rosters: [general, people])))
        XCTAssertNil(problem(.rosterTeamAssignments, lookup: audioLookup(inputs: nil)), "rosters unknown")
    }

    func testPickerNeedsARosterThatStillExists() {
        let roster = DashboardRoster(name: "Band", kind: .people)
        var noRosterTab = audioLookup(inputs: nil, rosters: [roster])
        noRosterTab.tabHasRosterColumns = false
        XCTAssertEqual(problem(.rosterPicker(RosterPickerModuleModel()), lookup: noRosterTab), "no roster chosen")
        XCTAssertNil(problem(.rosterPicker(RosterPickerModuleModel(selectedRosterID: roster.id)), lookup: noRosterTab))
        XCTAssertEqual(
            problem(.rosterPicker(RosterPickerModuleModel(selectedRosterID: UUID())), lookup: noRosterTab),
            "its roster was removed"
        )
        XCTAssertNil(
            problem(.rosterPicker(RosterPickerModuleModel(selectedRosterID: UUID(), cachedRosterColumns: [])), lookup: noRosterTab),
            "a removed roster still shows the values the module saved"
        )
    }

    func testPlanningCenterTilesNeedRelaySignedIn() {
        var signedOut = TileOverviewLookup()
        signedOut.pcoSignedIn = false
        var signedIn = TileOverviewLookup()
        signedIn.pcoSignedIn = true
        XCTAssertEqual(problem(.pcoRundown, lookup: signedOut), "not signed in to Planning Center")
        XCTAssertEqual(problem(.pcoTeamAssignments, lookup: signedOut), "not signed in to Planning Center")
        XCTAssertNil(problem(.pcoRundown, lookup: signedIn))
        XCTAssertNil(problem(.pcoTeamAssignments, lookup: TileOverviewLookup()), "sign-in unknown")

        // A Services Live page at a typed address loads without signing in.
        var module = DashboardModuleModel(kind: .pcoRundown, order: 0)
        var config = PCOModuleConfig.default()
        config.showLiveView = true
        config.liveUseCustomURL = true
        config.liveURLOverride = "https://services.planningcenteronline.com/live/123"
        module.pcoConfig = config
        XCTAssertNil(TileOverviewIssues.problem(for: module, in: tile([module]), lookup: signedOut))
    }

    func testChannelsText() {
        XCTAssertNil(TileOverviewModules.channelsText([]))
        XCTAssertEqual(TileOverviewModules.channelsText([3]), "channel 3")
        XCTAssertEqual(TileOverviewModules.channelsText([4, 2, 3]), "channels 2\u{2013}4")
        XCTAssertEqual(TileOverviewModules.channelsText([1, 5, 9]), "3 channels")
    }
}
