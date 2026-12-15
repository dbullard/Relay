import Network
import XCTest
@testable import Relay

/// Hold Automations with linked computers: whichever computer runs the dashboard's automations
/// is the one that holds, and the others show what it says.
@MainActor
final class HoldAutomationsSharingTests: XCTestCase {
    private let dashboard = "DASH-1"
    private var now = Date(timeIntervalSince1970: 10_000)
    private var coordinator: AutomationRunnerCoordinator!
    private var asked: [(runner: String, request: AutomationHoldRequest)] = []
    private var announcedHeld: [Bool] = []

    override func setUp() async throws {
        coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = GraphAutomationRuntime.makeForTesting()
        coordinator.runtime.outsideActionPolicy = { .alwaysSend }
        coordinator.schedule = { _, _ in }
        coordinator.clock = { [unowned self] in now }
        coordinator.sendHoldToRunner = { [unowned self] in asked.append(($0, $1)) }
        coordinator.announce = { [unowned self] _, _ in announcedHeld.append(coordinator.isHeld) }
    }

    private func foh(since: TimeInterval = 500, isHeld: Bool = false) -> AutomationPeerAnnouncement {
        AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                   claim: AutomationRunnerClaim(epoch: 0, since: since), isHeld: isHeld)
    }

    private func see(_ peers: [AutomationPeerAnnouncement]) {
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: peers, now: now)
    }

    private var holdsSends: Bool {
        coordinator.runtime.outsideSendHold(userInfo: [:]) == .automationsHeld
    }

    // MARK: This computer runs the automations

    func testHoldingWhereTheAutomationsRunHoldsAndTellsTheOthers() {
        see([])
        coordinator.setHeld(true)
        XCTAssertTrue(coordinator.isHeld)
        XCTAssertTrue(holdsSends)
        XCTAssertEqual(announcedHeld.last, true)
        XCTAssertTrue(asked.isEmpty)
        coordinator.setHeld(false)
        XCTAssertFalse(holdsSends)
        XCTAssertEqual(announcedHeld.last, false)
    }

    func testHoldWorksOnADashboardWithNoAutomationsOrNetwork() {
        coordinator.setHeld(true)
        XCTAssertTrue(holdsSends)
    }

    func testALinkedComputerCanHoldAndResumeIt() {
        see([])
        XCTAssertTrue(coordinator.receiveHold(.init(dashboardID: dashboard, isHeld: true)))
        XCTAssertTrue(holdsSends)
        XCTAssertTrue(coordinator.receiveHold(.init(dashboardID: dashboard, isHeld: false)))
        XCTAssertFalse(holdsSends)
    }

    func testAHoldForAnotherDashboardIsRefused() {
        see([])
        XCTAssertFalse(coordinator.receiveHold(.init(dashboardID: "OTHER", isHeld: true)))
        XCTAssertFalse(coordinator.isHeld)
    }

    /// Two dashboard windows both hear a Button tile's command: the second mustn't undo it.
    func testOnePressHeardTwiceTogglesOnce() {
        coordinator.toggleHeld()
        coordinator.toggleHeld()
        XCTAssertTrue(coordinator.isHeld)
        now += 1
        coordinator.toggleHeld()
        XCTAssertFalse(coordinator.isHeld)
    }

    // MARK: Another computer runs them

    func testHoldingHereAsksTheComputerThatRunsThem() {
        see([foh()])
        coordinator.setHeld(true)
        XCTAssertEqual(asked.map(\.runner), ["foh-id"])
        XCTAssertEqual(asked.map(\.request), [.init(dashboardID: dashboard, isHeld: true)])
        XCTAssertTrue(coordinator.isHeld)
    }

    func testItShowsWhatTheRunningComputerSays() {
        see([foh(isHeld: true)])
        XCTAssertTrue(coordinator.isHeld)
        see([foh(isHeld: false)])
        XCTAssertFalse(coordinator.isHeld)
        XCTAssertTrue(asked.isEmpty)
    }

    /// The network still says "not held" for a moment after FOH took the request.
    func testAPressIsntUndoneByOldNews() {
        see([foh()])
        coordinator.setHeld(true)
        coordinator.holdRequestFinished(runnerDeviceID: "foh-id", problem: nil)
        see([foh()])
        XCTAssertTrue(coordinator.isHeld)
        see([foh(isHeld: true)])
        see([foh(isHeld: false)]) // someone resumed at FOH
        XCTAssertFalse(coordinator.isHeld)
    }

    func testOldNewsIsBelievedInTheEnd() {
        see([foh()])
        coordinator.setHeld(true)
        coordinator.holdRequestFinished(runnerDeviceID: "foh-id", problem: nil)
        now += 60
        see([foh()])
        XCTAssertFalse(coordinator.isHeld, "FOH isn't held, so this computer mustn't say it is")
    }

    func testAHoldThatDidntReachTheRunningComputerSaysSo() {
        see([foh()])
        coordinator.setHeld(true)
        coordinator.holdRequestFinished(runnerDeviceID: "foh-id", problem: "FOH didn’t answer.")
        XCTAssertFalse(coordinator.isHeld)
        XCTAssertEqual(coordinator.holdProblem, .init(runnerName: "FOH", wantedHeld: true, reason: "FOH didn’t answer."))
        coordinator.dismissHoldProblem()
        XCTAssertNil(coordinator.holdProblem)
    }

    func testTakingOverHoldsHere() {
        see([foh()])
        coordinator.setHeld(true)
        coordinator.holdRequestFinished(runnerDeviceID: "foh-id", problem: "FOH didn’t answer.")
        coordinator.takeOverAndHold(now: now)
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: ["FOH"]))
        XCTAssertTrue(holdsSends)
        XCTAssertNil(coordinator.holdProblem)
    }

    // MARK: The running computer changes

    func testTheHoldStaysWhenTheRunningComputerLeaves() {
        see([foh(isHeld: true)])
        see([])
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        XCTAssertTrue(holdsSends)
    }

    /// A computer that outranks this one joins while this one holds: the hold goes with the
    /// automations, or they'd start sending from there.
    func testTheHoldFollowsTheAutomationsToAnotherComputer() {
        see([])
        coordinator.setHeld(true)
        see([foh(since: 1)])
        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
        XCTAssertEqual(asked.map(\.request), [.init(dashboardID: dashboard, isHeld: true)])
        XCTAssertTrue(coordinator.isHeld)
    }

    func testAHoldPressedWhileFindingLinkedComputersCarriesOver() {
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], discovering: true, now: now)
        XCTAssertEqual(coordinator.decision, .looking)
        coordinator.setHeld(true)
        see([foh()])
        XCTAssertEqual(asked.map(\.request), [.init(dashboardID: dashboard, isHeld: true)])
        XCTAssertTrue(coordinator.isHeld)
    }

    /// A laptop left held at home yesterday joins the computer running today's service.
    func testAnOldHoldDoesntSpreadToTheRunningComputer() {
        see([])
        coordinator.setHeld(true)
        now += 24 * 3600
        see([foh(since: 1)])
        XCTAssertTrue(asked.isEmpty)
        XCTAssertFalse(coordinator.isHeld)
    }

    // MARK: On the network

    func testTheHoldIsAnnouncedToLinkedComputers() {
        let defaults = TestDefaults.make("HoldSharing", in: self)
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: "foh-id", deviceName: "FOH", deviceKind: nil, in: [:]), to: defaults)
        let service = LANSharedTabsService(pairingSecretStore: InMemoryPairingSecretStore(), defaults: defaults)
        coordinator.connect(to: service)
        see([])
        coordinator.setHeld(true)
        XCTAssertTrue(service.advertisedAutomationsHeld)

        var peer = LANSharedTabsService.Peer(endpointKey: "192.0.2.1:38475", deviceId: "foh-id", deviceName: "FOH",
                                             deviceKind: nil, requiresPairing: true, host: .init("192.0.2.1"),
                                             port: 38475, lastSeen: now)
        peer.automationDashboardID = dashboard
        peer.automationClaim = AutomationRunnerClaim(epoch: 0, since: 500)
        peer.automationsHeld = true
        service.addPeerForTesting(peer)
        XCTAssertEqual(service.automationAnnouncements().first?.isHeld, true)
        XCTAssertEqual(service.onAutomationHoldRequest?(.init(dashboardID: dashboard, isHeld: false)), true)
        XCTAssertFalse(service.advertisedAutomationsHeld)
    }
}

/// The linked-computer message that holds or resumes (`POST /automation/hold/v1`).
@MainActor
final class HoldAutomationsRouteTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("HoldRoute", in: self)
    private let clientID = "LINKED-CLIENT"
    private let secret = Data(repeating: 7, count: 32)
    private var received: [AutomationHoldRequest] = []

    private func host(runsAutomations: Bool = true) -> LANSharedTabsService {
        DevicePairingStore.save(
            DevicePairingStore.setEnabled(true, deviceId: clientID, deviceName: "Laptop", deviceKind: nil, in: [:]), to: defaults)
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: clientID)
        let service = LANSharedTabsService(pairingSecretStore: store, defaults: defaults)
        service.onAutomationHoldRequest = { [unowned self] in
            if runsAutomations { received.append($0) }
            return runsAutomations
        }
        return service
    }

    private func status(_ service: LANSharedTabsService, deviceID: String, sign: Bool = true) throws -> Int {
        let body = try JSONEncoder().encode(AutomationHoldRequest(dashboardID: "DASH-1", isHeld: true))
        let method = "POST", target = "/automation/hold/v1"
        var s = "\(method) \(target) HTTP/1.1\r\nHost: relay.local\r\nX-Relay-Device-Id: \(deviceID)\r\n"
        if sign {
            let t = Int(Date().timeIntervalSince1970), nonce = UUID().uuidString
            let sig = LANRequestSigner.signature(secret: secret, method: method, target: target, timestamp: t, nonce: nonce, body: body)
            s += "X-Relay-Timestamp: \(t)\r\nX-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(sig)\r\n"
        }
        s += "Content-Length: \(body.count)\r\n\r\n" + String(decoding: body, as: UTF8.self)
        let answer = String(decoding: service.route(request: s), as: UTF8.self)
        return Int(answer.split(separator: " ").dropFirst().first ?? "") ?? 0
    }

    func testALinkedComputersHoldIsTaken() throws {
        XCTAssertEqual(try status(host(), deviceID: clientID), 202)
        XCTAssertEqual(received, [.init(dashboardID: "DASH-1", isHeld: true)])
    }

    func testAStrangersHoldIsRefused() throws {
        XCTAssertEqual(try status(host(), deviceID: "STRANGER", sign: false), 401)
        XCTAssertEqual(try status(host(), deviceID: clientID, sign: false), 401)
        XCTAssertTrue(received.isEmpty)
    }

    func testAComputerThatDoesntRunTheAutomationsSaysSo() throws {
        XCTAssertEqual(try status(host(runsAutomations: false), deviceID: clientID), 409)
    }

    func testClosedWhileSharingIsOff() throws {
        defaults.set(false, forKey: "lan_sharing_enabled")
        XCTAssertEqual(try status(host(), deviceID: clientID), 404)
    }
}
