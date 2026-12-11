import XCTest
@testable import Relay

/// The detail line the tile inspector's module list shows under each module.
final class TileOverviewModuleDetailTests: XCTestCase {
    private let rackID = UUID()
    private func name(_ id: UUID) -> String? { id == rackID ? "Vocal Rack A" : nil }

    func testShureShowsReceiverAndChannel() {
        var module = DashboardModuleModel.newModule(kind: .shureWireless, order: 0)
        module.shureConfig = ShureModuleConfig()
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "No channel chosen")
        XCTAssertEqual(
            TileOverviewModules.detail(for: module, tileShureChannel: .init(deviceID: rackID, channelIndex: 4), deviceName: name),
            "Vocal Rack A · channel 4", "falls back to the tile-wide channel")
        module.shureConfig?.selectedChannel = .init(deviceID: rackID, channelIndex: 2)
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "Vocal Rack A · channel 2")
        module.shureConfig?.selectedChannel = .init(deviceID: UUID(), channelIndex: 1)
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "Missing receiver · channel 1")
    }

    func testTimeShowsModeAndCountdownLength() {
        var module = DashboardModuleModel.newModule(kind: .time, order: 0)
        module.timeConfig = TimeModuleConfig()
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "Clock")
        module.timeConfig?.modeRaw = "countdown"
        module.timeConfig?.countdownSeconds = 300
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "Countdown · 5:00")
        module.timeConfig?.modeRaw = "timer"
        XCTAssertEqual(TileOverviewModules.detail(for: module, deviceName: name), "Timer")
    }

    func testOtherKindsUseTheOverviewDetail() {
        let headed = DashboardModuleModel.newModule(
            kind: .text(TextModuleModel(header: "Announcements", content: AttributedString("Body"))), order: 0)
        XCTAssertEqual(TileOverviewModules.detail(for: headed, deviceName: name), "Announcements")
        let empty = DashboardModuleModel.newModule(kind: .text(TextModuleModel()), order: 0)
        XCTAssertNil(TileOverviewModules.detail(for: empty, deviceName: name))
    }

    func testCountdownTextPastAnHour() {
        XCTAssertEqual(TileOverviewModules.countdownText(seconds: 65), "1:05")
        XCTAssertEqual(TileOverviewModules.countdownText(seconds: 3900), "1:05:00")
        XCTAssertEqual(TileOverviewModules.countdownText(seconds: -4), "0:00")
    }
}
