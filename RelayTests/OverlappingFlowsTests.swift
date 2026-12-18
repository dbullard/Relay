import XCTest
@testable import Relay

/// Automations that wait at the same time share the Toggles, Counters and variables on the
/// board. Each one used to run on its own copy from when it started and write all of it back
/// at the end, so presses during a Delay were lost and other automations' results undone.
@MainActor
final class OverlappingFlowsTests: XCTestCase {
    /// Runs of the "On" and "Off" actions: each is an OSC send with no address, which fails at once.
    private final class Runs: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [UUID: Int] = [:]
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.runStatusChanged, object: nil, queue: nil
            ) { [weak self] note in
                guard let self, let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID,
                      let status = note.userInfo?[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus,
                      status.isFailure else { return }
                self.lock.lock()
                self.counts[id, default: 0] += 1
                self.lock.unlock()
            }
        }

        func of(_ id: UUID) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return counts[id] ?? 0
        }

        deinit { token.map(NotificationCenter.default.removeObserver) }
    }

    /// Holds the graph the way an open dashboard does.
    private final class Dashboard {
        var tab: DashboardTab
        var universal: DashboardGraph?
        init(_ tab: DashboardTab, universal: DashboardGraph?) { (self.tab, self.universal) = (tab, universal) }
        var graph: DashboardGraph { universal ?? tab.graph! }
    }

    private let first = UUID(), second = UUID(), wait = UUID(), on = UUID(), off = UUID()
    private let toggleA = UUID(), toggleB = UUID(), counter = UUID(), variable = UUID()

    private func link(_ from: UUID, _ port: String? = nil, to: UUID) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: port ?? "node:\(from.uuidString)",
                  toTileId: to, toPortId: "node:\(to.uuidString)", kind: .automation)
    }

    private func port(_ toggle: UUID, on: Bool) -> String {
        GraphAutomationTraversal.toggleOutputPortId(nodeId: toggle, isOn: on)
    }

    private func graph(_ nodes: [(UUID, String)], delay: Int, links: [GraphLink]) -> DashboardGraph {
        var graph = DashboardGraph()
        let common = [(first, "moduleGroup.manualTrigger"), (second, "moduleGroup.manualTrigger"),
                      (wait, "utility.delay"), (on, "action.oscSend"), (off, "action.oscSend")]
        graph.moduleGroupNodeInstances = (common + nodes).map { .init(id: $0.0, groupKey: $0.1) }
        graph.delayActionConfigByNodeId[wait.uuidString] = .init(id: wait, delayMs: delay)
        for id in [on, off] {
            var config = DashboardGraph.OSCSendActionConfig()
            config.targetIP = ""
            graph.oscSendActionConfigByNodeId[id.uuidString] = config
        }
        graph.links = links
        return graph
    }

    /// `savesReachRuntime` is off for a dashboard that hasn't redrawn since the last save.
    private func open(
        _ graph: DashboardGraph, shared: Bool = false, savesReachRuntime: Bool = true
    ) async -> (GraphAutomationRuntime, Dashboard) {
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = shared ? .universal : .perTab
        tab.graph = shared ? nil : graph
        let dashboard = Dashboard(tab, universal: shared ? graph : nil)
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .holdOutsideLiveMode }
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        runtime.setUniversalGraph(dashboard.universal)
        runtime.setActiveTabProvider { dashboard.tab }
        runtime.setActiveTabGraphUpdater { _, graph in
            if shared { dashboard.universal = graph } else { dashboard.tab.graph = graph }
            guard savesReachRuntime else { return }
            runtime.setActiveTabsSnapshot([dashboard.tab], selectedTabId: dashboard.tab.id)
            runtime.setUniversalGraph(dashboard.universal)
        }
        runtime.setLiveMode(true)
        await pause(100)
        return (runtime, dashboard)
    }

    private func fire(_ runtime: GraphAutomationRuntime, _ trigger: UUID, text: String? = nil) {
        var info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: trigger, TriggerNodeUserInfoKeys.source: "canvas.button"
        ]
        info[TriggerNodeUserInfoKeys.payloadText] = text
        _ = runtime.handleTriggerFired(Notification(name: TriggerNodeNotifications.fired, object: nil, userInfo: info))
    }

    private func pause(_ milliseconds: UInt64) async {
        try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
    }

    /// first → Toggle A; On → the On action and a Delay, Off → the Off action.
    private func toggleThenDelay() -> DashboardGraph {
        graph([(toggleA, "utility.toggle")], delay: 2_000, links: [
            link(first, to: toggleA), link(toggleA, port(toggleA, on: true), to: on),
            link(toggleA, port(toggleA, on: false), to: off), link(toggleA, port(toggleA, on: true), to: wait)
        ])
    }

    func test_togglePressedAgainWhileItsDelayWaits_takesTheOtherBranch() async {
        for shared in [false, true] {
            let (runtime, dashboard) = await open(toggleThenDelay(), shared: shared)
            let runs = Runs()
            fire(runtime, first)
            await pause(600)
            XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleA.uuidString]?.currentState, true, "Shows at once")
            fire(runtime, first)
            await pause(2_600)
            XCTAssertEqual(runs.of(on), 1)
            XCTAssertEqual(runs.of(off), 1)
            XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleA.uuidString]?.currentState, false,
                           "The first press ending must not turn it back on")
        }
    }

    func test_counterAfterADelay_countsEveryPress() async {
        var graph = graph([(counter, "utility.counter")], delay: 1_500, links: [
            link(first, to: wait), link(wait, to: counter), link(counter, to: on)
        ])
        graph.counterNodeConfigByNodeId[counter.uuidString] = .init(id: counter, threshold: 2)
        for shared in [false, true] {
            let (runtime, _) = await open(graph, shared: shared)
            let runs = Runs()
            fire(runtime, first)
            await pause(600)
            fire(runtime, first)
            await pause(2_500)
            XCTAssertEqual(runs.of(on), 1)
        }
    }

    func test_waitingAutomation_leavesAnotherAutomationsToggleAlone() async {
        var graph = graph([(toggleA, "utility.toggle"), (toggleB, "utility.toggle")], delay: 1_200, links: [
            link(first, to: toggleA), link(toggleA, port(toggleA, on: true), to: wait), link(second, to: toggleB)
        ])
        graph.toggleNodeConfigByNodeId[toggleB.uuidString] = .init(id: toggleB)
        let (runtime, dashboard) = await open(graph)
        fire(runtime, first)
        await pause(400)
        fire(runtime, second)
        await pause(1_600)
        XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleA.uuidString]?.currentState, true)
        XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleB.uuidString]?.currentState, true)
    }

    /// Two automations in the same moment, before the dashboard has handed its graph back.
    func test_twoSavesBeforeTheDashboardRedraws_keepBoth() async {
        let graph = graph([(toggleA, "utility.toggle"), (toggleB, "utility.toggle")], delay: 0, links: [
            link(first, to: toggleA), link(second, to: toggleB)
        ])
        let (runtime, dashboard) = await open(graph, shared: true, savesReachRuntime: false)
        fire(runtime, first)
        fire(runtime, second)
        await pause(500)
        XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleA.uuidString]?.currentState, true)
        XCTAssertEqual(dashboard.graph.toggleNodeConfigByNodeId[toggleB.uuidString]?.currentState, true)
    }

    func test_anOlderWaitingAutomation_doesNotPutBackItsVariableText() async {
        var graph = graph([(variable, "utility.variable")], delay: 1_200, links: [
            link(first, to: variable), link(first, to: wait), link(second, to: variable)
        ])
        graph.variableNodeConfigByNodeId[variable.uuidString] = .init(id: variable, name: "Message")
        let (runtime, dashboard) = await open(graph)
        fire(runtime, first, text: "older")
        await pause(400)
        XCTAssertEqual(dashboard.graph.variableNodeConfigByNodeId[variable.uuidString]?.currentTextValue, "older")
        fire(runtime, second, text: "newer")
        await pause(1_600)
        XCTAssertEqual(dashboard.graph.variableNodeConfigByNodeId[variable.uuidString]?.currentTextValue, "newer")
    }

    /// A change made in the editor during the wait stays, and a deleted node doesn't come back.
    func test_editsMadeDuringADelay_stay() async {
        let (runtime, dashboard) = await open(toggleThenDelay())
        fire(runtime, first)
        await pause(400)
        dashboard.tab.graph?.delayActionConfigByNodeId[wait.uuidString]?.delayMs = 50
        dashboard.tab.graph?.moduleGroupNodeInstances.removeAll { $0.id == toggleA }
        dashboard.tab.graph?.toggleNodeConfigByNodeId[toggleA.uuidString] = nil
        runtime.setActiveTabsSnapshot([dashboard.tab], selectedTabId: dashboard.tab.id)
        await pause(2_200)
        XCTAssertEqual(dashboard.graph.delayActionConfigByNodeId[wait.uuidString]?.delayMs, 50)
        XCTAssertNil(dashboard.graph.toggleNodeConfigByNodeId[toggleA.uuidString])
    }
}
