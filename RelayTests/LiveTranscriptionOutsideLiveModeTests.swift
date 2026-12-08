import XCTest
@testable import Relay

/// A Live Transcription tile keeps listening outside Live mode unless its "Listen outside
/// Live mode" switch is off, and each input can be kept to Live mode only.
@MainActor
final class LiveTranscriptionOutsideLiveModeTests: XCTestCase {

    // MARK: - Decoding older dashboards

    func testModuleSavedWithoutTheSwitchListensOutsideLiveMode() throws {
        let json = #"{"isEnabled":true,"label":"MD & COMMS","sources":[]}"#.data(using: .utf8)!
        let model = try JSONDecoder().decode(LiveTranscriptionModuleModel.self, from: json)
        XCTAssertTrue(model.listensOutsideLiveMode)
    }

    func testModuleSwitchOffRoundTrips() throws {
        var model = LiveTranscriptionModuleModel()
        model.listensOutsideLiveMode = false
        let decoded = try JSONDecoder().decode(
            LiveTranscriptionModuleModel.self,
            from: JSONEncoder().encode(model)
        )
        XCTAssertFalse(decoded.listensOutsideLiveMode)
    }

    func testSourceSavedWithoutTheSwitchIsNotLiveModeOnly() throws {
        let json = """
        {
            "id": "12345678-1234-1234-1234-123456789012",
            "kind": "microphone",
            "displayName": "Mic 1",
            "channelIndex": 0,
            "color": {"red": 1, "green": 1, "blue": 1, "alpha": 1},
            "isEnabled": true
        }
        """.data(using: .utf8)!
        let source = try JSONDecoder().decode(LiveTranscriptionSourceConfig.self, from: json)
        XCTAssertFalse(source.isLiveModeOnly)
    }

    func testSourceLiveModeOnlyRoundTrips() throws {
        var source = makeSource()
        source.isLiveModeOnly = true
        let decoded = try JSONDecoder().decode(
            LiveTranscriptionSourceConfig.self,
            from: JSONEncoder().encode(source)
        )
        XCTAssertTrue(decoded.isLiveModeOnly)
    }

    // MARK: - Whether the tile listens

    func testEnabledTileListensOutsideLiveModeByDefault() {
        let model = LiveTranscriptionModuleModel(sources: [makeSource()])
        XCTAssertTrue(model.shouldListen(isLiveMode: false))
        XCTAssertTrue(model.shouldListen(isLiveMode: true))
    }

    func testTileWithSwitchOffListensOnlyInLiveMode() {
        var model = LiveTranscriptionModuleModel(sources: [makeSource()])
        model.listensOutsideLiveMode = false
        XCTAssertFalse(model.shouldListen(isLiveMode: false))
        XCTAssertTrue(model.shouldListen(isLiveMode: true))
    }

    func testDisabledTileNeverListens() {
        var model = LiveTranscriptionModuleModel(sources: [makeSource()])
        model.isEnabled = false
        XCTAssertFalse(model.shouldListen(isLiveMode: false))
        XCTAssertFalse(model.shouldListen(isLiveMode: true))
    }

    func testTileWhoseInputsAreAllLiveModeOnlyStopsOutsideLiveMode() {
        var source = makeSource()
        source.isLiveModeOnly = true
        let model = LiveTranscriptionModuleModel(sources: [source])
        XCTAssertFalse(model.shouldListen(isLiveMode: false))
        XCTAssertTrue(model.shouldListen(isLiveMode: true))
    }

    // MARK: - Which inputs are transcribed

    func testLiveModeTranscribesEveryEnabledInput() {
        var liveOnly = makeSource(displayName: "COMMS")
        liveOnly.isLiveModeOnly = true
        var off = makeSource(displayName: "Off")
        off.isEnabled = false
        let always = makeSource(displayName: "MD")
        var model = LiveTranscriptionModuleModel(sources: [always, liveOnly, off])
        model.listensOutsideLiveMode = false

        XCTAssertEqual(model.sourcesToTranscribe(isLiveMode: true).map(\.id), [always.id, liveOnly.id])
    }

    func testOutsideLiveModeSkipsLiveModeOnlyInputs() {
        var liveOnly = makeSource(displayName: "COMMS")
        liveOnly.isLiveModeOnly = true
        let always = makeSource(displayName: "MD")
        let model = LiveTranscriptionModuleModel(sources: [always, liveOnly])

        XCTAssertEqual(model.sourcesToTranscribe(isLiveMode: false).map(\.id), [always.id])
    }

    func testOutsideLiveModeTranscribesNothingWhenTheTileSwitchIsOff() {
        var model = LiveTranscriptionModuleModel(sources: [makeSource()])
        model.listensOutsideLiveMode = false
        XCTAssertTrue(model.sourcesToTranscribe(isLiveMode: false).isEmpty)
    }

    private func makeSource(displayName: String = "Microphone") -> LiveTranscriptionSourceConfig {
        LiveTranscriptionSourceConfig(kind: .microphone, displayName: displayName, color: CodableColor(red: 0, green: 1, blue: 1))
    }
}
