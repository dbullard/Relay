import XCTest
@testable import Relay

/// A small automation board whose OSC Send nodes have no address: a run reports a failure
/// instead of sending anything, so a failure means "it tried to send".
@MainActor
class FlowTestCase: XCTestCase {

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [(id: UUID, status: GraphActionRunStatus, at: Date)] = []
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.runStatusChanged, object: nil, queue: nil
            ) { [weak self] note in
                guard let self,
                      let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID,
                      let status = note.userInfo?[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus else { return }
                self.lock.lock(); self.events.append((id, status, Date())); self.lock.unlock()
            }
        }

        private func events(of id: UUID) -> [(id: UUID, status: GraphActionRunStatus, at: Date)] {
            lock.lock(); defer { lock.unlock() }
            return events.filter { $0.id == id }
        }

        func sends(of id: UUID) -> Int { events(of: id).filter { $0.status.isFailure }.count }
        func sendTimes(of id: UUID) -> [Date] { events(of: id).filter { $0.status.isFailure }.map(\.at) }
        func holds(of id: UUID) -> [GraphActionRunStatus] { events(of: id).map(\.status).filter(\.isHeld) }

        deinit { token.map(NotificationCenter.default.removeObserver) }
    }

    let trigger = UUID(), wait = UUID(), wait2 = UUID(), first = UUID(), second = UUID()

    func link(_ from: UUID, port: String? = nil, to: UUID) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: port ?? "node:\(from.uuidString)", toTileId: to,
                  toPortId: "node:\(to.uuidString)", kind: .automation)
    }

    func board(_ nodes: [(UUID, String)], links: [GraphLink]) -> DashboardGraph {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: trigger, groupKey: "moduleGroup.manualTrigger")]
            + nodes.map { .init(id: $0.0, groupKey: $0.1) }
        for (id, key) in nodes where key == "action.oscSend" {
            var config = DashboardGraph.OSCSendActionConfig()
            config.targetIP = ""
            graph.oscSendActionConfigByNodeId[id.uuidString] = config
        }
        graph.links = links
        return graph
    }

    /// trigger → Delay (300 ms) → first
    func delayBoard() -> DashboardGraph {
        var graph = board([(wait, "utility.delay"), (first, "action.oscSend")],
                          links: [link(trigger, to: wait), link(wait, to: first)])
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: 300)
        return graph
    }

    func liveRuntime(_ graph: DashboardGraph, policy: OutsideActionPolicy = .holdOutsideLiveMode) -> GraphAutomationRuntime {
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { policy }
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        runtime.setLiveMode(true)
        return runtime
    }

    func fire(_ runtime: GraphAutomationRuntime, source: String = "runtime.osc") {
        _ = runtime.handleTriggerFired(Notification(
            name: TriggerNodeNotifications.fired, object: nil,
            userInfo: [TriggerNodeUserInfoKeys.triggerNodeId: trigger, TriggerNodeUserInfoKeys.source: source]
        ))
    }

    func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }
}

/// Hold Automations: nothing an automation does by itself reaches other gear until someone
/// resumes, while Live mode stays on and presses still work.
final class HoldAutomationsTests: FlowTestCase {

    private func sendBoard() -> DashboardGraph {
        board([(first, "action.oscSend")], links: [link(trigger, to: first)])
    }

    func testAHeldAutomationDoesntSendAndSaysWhy() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setAutomationsHeld(true)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(recorder.sends(of: first), 0)
        XCTAssertEqual(recorder.holds(of: first), [.held("Automations are held")])
    }

    func testResumingLetsTheNextFireSend() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setAutomationsHeld(true)
        runtime.setAutomationsHeld(false)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(recorder.sends(of: first), 1)
    }

    func testHoldStopsAnAutomationWaitingInADelayAndResumingDoesntBringItBack() async {
        let runtime = liveRuntime(delayBoard()), recorder = Recorder()
        fire(runtime)
        await pause(100)
        runtime.setAutomationsHeld(true)
        runtime.setAutomationsHeld(false)
        await pause(700)
        XCTAssertEqual(recorder.sends(of: first), 0)
    }

    /// Send Anyway is about Live mode; it doesn't get around Hold.
    func testHoldAppliesWithSendAnywayToo() async {
        let runtime = liveRuntime(delayBoard(), policy: .alwaysSend), recorder = Recorder()
        fire(runtime)
        await pause(100)
        runtime.setAutomationsHeld(true)
        fire(runtime)
        await pause(700)
        XCTAssertEqual(recorder.sends(of: first), 0)
    }

    /// Fired while held, still in its Delay when someone resumes: it must not send late.
    func testAnAutomationFiredWhileHeldStaysUnsentAfterResuming() async {
        let runtime = liveRuntime(delayBoard()), recorder = Recorder()
        runtime.setAutomationsHeld(true)
        fire(runtime)
        await pause(100)
        runtime.setAutomationsHeld(false)
        await pause(700)
        XCTAssertEqual(recorder.sends(of: first), 0)
    }

    func testFireAndButtonTilesStillSendWhileHeld() async {
        let runtime = liveRuntime(delayBoard()), recorder = Recorder()
        runtime.setAutomationsHeld(true)
        fire(runtime, source: "canvas.button")
        await pause(700)
        XCTAssertEqual(recorder.sends(of: first), 1)
        XCTAssertNil(runtime.outsideSendHold(userInfo: ["eventKind": "manual.trigger"]))
    }

    /// Pressing Live isn't asking for a particular automation, so those wait too.
    func testEnterAndExitLiveModeAutomationsAreHeld() {
        let runtime = liveRuntime(sendBoard())
        runtime.setAutomationsHeld(true)
        for source in ["runtime.appState.enterLiveMode", "runtime.appState.exitLiveMode"] {
            XCTAssertEqual(runtime.outsideSendHold(userInfo: [TriggerNodeUserInfoKeys.source: source]), .automationsHeld)
        }
    }

    // MARK: Hold commands from an App Control node (a Stream Deck over OSC or MIDI)

    private func appControlRuns(_ kind: DashboardGraph.AppControlActionConfig.ActionKind,
                                prepare: (GraphAutomationRuntime) -> Void) async -> Int {
        var graph = board([(first, "action.appControl")], links: [link(trigger, to: first)])
        graph.appControlActionConfigByNodeId[first.uuidString] = .init(actionKind: kind)
        let runtime = liveRuntime(graph)
        prepare(runtime)
        let runs = XCTestExpectation(description: "app control")
        runs.isInverted = false
        var count = 0
        let token = NotificationCenter.default.addObserver(
            forName: ActionNodeNotifications.appControl, object: nil, queue: nil
        ) { _ in count += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        fire(runtime)
        await pause(250)
        return count
    }

    func testAResumeCommandGetsThroughWhileHeld() async {
        let runs = await appControlRuns(.resumeAutomations) { $0.setAutomationsHeld(true) }
        XCTAssertEqual(runs, 1)
    }

    func testOtherAppControlsWaitWhileHeld() async {
        let runs = await appControlRuns(.selectNextTab) { $0.setAutomationsHeld(true) }
        XCTAssertEqual(runs, 0)
    }

    /// The computer that runs the automations does the command; done here too, a toggle would
    /// cancel itself out.
    func testAHoldCommandWaitsWhereAnotherComputerRunsTheAutomations() async {
        let runs = await appControlRuns(.toggleHoldAutomations) {
            $0.setRunnerHold("FOH sends instead")
            $0.setAutomationsHeld(true)
        }
        XCTAssertEqual(runs, 0)
    }
}

/// A Delay holds up what comes after it, not the trigger's other branches.
final class FlowBranchTimingTests: FlowTestCase {

    func testADelayDoesntHoldUpTheOtherBranches() async throws {
        var graph = board([(wait, "utility.delay"), (first, "action.oscSend"), (second, "action.oscSend")],
                          links: [link(trigger, to: wait), link(wait, to: first), link(trigger, to: second)])
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: 500)
        let runtime = liveRuntime(graph), recorder = Recorder()
        fire(runtime)
        await pause(200)
        XCTAssertEqual(recorder.sends(of: second), 1, "the other branch runs at once")
        XCTAssertEqual(recorder.sends(of: first), 0)
        await pause(700)
        XCTAssertEqual(recorder.sends(of: first), 1)
        XCTAssertEqual(recorder.sends(of: second), 1)
    }

    func testTwoDelaysCountFromTheSameMoment() async {
        var graph = board([(wait, "utility.delay"), (wait2, "utility.delay"),
                           (first, "action.oscSend"), (second, "action.oscSend")],
                          links: [link(trigger, to: wait), link(wait, to: first),
                                  link(trigger, to: wait2), link(wait2, to: second)])
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: 800)
        graph.delayActionConfigByNodeId[wait2.uuidString] = .init(id: wait2, delayMs: 200)
        let runtime = liveRuntime(graph), recorder = Recorder()
        fire(runtime)
        await pause(500)
        XCTAssertEqual(recorder.sends(of: second), 1, "200 ms, not 800 + 200")
        XCTAssertEqual(recorder.sends(of: first), 0)
        await pause(600)
        XCTAssertEqual(recorder.sends(of: first), 1)
    }

    /// Repeater → Delay → action spaces the repeats by the Delay; they mustn't all land at once.
    func testARepeaterStillWaitsForADelayInsideEachRepeat() async {
        var graph = board([(wait, "utility.repeater"), (wait2, "utility.delay"), (first, "action.oscSend")], links: [])
        graph.repeaterActionConfigByNodeId[wait.uuidString] = .init(id: wait, outputCount: 1, repeatCount: 3, delayMs: 0)
        graph.delayActionConfigByNodeId[wait2.uuidString] = .init(id: wait2, delayMs: 200)
        graph.links = [link(trigger, to: wait),
                       link(wait, port: GraphAutomationTraversal.repeaterOutputPortId(nodeId: wait, index: 0), to: wait2),
                       link(wait2, to: first)]
        let runtime = liveRuntime(graph), recorder = Recorder()
        fire(runtime)
        await pause(1100)
        let times = recorder.sendTimes(of: first)
        XCTAssertEqual(times.count, 3)
        for (earlier, later) in zip(times, times.dropFirst()) {
            XCTAssertGreaterThan(later.timeIntervalSince(earlier), 0.15)
        }
    }

    /// Both branches change the same board: neither's result may be lost.
    func testBranchesThatWaitKeepEachOthersResults() async {
        var graph = board([(wait, "utility.delay"), (wait2, "utility.delay"),
                           (first, "utility.counter"), (second, "utility.counter")],
                          links: [link(trigger, to: wait), link(wait, to: first),
                                  link(trigger, to: wait2), link(wait2, to: second)])
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: 150)
        graph.delayActionConfigByNodeId[wait2.uuidString] = .init(id: wait2, delayMs: 50)
        for id in [first, second] {
            graph.counterNodeConfigByNodeId[id.uuidString] = .init(id: id)
        }
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let runtime = liveRuntime(graph)
        let context = runtime.makeExecutionContext(tab: tab, graph: graph)
        await runtime.executeGraphFlow(from: trigger, payload: GraphTriggerPayload(sourceNodeId: trigger),
                                       graph: &graph, tab: tab, context: context, visited: [])
        XCTAssertEqual(graph.counterNodeConfigByNodeId[first.uuidString]?.currentCount, 1)
        XCTAssertEqual(graph.counterNodeConfigByNodeId[second.uuidString]?.currentCount, 1)
    }
}
