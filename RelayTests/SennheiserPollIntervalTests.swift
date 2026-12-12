import XCTest
@testable import Relay

/// How often a Sennheiser receiver is polled is the receiver's own setting
/// (module settings audit, 2026-12-11), not each tile's.
final class SennheiserPollIntervalTests: XCTestCase {

    private func receiver(interval: Double? = nil) -> ExternalDeviceConfig {
        var device = ExternalDeviceConfig(name: "EW-DX Rack", kind: .sennheiserWireless, host: "192.0.2.33", port: 45)
        device.sennheiserPollInterval = interval
        return device
    }

    func testDefaultsToTwoSeconds() {
        XCTAssertEqual(receiver().sennheiserPollIntervalSeconds, 2)
    }

    func testUsesTheReceiversOwnSetting() {
        XCTAssertEqual(receiver(interval: 5).sennheiserPollIntervalSeconds, 5)
        XCTAssertEqual(receiver(interval: 0.5).sennheiserPollIntervalSeconds, 0.5)
    }

    func testKeepsTheRateBetweenHalfASecondAndTenSeconds() {
        XCTAssertEqual(receiver(interval: 0.1).sennheiserPollIntervalSeconds, 0.5)
        XCTAssertEqual(receiver(interval: 60).sennheiserPollIntervalSeconds, 10)
        XCTAssertEqual(receiver(interval: .nan).sennheiserPollIntervalSeconds, 2)
    }

    func testSavedReceiversWithoutTheSettingDecodeToTheDefault() throws {
        let saved = try JSONEncoder().encode(receiver())
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("sennheiserPollInterval"))
        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: saved)
        XCTAssertNil(decoded.sennheiserPollInterval)
        XCTAssertEqual(decoded.sennheiserPollIntervalSeconds, 2)
    }

    func testTheSettingSurvivesSaving() throws {
        let saved = try JSONEncoder().encode(receiver(interval: 5))
        let decoded = try JSONDecoder().decode(ExternalDeviceConfig.self, from: saved)
        XCTAssertEqual(decoded.sennheiserPollInterval, 5)
    }
}
