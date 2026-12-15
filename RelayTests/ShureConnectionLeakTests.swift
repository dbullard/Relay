import AppKit
import Network
import XCTest
@testable import Relay

/// Every connection Relay opens to a Shure device must be closed again. One left open but
/// unread is worse than a spare: the device keeps streaming meter reports into it until
/// its buffers fill, which can hang a simple controller such as a PSM1000 P10T.
@MainActor
final class ShureConnectionLeakTests: XCTestCase {
    private var fake: FakeShureTCPDevice!

    override func tearDown() async throws {
        fake?.stop()
        fake = nil
        try await super.tearDown()
    }

    private func start(_ behavior: @escaping (Int) -> FakeShureTCPDevice.Behavior) throws -> ExternalDeviceConfig {
        fake = FakeShureTCPDevice(behavior: behavior)
        try fake.start()
        var config = ExternalDeviceConfig(name: "Test P10T", kind: .shureWireless, host: "127.0.0.1", port: fake.port.rawValue)
        config.shureModelIdentifier = "P10T"
        return config
    }

    private func liveService(_ config: ExternalDeviceConfig, silence: TimeInterval = 60) -> ShureWirelessService {
        let service = ShureWirelessService(deviceID: nil)
        service.device = config
        service.connectionTiming = ShureConnectionTiming(
            silenceThresholdSeconds: silence, silenceCheckIntervalSeconds: 0.05,
            waitingEscalationSeconds: 0.3, reconnectDelayScale: 0.1
        )
        return service
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 6, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline {
                XCTFail("Timed out: \(what) (accepted \(fake.acceptedCount), open \(fake.openCount))")
                return
            }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    func testReleasedServiceClosesItsConnection() async throws {
        let config = try start { _ in .streamReports }
        var service: ShureWirelessService? = liveService(config)
        weak var released = service
        service?.setLiveModeEnabled(true)
        try await waitUntil("connected") { self.fake.acceptedCount == 1 && service?.lastHeardAt != nil }
        service = nil
        try await waitUntil("the service is released") { released == nil }
        try await waitUntil("its connection closes") { self.fake.openCount == 0 }
    }

    func testTogglingLiveModeLeavesNothingOpen() async throws {
        let config = try start { _ in .streamReports }
        let service = liveService(config)
        for _ in 0..<25 {
            service.setLiveModeEnabled(true)
            try await Task.sleep(nanoseconds: UInt64.random(in: 0...60_000_000))
            service.setLiveModeEnabled(false)
        }
        try await waitUntil("all closed") { self.fake.openCount == 0 }
        XCTAssertGreaterThan(fake.acceptedCount, 5)
    }

    func testReconnectingToASilentDeviceKeepsOneConnection() async throws {
        let config = try start { _ in .silent }
        let service = liveService(config, silence: 0.1)
        service.setLiveModeEnabled(true)
        var most = 0
        for _ in 0..<60 {
            most = max(most, fake.openCount)
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertGreaterThanOrEqual(fake.acceptedCount, 3)
        XCTAssertLessThanOrEqual(most, 2)
        service.setLiveModeEnabled(false)
        try await waitUntil("all closed") { self.fake.openCount == 0 }
    }

    func testNameRefreshesCommandsAndProbesCloseWhetherOrNotTheDeviceAnswers() async throws {
        for behavior in [FakeShureTCPDevice.Behavior.streamReports, .silent] {
            let config = try start { _ in behavior }
            _ = await ShureWirelessService.refreshChannelNamesSync(for: config, timeoutSeconds: 0.5)
            _ = await ShureWirelessService.refreshDeviceIDNameSync(
                for: config, allowP10T: true, forceRefresh: true, timeoutSeconds: 0.5)
            _ = await ShureScanIdentity.queryName(host: config.host, port: config.port, timeout: 0.3)
            try? await ShureWirelessDestinationService.sendCommand(device: config, command: "GET 1 CHAN_NAME")
            XCTAssertGreaterThanOrEqual(fake.acceptedCount, 3)
            try await waitUntil("all closed for \(behavior)") { self.fake.openCount == 0 }
            fake.stop()
        }
    }

    func testConnectionClosesForSleepAndReopensOnWake() async throws {
        let config = try start { _ in .streamReports }
        let service = liveService(config)
        service.setLiveModeEnabled(true)
        try await waitUntil("connected") { service.lastHeardAt != nil }

        let center = NSWorkspace.shared.notificationCenter
        center.post(name: NSWorkspace.willSleepNotification, object: nil)
        try await waitUntil("closed for sleep") { self.fake.openCount == 0 }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(fake.acceptedCount, 1, "no reconnect while asleep")

        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await waitUntil("reconnected on wake") { self.fake.openCount == 1 && service.isConnected }
        service.setLiveModeEnabled(false)
    }

    /// Pointing one tile's service at a receiver another tile already uses must not take
    /// that tile's shared service over.
    func testSwitchingAServiceToAnotherTilesReceiverKeepsThatTilesService() async throws {
        let store = ExternalDevicesStore.shared
        let savedDevices = store.devices
        defer { store.devices = savedDevices }

        let configA = try start { _ in .streamReports }
        let fakeB = FakeShureTCPDevice { _ in .streamReports }
        try fakeB.start()
        defer { fakeB.stop() }
        var configB = ExternalDeviceConfig(name: "Test P10T B", kind: .shureWireless, host: "127.0.0.1", port: fakeB.port.rawValue)
        configB.shureModelIdentifier = "P10T"
        store.devices = [configA, configB]

        let serviceA = ShureWirelessService.shared(for: configA.id)
        let serviceB = ShureWirelessService.shared(for: configB.id)
        serviceA.setLiveModeEnabled(true)
        serviceB.setLiveModeEnabled(true)
        try await waitUntil("both connected") { self.fake.openCount == 1 && fakeB.openCount == 1 }

        serviceB.setDevice(id: configA.id)
        XCTAssertTrue(ShureWirelessService.shared(for: configA.id) === serviceA)
        try await waitUntil("the old receiver is let go") { fakeB.openCount == 0 }

        serviceA.setLiveModeEnabled(false)
        serviceB.setLiveModeEnabled(false)
        try await waitUntil("nothing left open") { self.fake.openCount == 0 && fakeB.openCount == 0 }
    }

    /// A receiver left connected by a tile that was switched away, deleted or is on another
    /// tab is let go when Live Mode ends. Not sooner: Shure triggers read it without
    /// registering, and would see it as disconnected.
    func testLeavingLiveModeClosesConnectionsNothingUses() async throws {
        let config = try start { _ in .streamReports }
        let unused = liveService(config)
        let used = liveService(config)
        let consumer = UUID(), leftTile = UUID()
        for service in [unused, used] { service.setLiveModeEnabled(true) }
        unused.setChannelConsumer(leftTile, channelIndex: 1)
        used.setOverviewConsumerVisible(consumer, visible: true)
        try await waitUntil("both connected") { unused.isConnected && used.isConnected }

        unused.removeConsumer(leftTile)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(fake.openCount, 2, "still connected while live")

        NotificationCenter.default.post(name: .relayLiveModeDidChange, object: nil, userInfo: ["isLiveMode": false])
        try await waitUntil("the unused one closes") { self.fake.openCount == 1 }
        XCTAssertTrue(used.isConnected, "battery names may still be using this one")
        used.setLiveModeEnabled(false)
        try await waitUntil("nothing left open") { self.fake.openCount == 0 }
    }
}
