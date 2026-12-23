import XCTest
@testable import Relay

/// What the history says an automation did. The OSC Send nodes have no address, so a run
/// reports a failure instead of sending anything.
final class AutomationHistoryRunTests: FlowTestCase {
    private var folder: URL!
    private var file: AutomationHistoryFile!
    private var history: AutomationHistory!
    /// Read from whichever thread records something.
    private final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_773_590_400) }
    private let clock = Clock()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutomationHistory-\(UUID().uuidString)")
        file = AutomationHistoryFile(folder: folder)
        history = AutomationHistory(file: file, clock: { [clock] in clock.now }, deviceNames: { ["CANARY-RACK"] })
        history.appStarted()
    }

    override func tearDown() async throws {
        history = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func records(_ kinds: AutomationHistoryRecord.Kind...) -> [AutomationHistoryRecord] {
        history.flush()
        return file.records(from: .distantPast, to: .distantFuture).filter { kinds.isEmpty || kinds.contains($0.kind) }
    }

    private func savedText() -> String {
        history.flush()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }.joined()
    }

    /// trigger → first
    private func sendBoard() -> DashboardGraph {
        board([(first, "action.oscSend")], links: [link(trigger, to: first)])
    }

    private func recordedRuntime(_ graph: DashboardGraph) -> GraphAutomationRuntime {
        let runtime = liveRuntime(graph)
        runtime.history = history
        return runtime
    }

    // MARK: Fires and actions

    func testAFireAndItsActionShareARunID() async {
        fire(recordedRuntime(sendBoard()))
        await pause(200)
        let fires = records(.fired), actions = records(.action)
        XCTAssertEqual(fires.map(\.nodeID), [trigger])
        XCTAssertNotNil(fires.first?.runID)
        XCTAssertEqual(actions.map(\.outcome), [.started, .failed])
        XCTAssertEqual(actions.map(\.nodeID), [first, first])
        XCTAssertEqual(actions.map(\.nodeKey), ["action.oscSend", "action.oscSend"])
        XCTAssertEqual(actions.map(\.runID), [fires.first?.runID, fires.first?.runID])
        XCTAssertEqual(actions.last?.detail, "Set a target host before sending.")
    }

    func testAnActionHeldOutsideLiveModeIsRecordedAsHeld() async {
        let runtime = recordedRuntime(sendBoard())
        runtime.setLiveMode(false)
        fire(runtime)
        await pause(200)
        XCTAssertEqual(records(.action).map(\.outcome), [.heldLiveModeOff])
        XCTAssertEqual(records(.action).first?.runID, records(.fired).first?.runID)
    }

    func testAnActionHeldForAnotherComputerSaysSoWithoutItsName() async {
        let runtime = recordedRuntime(sendBoard())
        runtime.setRunnerHold("CANARY-MAC sends instead")
        runtime.setRunnerHold("CANARY-MAC sends instead")
        fire(runtime)
        await pause(200)
        runtime.setRunnerHold(nil)
        XCTAssertEqual(records(.action).map(\.outcome), [.heldOtherComputer])
        XCTAssertEqual(records(.holdStarted, .holdEnded).map(\.kind), [.holdStarted, .holdEnded])
        XCTAssertFalse(savedText().contains("CANARY"))
    }

    func testHoldAutomationsIsItsOwnReason() async {
        let runtime = recordedRuntime(sendBoard())
        runtime.setAutomationsHeld(false)
        runtime.setAutomationsHeld(true)
        fire(runtime)
        await pause(200)
        runtime.setAutomationsHeld(false)
        XCTAssertEqual(records(.action).map(\.outcome), [.heldAutomations])
        XCTAssertEqual(records(.automationsHeld, .automationsResumed).map(\.kind), [.automationsHeld, .automationsResumed])
    }

    func testLeavingLiveModeDuringADelayIsRecordedAsStopped() async {
        let runtime = recordedRuntime(delayBoard())
        fire(runtime)
        await pause(100)
        runtime.setLiveMode(false)
        await pause(500)
        XCTAssertEqual(records(.stoppedWaiting).map(\.runID), [records(.fired).first?.runID])
        XCTAssertEqual(records(.action), [])
    }

    func testAnAutomationThatFinishedWasntStopped() async {
        let runtime = recordedRuntime(delayBoard())
        fire(runtime)
        await pause(700)
        runtime.setLiveMode(false)
        await pause(100)
        XCTAssertEqual(records(.stoppedWaiting), [])
        XCTAssertEqual(records(.action).first?.runID, records(.fired).first?.runID, "the action after the Delay belongs to the fire")
    }

    func testATriggerWithNothingLinkedIsRecorded() {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: trigger, groupKey: "moduleGroup.time")]
        graph.timeTriggerConfigByNodeId[trigger.uuidString] = DashboardGraph.TimeTriggerConfig(
            mode: .interval, intervalSeconds: 1)
        let runtime = recordedRuntime(graph)
        runtime.handleTriggerPoll(clock.now)
        runtime.handleTriggerPoll(clock.now + 5)
        XCTAssertEqual(records(.firedNothingLinked).first?.nodeID, trigger)
        XCTAssertEqual(records(.fired), [])
    }

    /// A smart light's result goes on with the automation that switched it; it isn't a new fire.
    func testWhatRunsAfterASmartLightBelongsToTheSameFire() async {
        let light = UUID()
        let graph = board([(light, "action.smartLightControl"), (first, "action.oscSend")], links: [
            link(light, port: GraphAutomationTraversal.smartLightOutputPortId(nodeId: light, kind: "success"), to: first)
        ])
        let runtime = recordedRuntime(graph)
        let run = history.fired(nodeID: trigger)
        history.action(runID: run, nodeID: light, nodeKey: "action.smartLightControl", outcome: .started)
        runtime.handleSmartLightCompletion(Notification(
            name: ActionNodeNotifications.smartLightSucceeded, object: nil, userInfo: ["nodeId": light]), outcome: "success")
        await pause(200)
        XCTAssertEqual(records(.fired).count, 1)
        XCTAssertEqual(records(.action).filter { $0.nodeID == first }.map(\.runID), [run, run])
    }

    // MARK: Results

    private func result(_ name: Notification.Name, _ info: [AnyHashable: Any]) {
        history.noteResult(Notification(name: name, object: nil, userInfo: info))
    }

    func testASuccessAddressIsNotStored() {
        result(ActionNodeNotifications.runStatusChanged, [
            ActionNodeUserInfoKeys.nodeId: first,
            ActionNodeUserInfoKeys.runStatus: GraphActionRunStatus.succeeded("Sent to 192.0.2.5:8000")])
        XCTAssertEqual(records(.action).map(\.outcome), [.sent])
        XCTAssertNil(records(.action).first?.detail)
        XCTAssertFalse(savedText().contains("192.0.2"))
    }

    func testAFailureIsSavedWithoutAddressesOrDeviceNames() {
        result(ActionNodeNotifications.proPresenterTriggerFailed, [
            ActionNodeUserInfoKeys.nodeId: first,
            ActionNodeUserInfoKeys.errorMessage: "CANARY-RACK refused http://192.0.2.5:1025/v1?token=CANARY"])
        XCTAssertEqual(records(.action).first?.detail, "[name] refused [address]")
        XCTAssertFalse(savedText().contains("CANARY"))
    }

    func testAFailedConsoleNameSendSaysWhichConsole() {
        let console = UUID()
        result(ActionNodeNotifications.consoleSendFailed, [
            ActionNodeUserInfoKeys.externalDeviceId: console, ActionNodeUserInfoKeys.errorMessage: "Names: not connected"])
        XCTAssertEqual(records(.action).map(\.outcome), [.failed])
        XCTAssertEqual(records(.action).first?.subjectID, console.uuidString)
    }

    func testAConsoleActionJoinsTheFireThatRanIt() {
        let run = history.fired(nodeID: trigger)
        history.willRun(nodeID: first, nodeKey: "destination.console", runID: run)
        result(ActionNodeNotifications.consoleActionStarted, [ActionNodeUserInfoKeys.nodeId: first])
        result(ActionNodeNotifications.consoleActionSucceeded, [ActionNodeUserInfoKeys.nodeId: first])
        XCTAssertEqual(records(.action).map(\.outcome), [.started, .sent])
        XCTAssertEqual(records(.action).map(\.runID), [run, run])
        // Someone presses the node's own Send button much later.
        clock.now += 3600
        result(ActionNodeNotifications.consoleActionSucceeded, [ActionNodeUserInfoKeys.nodeId: first])
        XCTAssertNil(records(.action).last?.runID)
    }

    // MARK: Repeats

    func testAOneSecondTimerWritesOneLineAMinute() {
        for _ in 0..<3600 {
            clock.now += 1
            let run = history.fired(nodeID: trigger)
            history.action(runID: run, nodeID: first, nodeKey: "action.oscSend", outcome: .started)
        }
        let fires = records(.fired), actions = records(.action)
        XCTAssertLessThanOrEqual(fires.count, 61)
        XCTAssertEqual(fires.reduce(0) { $0 + ($1.repeats ?? 1) }, 3600)
        XCTAssertEqual(actions.reduce(0) { $0 + ($1.repeats ?? 1) }, 3600)
        XCTAssertEqual(fires.last?.until, clock.now)
        XCTAssertTrue(Set(actions.map(\.runID)).isSubset(of: Set(fires.map(\.runID))), "each line still joins a fire")
    }

    /// A timer left running must not use up the day's space.
    func testATimerThatRunsAllDayStaysSmall() {
        for _ in 0..<86_000 {
            clock.now += 1
            history.fired(nodeID: trigger)
        }
        XCTAssertLessThan(savedText().utf8.count, 60_000)
    }

    func testTheFirstFireIsSavedAtOnce() {
        history.fired(nodeID: trigger)
        history.waitForWrites()
        XCTAssertEqual(file.records(from: .distantPast, to: .distantFuture).filter { $0.kind == .fired }.count, 1)
    }

    func testAFailureAmongSendsIsntHidden() {
        for second in 0..<30 {
            clock.now += 1
            history.action(runID: nil, nodeID: first, nodeKey: nil, outcome: second == 20 ? .failed : .sent)
        }
        XCTAssertEqual(records(.action).filter { $0.outcome == .failed }.count, 1)
    }

    func testFiresFarApartEachGetALine() {
        for _ in 0..<5 {
            clock.now += 61
            history.fired(nodeID: trigger)
        }
        XCTAssertEqual(records(.fired).map(\.repeats), [nil, nil, nil, nil, nil])
        XCTAssertEqual(Set(records(.fired).map(\.runID)).count, 5)
    }

    // MARK: Relay itself

    func testSendingLiveModeTwiceWritesOneLine() {
        let runtime = recordedRuntime(sendBoard())
        for isLive in [true, true, false, false, true] { runtime.setLiveMode(isLive) }
        XCTAssertEqual(records(.liveModeOn, .liveModeOff).map(\.kind), [.liveModeOn, .liveModeOff, .liveModeOn])
    }

    func testQuittingIsTheLastLine() {
        history.setDashboard("board")
        history.noteChecks([GraphTriggerCheck(nodeId: trigger, groupKey: "moduleGroup.shure", state: .notMet, reading: 50)], at: clock.now)
        clock.now += 5
        history.appQuit()
        history.flush()
        let all = records()
        XCTAssertEqual(all.map(\.kind), [.appStarted, .check, .appQuit])
        XCTAssertEqual(all.map(\.dashboardID), [nil, "board", "board"])
    }

    func testNoTriggerTextReachesTheFile() async {
        let runtime = recordedRuntime(sendBoard())
        _ = runtime.handleTriggerFired(Notification(name: TriggerNodeNotifications.fired, object: nil, userInfo: [
            TriggerNodeUserInfoKeys.triggerNodeId: trigger,
            TriggerNodeUserInfoKeys.payloadText: "CANARY-TEXT",
            TriggerNodeUserInfoKeys.payloadNumber: 771.25,
            TriggerNodeUserInfoKeys.address: "CANARY-ADDRESS"
        ]))
        await pause(200)
        XCTAssertEqual(records(.fired).count, 1)
        XCTAssertFalse(savedText().contains("CANARY"))
        // With its decimals: the saved IDs are random, and three digits alone turn up in them.
        XCTAssertFalse(savedText().contains("771.25"))
    }

    // MARK: Clear History

    func testClearingAlsoDropsWhatIsntSavedYet() async {
        let check = GraphTriggerCheck(nodeId: trigger, groupKey: "moduleGroup.shure", state: .notMet, reading: 50)
        for _ in 0..<3 {
            clock.now += 1
            history.noteChecks([check], at: clock.now)
            history.fired(nodeID: trigger)
        }
        let sizeBefore = await history.savedBytes()
        XCTAssertGreaterThan(sizeBefore, 0)
        let isCleared = await history.clear()
        XCTAssertTrue(isCleared)
        XCTAssertEqual(records(), [], "an open stretch or count isn't written back")
        let sizeAfter = await history.savedBytes()
        XCTAssertEqual(sizeAfter, 0)
    }

    func testRecordingCarriesOnAfterClearing() async {
        let check = GraphTriggerCheck(nodeId: trigger, groupKey: "moduleGroup.shure", state: .notMet, reading: 50)
        history.setDashboard("board")
        history.noteChecks([check], at: clock.now)
        history.fired(nodeID: trigger)
        _ = await history.clear()
        clock.now += 5
        history.noteChecks([check], at: clock.now)
        history.fired(nodeID: trigger)
        XCTAssertEqual(records(.check).map(\.check?.from), [clock.now], "nothing from before the clear")
        XCTAssertEqual(records(.fired).map(\.repeats), [nil])
        XCTAssertEqual(records(.fired).map(\.dashboardID), ["board"])
    }

    func testAResultAfterClearingDoesntPointToADeletedFire() async {
        let run = history.fired(nodeID: trigger)
        history.action(runID: run, nodeID: first, nodeKey: "action.oscSend", outcome: .started)
        _ = await history.clear()
        result(ActionNodeNotifications.proPresenterTriggerSucceeded, [ActionNodeUserInfoKeys.nodeId: first])
        XCTAssertEqual(records(.action).map(\.outcome), [.sent])
        XCTAssertNil(records(.action).first?.runID)
    }

    /// Relay says these again and again, so the new history soon knows them too.
    func testClearingForgetsTheStateItHadWritten() async {
        let runtime = recordedRuntime(sendBoard())
        runtime.setLiveMode(true)
        _ = await history.clear()
        runtime.setLiveMode(true)
        XCTAssertEqual(records().map(\.kind), [.liveModeOn])
    }

    func testAFileThatCantBeDeletedIsReported() async throws {
        history.waitForWrites()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let isCleared = await history.clear()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        XCTAssertFalse(isCleared)
    }

    func testASandboxedActionIsRecordedAsNotSent() async {
        let runtime = recordedRuntime(sendBoard())
        runtime.setSandboxed(true)
        fire(runtime)
        await pause(200)
        runtime.setSandboxed(false)
        XCTAssertEqual(records(.action).map(\.outcome), [.sandboxed])
        XCTAssertEqual(records(.sandboxOn, .sandboxOff).map(\.kind), [.sandboxOn, .sandboxOff])
    }

    // MARK: Wireless Overview alerts

    private func alertCenter() -> WirelessAlertCenter {
        let center = WirelessAlertCenter(deliver: { _, _ in })
        center.history = history
        return center
    }

    func testOverviewAlertsAreRecordedWithoutNames() {
        let center = alertCenter()
        let alert = WirelessAlert(kind: .batteryCritical, subjectID: "rack|1", title: "CANARY-MIC: battery critical", body: "CANARY-BODY")
        center.report(sourceID: UUID(), alerts: [alert], playSound: false, now: clock.now)
        center.report(sourceID: UUID(), alerts: [alert], playSound: false, now: clock.now + 1)
        XCTAssertEqual(records(.overviewAlert).map(\.detail), ["batteryCritical"])
        XCTAssertEqual(records(.overviewAlert).map(\.subjectID), ["rack|1"])
        XCTAssertFalse(savedText().contains("CANARY"))
    }

    func testLeavingTheOverviewTabIsRecordedAsAlertsStopped() {
        let center = alertCenter(), first = UUID(), second = UUID()
        func report(_ tile: UUID) { center.report(sourceID: tile, alerts: [], playSound: false, now: clock.now) }
        report(first); report(second); report(first)
        center.removeSource(first, now: clock.now)
        XCTAssertEqual(records(.overviewAlertsStarted, .overviewAlertsStopped).map(\.kind), [.overviewAlertsStarted])
        center.removeSource(second, now: clock.now)
        center.removeSource(second, now: clock.now)
        XCTAssertEqual(records(.overviewAlertsStarted, .overviewAlertsStopped).map(\.kind),
                       [.overviewAlertsStarted, .overviewAlertsStopped])
    }
}
