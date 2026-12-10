import XCTest
@testable import Relay

/// When another computer runs a dashboard's automations, a trigger word heard on this one is
/// passed to that computer, which does the send. The mic can be on any linked computer and
/// nothing goes out twice. The transcription tile underlines the words that can fire.
@MainActor
final class WordTriggerHandoffTests: XCTestCase {

    private let dashboard = "DASH-1"
    private let t0 = Date(timeIntervalSince1970: 1_000)

    // MARK: - Helpers

    private func transcriptionTile() -> DashboardTileModel {
        let module = DashboardModuleModel(kind: .liveTranscription(LiveTranscriptionModuleModel()), order: 0)
        return DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
    }

    /// A shared-automation dashboard with a Live Transcription tile and a standalone Word Trigger
    /// node listening for "David". The tab's own graph is empty, as it is under shared automation.
    private struct Board {
        let tab: DashboardTab
        let graph: DashboardGraph
        let wordNode: UUID
        let rule: DashboardGraph.WordTriggerRule
        var tileId: UUID { tab.tiles[0].id }
    }

    private func board(cooldown: Double = 0) -> Board {
        let tab = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        var graph = DashboardGraph()
        let wordNode = UUID()
        graph.moduleGroupNodeInstances.append(.init(id: wordNode, groupKey: "moduleGroup.wordTrigger"))
        var rule = DashboardGraph.WordTriggerRule(phrase: "David")
        rule.cooldownSeconds = cooldown
        graph.wordTriggerConfigByNodeId[wordNode.uuidString] = .init(rules: [rule])
        return Board(tab: tab, graph: graph, wordNode: wordNode, rule: rule)
    }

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

    private func foh(claim: AutomationRunnerClaim? = AutomationRunnerClaim(epoch: 0, since: 500)) -> AutomationPeerAnnouncement {
        AutomationPeerAnnouncement(deviceID: "foh-id", deviceName: "FOH", dashboardID: dashboard, claim: claim)
    }

    private func hear(_ text: String, on board: Board, runtime: GraphAutomationRuntime) {
        let entry = TranscriptEntry(id: UUID(), timestamp: Date(), sourceId: UUID(), sourceDisplayName: "MD",
                                    rawText: text, displayText: text, isFinal: true, confidence: 1)
        var payload = TranscriptOutputPayload(latestEntry: entry, window: [entry], inputLevel: 0)
        payload.changedEntries = [entry]
        runtime.handleLiveTranscriptionPublish(Notification(
            name: .liveTranscriptionDidPublish, object: nil,
            userInfo: ["tileId": board.tileId, "payload": payload]))
    }

    private func passed(_ board: Board) -> ForwardedWordTrigger {
        ForwardedWordTrigger(
            dashboardID: dashboard, nodeId: board.wordNode, ruleId: board.rule.id, phrase: "David",
            sourceId: UUID().uuidString, sourceName: "MD", matchedText: "Thanks David",
            timestamp: Date(), fromDeviceName: "Laptop")
    }

    /// Word Trigger node ids that fired while `body` ran.
    private func fired(during body: () -> Void) -> [UUID] {
        var fired: [UUID] = []
        let token = NotificationCenter.default.addObserver(forName: TriggerNodeNotifications.fired, object: nil, queue: nil) { note in
            if let id = note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID { fired.append(id) }
        }
        body()
        NotificationCenter.default.removeObserver(token)
        return fired
    }

    // MARK: - The held computer passes what it hears

    func testAHeldComputerPassesAWordItHearsToTheComputerThatRunsTheAutomations() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        var sent: [(runner: String, trigger: ForwardedWordTrigger)] = []
        coordinator.sendToRunner = { sent.append(($0, $1)) }

        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [foh()], now: t0)
        XCTAssertEqual(coordinator.decision, .heldBy("FOH"))

        hear("Thanks David", on: board, runtime: runtime)

        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.runner, "foh-id")
        XCTAssertEqual(sent.first?.trigger.dashboardID, dashboard)
        XCTAssertEqual(sent.first?.trigger.nodeId, board.wordNode)
        XCTAssertEqual(sent.first?.trigger.ruleId, board.rule.id)
    }

    func testTheRunningComputerDoesntPassWordsOn() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        var sent = 0
        coordinator.sendToRunner = { _, _ in sent += 1 }

        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], now: t0)
        XCTAssertEqual(coordinator.decision, .runs(alsoOpenOn: []))
        hear("Thanks David", on: board, runtime: runtime)

        XCTAssertEqual(sent, 0)
    }

    func testWhileStillLookingThereIsNoComputerToPassTo() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        var sent = 0
        coordinator.sendToRunner = { _, _ in sent += 1 }

        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [], discovering: true, browsedAt: nil, now: t0)
        XCTAssertEqual(coordinator.decision, .looking)
        hear("Thanks David", on: board, runtime: runtime)

        XCTAssertEqual(sent, 0)
    }

    // MARK: - The running computer sends it

    func testTheRunningComputerRunsAWordPassedToIt() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        var accepted = false
        let ids = fired { accepted = coordinator.receiveForwarded(passed(board)) }

        XCTAssertTrue(accepted)
        XCTAssertEqual(ids, [board.wordNode])
    }

    func testAComputerThatIsHoldingRefusesPassedWords() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "laptop-id", dashboardID: dashboard, peers: [foh()], now: t0)

        var accepted = true
        let ids = fired { accepted = coordinator.receiveForwarded(passed(board)) }

        XCTAssertFalse(accepted, "it doesn't run the automations, so it can't send them")
        XCTAssertEqual(ids, [])
    }

    func testAWordForAnotherDashboardIsRefused() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: "DASH-2", peers: [], now: t0)

        var accepted = true
        let ids = fired { accepted = coordinator.receiveForwarded(passed(board)) }

        XCTAssertFalse(accepted)
        XCTAssertEqual(ids, [])
    }

    func testAWordWhoseRuleIsntOnThisDashboardIsRefused() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var unknown = passed(board)
        unknown = ForwardedWordTrigger(
            dashboardID: unknown.dashboardID, nodeId: unknown.nodeId, ruleId: UUID(), phrase: unknown.phrase,
            sourceId: unknown.sourceId, sourceName: unknown.sourceName, matchedText: unknown.matchedText,
            timestamp: unknown.timestamp, fromDeviceName: unknown.fromDeviceName)

        XCTAssertEqual(fired { _ = coordinator.receiveForwarded(unknown) }, [])
    }

    // MARK: - Nothing goes out twice

    func testWhenTheRunningComputerHeardTheWordToo_ItSendsOnce() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        // The other computer finishes the line a moment later than this one.
        var clock = t0
        runtime.triggerClock = { clock }
        let ids = fired {
            hear("Thanks David", on: board, runtime: runtime)
            clock = t0.addingTimeInterval(1.5)
            _ = coordinator.receiveForwarded(passed(board))
        }

        XCTAssertEqual(ids, [board.wordNode])
    }

    func testWhenThePassedWordArrivesFirst_TheRunningComputerDoesntSendItAgain() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)

        var clock = t0
        runtime.triggerClock = { clock }
        let ids = fired {
            _ = coordinator.receiveForwarded(passed(board))
            clock = t0.addingTimeInterval(1.5)
            hear("Thanks David", on: board, runtime: runtime)
        }

        XCTAssertEqual(ids, [board.wordNode])
    }

    // MARK: - Underlines

    func testTheTileUnderlinesWordsFromTheSharedGraph() {
        let board = board()
        let runtime = runtime(for: board)
        XCTAssertNil(board.tab.graph, "under shared automation the tab has no graph of its own")

        let rules = runtime.wordTriggerRules(heardBy: board.tileId, on: board.tab)

        XCTAssertEqual(rules.map(\.phrase), ["David"])
    }

    func testTheTileUnderlinesItsOwnTabsWordsUnderPerTabAutomation() {
        var tab = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        tab.automationMode = .perTab
        var graph = DashboardGraph()
        let node = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tab.id, groupKey: "moduleGroup.transcription")
        graph.wordTriggerConfigByNodeId[node.uuidString] = .init(rules: [.init(phrase: "Amen")])
        tab.graph = graph
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)

        XCTAssertEqual(runtime.wordTriggerRules(heardBy: tab.tiles[0].id, on: tab).map(\.phrase), ["Amen"])
    }

    func testThePassedWordTravelsAsJSON() throws {
        let trigger = passed(board())
        let decoded = try JSONDecoder().decode(ForwardedWordTrigger.self, from: JSONEncoder().encode(trigger))
        XCTAssertEqual(decoded, trigger)
    }
}

/// The linked-computer message that carries a heard trigger word to the computer that runs the
/// automations (`POST /automation/wordTrigger/v1`).
@MainActor
final class WordTriggerHandoffRouteTests: XCTestCase {
    private lazy var defaults: UserDefaults = TestDefaults.make("WordTriggerHandoff", in: self)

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
        let method = "POST", target = "/automation/wordTrigger/v1"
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
        try JSONEncoder().encode(ForwardedWordTrigger(
            dashboardID: "DASH-1", nodeId: UUID(), ruleId: UUID(), phrase: "David", sourceId: "S",
            sourceName: "MD", matchedText: "Thanks David", timestamp: Date(), fromDeviceName: "Spoofed"))
    }

    func testALinkedComputersWordIsHandedToTheRunner() throws {
        let service = host()
        var received: [ForwardedWordTrigger] = []
        service.onForwardedWordTrigger = { received.append($0); return true }

        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 202)
        XCTAssertEqual(received.map(\.phrase), ["David"])
        XCTAssertEqual(received.first?.fromDeviceName, "Laptop", "named from the link, not from what it says")
    }

    func testAStrangersWordIsRefused() throws {
        let service = host()
        var received = 0
        service.onForwardedWordTrigger = { _ in received += 1; return true }

        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: "STRANGER", sign: false))), 401)
        XCTAssertEqual(received, 0)
    }

    func testAComputerThatDoesntRunTheAutomationsSaysSo() throws {
        let service = host()
        service.onForwardedWordTrigger = { _ in false }
        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 409)
    }

    func testClosedWhileSharingIsOff() throws {
        defaults.set(false, forKey: "lan_sharing_enabled")
        let service = host()
        var received = 0
        service.onForwardedWordTrigger = { _ in received += 1; return true }
        XCTAssertEqual(status(service.route(request: request(try body(), deviceID: clientID))), 404)
        XCTAssertEqual(received, 0)
    }
}

extension WordTriggerHandoffTests {
    func testTheSameWordSaidAgainLaterStillFires() {
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        let ids = fired {
            _ = coordinator.receiveForwarded(passed(board))
            clock = t0.addingTimeInterval(GraphAutomationRuntime.forwardedWordDedupeSeconds + 1)
            hear("Thanks again David", on: board, runtime: runtime)
        }

        XCTAssertEqual(ids, [board.wordNode, board.wordNode])
    }
}

extension WordTriggerHandoffTests {
    func testTwoPassedWordsAfterTheRulesCooldownBothFire() {
        // Said twice a second apart, heard only by the held computer: the rule's cooldown (none
        // here) decides, as for words heard on the running computer.
        let board = board()
        let runtime = runtime(for: board)
        let coordinator = coordinator(runtime)
        coordinator.update(deviceID: "foh-id", dashboardID: dashboard, peers: [], now: t0)
        var clock = t0
        runtime.triggerClock = { clock }

        let ids = fired {
            _ = coordinator.receiveForwarded(passed(board))
            clock = t0.addingTimeInterval(1)
            _ = coordinator.receiveForwarded(passed(board))
        }

        XCTAssertEqual(ids, [board.wordNode, board.wordNode])
    }
}
