import Network
import XCTest
@testable import Relay

/// Which dashboard a computer has open, for deciding who runs its automations: per-tab
/// automations count as much as shared ones, and copies of a dashboard whose automations
/// differ are shown, with a way to make them separate dashboards.
@MainActor
final class AutomationDashboardIdentityTests: XCTestCase {
    private typealias Identity = AutomationDashboardIdentity
    private let t0 = Date(timeIntervalSince1970: 10_000)
    private var kept: [AnyObject] = []

    private func link(_ from: UUID = UUID(), _ to: UUID = UUID()) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: "out", toTileId: to, toPortId: "in", kind: .automation, isEnabled: true)
    }

    /// A tab with per-tab automation and one link, like CFAWCDef.relay.
    private func perTabTab() -> DashboardTab {
        var tab = DashboardTab(name: "Main", tiles: [])
        tab.automationMode = .perTab
        var graph = DashboardGraph()
        graph.links = [link()]
        tab.graph = graph
        return tab
    }

    private func sharedDashboard() -> (tabs: [DashboardTab], graph: DashboardGraph) {
        var tab = DashboardTab(name: "Main", tiles: [])
        tab.automationMode = .universal
        var graph = DashboardGraph()
        graph.links = [link()]
        return ([tab], graph)
    }

    private func coordinator() -> AutomationRunnerCoordinator {
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.schedule = { _, _ in }
        kept.append(coordinator)
        return coordinator
    }

    private func foh(_ dashboardID: String, fingerprint: String?) -> AutomationPeerAnnouncement {
        AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboardID,
                                   claim: AutomationRunnerClaim(epoch: 0, since: 500), fingerprint: fingerprint)
    }

    // MARK: Per-tab automation

    func testADashboardWithPerTabAutomationIsCoordinated() {
        let tabs = [perTabTab()]

        let id = Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: nil))

        XCTAssertNotNil(id, "before, only the shared graph counted, so both computers sent")
    }

    func testTwoComputersWithTheSamePerTabDashboardOneHolds() {
        let tabs = [perTabTab()]
        let id = Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: nil))!
        let coordinator = coordinator()

        coordinator.update(deviceID: "laptop-id", dashboardID: id, peers: [foh(id, fingerprint: nil)], now: t0)

        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
    }

    func testASharedAutomationDashboardKeepsTheIdEarlierRelaysSay() {
        let (tabs, graph) = sharedDashboard()

        XCTAssertEqual(Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: graph)), graph.id.uuidString)
    }

    func testTheSharedGraphDoesntCountWhenNoTabUsesIt() {
        var (tabs, graph) = sharedDashboard()
        tabs[0].automationMode = .perTab
        graph.links = [link()]

        XCTAssertNil(Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: graph)))
    }

    func testATabJoinedFromAComputerThatRunsItDoesntCount() {
        var tab = perTabTab()
        tab.syncGroupID = "group-1"
        tab.syncIsOwner = false

        XCTAssertNil(Identity.dashboardID(of: Identity.parts(tabs: [tab], universalGraph: nil)))
    }

    func testATabWithoutAutomationsDoesntCount() {
        var tab = perTabTab()
        tab.graph?.links = []

        XCTAssertNil(Identity.dashboardID(of: Identity.parts(tabs: [tab], universalGraph: nil)))
    }

    // MARK: Fingerprint

    func testTheSameAutomationsHaveTheSameFingerprint() throws {
        let tabs = [perTabTab()]
        let parts = Identity.parts(tabs: tabs, universalGraph: nil)
        // Read back as another computer would, from the file.
        let reloaded = try JSONDecoder().decode([DashboardTab].self, from: JSONEncoder().encode(tabs))

        XCTAssertEqual(Identity.fingerprint(of: parts), Identity.fingerprint(of: Identity.parts(tabs: reloaded, universalGraph: nil)))
    }

    func testMovingNodesOrCountersCountingDoesntChangeTheFingerprint() {
        var tab = perTabTab()
        let counter = UUID()
        tab.graph?.counterNodeConfigByNodeId[counter.uuidString] = .init()
        let before = Identity.fingerprint(of: Identity.parts(tabs: [tab], universalGraph: nil))

        tab.graph?.tileLayouts[counter] = TileGraphLayout(position: CGPoint(x: 400, y: 80))
        tab.graph?.counterNodeConfigByNodeId[counter.uuidString]?.currentCount = 2

        XCTAssertEqual(Identity.fingerprint(of: Identity.parts(tabs: [tab], universalGraph: nil)), before)
    }

    func testAddingANodeOrLinkChangesTheFingerprint() {
        var tab = perTabTab()
        let before = Identity.fingerprint(of: Identity.parts(tabs: [tab], universalGraph: nil))

        tab.graph?.wordTriggerConfigByNodeId[UUID().uuidString] = .init(rules: [.init(phrase: "Amen")])
        let withNode = Identity.fingerprint(of: Identity.parts(tabs: [tab], universalGraph: nil))
        tab.graph?.links.append(link())
        let withLink = Identity.fingerprint(of: Identity.parts(tabs: [tab], universalGraph: nil))

        XCTAssertNotEqual(withNode, before)
        XCTAssertNotEqual(withLink, withNode)
    }

    func testTheFingerprintDoesntDependOnTheOrderSettingsAreStored() {
        var first = perTabTab()
        var second = first
        let ids = (0..<20).map { _ in UUID().uuidString }
        for id in ids { first.graph?.toggleNodeConfigByNodeId[id] = .init() }
        for id in ids.reversed() { second.graph?.toggleNodeConfigByNodeId[id] = .init() }

        XCTAssertEqual(Identity.fingerprint(of: Identity.parts(tabs: [first], universalGraph: nil)),
                       Identity.fingerprint(of: Identity.parts(tabs: [second], universalGraph: nil)))
    }

    // MARK: Different versions

    func testAComputerWithADifferentVersionIsShown() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa",
                           peers: [foh("DASH", fingerprint: "bbbb")], now: t0)

        XCTAssertEqual(coordinator.decision, .heldBy("FOH"), "still one runs, so nothing double-sends")
        XCTAssertEqual(coordinator.differentVersionOn, ["FOH"])
        XCTAssertEqual(
            HeldActionsBadgeReason.make(decision: coordinator.decision, isLive: true, policy: .holdOutsideLiveMode,
                                        differentVersionOn: coordinator.differentVersionOn),
            .differentVersion(["FOH"], thisComputerRuns: false))
    }

    func testTheSameVersionShowsNothing() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa",
                           peers: [foh("DASH", fingerprint: "aaaa")], now: t0)

        XCTAssertEqual(coordinator.differentVersionOn, [])
    }

    func testAnOlderRelayThatSaysNoFingerprintShowsNothing() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa",
                           peers: [foh("DASH", fingerprint: nil)], now: t0)

        XCTAssertEqual(coordinator.differentVersionOn, [])
    }

    func testTheRunningComputerIsToldToo() {
        let coordinator = coordinator()
        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa", peers: [], now: t0)
        var holding = foh("DASH", fingerprint: "bbbb")
        holding = AutomationPeerAnnouncement(deviceID: holding.deviceID, deviceName: holding.deviceName,
                                             dashboardID: "DASH", claim: nil, fingerprint: "bbbb")

        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa", peers: [holding], now: t0)

        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: ["FOH"]))
        XCTAssertEqual(
            HeldActionsBadgeReason.make(decision: coordinator.decision, isLive: true, policy: .holdOutsideLiveMode,
                                        differentVersionOn: coordinator.differentVersionOn),
            .differentVersion(["FOH"], thisComputerRuns: true))
    }

    func testMakingItSeparateGivesItItsOwnId() {
        var (tabs, graph) = sharedDashboard()
        tabs.append(perTabTab())
        var optionalGraph: DashboardGraph? = graph
        let before = Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: optionalGraph))

        Identity.separate(tabs: &tabs, universalGraph: &optionalGraph)

        let after = Identity.dashboardID(of: Identity.parts(tabs: tabs, universalGraph: optionalGraph))
        XCTAssertNotNil(after)
        XCTAssertNotEqual(after, before)
        XCTAssertNotEqual(optionalGraph?.id, graph.id)
        XCTAssertEqual(optionalGraph?.links, graph.links, "the automations themselves stay")
    }

    func testTheFingerprintIsSaidOnTheNetwork() {
        let defaults = TestDefaults.make("AutomationDashboardIdentity", in: self)
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        let coordinator = coordinator()
        coordinator.connect(to: service)

        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "aaaa", peers: [], now: t0)
        XCTAssertEqual(service.advertisedAutomationFingerprint, "aaaa")
        coordinator.update(deviceID: "laptop-id", dashboardID: "DASH", fingerprint: "cccc", peers: [], now: t0)

        XCTAssertEqual(service.advertisedAutomationFingerprint, "cccc")
    }

    func testAPeersFingerprintReachesTheDecision() {
        let defaults = TestDefaults.make("AutomationDashboardIdentityPeers", in: self)
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "foh-id", deviceName: "FOH", deviceKind: nil, in: [:]),
            to: defaults)
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        var peer = LANSharedTabsService.Peer(endpointKey: "192.0.2.1:38475", deviceId: "foh-id", deviceName: "FOH",
                                             deviceKind: nil, requiresPairing: true, host: "192.0.2.1", port: 38475,
                                             lastSeen: t0)
        peer.automationDashboardID = "DASH"
        peer.automationClaim = AutomationRunnerClaim(epoch: 0, since: 500)
        peer.automationFingerprint = "bbbb"
        service.addPeerForTesting(peer)

        XCTAssertEqual(service.automationAnnouncements().first?.fingerprint, "bbbb")
    }
}
