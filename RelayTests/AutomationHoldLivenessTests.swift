import Network
import XCTest
@testable import Relay

/// Which other computers' claims count when deciding who runs a dashboard's automations
/// (`LANSharedTabsService.automationAnnouncements`): a computer that stopped answering doesn't
/// hold this one for long, and while sharing is off no one holds it at all.
@MainActor
final class AutomationHoldLivenessTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("AutomationHoldLiveness", in: self)
    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 10_000)
    private var silence: TimeInterval { LANSharedTabsService.automationPeerSilenceSeconds }

    private func service() -> LANSharedTabsService {
        // FOH and BOH are linked with this computer.
        var paired: [String: PairedDevice] = [:]
        for (id, name) in [("foh-id", "FOH"), ("boh-id", "BOH")] {
            paired = DevicePairingStore.setEnabled(true, deviceId: id, deviceName: name, deviceKind: nil, in: paired)
        }
        DevicePairingStore.save(paired, to: defaults)
        return LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
    }

    /// A linked computer running this Relay answers.
    private let answering = PeerHealth.connected(PeerHealthReport(
        version: "9.9", features: LANSharedTabsService.peerFeatures, trustsYou: true, sharesVariablesWithYou: false))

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
        service.automationPeerAnswersOverride = { [answering] _ in answering }

        for step in 0...6 {
            await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(Double(step) * 5))
        }

        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }

    func testAComputerThatStopsAnsweringStopsHoldingThisOneAfterTheTimeout() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.automationPeerAnswersOverride = { _ in .unreachable }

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
        service.automationPeerAnswersOverride = { [answering] _ in answers ? answering : .unreachable }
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
        service.automationPeerAnswersOverride = { [answering] in asked.append($0.deviceId); return answering }

        await service.checkAutomationPeersOnce(at: t0)

        XCTAssertEqual(asked, ["foh-id"])
    }

    func testAComputerThatLeftAndCameBackStartsAFreshTimeout() async {
        let service = service()
        let foh = peer("foh-id", "FOH")
        service.addPeerForTesting(foh)
        service.automationPeerAnswersOverride = { _ in .unreachable }
        await service.checkAutomationPeersOnce(at: t0)

        // FOH stops claiming (it closed the dashboard), so its missed answers are forgotten…
        service.clearDiscoveredState()
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(5))
        // …and when it claims again, one missed answer doesn't count as the whole timeout.
        service.addPeerForTesting(foh)
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(silence + 1))

        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }

    // MARK: Sharing off

    func testWhileSharingIsOffNoOtherComputerHoldsThisOne() async {
        defaults.set(false, forKey: "lan_sharing_enabled")
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.automationPeerAnswersOverride = { [answering] _ in answering }
        await service.checkAutomationPeersOnce(at: t0)

        XCTAssertEqual(service.automationAnnouncements(), [])
        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []))
    }

    func testSharingOffStaysOffWhenTheOtherComputerIsFoundAgain() {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        XCTAssertEqual(decision(service), .heldBy("FOH"))

        // What the toolbar does when sharing is turned off…
        defaults.set(false, forKey: "lan_sharing_enabled")
        service.clearDiscoveredState()
        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []))
        // …and the network keeps being browsed, so FOH is found again a few seconds later.
        service.addPeerForTesting(peer("foh-id", "FOH"))

        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []))
    }

    func testTurningSharingBackOnHoldsAgain() {
        defaults.set(false, forKey: "lan_sharing_enabled")
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        XCTAssertEqual(decision(service), .runs(alsoOpenOn: []))

        defaults.set(true, forKey: "lan_sharing_enabled")

        XCTAssertEqual(decision(service), .heldBy("FOH"))
    }
}
