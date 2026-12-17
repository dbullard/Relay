import XCTest
@testable import Relay

/// "Why did or didn't it fire?", from what was recorded.
final class AITriggerExplainerTests: XCTestCase {
    private let receiver = UUID(), trigger = UUID(), action = UUID(), tile = UUID(), run = UUID()
    private let utc = TimeZone(identifier: "UTC")!
    /// A made-up Sunday, 8:00 to 13:00.
    private let midnight = Date(timeIntervalSince1970: 1_773_532_800)

    private func at(_ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date { midnight.addingTimeInterval(Double(hour * 3600 + minute * 60 + second)) }

    private func facts(_ key: String = "moduleGroup.shure") -> AIFacts {
        var facts = AIFacts()
        facts.app.isLive = true
        facts.app.historyBegan = at(0)
        facts.devices = [.init(id: receiver.uuidString, deviceID: receiver, name: "Rack A", kind: "shureWireless",
                               kindTitle: "Shure Wireless", isEnabled: true, health: .online)]
        facts.nodes = [
            .init(id: trigger, key: key, name: "Battery", kind: "Shure", role: "trigger", needsInput: false, isHidden: false, isAutomatic: false,
                  deviceID: receiver, channel: 1, watch: key == "moduleGroup.shure"
                    ? .init(kind: "batteryBelow", limit: 25, anyChannel: false, watchesReceiver: false, cooldownSeconds: 60) : nil),
            .init(id: action, key: "action.oscSend", name: "Cue lights", kind: "OSC Send", role: "action", needsInput: true, isHidden: false, isAutomatic: false)
        ]
        facts.links = [.init(id: UUID(), from: trigger, to: action, isOn: true)]
        return facts
    }

    private var started: [AutomationHistoryRecord] { [.init(at: at(7), kind: .appStarted), .init(at: at(7, 1), kind: .liveModeOn)] }

    private func check(_ state: AutomationCheckState, _ from: Date, _ to: Date, _ lowest: Double? = nil) -> AutomationHistoryRecord {
        .init(at: to, kind: .check, nodeID: trigger,
              check: .init(state: state, from: from, to: to, lowest: lowest, highest: lowest.map { $0 + 40 }, limit: 25))
    }

    private func explain(_ history: [AutomationHistoryRecord], facts: AIFacts? = nil) -> AITriggerExplanation {
        AITriggerExplainer.explain(nodeID: trigger, facts: facts ?? self.facts(), history: history, from: at(8), to: at(13), timeZone: utc)
    }

    private func fired(_ outcomes: AutomationActionOutcome..., detail: String? = nil) -> [AutomationHistoryRecord] {
        [.init(at: at(10, 14), kind: .fired, nodeID: trigger, runID: run)] + outcomes.map {
            .init(at: at(10, 14), kind: .action, nodeID: action, nodeKey: "action.oscSend", runID: run, outcome: $0, detail: $0 == .failed ? detail : nil)
        }
    }

    // MARK: It didn't fire

    func testATriggerThatIsNotSetUp() {
        var facts = facts()
        facts.nodes[0].deviceID = nil
        XCTAssertTrue(explain(started, facts: facts).conclusion.hasPrefix("It isn't set up"))
    }

    func testATriggerWithNothingLinked() {
        var facts = facts()
        facts.links = []
        XCTAssertTrue(explain(started, facts: facts).conclusion.hasPrefix("Nothing is linked to it"))
    }

    func testNoReadingWinsOverNeverReachedTheLimit() {
        let answer = explain(started + [check(.notMet, at(8), at(9, 2), 31), check(.noReading, at(9, 2), at(9, 40)), check(.notMet, at(9, 40), at(13), 60)])
        XCTAssertTrue(answer.conclusion.hasPrefix("Relay had no battery reading for this channel from 9:02 AM to 9:40 AM."), answer.conclusion)
        XCTAssertTrue(answer.conclusion.contains("31%"), answer.conclusion)
        XCTAssertEqual(answer.findings.first?.code, "no_reading")
    }

    func testTheLowestReadingIsInTheAnswer() {
        let answer = explain(started + [check(.notMet, at(8), at(13), 31)])
        XCTAssertEqual(answer.conclusion, "It never reached its limit: the lowest reading was 31%, above the limit of 25%.")
    }

    /// A receiver takes a few seconds to answer after Live Mode starts.
    func testAShortWaitForTheFirstReadingIsNotTheCause() {
        let answer = explain(started + [check(.noReading, at(8), at(8).addingTimeInterval(8)), check(.notMet, at(8, 1), at(13), 31)])
        XCTAssertTrue(answer.conclusion.hasPrefix("It never reached its limit"), answer.conclusion)
    }

    func testACooldown() {
        XCTAssertTrue(explain(started + [check(.coolingDown, at(9), at(9, 5), 20)]).conclusion.contains("too recently"))
    }

    func testRelayWasClosed() {
        let history = started + [.init(at: at(7, 30), kind: .appQuit)]
        XCTAssertEqual(explain(history).conclusion, "Relay wasn't running.")
        XCTAssertEqual(explain(history).gaps.map(\.code), ["relay_closed"])
    }

    func testAnotherComputerRanIt() {
        XCTAssertTrue(explain(started + [.init(at: at(7, 2), kind: .holdStarted)]).conclusion.hasPrefix("Another computer was running"))
    }

    func testLiveModeWasOff() {
        let history: [AutomationHistoryRecord] = [.init(at: at(7), kind: .appStarted), .init(at: at(7), kind: .liveModeOff), check(.noReading, at(8), at(13))]
        XCTAssertTrue(explain(history).conclusion.hasPrefix("Live Mode was off"))
    }

    func testATimeBeforeHistoryStartedIsNotRecorded() {
        var facts = facts()
        facts.app.historyBegan = at(20)
        let answer = explain([.init(at: at(20), kind: .appStarted)], facts: facts)
        XCTAssertEqual(answer.conclusion, "Relay wasn't recording yet. Its history begins on Mar 15, 2026 at 8:00 PM.")
        XCTAssertEqual(answer.gaps.first?.code, "before_history")
    }

    func testACrashShowsAsAGap() {
        let answer = explain(started + [check(.notMet, at(8), at(9, 10), 50), .init(at: at(9, 20), kind: .appStarted),
                                        .init(at: at(9, 20), kind: .liveModeOn), check(.notMet, at(9, 21), at(13), 40)])
        XCTAssertEqual(answer.gaps.map(\.code), ["crashed"])
        XCTAssertEqual(answer.gaps.first?.text, "Relay stopped without quitting after 9:10 AM, and started again at 9:20 AM.")
    }

    func testTriggersWithoutCheckHistorySaySo() {
        let answer = explain(started, facts: facts("moduleGroup.dbThreshold"))
        XCTAssertTrue(answer.conclusion.contains("not how close it came"), answer.conclusion)
        XCTAssertTrue(answer.findings.contains { $0.code == "trigger_no_source" })
    }

    func testAnotherDashboardWasOpen() {
        var facts = facts()
        facts.app.dashboardID = "ours"
        var other = check(.notMet, at(8), at(13), 31)
        (other.nodeID, other.dashboardID) = (UUID(), "theirs")
        XCTAssertTrue(explain(started + [other], facts: facts).conclusion.contains("A different dashboard"))
    }

    /// The ID changes when a tab gets its first automation. The trigger is still the same one.
    func testHistoryFromBeforeTheDashboardsIDChangedCounts() {
        var facts = facts()
        facts.app.dashboardID = "d-new"
        var earlier = check(.notMet, at(8), at(13), 31)
        earlier.dashboardID = "old"
        XCTAssertTrue(explain(started + [earlier], facts: facts).conclusion.contains("31%"))
    }

    // MARK: It fired

    func testFiredButHeld() {
        let answer = explain(started + fired(.started, .heldLiveModeOff))
        XCTAssertEqual(answer.conclusion, "It fired at 10:14 AM. Cue lights wasn't sent, because Live Mode was off.")
        XCTAssertTrue(explain(started + fired(.heldOtherComputer)).conclusion.contains("another computer"))
        XCTAssertTrue(explain(started + fired(.heldAutomations)).conclusion.contains("Hold Automations"))
    }

    func testFiredButStoppedWaiting() {
        let history = started + fired() + [.init(at: at(10, 15), kind: .stoppedWaiting, runID: run)]
        XCTAssertTrue(explain(history).conclusion.contains("stopped while waiting"))
    }

    func testFiredButFailed() {
        XCTAssertEqual(explain(started + fired(.started, .failed, detail: "Timed out")).conclusion,
                       "It fired at 10:14 AM. Cue lights failed. It said: Timed out")
    }

    func testFiredAndSent() {
        XCTAssertEqual(explain(started + fired(.started, .sent)).conclusion, "It fired at 10:14 AM, and what it leads to ran.")
    }

    func testFiredWithNothingLinked() {
        let history = started + [.init(at: at(10, 14), kind: .firedNothingLinked, nodeID: trigger)]
        XCTAssertEqual(explain(history).conclusion, "It fired at 10:14 AM, but nothing was linked to it.")
    }

    /// Someone asking about a fire shouldn't be told about a reading that was missing earlier.
    func testAFireWinsOverAMissingReading() {
        let answer = explain(started + [check(.noReading, at(8), at(9))] + fired(.sent))
        XCTAssertTrue(answer.conclusion.hasPrefix("It fired at 10:14 AM"))
        XCTAssertTrue(answer.findings.contains { $0.code == "no_reading" })
    }

    func testLiveModeOffSinceTheHistoryBeganIsTheReason() {
        var facts = facts()
        facts.app.historyBegan = at(9)
        let answer = explain([.init(at: at(9), kind: .appStarted), .init(at: at(9), kind: .liveModeOff), check(.noReading, at(9), at(13))], facts: facts)
        XCTAssertTrue(answer.conclusion.hasPrefix("Live Mode was off"), answer.conclusion)
    }

    func testNoReadingAfterLiveModeWentOffIsNotTheReason() {
        let answer = explain(started + [check(.notMet, at(8), at(11), 31), .init(at: at(11), kind: .liveModeOff), check(.noReading, at(11), at(13))])
        XCTAssertTrue(answer.conclusion.hasPrefix("It never reached its limit"), answer.conclusion)
        XCTAssertTrue(answer.findings.contains { $0.code == "live_mode_off" })
    }

    // MARK: Wireless Overview alerts

    private func overview(_ history: [AutomationHistoryRecord], isOn: Bool = true, began: Date? = nil) -> AITriggerExplanation {
        var facts = facts()
        if let began { facts.app.historyBegan = began }
        let alerts = AIFacts.OverviewAlerts(isOn: isOn, kinds: ["battery"], lowBatteryPercent: 30, criticalBatteryPercent: 15)
        facts.tabs = [.init(id: UUID(), name: "RF", position: 1, isSynced: false, tiles: [
            .init(id: tile, name: "All mics", isHidden: false, modules: [.init(kind: "wirelessOverview", title: "Shure Overview", alerts: alerts)])
        ])]
        return AITriggerExplainer.explainOverviewAlerts(tileID: tile, facts: facts, history: history, from: at(8), to: at(13), timeZone: utc)
    }

    func testOverviewAlertsExplainATabThatWasNotShowing() {
        let answer = overview(started + [.init(at: at(7, 5), kind: .overviewAlertsStarted), .init(at: at(9, 2), kind: .overviewAlertsStopped),
                                         .init(at: at(9, 40), kind: .overviewAlertsStarted)])
        XCTAssertEqual(answer.conclusion, "The Wireless Overview wasn't on screen from 9:02 AM to 9:40 AM, so it couldn't alert then.")
    }

    func testOverviewAlertsThatAreOffSaySoFirst() {
        XCTAssertEqual(overview(started, isOn: false).conclusion, "Its alerts are switched off.")
    }

    func testAnOverviewAlertThatWasShown() {
        let answer = overview(started + [.init(at: at(7, 5), kind: .overviewAlertsStarted), .init(at: at(9, 30), kind: .overviewAlert, detail: "batteryLow", subjectID: "x")])
        XCTAssertEqual(answer.conclusion, "Relay showed 1 low battery alert, at 9:30 AM.")
    }

    func testAnOverviewThatWatchedAndSawNothing() {
        XCTAssertTrue(overview(started + [.init(at: at(7, 5), kind: .overviewAlertsStarted)]).conclusion.hasPrefix("It was watching and raised no alert."))
    }

    /// The alerts only watch in Live Mode, so Live Mode off must not read as "wasn't on screen".
    func testOverviewAlertsOutsideLiveModeBlameLiveModeNotTheScreen() {
        let answer = overview([.init(at: at(9), kind: .appStarted), .init(at: at(9), kind: .liveModeOff)], began: at(9))
        XCTAssertEqual(answer.conclusion, "Live Mode was off, so it wasn't watching.")
        XCTAssertFalse(answer.findings.contains { $0.code == "not_showing" })
    }

    func testAnOverviewThatWatchedOnlyInLiveMode() {
        let answer = overview(started + [.init(at: at(7, 5, 3), kind: .overviewAlertsStarted), .init(at: at(11), kind: .overviewAlertsStopped),
                                         .init(at: at(11), kind: .liveModeOff)])
        XCTAssertTrue(answer.conclusion.hasPrefix("While Live Mode was on, it was watching and raised no alert."), answer.conclusion)
        XCTAssertFalse(answer.findings.contains { $0.code == "not_showing" })
        XCTAssertEqual(answer.findings.first { $0.code == "live_mode_off" }?.text, "Live Mode was off from 11:00 AM to 1:00 PM.")
    }

    func testATabThatWasNotShowingInLiveModeIsStillTheReason() {
        let answer = overview(started + [.init(at: at(7, 5), kind: .overviewAlertsStarted), .init(at: at(9, 2), kind: .overviewAlertsStopped),
                                         .init(at: at(11), kind: .liveModeOff)])
        XCTAssertEqual(answer.conclusion, "The Wireless Overview wasn't on screen from 9:02 AM to 11:00 AM, so it couldn't alert then.")
    }
}
