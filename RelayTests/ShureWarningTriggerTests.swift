//
//  ShureWarningTriggerTests.swift
//  RelayTests
//
//  Shure interference and encryption-mismatch triggers (Preview): how they save so an older
//  Relay still reads the graph, and the tile's warning badges.
//

import XCTest
@testable import Relay

@MainActor
final class ShureWarningTriggerTests: XCTestCase {
    private typealias Config = DashboardGraph.WirelessTriggerConfig

    func testWarningKindsRoundTrip() throws {
        for kind in [Config.TriggerKind.interference, .encryptionWarning] {
            let cfg = Config(deviceID: UUID(), channelIndex: 2, triggerKind: kind, threshold: 0, cooldownSeconds: 30)
            let decoded = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(cfg))
            XCTAssertEqual(decoded, cfg)
        }
    }

    func testAnOlderRelaySeesABatteryTriggerThatCannotFire() throws {
        let cfg = Config(deviceID: UUID(), channelIndex: 1, triggerKind: .interference, threshold: 0)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cfg)) as? [String: Any])
        XCTAssertEqual(json["triggerKind"] as? String, "batteryBelow")
        XCTAssertEqual(json["threshold"] as? Double, -1)
        XCTAssertEqual(json["warningKind"] as? String, "interference")
    }

    func testExistingTriggersSaveExactlyAsBefore() throws {
        let cfg = Config(deviceID: UUID(), channelIndex: 1, triggerKind: .rfBelow, threshold: 2, cooldownSeconds: 60)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(cfg)) as? [String: Any])
        XCTAssertEqual(json["triggerKind"] as? String, "rfBelow")
        XCTAssertEqual(json["threshold"] as? Double, 2)
        XCTAssertNil(json["warningKind"])
        let old = #"{"id":"6F1D2A40-0000-4000-8000-000000000003","triggerKind":"disconnected","threshold":0,"cooldownSeconds":60}"#
        let read = try JSONDecoder().decode(Config.self, from: Data(old.utf8))
        XCTAssertEqual(read.triggerKind, .disconnected)
    }

    func testWarningsFireOnceWhenTheyStart() {
        XCTAssertTrue(Config.TriggerKind.interference.firesOnEdge)
        XCTAssertTrue(Config.TriggerKind.encryptionWarning.firesOnEdge)
        XCTAssertFalse(Config.TriggerKind.batteryBelow.firesOnEdge)
        XCTAssertFalse(Config.TriggerKind.sennheiserKinds.contains(.interference))
    }

    func testBadgesFollowTheReceiversReports() {
        var statuses: [Int: ShureChannelStatus] = [:]
        ShureChannelStatusParser.apply(["REP", "1", "RF_INT_DET", "CRITICAL"], to: &statuses)
        ShureChannelStatusParser.apply(["REP", "1", "ENCRYPTION_WARNING", "ON"], to: &statuses)
        XCTAssertEqual(ShureChannelWarningBadges.warnings(for: statuses[1]), ["Interference", "Encryption mismatch"])

        ShureChannelStatusParser.apply(["REP", "1", "RF_INT_DET", "NONE"], to: &statuses)
        ShureChannelStatusParser.apply(["REP", "1", "ENCRYPTION_WARNING", "OFF"], to: &statuses)
        XCTAssertEqual(ShureChannelWarningBadges.warnings(for: statuses[1]), [])
        XCTAssertEqual(ShureChannelWarningBadges.warnings(for: nil), [])
    }
}
