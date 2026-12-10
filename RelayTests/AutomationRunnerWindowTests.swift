import Network
import XCTest
@testable import Relay

/// The automation runner talks to the network through the dashboard window that is open. A
/// window opened later (the dashboard window closed and opened again, or another iPad window)
/// takes over once the earlier one closes.
@MainActor
final class AutomationRunnerWindowTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("AutomationRunnerWindow", in: self)
    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 10_000)

    private func service() -> LANSharedTabsService {
        LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
    }

    private func coordinator() -> AutomationRunnerCoordinator {
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        return coordinator
    }

    func testTheOpenWindowsServiceSaysThisComputerRunsTheDashboard() {
        let coordinator = coordinator()
        let window = service()
        coordinator.connect(to: window)

        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], now: t0)

        XCTAssertEqual(window.advertisedAutomationDashboardID, dashboard)
        XCTAssertNotNil(window.advertisedAutomationClaim)
        XCTAssertNotNil(window.onForwardedWordTrigger)
        XCTAssertNotNil(window.onForwardedTriggerFire)
    }

    func testAWindowOpenedAfterTheFirstClosedTakesOver() {
        let coordinator = coordinator()
        let first = service()
        coordinator.connect(to: first)
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], now: t0)
        let claim = first.advertisedAutomationClaim

        coordinator.disconnect(from: first)
        let second = service()
        coordinator.connect(to: second)

        XCTAssertEqual(second.advertisedAutomationDashboardID, dashboard, "says at once what the first one said")
        XCTAssertEqual(second.advertisedAutomationClaim, claim)
        XCTAssertNotNil(second.onForwardedWordTrigger)
        XCTAssertNil(first.onForwardedWordTrigger)
        XCTAssertNil(first.onForwardedTriggerFire)

        coordinator.update(deviceID: "laptop-id", dashboardID: nil, peers: [], now: t0)
        XCTAssertNil(second.advertisedAutomationDashboardID, "later changes go to the open window")
        XCTAssertEqual(first.advertisedAutomationDashboardID, dashboard)
    }

    func testASecondOpenWindowDoesntTakeOver() {
        let coordinator = coordinator()
        let first = service()
        let second = service()
        coordinator.connect(to: first)
        coordinator.connect(to: second)

        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], now: t0)

        XCTAssertEqual(first.advertisedAutomationDashboardID, dashboard)
        XCTAssertNil(second.advertisedAutomationDashboardID)
        XCTAssertNil(second.onForwardedWordTrigger)
    }

    func testClosingAnotherWindowChangesNothing() {
        let coordinator = coordinator()
        let first = service()
        let second = service()
        coordinator.connect(to: first)
        coordinator.connect(to: second)

        coordinator.disconnect(from: second)
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], now: t0)

        XCTAssertEqual(first.advertisedAutomationDashboardID, dashboard)
        XCTAssertNotNil(first.onForwardedWordTrigger)
    }

    func testAHeldComputerPassesWordsThroughTheOpenWindow() {
        // The hand-off closures go to the connected window's service, not to a closed one.
        let coordinator = coordinator()
        let first = service()
        coordinator.connect(to: first)
        coordinator.disconnect(from: first)
        let second = service()
        coordinator.connect(to: second)

        XCTAssertNotNil(coordinator.sendToRunner)
        XCTAssertNotNil(coordinator.sendFireToRunner)
        XCTAssertNotNil(coordinator.announce)
    }
}

/// A computer Bonjour says has left the network is forgotten at once, in every view, so it
/// doesn't linger in lists or keep holding this computer's automations.
@MainActor
final class DepartedPeerTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("DepartedPeer", in: self)
    private let dashboard = "DASH-1"

    private func service() -> LANSharedTabsService {
        // FOH is linked with this computer.
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "foh-id", deviceName: "FOH", deviceKind: nil, in: [:]),
            to: defaults)
        return LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
    }

    private func peer(_ id: String, service name: String, host: String) -> LANSharedTabsService.Peer {
        var peer = LANSharedTabsService.Peer(endpointKey: "\(host):38475", deviceId: id, deviceName: name, deviceKind: nil,
                                             requiresPairing: true, host: .init(host), port: 38475, lastSeen: Date())
        peer.serviceName = name
        peer.automationDashboardID = dashboard
        peer.automationClaim = AutomationRunnerClaim(epoch: 0, since: 500)
        return peer
    }

    func testAComputerThatLeftIsForgotten() {
        let service = service()
        service.addPeerForTesting(peer("foh-id", service: "FOH", host: "192.0.2.1"))
        service.addPeerForTesting(peer("boh-id", service: "BOH", host: "192.0.2.2"))
        service.recordAuthFailureForTesting(endpointKey: "192.0.2.1:38475")

        service.forgetPeers(departedServiceNames: ["FOH"])

        XCTAssertEqual(service.peers.map(\.deviceId), ["boh-id"])
        XCTAssertFalse(service.isAuthFailedForTesting(endpointKey: "192.0.2.1:38475"))
    }

    func testTheComputerThatLeftNoLongerHoldsThisOne() {
        let service = service()
        service.addPeerForTesting(peer("foh-id", service: "FOH", host: "192.0.2.1"))
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: service.automationAnnouncements())
        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))

        service.forgetPeers(departedServiceNames: ["FOH"])
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: service.automationAnnouncements())

        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
    }

    func testOnlyServicesGoneFromEveryNetworkHaveLeft() {
        // FOH on Wi-Fi and Ethernet: losing one interface isn't leaving.
        XCTAssertEqual(LANSharedTabsService.departedServiceNames(removed: ["FOH", "BOH"], remaining: ["FOH", "Stage"]), ["BOH"])
        XCTAssertEqual(LANSharedTabsService.departedServiceNames(removed: [], remaining: ["FOH"]), [])
    }

    func testAComputerFoundWithoutItsServiceNameIsKept() {
        let service = service()
        var unnamed = peer("foh-id", service: "FOH", host: "192.0.2.1")
        unnamed.serviceName = nil
        service.addPeerForTesting(unnamed)

        service.forgetPeers(departedServiceNames: ["FOH"])

        XCTAssertEqual(service.peers.map(\.deviceId), ["foh-id"])
    }
}
