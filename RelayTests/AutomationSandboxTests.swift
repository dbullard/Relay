import XCTest
@testable import Relay

/// Sandbox mode: automations run and say what they would send, and nothing is sent. The OSC
/// Send nodes have no address, so "it tried to send" shows up as a failure.
final class AutomationSandboxTests: FlowTestCase {
    private var sandbox: AutomationSandbox { .shared }

    override func setUp() async throws {
        sandbox.setOn(false)
        sandbox.clearLog()
    }

    override func tearDown() async throws {
        sandbox.setOn(false)
        sandbox.clearLog()
    }

    private func sendBoard() -> DashboardGraph {
        board([(first, "action.oscSend")], links: [link(trigger, to: first)])
    }

    private func assertOnlyLogged(_ recorder: Recorder, _ id: UUID, line: UInt = #line) {
        XCTAssertEqual(recorder.sends(of: id), 0, "it tried to send", line: line)
        let holds = recorder.holds(of: id)
        XCTAssertEqual(holds.count, 1, line: line)
        guard case .held(let text)? = holds.first else { return }
        XCTAssertTrue(text.hasPrefix("Sandbox"), text, line: line)
    }

    // MARK: Nothing gets out

    func testAnAutomationIsLoggedAndNotSent() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setSandboxed(true)
        fire(runtime)
        await pause(200)
        assertOnlyLogged(recorder, first)
        XCTAssertEqual(sandbox.entries.map(\.kind), [.trigger, .notSent])
        XCTAssertEqual(sandbox.entries.map(\.title), ["Manual Trigger", "OSC Send"])
    }

    /// Fire and Button presses send during Hold Automations, but not here.
    func testAPressIsLoggedToo() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setSandboxed(true)
        fire(runtime, source: "canvas.button")
        await pause(200)
        assertOnlyLogged(recorder, first)
        XCTAssertEqual(sandbox.entries.first?.title, "Button tile")
    }

    func testEveryKindOfActionThatLeavesThisComputerIsHeldBack() {
        let keys = DashboardActionKind.allCases.map(\.rawValue) + ["action.httpRequest", "action.addedLater"]
        for key in keys where OutsideActionPolicy.leavesThisComputer(actionKey: key) {
            let node = UUID(), recorder = Recorder()
            var context = GraphAutomationRuntime.makeForTesting()
                .makeExecutionContext(tab: DashboardTab(name: "Test", tiles: []), graph: DashboardGraph())
            context.isSandboxed = true
            sandbox.clearLog()
            GraphActionExecutor.execute(actionKey: key, nodeId: node, graph: DashboardGraph(), context: context)
            assertOnlyLogged(recorder, node)
            XCTAssertEqual(sandbox.entries.map(\.kind), [.notSent], key)
        }
    }

    /// The Run button on a node has no automation behind it, so it asks the switch itself.
    func testTheRunButtonOnANodeIsLoggedWhileTheSwitchIsOn() {
        let recorder = Recorder()
        sandbox.setOn(true)
        GraphActionExecutor.execute(actionKey: "action.oscSend", nodeId: first, graph: sendBoard(), context: nil)
        assertOnlyLogged(recorder, first)
        sandbox.setOn(false)
        GraphActionExecutor.execute(actionKey: "action.oscSend", nodeId: first, graph: sendBoard(), context: nil)
        XCTAssertEqual(recorder.sends(of: first), 1)
    }

    // MARK: When it runs

    func testItRunsOutsideLiveModeAndOnAComputerThatDoesntSend() async {
        for prepare in [{ $0.setLiveMode(false) }, { $0.setRunnerHold("FOH sends instead") }] as [(GraphAutomationRuntime) -> Void] {
            let runtime = liveRuntime(sendBoard()), recorder = Recorder()
            prepare(runtime)
            runtime.setSandboxed(true)
            fire(runtime)
            await pause(200)
            assertOnlyLogged(recorder, first)
        }
    }

    /// The computer that sends isn't in sandbox mode, so handing it the trigger would really send.
    func testATriggerIsntPassedToTheComputerThatSends() async {
        let runtime = liveRuntime(sendBoard())
        var passedOn = 0
        runtime.onHeldTriggerFire = { _ in passedOn += 1 }
        runtime.setRunnerHold("FOH sends instead")
        fire(runtime)
        await pause(200)
        XCTAssertEqual(passedOn, 1)
        runtime.setSandboxed(true)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(passedOn, 1)
    }

    func testHoldAutomationsStillHolds() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setSandboxed(true)
        runtime.setAutomationsHeld(true)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(recorder.holds(of: first), [.automationsHeld])
    }

    // MARK: Turning it on and off

    func testAnAutomationWaitingInADelayDoesntCrossOver() async {
        for startsSandboxed in [true, false] {
            let runtime = liveRuntime(delayBoard()), recorder = Recorder()
            runtime.setSandboxed(startsSandboxed)
            fire(runtime)
            await pause(100)
            runtime.setSandboxed(!startsSandboxed)
            await pause(700)
            XCTAssertEqual(recorder.sends(of: first), 0)
            XCTAssertEqual(recorder.holds(of: first), [])
        }
    }

    func testTurningItOffLetsTheNextFireSend() async {
        let runtime = liveRuntime(sendBoard()), recorder = Recorder()
        runtime.setSandboxed(true)
        runtime.setSandboxed(false)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(recorder.sends(of: first), 1)
    }

    /// Holds the tab the way an open dashboard does.
    private final class Dashboard {
        var tab: DashboardTab
        init(_ tab: DashboardTab) { self.tab = tab }
    }

    /// The gear never got the step the rehearsal moved to, so the first real press must send
    /// the one that was next before it.
    func testTogglesAndCountersGoBackWhenItIsTurnedOff() async {
        var graph = board([(first, "utility.toggle"), (second, "utility.counter")],
                          links: [link(trigger, to: first), link(trigger, to: second)])
        graph.counterNodeConfigByNodeId[second.uuidString] = .init(id: second, threshold: 5, currentCount: 2)
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let dashboard = Dashboard(tab), runtime = GraphAutomationRuntime.makeForTesting()
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        runtime.setActiveTabProvider { dashboard.tab }
        runtime.setActiveTabGraphUpdater { _, graph in
            dashboard.tab.graph = graph
            runtime.setActiveTabsSnapshot([dashboard.tab], selectedTabId: dashboard.tab.id)
        }
        func isOn() -> Bool? { dashboard.tab.graph?.toggleNodeConfigByNodeId[first.uuidString]?.currentState }
        func count() -> Int? { dashboard.tab.graph?.counterNodeConfigByNodeId[second.uuidString]?.currentCount }

        runtime.setSandboxed(true)
        fire(runtime)
        await pause(600)
        XCTAssertEqual(isOn(), true)
        XCTAssertEqual(count(), 3)
        runtime.setSandboxed(false)
        await pause(200)
        XCTAssertEqual(isOn(), false)
        XCTAssertEqual(count(), 2)
    }

    // MARK: The log

    func testTurningItOnStartsANewLogAndTurningItOffKeepsIt() {
        sandbox.setOn(true)
        sandbox.log(.notSent, title: "OSC Send", detail: "/go")
        sandbox.setOn(false)
        XCTAssertEqual(sandbox.entries.count, 1)
        sandbox.setOn(true)
        XCTAssertEqual(sandbox.entries, [])
    }

    func testTheLogDropsItsOldestLines() {
        for number in 0...AutomationSandbox.longestLog { sandbox.log(.done, title: "\(number)") }
        XCTAssertEqual(sandbox.entries.count, AutomationSandbox.longestLog)
        XCTAssertEqual(sandbox.entries.first?.title, "1")
    }

    func testWhatTheLogSays() {
        let console = UUID()
        XCTAssertEqual(GraphActionExecutor.sandboxText(ofMIDI: [0x90, 60, 100]), "Note On 60, velocity 100, channel 1 (90 3C 64)")
        XCTAssertEqual(GraphActionExecutor.sandboxText(of: .console(.setChannelName(externalDeviceId: console, channel: 3, name: "Ana"))),
                       "Channel 3 name \u{201C}Ana\u{201D}")
        XCTAssertEqual(GraphActionExecutor.sandboxText(
            of: .console(.setChannelParameter(externalDeviceId: console, channel: 3, parameter: .mute, value: 1))), "Mute channel 3")

        var graph = sendBoard()
        graph.oscSendActionConfigByNodeId[first.uuidString]?.targetIP = "10.0.0.5"
        graph.oscSendActionConfigByNodeId[first.uuidString]?.targetPort = 53000
        graph.oscSendActionConfigByNodeId[first.uuidString]?.address = "/cue/1/start"
        graph.oscSendActionConfigByNodeId[first.uuidString]?.arguments = []
        XCTAssertEqual(GraphActionExecutor.sandboxText(actionKey: "action.oscSend", nodeId: first, graph: graph, context: nil),
                       "/cue/1/start to 10.0.0.5:53000")
    }

    /// Relay's own commands stay on this computer, so a Button tile still runs them.
    func testWhichButtonTileCommandsAreHeldBack() {
        XCTAssertNil(ButtonModuleAction.internalCommand(.resetSpl).sandboxText)
        let osc = OSCButtonAction(endpoint: OSCEndpoint(host: "10.0.0.5", port: 8000), address: "/go", argument: .int(1))
        XCTAssertEqual(ButtonModuleAction.osc(osc).sandboxText, "/go 1 to 10.0.0.5:8000")
        XCTAssertNotNil(ButtonModuleAction.midi(MIDIButtonAction()).sandboxText)
    }
}
