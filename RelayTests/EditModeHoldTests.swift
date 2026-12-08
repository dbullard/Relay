import XCTest
@testable import Relay

/// A flow run while Live mode is off holds its sends outside this computer, and says so on
/// the node, while the rest of the flow (variables, utilities) keeps running.
final class EditModeHoldTests: XCTestCase {

    private final class StatusRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var statuses: [UUID: [GraphActionRunStatus]] = [:]
        private var consoleRuns: [UUID: Int] = [:]
        private var tokens: [NSObjectProtocol] = []

        init() {
            tokens.append(NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.runStatusChanged, object: nil, queue: nil
            ) { [weak self] note in
                guard let self,
                      let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID,
                      let status = note.userInfo?[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus else { return }
                self.lock.lock(); self.statuses[id, default: []].append(status); self.lock.unlock()
            })
            // A console with Qu actions and no device posts this each time its actions run.
            tokens.append(NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.consoleActionFailed, object: nil, queue: nil
            ) { [weak self] note in
                guard let self, let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
                self.lock.lock(); self.consoleRuns[id, default: 0] += 1; self.lock.unlock()
            })
        }

        func statuses(of id: UUID) -> [GraphActionRunStatus] {
            lock.lock(); defer { lock.unlock() }
            return statuses[id] ?? []
        }

        func consoleRuns(of id: UUID) -> Int {
            lock.lock(); defer { lock.unlock() }
            return consoleRuns[id] ?? 0
        }

        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }
    }

    private func link(_ from: UUID, to: UUID) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: "node:\(from.uuidString)", toTileId: to,
                  toPortId: "node:\(to.uuidString)", kind: .automation)
    }

    /// A Manual Trigger wired to an OSC Send, a console with Qu actions and a Set Variable.
    private func graph(trigger: UUID, osc: UUID, console: UUID, setVariable: UUID) -> DashboardGraph {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: trigger, groupKey: "moduleGroup.manualTrigger"),
            .init(id: osc, groupKey: "action.oscSend"),
            .init(id: console, groupKey: "destination.console"),
            .init(id: setVariable, groupKey: "action.setVariable")
        ]
        graph.quConsoleActionsByNodeId[console.uuidString] = [DashboardGraph.QuConsoleAction(kind: .sceneRecall)]
        graph.links = [link(trigger, to: osc), link(trigger, to: console), link(trigger, to: setVariable)]
        return graph
    }

    @MainActor
    private func run(_ runtime: GraphAutomationRuntime, from trigger: UUID, graph: inout DashboardGraph, sendsOutside: Bool) async {
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        var context = runtime.makeExecutionContext(tab: tab, graph: graph)
        context.sendsOutside = sendsOutside
        await runtime.executeGraphFlow(from: trigger, payload: GraphTriggerPayload(sourceNodeId: trigger),
                                       graph: &graph, tab: tab, context: context, visited: [])
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    @MainActor
    func testHeldFlowSendsNothingOutsideAndSaysSo() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let trigger = UUID(), osc = UUID(), console = UUID(), setVariable = UUID()
        var graph = graph(trigger: trigger, osc: osc, console: console, setVariable: setVariable)
        let recorder = StatusRecorder()

        await run(runtime, from: trigger, graph: &graph, sendsOutside: false)

        XCTAssertEqual(recorder.consoleRuns(of: console), 0, "the console's actions must not run")
        XCTAssertTrue(recorder.statuses(of: osc).contains { $0.isHeld }, "OSC Send shows it was held")
        XCTAssertFalse(recorder.statuses(of: osc).contains { !$0.isHeld }, "OSC Send must not try to send")
        XCTAssertFalse(recorder.statuses(of: setVariable).contains { $0.isHeld }, "Set Variable stays on this computer")
    }

    @MainActor
    func testFlowAllowedToSendStillRunsTheConsole() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let trigger = UUID(), osc = UUID(), console = UUID(), setVariable = UUID()
        var graph = graph(trigger: trigger, osc: osc, console: console, setVariable: setVariable)
        let recorder = StatusRecorder()

        await run(runtime, from: trigger, graph: &graph, sendsOutside: true)

        XCTAssertEqual(recorder.consoleRuns(of: console), 1)
        XCTAssertFalse(recorder.statuses(of: osc).contains { $0.isHeld })
    }

    func testRuntimeHoldsOutsideLiveModeUnlessOnPurpose() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .holdOutsideLiveMode }

        runtime.setLiveMode(false)
        XCTAssertFalse(runtime.allowsOutsideSends(userInfo: ["eventKind": "keystroke.trigger"]))
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: ["eventKind": "manual.trigger"]))

        runtime.setLiveMode(true)
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: ["eventKind": "keystroke.trigger"]))
    }

    func testRuntimeFollowsLiveModeNotifications() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .holdOutsideLiveMode }
        runtime.setLiveMode(false)

        NotificationCenter.default.post(name: .relayLiveModeDidChange, object: nil, userInfo: ["isLiveMode": true])

        let sends = expectation(description: "Live mode reaches the runtime")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            if runtime.allowsOutsideSends(userInfo: [:]) { sends.fulfill() }
        }
        wait(for: [sends], timeout: 2)
    }
}
