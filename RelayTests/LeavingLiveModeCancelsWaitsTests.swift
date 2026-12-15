import XCTest
@testable import Relay

/// Leaving Live mode stops automations that are waiting in a Delay or between a Repeater's
/// repeats, so nothing lands on a console or another computer after the service has ended.
@MainActor
final class LeavingLiveModeCancelsWaitsTests: XCTestCase {

    /// Counts how often each action node ran. The OSC Send nodes here have no address, so a
    /// run reports a failure instead of sending anything.
    private final class RunCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [UUID: Int] = [:]
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.runStatusChanged, object: nil, queue: nil
            ) { [weak self] note in
                guard let self,
                      let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID,
                      let status = note.userInfo?[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus,
                      status.isFailure else { return }
                self.lock.lock(); self.counts[id, default: 0] += 1; self.lock.unlock()
            }
        }

        func runs(of id: UUID) -> Int {
            lock.lock(); defer { lock.unlock() }
            return counts[id] ?? 0
        }

        deinit { token.map(NotificationCenter.default.removeObserver) }
    }

    private let trigger = UUID(), wait = UUID(), action = UUID(), sibling = UUID()

    private func link(_ from: UUID, port: String? = nil, to: UUID) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: port ?? "node:\(from.uuidString)", toTileId: to,
                  toPortId: "node:\(to.uuidString)", kind: .automation)
    }

    /// trigger → Delay (300 ms) → action, and trigger → sibling after the Delay.
    private func delayGraph() -> DashboardGraph {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: trigger, groupKey: "moduleGroup.manualTrigger"),
            .init(id: wait, groupKey: "utility.delay"),
            .init(id: action, groupKey: "action.oscSend"),
            .init(id: sibling, groupKey: "action.oscSend")
        ]
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: 300)
        graph.links = [link(trigger, to: wait), link(wait, to: action), link(trigger, to: sibling)]
        clearAddresses(in: &graph)
        return graph
    }

    private func clearAddresses(in graph: inout DashboardGraph) {
        for id in [action, sibling] {
            var config = DashboardGraph.OSCSendActionConfig()
            config.targetIP = ""
            graph.oscSendActionConfigByNodeId[id.uuidString] = config
        }
    }

    private func liveRuntime(
        _ graph: DashboardGraph,
        policy: OutsideActionPolicy = .holdOutsideLiveMode
    ) -> GraphAutomationRuntime {
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { policy }
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        runtime.setLiveMode(true)
        return runtime
    }

    private func fire(_ runtime: GraphAutomationRuntime, source: String = "runtime.osc") {
        _ = runtime.handleTriggerFired(Notification(
            name: TriggerNodeNotifications.fired, object: nil,
            userInfo: [TriggerNodeUserInfoKeys.triggerNodeId: trigger, TriggerNodeUserInfoKeys.source: source]
        ))
    }

    private func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    func testADelayStillRunsWhileLiveModeStaysOn() async {
        let runtime = liveRuntime(delayGraph()), counter = RunCounter()
        fire(runtime)
        await pause(900)
        XCTAssertEqual(counter.runs(of: action), 1)
        XCTAssertEqual(counter.runs(of: sibling), 1)
    }

    func testLeavingLiveModeStopsAnAutomationWaitingInADelay() async {
        let runtime = liveRuntime(delayGraph()), counter = RunCounter()
        fire(runtime)
        await pause(100)
        runtime.setLiveMode(false)
        await pause(800)
        XCTAssertEqual(counter.runs(of: action), 0, "the action after the Delay must not run")
        XCTAssertEqual(counter.runs(of: sibling), 0, "nor the branch the Delay was holding up")
    }

    func testGoingLiveAgainDoesNotBringTheAutomationBack() async {
        let runtime = liveRuntime(delayGraph()), counter = RunCounter()
        fire(runtime)
        await pause(100)
        runtime.setLiveMode(false)
        runtime.setLiveMode(true)
        await pause(800)
        XCTAssertEqual(counter.runs(of: action), 0)
    }

    func testAPressedTriggerWaitingInADelayStopsToo() async {
        let runtime = liveRuntime(delayGraph()), counter = RunCounter()
        fire(runtime, source: "canvas.button")
        await pause(100)
        runtime.setLiveMode(false)
        await pause(800)
        XCTAssertEqual(counter.runs(of: action), 0)
    }

    func testLeavingLiveModeStopsARepeaterPartWay() async {
        var graph = delayGraph()
        graph.moduleGroupNodeInstances[1] = .init(id: wait, groupKey: "utility.repeater")
        graph.repeaterActionConfigByNodeId[wait.uuidString] = .init(id: wait, outputCount: 1, repeatCount: 4, delayMs: 300)
        let output = GraphAutomationTraversal.repeaterOutputPortId(nodeId: wait, index: 0)
        graph.links = [link(trigger, to: wait), link(wait, port: output, to: action)]
        let runtime = liveRuntime(graph), counter = RunCounter()
        fire(runtime)
        await pause(150)
        XCTAssertEqual(counter.runs(of: action), 1, "the first repeat runs at once")
        runtime.setLiveMode(false)
        await pause(1300)
        XCTAssertEqual(counter.runs(of: action), 1, "no more repeats after leaving Live mode")
    }

    /// Exit Live Mode triggers fire just after Live mode turns off; their Delays must finish.
    func testAnExitLiveModeAutomationFinishesItsDelay() async {
        let runtime = liveRuntime(delayGraph()), counter = RunCounter()
        runtime.setLiveMode(false)
        fire(runtime, source: "runtime.appState.exitLiveMode")
        runtime.setLiveMode(false) // the dashboard's own snapshot repeats the state
        await pause(900)
        XCTAssertEqual(counter.runs(of: action), 1)
    }

    /// With "When Not Live" set to Send Anyway, Live mode doesn't decide what automations do.
    func testSendAnywayKeepsWaitingAutomations() async {
        let runtime = liveRuntime(delayGraph(), policy: .alwaysSend), counter = RunCounter()
        fire(runtime)
        await pause(100)
        runtime.setLiveMode(false)
        await pause(800)
        XCTAssertEqual(counter.runs(of: action), 1)
    }
}
