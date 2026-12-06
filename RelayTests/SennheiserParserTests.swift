import XCTest
@testable import Relay

/// The EW-DX, Digital 6000 and EW G4 (MCP) message parsers, fed messages directly. No
/// network: the clients are never started.
@MainActor
final class SennheiserParserTests: XCTestCase {

    private let deviceID = UUID()

    /// Messages arrive as JSON text on the wire; parse them the same way.
    private func message(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    // MARK: - EW-DX (SSC v1)

    func test_ewdx_parsesNameFrequencyRFAndBattery() {
        let client = SennheiserEWDXClient(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.10", port: 45, channelCount: 2, deviceName: "EW-DX")

        client.handleMessage(message(#"{"osc":{"state":{"rx2":{"name":"Pastor","frequency":606500}}}}"#))
        client.handleMessage(message(#"{"osc":{"state":{"m":{"rx2":{"rsqi":80}}}}}"#))
        client.handleMessage(message(#"{"osc":{"state":{"mates":{"tx2":{"battery":{"gauge":70}}}}}}"#))

        let snapshots = client.currentSnapshots(deviceID: deviceID, deviceName: "EW-DX")
        XCTAssertEqual(snapshots.count, 2)
        let ch2 = snapshots[1]
        XCTAssertEqual(ch2.channelIndex, 2)
        XCTAssertEqual(ch2.channelName, "Pastor")
        XCTAssertEqual(ch2.frequencyMHz ?? 0, 606.5, accuracy: 0.0001, "kHz is converted to MHz")
        XCTAssertEqual(ch2.rfLevel01 ?? -1, 0.8, accuracy: 0.0001)
        XCTAssertEqual(ch2.batteryPercent, 70)
        XCTAssertNil(snapshots[0].channelName, "channel 1 is untouched")
    }

    func test_ewdx_ignoresChannelsAboveItsCountAndClampsRF() {
        let client = SennheiserEWDXClient(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.10", port: 45, channelCount: 2, deviceName: "EW-DX")

        client.handleMessage(message(#"{"rx4":{"name":"Too far"},"m":{"rx1":{"rsqi":250}}}"#))

        let snapshots = client.currentSnapshots(deviceID: deviceID, deviceName: "EW-DX")
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0].rfLevel01, 1.0)
        XCTAssertFalse(snapshots.contains { $0.channelName == "Too far" })
    }

    // MARK: - Digital 6000

    func test_d6000_parsesMetersNamesCarrierAndBattery() {
        let client = SennheiserDigital6000Client(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.11", port: 6970, channelCount: 2, deviceName: "EM 6000")

        // mm rows: [rf1, rf2, …, lqi (index 6), af (index 7)]
        client.handleMessage(message(#"{"mm":[[0,0,0,0,0,0,255,255],[0,0,0,0,0,0,0,135]]}"#))
        client.handleMessage(message(#"{"rx1":{"name":"Vox 1","carrier":550000,"skx":{"battery":[45]}}}"#))

        let snapshots = client.currentSnapshots(deviceID: deviceID, deviceName: "EM 6000")
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(snapshots[0].rfLevel01 ?? -1, 1.0, accuracy: 0.0001, "LQI 255 is full signal")
        XCTAssertEqual(snapshots[0].audioLevel01 ?? -1, 1.0, accuracy: 0.0001, "AF 255 is 0 dBFS")
        XCTAssertEqual(snapshots[1].rfLevel01 ?? -1, 0.0, accuracy: 0.0001)
        XCTAssertEqual(snapshots[1].audioLevel01 ?? -1, 0.0, accuracy: 0.0001, "AF 135 is -60 dBFS, the bottom of the meter")
        XCTAssertEqual(snapshots[0].channelName, "Vox 1")
        XCTAssertEqual(snapshots[0].frequencyMHz ?? 0, 550.0, accuracy: 0.0001)
        XCTAssertEqual(snapshots[0].batteryPercent, 45)
    }

    func test_d6000_transmitterNameWinsOverReceiverName() {
        let client = SennheiserDigital6000Client(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.11", port: 6970, channelCount: 2, deviceName: "EM 6000")
        client.handleMessage(message(#"{"rx2":{"name":"RX","skx":{"name":"Handheld"}}}"#))
        XCTAssertEqual(client.currentSnapshots(deviceID: deviceID, deviceName: "EM 6000")[1].channelName, "Handheld")
    }

    // MARK: - EW G4 (MCP)

    func test_mcp_parsesLinesAndRaisesWarnings() throws {
        let client = SennheiserMCPClient(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.12", port: 53212, channelCount: 1, deviceName: "G4")

        client.handleMessage("RF 64 1 0\rAF 50 70 1\rBAT 20\rName Choir Left\rFrequency 518200\r")

        let snapshot = try XCTUnwrap(client.currentSnapshots(deviceID: deviceID, deviceName: "G4").first)
        XCTAssertEqual(snapshot.rfLevel01 ?? -1, 0.64, accuracy: 0.0001)
        XCTAssertEqual(snapshot.audioLevel01 ?? -1, 0.5, accuracy: 0.0001)
        XCTAssertEqual(snapshot.batteryPercent, 20)
        XCTAssertEqual(snapshot.channelName, "Choir Left", "names keep their spaces")
        XCTAssertEqual(snapshot.frequencyMHz ?? 0, 518.2, accuracy: 0.0001)
        XCTAssertEqual(Set(snapshot.warnings), [.lowBattery, .muted])
    }

    func test_mcp_clampsOutOfRangeValuesAndIgnoresUnknownLines() throws {
        let client = SennheiserMCPClient(deviceID: deviceID)
        client.updateEndpoint(host: "192.0.2.12", port: 53212, channelCount: 1, deviceName: "G4")

        client.handleMessage("BAT 140\nRF 300\nSquelch 5\nAF 10 20 0\n")

        let snapshot = try XCTUnwrap(client.currentSnapshots(deviceID: deviceID, deviceName: "G4").first)
        XCTAssertEqual(snapshot.batteryPercent, 100)
        XCTAssertEqual(snapshot.rfLevel01, 1.0)
        XCTAssertTrue(snapshot.warnings.isEmpty)
    }

    // MARK: - Channel count (Spectera has no fixed count)

    func test_specteraChannelCount_followsWhatTheBaseStationReported() {
        var device = ExternalDeviceConfig(name: "Spectera Test \(UUID().uuidString)", kind: .sennheiserWireless, host: "192.0.2.13", port: 443)
        device.sennheiserModelIdentifier = SennheiserNetworkModel.specteraBaseStation.rawValue
        let store = ExternalDevicesStore.shared

        XCTAssertEqual(store.sennheiserChannelCount(for: device), 1, "before any report, offer one channel")
        store.recordSennheiserReportedChannelCount(deviceID: device.id, count: 12)
        XCTAssertEqual(store.sennheiserChannelCount(for: device), 12)
    }

    func test_fixedModelChannelCount_ignoresReports() {
        var device = ExternalDeviceConfig(name: "EW-DX Test \(UUID().uuidString)", kind: .sennheiserWireless, host: "192.0.2.14", port: 45)
        device.sennheiserModelIdentifier = SennheiserNetworkModel.ewdxEm4Dante.rawValue
        let store = ExternalDevicesStore.shared

        store.recordSennheiserReportedChannelCount(deviceID: device.id, count: 2)
        XCTAssertEqual(store.sennheiserChannelCount(for: device), 4)
    }
}
