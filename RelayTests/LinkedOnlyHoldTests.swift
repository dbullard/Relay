import Network
import XCTest
@testable import Relay

/// Only a computer linked with this one, both ways, holds it: any other couldn't take the
/// triggers heard here, so they'd be dropped. And when triggers heard here don't reach the
/// computer that runs the automations (it runs an older Relay, or a hand-off fails), the Held
/// badge says so.
@MainActor
final class LinkedOnlyHoldTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("LinkedOnlyHold", in: self)
    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 10_000)
    private var kept: [AnyObject] = []

    /// A service on a computer linked with FOH only.
    private func service() -> LANSharedTabsService {
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "foh-id", deviceName: "FOH", deviceKind: nil, in: [:]),
            to: defaults)
        return LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
    }

    private func peer(_ id: String, _ name: String, host: String = "192.0.2.1") -> LANSharedTabsService.Peer {
        var peer = LANSharedTabsService.Peer(endpointKey: "\(host):38475", deviceId: id, deviceName: name, deviceKind: nil,
                                             requiresPairing: true, host: .init(host), port: 38475, lastSeen: t0)
        peer.automationDashboardID = dashboard
        peer.automationClaim = AutomationRunnerClaim(epoch: 0, since: 500)
        return peer
    }

    private func report(features: [String] = LANSharedTabsService.peerFeatures) -> PeerHealth {
        .connected(PeerHealthReport(version: "9.9", features: features, trustsYou: true, sharesVariablesWithYou: false))
    }

    private func coordinator() -> AutomationRunnerCoordinator {
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        kept.append(coordinator)
        return coordinator
    }

    private func decide(_ coordinator: AutomationRunnerCoordinator, _ service: LANSharedTabsService) {
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: service.automationAnnouncements(), now: t0)
    }

    private func word() -> ForwardedWordTrigger {
        ForwardedWordTrigger(dashboardID: "", nodeId: UUID(), ruleId: UUID(), phrase: "David", sourceId: "s",
                             sourceName: "Pastor", matchedText: "Thanks David", timestamp: t0, fromDeviceName: "")
    }

    // MARK: Only linked computers hold

    func testAComputerThisOneIsntLinkedWithDoesntHoldIt() {
        let service = service()
        service.addPeerForTesting(peer("stranger-id", "Lobby Mac"))
        let coordinator = coordinator()

        decide(coordinator, service)

        XCTAssertEqual(service.automationAnnouncements(), [])
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
    }

    func testALinkedComputerStillHoldsIt() {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        let coordinator = coordinator()

        decide(coordinator, service)

        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
    }

    func testAComputerThatNoLongerTrustsThisOneStopsHoldingIt() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        service.automationPeerAnswersOverride = { _ in .doesNotTrustThisComputer }
        let coordinator = coordinator()

        await service.checkAutomationPeersOnce(at: t0)
        decide(coordinator, service)

        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertEqual(service.silentAutomationPeerIDs, [], "it answers; it just doesn't trust this computer")
    }

    func testTrustingThisOneAgainHoldsAgain() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        var trusts = false
        let answering = report()
        service.automationPeerAnswersOverride = { _ in trusts ? answering : .doesNotTrustThisComputer }
        await service.checkAutomationPeersOnce(at: t0)

        trusts = true
        await service.checkAutomationPeersOnce(at: t0.addingTimeInterval(5))
        let coordinator = coordinator()
        decide(coordinator, service)

        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
    }

    // MARK: An older Relay

    func testARunnerOnAnOlderRelayIsShownOnTheBadge() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        let older = report(features: ["syncedTabs", "mirror", "variables", "batteryNames", "timecode", "unlink"])
        service.automationPeerAnswersOverride = { _ in older }
        let coordinator = coordinator()

        await service.checkAutomationPeersOnce(at: t0)
        decide(coordinator, service)

        XCTAssertEqual(service.automationAnnouncements().first?.takesHandOffs, false)
        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
        XCTAssertEqual(coordinator.handOffProblem?.contains("older Relay"), true)
    }

    func testARunnerOnThisRelayShowsNoProblem() async {
        let service = service()
        service.addPeerForTesting(peer("foh-id", "FOH"))
        let answering = report()
        service.automationPeerAnswersOverride = { _ in answering }
        let coordinator = coordinator()

        await service.checkAutomationPeersOnce(at: t0)
        decide(coordinator, service)

        XCTAssertEqual(service.automationAnnouncements().first?.takesHandOffs, true)
        XCTAssertNil(coordinator.handOffProblem)
    }

    // MARK: Failed hand-offs

    func testATriggerThatCantBePassedOnIsShownOnTheBadge() {
        // FOH holds this computer but isn't in the network list any more, so the word heard here
        // can't be sent there.
        let service = service()
        let coordinator = coordinator()
        coordinator.connect(to: service)
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [
            AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                       claim: AutomationRunnerClaim(epoch: 0, since: 500))
        ], now: t0)
        XCTAssertNil(coordinator.handOffProblem)

        coordinator.runtime.onHeldWordTrigger?(word())

        XCTAssertEqual(coordinator.handOffProblem, "FOH isn\u{2019}t on the network.")
        XCTAssertEqual(
            HeldActionsBadgeReason.make(decision: coordinator.decision, isLive: true, policy: .holdOutsideLiveMode,
                                        handOffProblem: coordinator.handOffProblem),
            .triggersNotReaching("FOH", problem: "FOH isn\u{2019}t on the network."))
    }

    func testAHandOffThatGetsThroughClearsTheProblem() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [
            AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                       claim: AutomationRunnerClaim(epoch: 0, since: 500))
        ], now: t0)

        coordinator.handOffFinished(runnerDeviceID: "foh-id", problem: "FOH didn\u{2019}t answer.")
        XCTAssertEqual(coordinator.handOffProblem, "FOH didn\u{2019}t answer.")
        coordinator.handOffFinished(runnerDeviceID: "foh-id", problem: nil)

        XCTAssertNil(coordinator.handOffProblem)
    }

    func testRunningTheAutomationsHereClearsTheProblem() {
        let coordinator = coordinator()
        let foh = AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                             claim: AutomationRunnerClaim(epoch: 0, since: 500))
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [foh], now: t0)
        coordinator.handOffFinished(runnerDeviceID: "foh-id", problem: "FOH didn\u{2019}t answer.")

        coordinator.runHere(now: t0)

        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: ["FOH"]))
        XCTAssertNil(coordinator.handOffProblem)
    }

    func testAProblemPassingToAnotherComputerIsntShown() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [
            AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                       claim: AutomationRunnerClaim(epoch: 0, since: 500))
        ], now: t0)

        coordinator.handOffFinished(runnerDeviceID: "boh-id", problem: "BOH didn\u{2019}t answer.")

        XCTAssertNil(coordinator.handOffProblem)
    }

    func testWhatEachAnswerMeans() {
        XCTAssertNil(LANSharedTabsService.handOffProblem(status: 202, runnerName: "FOH"))
        XCTAssertEqual(LANSharedTabsService.handOffProblem(status: nil, runnerName: "FOH"), "FOH didn\u{2019}t answer.")
        XCTAssertEqual(LANSharedTabsService.handOffProblem(status: 401, runnerName: "FOH")?.hasPrefix("FOH doesn\u{2019}t trust this computer"), true)
        XCTAssertEqual(LANSharedTabsService.handOffProblem(status: 409, runnerName: "FOH"),
                       "FOH doesn\u{2019}t run this dashboard\u{2019}s automations right now.")
    }
}
