import XCTest
@testable import Relay

/// On campus (2026-12-21) turning "Work with other Relay computers" off and back on left the
/// copy unreachable until it was relaunched: nothing listened on its port and it was gone from
/// Bonjour, while Settings still said "Connected". These tests flip the switch the way the app
/// does — the setting changes and the dashboard calls `setHostingAllowed` at once — and check
/// that this computer listens again.
@MainActor
final class SharingSwitchListenerTests: XCTestCase {
    private var service: LANSharedTabsService?

    override func tearDown() async throws {
        service?.stop()
        service = nil
        try await super.tearDown()
    }

    private func makeService() -> (LANSharedTabsService, UserDefaults, UInt16) {
        let defaults = TestDefaults.make("SharingSwitchListener", in: self)
        let port = UInt16.random(in: 45_000...55_000)
        defaults.set(true, forKey: "lan_sharing_enabled")
        defaults.set(Int(port), forKey: "lan_browser_listen_port")
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        self.service = service
        return (service, defaults, port)
    }

    /// The dashboard's reaction to the switch: the setting is stored, then `setHostingAllowed`,
    /// `start`, and the tabs it shares are handed over again (which reads the setting at once,
    /// before the service's own settings watcher gets to it).
    private func flip(_ on: Bool, _ service: LANSharedTabsService, _ defaults: UserDefaults) {
        defaults.set(on, forKey: "lan_sharing_enabled")
        service.setHostingAllowed(on)
        service.start()
        service.setSharedTabs([])
    }

    private func waitFor(_ seconds: Double, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return condition()
    }

    func testListensAgainAfterTheSwitchIsTurnedOffAndOn() async {
        let (service, defaults, port) = makeService()
        service.setHostingAllowed(true)
        service.start()
        let first = await waitFor(5) { service.activeListenPort == port }
        XCTAssertTrue(first, "listens when started")

        flip(false, service, defaults)
        let stopped = await waitFor(5) { service.activeListenPort == nil }
        XCTAssertTrue(stopped, "stops listening with the switch off")
        // The settings watcher has caught up before the switch goes back on, as on campus.
        try? await Task.sleep(nanoseconds: 2_500_000_000)

        flip(true, service, defaults)
        let again = await waitFor(8) { service.activeListenPort == port }
        XCTAssertTrue(again, "listens again once the switch is back on")
    }

    func testListensAgainWhenTheSwitchIsFlippedQuickly() async {
        let (service, defaults, port) = makeService()
        service.setHostingAllowed(true)
        service.start()
        let first = await waitFor(5) { service.activeListenPort == port }
        XCTAssertTrue(first, "listens when started")

        flip(false, service, defaults)
        try? await Task.sleep(nanoseconds: 300_000_000)
        flip(true, service, defaults)
        let again = await waitFor(8) { service.activeListenPort == port }
        XCTAssertTrue(again, "listens again once the switch is back on")
    }
}
