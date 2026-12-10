import Network
import XCTest
@testable import Relay

/// Which other computers' claims count when deciding who runs a dashboard's automations
/// (`LANSharedTabsService.automationAnnouncements`): a computer that stopped answering doesn't
/// hold this one for long.
@MainActor
final class AutomationHoldLivenessTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("AutomationHoldLiveness", in: self)
    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 10_000)
    private var silence: TimeInterval { LANSharedTabsService.automationPeerSilenceSeconds }

    private func service() -> LANSharedTabsService {
        LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
    }

    private func peer(_ id: String, _ name: String, host: String = "192.0.2.1",
                      claim: AutomationRunnerClaim? = AutomationRunnerClaim(epoch: 0, since: 500)) -> LANSharedTabsService.Peer {
        var peer = LANSharedTabsService.Peer(endpointKey: "\(host):38475", deviceId: id, deviceName: name, deviceKind: nil,
                                             requiresPairing: true, host: .init(host), port: 38475, lastSeen: t0)
        peer.automationDashboardID = dashboard
        peer.automationClaim = claim
        return peer
    }

    /// What this computer decides from what the service says about the others.
    private func decision(_ service: LANSharedTabsService) -> AutomationRunnerDecision? {
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: service.automationAnnouncements(), now: t0)
        return coordinator.decision
    }

    // MARK: A computer that stops answering

    func testAComputerThatAnswersKeepsHoldingThisOne() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.automationPeerAnswersOverride = { _ in true }

        for step in 0...6 {
            await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(Double(step) * 5))
        }

        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }

    func testAComputerThatStopsAnsweringStopsHoldingThisOneAfterTheTimeout() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.automationPeerAnswersOverride = { _ in false }

        await service.checkAutomationPeersOnce(at: t0)
        XCTAssertEqual(decision(service), .heldBy("FOH"), "one missed answer isn't enough")
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence - 1))
        XCTAssertEqual(decision(service), .heldBy("FOH"))

        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence))

        XCTAssertEqual(service.silentAutomationPeerIDs, ["foh-id"])
        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []), "alone on the network: runs its automations")
    }

    func testAComputerThatAnswersAgainHoldsThisOneAgain() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        var answers = false
        service.automationPeerAnswersOverride = { _ in answers }
        await service.checkAutomationPeersOnce(at: t0)
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence))
        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []))

        answers = true
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence + 5))

        XCTAssertEqual(service.silentAutomationPeerIDs, [])
        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }

    func testOnlyComputersClaimingADashboardAreAsked() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.addPeerForTesting(peer("boh-id", "BOH", host: "192.0.2.2", claim: nil))
        var asked: [String] = []
        service.automationPeerAnswersOverride = { asked.append($0.deviceId); return true }

        await service.checkAutomationPeersOnce(at: t0)

        XCTAssertEqual(asked, ["foh-id"])
    }

    func testAComputerThatLeftAndCameBackStartsAFreshTimeout() async {
        let service = service()
        let foh = peer("foh-id", "FOH")
        service.addPeerForTesting(foh)
        service.automationPeerAnswersOverride = { _ in false }
        await service.checkAutomationPeersOnce(at: t0)

        // FOH stops claiming (it closed the dashboard), so its missed answers are forgotten…
        service.clearDiscoveredState()
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(5))
        // …and when it claims again, one missed answer doesn't count as the whole timeout.
        service.addPeerForTesting(foh)
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence + 1))

        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }
}
