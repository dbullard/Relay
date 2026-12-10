import XCTest
@testable import Relay

/// When another computer runs a dashboard's automations, a trigger that only this computer
/// receives (OSC, MIDI, a dB level, a keystroke) is passed to that computer, which does the send.
/// Triggers every computer gets for itself (timers, Planning Center, ProPresenter) aren't passed,
/// and nothing goes out twice.
@MainActor
final class TriggerFireHandoffTests: XCTestCase {

    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 1_000)
    /// Coordinators the tests read through callbacks, kept alive for the test.
    private var kept: [AnyObject] = []

    // MARK: - Helpers

    /// A shared-automation dashboard with one trigger node of each kind.
    private struct Board {
        let tab = DashboardTab(name: "MAIN", tiles: [])
        let osc = UUID(), midi = UUID(), db = UUID(), key = UUID()
        /// A Planning Center node: every computer gets those events itself.
        let pco = UUID()

        var graph: DashboardGraph {
            var graph = DashboardGraph()
            for (id, key) in [(osc, "moduleGroup.oscReceive"), (midi, "moduleGroup.midiReceive"),
                              (db, "moduleGroup.dbThreshold"), (self.key, "moduleGroup.keystroke"),
                              (pco, "moduleGroup.pcoItem")] {
                graph.moduleGroupNodeInstances.append(.init(id: id, groupKey: key))
            }
            graph.oscReceiveConfigByNodeId[osc.uuidString] = .init(addressFilter: "/go")
            graph.midiReceiveConfigByNodeId[midi.uuidString] = .init()
            graph.dbThresholdConfigByNodeId[db.uuidString] = .init()
            graph.keystrokeTriggerConfigByNodeId[self.key.uuidString] = .init(keyEquivalent: "g")
            return graph
        }
    }

    private func board() -> Board { Board() }

    private func runtime(for board: Board) -> GraphAutomationRuntime {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .alwaysSend }
        runtime.setUniversalGraph(board.graph)
        runtime.setActiveTabsSnapshot([board.tab], selectedTabId: board.tab.id)
        return runtime
    }

    private func coordinator(_ runtime: GraphAutomationRuntime) -> AutomationRunnerCoordinator {
        let coordinator = AutomationRunnerCoordinator()
        coordinator.runtime = runtime
        coordinator.schedule = { _, _ in }
        return coordinator
    }

    private func foh() -> AutomationPeerAnnouncement {
        AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard,
                                   claim: AutomationRunnerClaim(epoch: 0, since: 500))
    }

    /// A held computer, recording what it passes on.
    private func heldLaptop(_ board: Board) -> (GraphAutomationRuntime, AutomationRunnerCoordinator, () -> [(runner: String, fire: ForwardedTriggerFire)]) {
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        var sent: [(runner: String, fire: ForwardedTriggerFire)] = []
        coordinator.sendFireToRunner = { sent.append(($0, $1)) }
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [foh()], now: t0)
        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))
        kept.append(coordinator)
        return (runtime, coordinator, { sent })
    }

    @discardableResult
    private func fire(_ node: UUID, source: String? = nil, eventKind: String? = nil, text: String? = nil,
                      on runtime: GraphAutomationRuntime) -> Bool {
        var info: [AnyHashable: Any] = [TriggerNodeUserInfoKeys.triggerNodeId: node, "timestamp": Date()]
        if let source { info["source"] = source }
        if let eventKind { info["eventKind"] = eventKind }
        if let text { info[TriggerNodeUserInfoKeys.payloadText] = text }
        return runtime.handleTriggerFired(Notification(name: TriggerNodeNotifications.fired, object: nil, userInfo: info))
    }

    private func passed(_ node: UUID, kind: String = "osc", text: String? = "/go") -> ForwardedTriggerFire {
        ForwardedTriggerFire(dashboardID: dashboard, nodeId: node, kind: kind, eventKind: "osc.received",
                             text: text, number: 1, boolean: nil, address: "/go", localPort: 9000,
                             timestamp: t0, fromDeviceName: "Laptop")
    }

    private func fired(during body: () -> Void) -> [[AnyHashable: Any]] {
        var fired: [[AnyHashable: Any]] = []
        let token = NotificationCenter.default.addObserver(forName: TriggerNodeNotifications.fired, object: nil, queue: nil) { note in
            fired.append(note.userInfo ?? [:])
        }
        body()
        NotificationCenter.default.removeObserver(token)
        return fired
    }

    // MARK: - The held computer passes what only it receives

    func testAHeldComputerPassesOSCMIDIDbLevelAndKeystrokeTriggers() {
        let board = board()
        let (runtime, _, sent) = heldLaptop(board)

        fire(board.osc, source: "runtime.osc", text: "/go", on: runtime)
        fire(board.midi, source: "runtime.midi", on: runtime)
        fire(board.db, source: "runtime.dbReader", on: runtime)
        fire(board.key, source: "runtime.keystroke", on: runtime)

        XCTAssertEqual(sent().map(\.runner), ["foh-id", "foh-id", "foh-id", "foh-id"])
        XCTAssertEqual(sent().map(\.fire.kind), ["osc", "midi", "dbLevel", "keystroke"])
        XCTAssertEqual(sent().map(\.fire.nodeId), [board.osc, board.midi, board.db, board.key])
        XCTAssertEqual(sent().first?.fire.dashboardID, dashboard)
        XCTAssertEqual(sent().first?.fire.text, "/go")
    }

    func testAFirePostedByATriggerNodeOnScreenIsPassedToo() {
        // The Automation view's trigger nodes post fires with no source.
        let board = board()
        let (runtime, _, sent) = heldLaptop(board)

        fire(board.osc, on: runtime)

        XCTAssertEqual(sent().map(\.fire.kind), ["osc"])
    }

    func testTriggersEveryComputerGetsItselfArentPassed() {
        let board = board()
        let (runtime, _, sent) = heldLaptop(board)

        fire(board.pco, source: "runtime.pcoItemChanged", on: runtime)

        XCTAssertTrue(sent().isEmpty)
    }

    func testAPressedFireButtonIsntPassed() {
        // A press sends from the computer it's pressed on.
        let board = board()
        let (runtime, _, sent) = heldLaptop(board)

        fire(board.osc, eventKind: "manual.trigger", on: runtime)

        XCTAssertTrue(sent().isEmpty)
    }

    func testTheRunningComputerDoesntPassTriggersOn() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        var sent = 0
        coordinator.sendFireToRunner = { _, _ in sent += 1 }
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        fire(board.osc, source: "runtime.osc", on: runtime)

        XCTAssertEqual(sent, 0)
    }

    // MARK: - The running computer sends what's passed to it

    func testTheRunningComputerRunsAPassedTrigger() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        var accepted = false
        let fires = fired { accepted = coordinator.receiveForwardedFire(passed(board.osc)) }

        XCTAssertTrue(accepted)
        XCTAssertEqual(fires.count, 1)
        XCTAssertEqual(fires.first?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID, board.osc)
        XCTAssertEqual(fires.first?[TriggerNodeUserInfoKeys.payloadText] as? String, "/go")
        XCTAssertEqual(fires.first?[TriggerNodeUserInfoKeys.address] as? String, "/go")
        XCTAssertEqual(fires.first?["forwardedFrom"] as? String, "Laptop")
    }

    func testAPassedTriggerIsntPassedOnAgain() {
        // Even if the computer that got it starts holding in the meantime.
        let board = board()
        let (runtime, _, sent) = heldLaptop(board)

        let info: [AnyHashable: Any] = [TriggerNodeUserInfoKeys.triggerNodeId: board.osc, "forwardedFrom": "BOH"]
        runtime.handleTriggerFired(Notification(name: TriggerNodeNotifications.fired, object: nil, userInfo: info))

        XCTAssertTrue(sent().isEmpty)
    }

    func testAComputerThatIsHoldingRefusesPassedTriggers() {
        let board = board()
        let (_, coordinator, _) = heldLaptop(board)

        let fires = fired { XCTAssertFalse(coordinator.receiveForwardedFire(passed(board.osc))) }

        XCTAssertTrue(fires.isEmpty)
    }

    func testATriggerForAnotherDashboardIsRefused() {
        let board = board()
        let coordinator = coordinator(runtime(for: board))
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var other = passed(board.osc)
        other.dashboardID = "DASH-2"

        XCTAssertFalse(coordinator.receiveForwardedFire(other))
    }

    func testATriggerNodeThatIsntOnThisDashboardIsRefused() {
        let board = board()
        let coordinator = coordinator(runtime(for: board))
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        XCTAssertFalse(coordinator.receiveForwardedFire(passed(UUID())))
        XCTAssertFalse(coordinator.receiveForwardedFire(passed(board.pco)), "not a trigger only one computer gets")
    }

    // MARK: - Nothing goes out twice

    func testWhenTheRunningComputerGotTheTriggerToo_ItIsntSentAgain() {
        // OSC broadcast or a shared MIDI network reaches both computers.
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        XCTAssertTrue(fire(board.osc, source: "runtime.osc", on: runtime))
        clock = t0.addingTimeInterval(0.5)
        let fires = fired { XCTAssertTrue(coordinator.receiveForwardedFire(passed(board.osc))) }

        XCTAssertTrue(fires.isEmpty)
    }

    func testWhenThePassedTriggerArrivesFirst_TheRunningComputerDoesntSendItAgain() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        _ = coordinator.receiveForwardedFire(passed(board.osc))
        runtime.drainQueueForTesting()
        clock = t0.addingTimeInterval(0.5)

        XCTAssertFalse(fire(board.osc, source: "runtime.osc", on: runtime))
    }

    func testTheSameTriggerAgainLaterStillSends() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        _ = coordinator.receiveForwardedFire(passed(board.osc))
        runtime.drainQueueForTesting()
        clock = t0.addingTimeInterval(GraphAutomationRuntime.forwardedFireDedupeSeconds + 0.1)
        XCTAssertTrue(fire(board.osc, source: "runtime.osc", on: runtime))
        clock = clock.addingTimeInterval(GraphAutomationRuntime.forwardedFireDedupeSeconds + 0.1)
        let fires = fired { _ = coordinator.receiveForwardedFire(passed(board.osc)) }

        XCTAssertEqual(fires.count, 1)
    }

    func testTwoQuickTriggersOnlyTheHeldComputerGotBothSend() {
        // An OSC cue hit twice in half a second, reaching only the held computer.
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        let fires = fired {
            _ = coordinator.receiveForwardedFire(passed(board.osc))
            runtime.drainQueueForTesting()
            clock = t0.addingTimeInterval(0.5)
            _ = coordinator.receiveForwardedFire(passed(board.osc))
        }

        XCTAssertEqual(fires.count, 2)
    }

    func testThePassedTriggerTravelsAsJSON() throws {
        let fire = passed(UUID(), kind: "midi", text: nil)
        let decoded = try JSONDecoder().decode(ForwardedTriggerFire.self, from: JSONEncoder().encode(fire))
        XCTAssertEqual(decoded, fire)
    }
}

/// The linked-computer message that carries a trigger to the computer that runs the automations
/// (`POST /automation/triggerFire/v1`).
@MainActor
final class TriggerFireHandoffRouteTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("TriggerFireHandoff", in: self)
    private let clientID = "LINKED-CLIENT"
    private let secret = Data(repeating: 7, count: 32)

    private func host() -> LANSharedTabsService {
        let devices = DevicePairingStore.setEnabled(true, deviceId: clientID, deviceName: "Laptop", deviceKind: nil, in: [:])
        DevicePairingStore.save(devices, to: defaults)
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: clientID)
        return LANSharedTabsService(pairingSecretStore: store, defaults: defaults)
    }

    private func request(_ body: Data, deviceID: String, sign: Bool = true) -> String {
        let method = "POST", target = "/automation/triggerFire/v1"
        var s = "\(method) \(target) HTTP/1.1\r\nHost: relay.local\r\nX-Relay-Device-Id: \(deviceID)\r\n"
        if sign {
            let t = Int(Date().timeIntervalSince1970)
            let nonce = UUID().uuidString
            let sig = LANRequestSigner.signature(secret: secret, method: method, target: target, timestamp: t, nonce: nonce, body: body)
            s += "X-Relay-Timestamp: \(t)\r\nX-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(sig)\r\n"
        }
        return s + "Content-Length: \(body.count)\r\n\r\n" + String(decoding: body, as: UTF8.self)
    }

    private func status(_ data: Data) -> Int {
        Int(String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first ?? "") ?? 0
    }

    private func body() throws -> Data {
        try JSONEncoder().encode(ForwardedTriggerFire(
            dashboardID: "DASH-1", nodeId: UUID(), kind: "osc", eventKind: nil, text: "/go", number: nil,
            boolean: nil, address: "/go", localPort: 9000, timestamp: Date(), fromDeviceName: "Spoofed"))
    }

    func testALinkedComputersTriggerIsHandedToTheRunner() throws {
        let service = host()
        var received: [ForwardedTriggerFire] = []
        service.onForwardedTriggerFire = { received.append($0); return true }

        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 202)
        XCTAssertEqual(received.map(\.kind), ["osc"])
        XCTAssertEqual(received.first?.fromDeviceName, "Laptop", "named from the link, not from what it says")
    }

    func testAStrangersTriggerIsRefused() throws {
        let service = host()
        var received = 0
        service.onForwardedTriggerFire = { _ in received += 1; return true }
        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: "STRANGER", sign: false))), 401)
        XCTAssertEqual(received, 0)
    }

    func testAComputerThatDoesntRunTheAutomationsSaysSo() throws {
        let service = host()
        service.onForwardedTriggerFire = { _ in false }
        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 409)
    }

    func testClosedWhileSharingIsOff() throws {
        defaults.set(false, forKey: "lan_sharing_enabled")
        let service = host()
        var received = 0
        service.onForwardedTriggerFire = { _ in received += 1; return true }
        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 404)
        XCTAssertEqual(received, 0)
    }
}
