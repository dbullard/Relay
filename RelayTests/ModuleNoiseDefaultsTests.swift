import XCTest
@testable import Relay

/// New modules start without debug text, invented commands or made-up readings
/// (module settings audit, 2026-12-11).
@MainActor
final class ModuleNoiseDefaultsTests: XCTestCase {

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
    }

    private func decode<T: Decodable>(_ type: T.Type, object: [String: Any]) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: object))
    }

    // MARK: - DAW Transport

    func testDAWTransportDebugLinesAreOffForNewAndUnsavedTiles() throws {
        XCTAssertFalse(DAWTransportModuleConfiguration().showDebugUI)
        XCTAssertFalse(try decode(DAWTransportModuleConfiguration.self, "{}").showDebugUI)
    }

    func testDAWTransportKeepsDebugLinesSomeoneTurnedOn() throws {
        var config = DAWTransportModuleConfiguration()
        config.showDebugUI = true
        let decoded = try JSONDecoder().decode(DAWTransportModuleConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(decoded.showDebugUI)
    }

    // MARK: - Live Transcription

    func testLiveTranscriptionDiagnosticsAreOffByDefault() throws {
        XCTAssertFalse(LiveTranscriptionModuleModel().showsDiagnostics)
        XCTAssertFalse(try decode(LiveTranscriptionModuleModel.self, "{}").showsDiagnostics)
    }

    func testLiveTranscriptionStillListensOutsideLiveModeByDefault() throws {
        // Chosen on purpose in 07dbb76 so word triggers keep firing while editing.
        XCTAssertTrue(LiveTranscriptionModuleModel().listensOutsideLiveMode)
    }

    // MARK: - Button

    func testANewButtonHasNoCommand() throws {
        XCTAssertEqual(ButtonConfig().actions, [])
        let module = ButtonModuleModel()
        XCTAssertEqual(module.buttons.count, 1)
        XCTAssertEqual(module.buttons.first?.actions, [])
    }

    func testAButtonSavedWithoutAnyCommandLoadsWithNone() throws {
        var object = try jsonObject(ButtonConfig(title: "Go"))
        object.removeValue(forKey: "actions")
        object.removeValue(forKey: "action")
        let decoded = try decode(ButtonConfig.self, object: object)
        XCTAssertEqual(decoded.title, "Go")
        XCTAssertEqual(decoded.actions, [], "a missing command must not become Clear SPL Meters")
    }

    func testALegacySingleCommandButtonKeepsItsCommand() throws {
        let entry = ButtonActionEntry(action: .internalCommand(.selectNextTab))
        var object = try jsonObject(ButtonConfig(actions: [entry]))
        let actions = try XCTUnwrap(object["actions"] as? [[String: Any]])
        object["action"] = actions[0]["action"]
        object.removeValue(forKey: "actions")
        let decoded = try decode(ButtonConfig.self, object: object)
        XCTAssertEqual(decoded.actions.map(\.action), [.internalCommand(.selectNextTab)])
    }

    func testSavedButtonCommandsSurviveASave() throws {
        let config = ButtonConfig(actions: [
            ButtonActionEntry(action: .internalCommand(.resetSpl)),
            ButtonActionEntry(action: .internalCommand(.selectFirstTab))
        ])
        let decoded = try JSONDecoder().decode(ButtonConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.actions, config.actions)
    }

    func testALegacyFlatButtonModuleWithoutACommandLoadsWithNone() throws {
        let decoded = try decode(ButtonModuleModel.self, #"{"title":"Old"}"#)
        XCTAssertEqual(decoded.buttons.map(\.title), ["Old"])
        XCTAssertEqual(decoded.buttons.first?.actions, [])
    }

    // MARK: - SPL

    func testNoReadingHasNoLimitColour() {
        let model = DbReaderModuleModel(limitColorEnabled: true, limitWarningDb: 90, limitAlertDb: 100)
        XCTAssertNil(DbReaderLimitLevel.level(for: .nan, model: model))
        XCTAssertEqual(DbReaderLimitLevel.level(for: 80, model: model), .normal)
    }

    // MARK: - Shure

    func testANewShureModuleStartsWithoutTheIPLine() {
        // The tile-level fields default to showing everything, IP:port included.
        let config = ShureModuleConfig.seeded(
            legacySelection: nil,
            showDeviceName: true, showChannelName: true, showIPPort: true,
            showFrequency: true, showBattery: true, showRFStrength: true
        )
        XCTAssertEqual(config, ShureModuleConfig.default())
        XCTAssertFalse(config.showIPPort)
    }

    func testALegacyShureTileKeepsItsDisplaySettings() {
        let selection = ExternalDevicesStore.ShureSelectedChannel(deviceID: UUID(), channelIndex: 2)
        let config = ShureModuleConfig.seeded(
            legacySelection: selection,
            showDeviceName: false, showChannelName: true, showIPPort: true,
            showFrequency: false, showBattery: true, showRFStrength: false
        )
        XCTAssertEqual(config.selectedChannel, selection)
        XCTAssertTrue(config.showIPPort)
        XCTAssertFalse(config.showDeviceName)
        XCTAssertFalse(config.showFrequency)
        XCTAssertFalse(config.showRFStrength)
    }

    // MARK: - Time

    func testOnlyModesWithATitleOfferShowTitle() {
        XCTAssertFalse(TimeModuleView.TimeDisplayMode.clock.showsTitle)
        XCTAssertTrue(TimeModuleView.TimeDisplayMode.countdown.showsTitle)
        XCTAssertTrue(TimeModuleView.TimeDisplayMode.timer.showsTitle)
    }

    // MARK: - Fitting the default tile size

    func testANewClockFillsItsModuleButSavedOnesKeepTheirSize() throws {
        XCTAssertEqual(DashboardModuleModel.newModule(kind: .time, order: 0).timeConfig?.clockFillsTile, true)
        XCTAssertFalse(try decode(TimeModuleConfig.self, "{}").clockFillsTile)
        XCTAssertFalse(TimeModuleConfig.default().clockFillsTile)
        var config = TimeModuleConfig()
        config.clockFillsTile = true
        let decoded = try JSONDecoder().decode(TimeModuleConfig.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(decoded.clockFillsTile)
    }

    func testANewDAWTransportLeavesOutItsTitleButSavedOnesKeepIt() throws {
        XCTAssertEqual(DashboardModuleModel.newModule(kind: .dawTransport, order: 0).dawTransportConfig?.showHeader, false)
        XCTAssertTrue(try decode(DAWTransportModuleConfiguration.self, "{}").showHeader)
    }
}
