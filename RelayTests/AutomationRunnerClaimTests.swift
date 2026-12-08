import XCTest
@testable import Relay

/// When one dashboard is open on two computers, only one of them runs its automations. Each
/// Relay says on the network which dashboard it has open and whether it runs it; the one that
/// was running first keeps running until "Run Automations Here" is pressed on the other.
final class AutomationRunnerClaimTests: XCTestCase {

    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 1_000)

    private func state(_ deviceID: String = "me") -> AutomationRunnerState {
        var state = AutomationRunnerState(deviceID: deviceID)
        state.setDashboard(dashboard)
        return state
    }

    private func peer(_ name: String, dashboard: String? = nil, claim: AutomationRunnerClaim?) -> AutomationPeerAnnouncement {
        AutomationPeerAnnouncement(deviceID: "id-\(name)", deviceName: name, dashboardID: dashboard ?? self.dashboard, claim: claim)
    }

    // MARK: - Deciding who runs

    func testAloneItRunsAndSaysSo() {
        var me = state()
        XCTAssertEqual(me.update(peers: [], now: t0), .runs(alsoOpenOn: []))
        XCTAssertNotNil(me.claim, "it tells the network it runs this dashboard")
    }

    func testOpeningWhereAnotherComputerRunsItHolds() {
        var me = state()
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        XCTAssertEqual(me.update(peers: [foh], now: t0), .heldBy("FOH Mac"))
        XCTAssertNil(me.claim)
    }

    func testAnotherDashboardOnTheNetworkDoesntMatter() {
        var me = state()
        let other = peer("Stage Mac", dashboard: "DASH-2", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        XCTAssertEqual(me.update(peers: [other], now: t0), .runs(alsoOpenOn: []))
    }

    func testTheRunningComputerSeesWhoElseHasItOpen() {
        var me = state()
        _ = me.update(peers: [], now: t0)
        let backup = peer("Backup Mac", claim: nil)
        XCTAssertEqual(me.update(peers: [backup], now: t0.addingTimeInterval(5)), .runs(alsoOpenOn: ["Backup Mac"]))
    }

    func testOpenedAtOnceTheFirstToRunKeepsIt() {
        var first = state("a")
        var second = state("b")
        _ = first.update(peers: [], now: t0)
        _ = second.update(peers: [], now: t0.addingTimeInterval(2))

        let firstSeen = AutomationPeerAnnouncement(deviceID: "a", deviceName: "A", dashboardID: dashboard, claim: first.claim)
        let secondSeen = AutomationPeerAnnouncement(deviceID: "b", deviceName: "B", dashboardID: dashboard, claim: second.claim)

        XCTAssertEqual(first.update(peers: [secondSeen], now: t0.addingTimeInterval(3)), .runs(alsoOpenOn: ["B"]))
        XCTAssertEqual(second.update(peers: [firstSeen], now: t0.addingTimeInterval(3)), .heldBy("A"))
        XCTAssertNil(second.claim, "the later one stops saying it runs")
    }

    func testRunHereTakesOverAndTheOtherComputerYields() {
        var foh = state("foh")
        var backup = state("backup")
        _ = foh.update(peers: [], now: t0)
        let fohSeen = { AutomationPeerAnnouncement(deviceID: "foh", deviceName: "FOH", dashboardID: self.dashboard, claim: foh.claim) }
        XCTAssertEqual(backup.update(peers: [fohSeen()], now: t0.addingTimeInterval(1)), .heldBy("FOH"))

        XCTAssertEqual(backup.runHere(peers: [fohSeen()], now: t0.addingTimeInterval(60)), .runs(alsoOpenOn: ["FOH"]))
        let backupSeen = AutomationPeerAnnouncement(deviceID: "backup", deviceName: "Backup", dashboardID: dashboard, claim: backup.claim)
        XCTAssertEqual(foh.update(peers: [backupSeen], now: t0.addingTimeInterval(61)), .heldBy("Backup"))
        XCTAssertNil(foh.claim)
    }

    func testWhenTheRunningComputerGoesAwayTheHeldOneTakesOver() {
        var me = state()
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        XCTAssertEqual(me.update(peers: [foh], now: t0), .heldBy("FOH Mac"))
        XCTAssertEqual(me.update(peers: [], now: t0.addingTimeInterval(30)), .runs(alsoOpenOn: []))
        XCTAssertNotNil(me.claim)
    }

    func testATakeoverOutranksAnOlderComputerComingBack() {
        // FOH was running, Backup took over, then FOH dropped off the network and came back.
        var foh = state("foh")
        let backup = AutomationPeerAnnouncement(deviceID: "backup", deviceName: "Backup", dashboardID: dashboard,
                                                claim: AutomationRunnerClaim(epoch: 1, since: 2_000))
        _ = foh.update(peers: [], now: t0)
        XCTAssertEqual(foh.update(peers: [backup], now: t0.addingTimeInterval(5)), .heldBy("Backup"))
    }

    func testWithoutAutomationsThereIsNothingToClaim() {
        var me = AutomationRunnerState(deviceID: "me")
        me.setDashboard(nil)
        XCTAssertEqual(me.update(peers: [peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 1))], now: t0),
                       .runs(alsoOpenOn: []))
        XCTAssertNil(me.claim)
    }

    func testOpeningAnotherDashboardDropsTheClaim() {
        var me = state()
        _ = me.update(peers: [], now: t0)
        me.setDashboard("DASH-2")
        XCTAssertNil(me.claim)
    }

    // MARK: - Just opened: looking for another computer first

    func testWhileLookingItHoldsInsteadOfClaiming() {
        var me = state()
        me.lookingUntil = t0.addingTimeInterval(2)
        XCTAssertEqual(me.update(peers: [], now: t0), .looking)
        XCTAssertNil(me.claim, "it doesn't tell the network it runs the dashboard yet")
        XCTAssertEqual(me.update(peers: [], now: t0.addingTimeInterval(2)), .runs(alsoOpenOn: []))
        XCTAssertNotNil(me.claim)
    }

    func testWhileLookingAComputerAlreadyRunningItWins() {
        var me = state()
        me.lookingUntil = t0.addingTimeInterval(2)
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        XCTAssertEqual(me.update(peers: [foh], now: t0), .heldBy("FOH Mac"))
    }

    func testEachDecisionSaysWhySendsAreHeld() {
        XCTAssertNil(AutomationRunnerDecision.runs(alsoOpenOn: ["FOH Mac"]).holdReason)
        XCTAssertEqual(AutomationRunnerDecision.heldBy("FOH Mac").holdReason, "FOH Mac runs automations")
        XCTAssertEqual(AutomationRunnerDecision.looking.holdReason, "Looking for other computers")
    }

    // MARK: - Applying the decision

    /// A coordinator whose wake-ups are collected instead of slept on.
    @MainActor
    private func lookingCoordinator() -> (AutomationRunnerCoordinator, GraphAutomationRuntime, Wakeups) {
        let coordinator = AutomationRunnerCoordinator()
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .alwaysSend }
        coordinator.runtime = runtime
        let wakeups = Wakeups()
        coordinator.schedule = { delay, work in wakeups.pending.append((delay, work)) }
        return (coordinator, runtime, wakeups)
    }

    @MainActor
    private final class Wakeups {
        var pending: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
    }

    @MainActor
    func testANewlyOpenedDashboardHoldsUntilTheNetworkHasAnswered() {
        let (coordinator, runtime, wakeups) = lookingCoordinator()
        var announced: [AutomationRunnerClaim?] = []
        coordinator.announce = { _, claim in announced.append(claim) }

        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: nil, now: t0)
        XCTAssertEqual(coordinator.decision, .looking)
        XCTAssertEqual(runtime.outsideSendHold(userInfo: [:]), .held("Looking for other computers"))
        XCTAssertEqual(announced, [nil])
        XCTAssertEqual(wakeups.pending.last?.delay ?? 0, AutomationRunnerCoordinator.maxLookSeconds, accuracy: 0.01,
                       "with no answer from the network it gives up waiting after a while")

        // The network answers a second later: a short settle, then it runs.
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: t0.addingTimeInterval(1), now: t0.addingTimeInterval(1))
        XCTAssertEqual(coordinator.decision, .looking)
        XCTAssertEqual(wakeups.pending.last?.delay ?? 0, AutomationRunnerCoordinator.settleSeconds, accuracy: 0.01)

        coordinator.clock = { self.t0.addingTimeInterval(1 + AutomationRunnerCoordinator.settleSeconds) }
        wakeups.pending.last?.work()
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: [:]))
        XCTAssertNotNil(announced.last ?? nil, "now it says it runs the dashboard")
    }

    @MainActor
    func testANewlyOpenedDashboardThatFindsTheRunnerHolds() {
        let (coordinator, _, _) = lookingCoordinator()
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: nil, now: t0)
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [foh], discovering: true, browsedAt: t0.addingTimeInterval(1), now: t0.addingTimeInterval(1))
        XCTAssertEqual(coordinator.decision, .heldBy("FOH Mac"))
    }

    @MainActor
    func testWhenTheNetworkAnsweredWellBeforeOpeningItRunsAtOnce() {
        let (coordinator, _, wakeups) = lookingCoordinator()
        coordinator.update(deviceID: "me", dashboardID: nil, peers: [], discovering: true, browsedAt: t0.addingTimeInterval(-30), now: t0.addingTimeInterval(-30))
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: t0.addingTimeInterval(-30), now: t0)
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertTrue(wakeups.pending.isEmpty)
    }

    @MainActor
    func testWithoutNetworkDiscoveryItRunsAtOnce() {
        let (coordinator, _, wakeups) = lookingCoordinator()
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: false, browsedAt: nil, now: t0)
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertTrue(wakeups.pending.isEmpty)
    }

    @MainActor
    func testRunHereDoesntWait() {
        let (coordinator, runtime, _) = lookingCoordinator()
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: nil, now: t0)
        coordinator.runHere(now: t0.addingTimeInterval(0.5))
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: [:]))
    }

    @MainActor
    func testATakeoverAfterTheRunnerLeavesDoesntWaitAgain() {
        let (coordinator, _, _) = lookingCoordinator()
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [foh], discovering: true, browsedAt: t0, now: t0)
        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [], discovering: true, browsedAt: t0, now: t0.addingTimeInterval(60))
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
    }

    @MainActor
    func testHeldWhileAnotherComputerRunsThenRunHereTakesOver() {
        let coordinator = AutomationRunnerCoordinator()
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .alwaysSend }
        coordinator.runtime = runtime
        var announced: [AutomationRunnerClaim?] = []
        coordinator.announce = { _, claim in announced.append(claim) }
        let foh = peer("FOH Mac", claim: AutomationRunnerClaim(epoch: 0, since: 500))

        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [foh], now: t0)
        XCTAssertEqual(coordinator.decision, .heldBy("FOH Mac"))
        XCTAssertFalse(runtime.allowsOutsideSends(userInfo: [:]))
        XCTAssertEqual(announced, [nil], "says it has the dashboard open, without a claim")

        coordinator.update(deviceID: "me", dashboardID: dashboard, peers: [foh], now: t0.addingTimeInterval(10))
        XCTAssertEqual(announced.count, 1, "nothing new to say")

        coordinator.runHere(now: t0.addingTimeInterval(20))
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: ["FOH Mac"]))
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: [:]))
        XCTAssertEqual(announced.last??.epoch, 1)
    }

    // MARK: - What goes on the network

    func testClaimRoundTripsThroughTheTXTRecord() {
        let claim = AutomationRunnerClaim(epoch: 3, since: 1_765_000_000.25)
        XCTAssertEqual(AutomationRunnerTXT.decodeClaim(AutomationRunnerTXT.encode(claim)), claim)
    }

    func testAMalformedClaimIsIgnored() {
        XCTAssertNil(AutomationRunnerTXT.decodeClaim(nil))
        XCTAssertNil(AutomationRunnerTXT.decodeClaim(""))
        XCTAssertNil(AutomationRunnerTXT.decodeClaim("x:y"))
    }
}
