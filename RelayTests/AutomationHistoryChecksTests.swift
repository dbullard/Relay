import XCTest
@testable import Relay

/// What the history says a Shure or Sennheiser trigger saw, with made-up receivers and a
/// made-up clock.
@MainActor
final class AutomationHistoryChecksTests: XCTestCase {
    private typealias Config = DashboardGraph.WirelessTriggerConfig
    private let node = UUID(), rack = UUID()
    private var folder: URL!
    private var file: AutomationHistoryFile!
    private var history: AutomationHistory!
    private var evaluator = WirelessTriggerEvaluator()
    private var receiver: WirelessTriggerReceiver!
    private var now = Date()
    private let midnight = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 15))!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("AutomationHistory-\(UUID().uuidString)")
        file = AutomationHistoryFile(folder: folder)
        history = AutomationHistory(file: file)
        evaluator = WirelessTriggerEvaluator()
        receiver = WirelessTriggerReceiver(name: "CANARY-RACK", isWanted: true, isConnected: true, channels: [
            WirelessTriggerReading(channelIndex: 1, name: "CANARY-MIC", batteryPercent: 80, rf: 5, isTransmitterOn: true),
            WirelessTriggerReading(channelIndex: 2, name: "CANARY-GUEST", batteryPercent: 60, rf: 5, isTransmitterOn: true)
        ])
        now = midnight
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: What one check says

    private func watch(_ kind: Config.TriggerKind, any: Bool = false, threshold: Double = 25,
                       cooldown: Double = 60, hasReceiver: Bool = true) -> WirelessTriggerWatch {
        WirelessTriggerWatch(nodeID: node, isShure: true, config: Config(
            deviceID: hasReceiver ? rack : nil, channelIndex: any ? nil : 1, watchesAnyChannel: any,
            triggerKind: kind, threshold: threshold, cooldownSeconds: cooldown))
    }

    /// Checks once a second and returns what the last check said.
    @discardableResult
    private func check(_ watch: WirelessTriggerWatch, seconds: Int = 1, gone: Bool = false) -> GraphTriggerCheck? {
        for _ in 0..<seconds {
            now += 1
            _ = evaluator.evaluate([watch], now: now) { _, _ in gone ? nil : self.receiver }
        }
        XCTAssertEqual(evaluator.checks.count, 1)
        return evaluator.checks.first
    }

    func testNoBatteryReadingIsNotTheSameAsAHealthyBattery() {
        let battery = watch(.batteryBelow)
        XCTAssertEqual(check(battery), GraphTriggerCheck(
            nodeId: node, groupKey: "moduleGroup.shure", state: .notMet, reading: 80, limit: 25))
        receiver.channels[0].batteryPercent = nil
        XCTAssertEqual(check(battery)?.state, .noReading)
        XCTAssertNil(check(battery)?.reading)
    }

    func testAReceiverRelayCantReachHasNoReading() {
        let battery = watch(.batteryBelow)
        receiver.isConnected = false
        XCTAssertEqual(check(battery)?.state, .noReading, "the last battery it heard is old news")
        receiver.isConnected = true
        receiver.isWanted = false
        XCTAssertEqual(check(battery)?.state, .noReading, "outside Live Mode")
    }

    func testAnyChannelReportsTheWorstOneThatsOn() {
        let battery = watch(.batteryBelow, any: true)
        XCTAssertEqual(check(battery)?.reading, 60)
        receiver.channels[1].isTransmitterOn = false
        XCTAssertEqual(check(battery)?.reading, 80)
        receiver.channels[0].isTransmitterOn = false
        XCTAssertEqual(check(battery)?.state, .noReading, "every mic is off")
    }

    func testATriggerThatFiredStaysMetWhileItLasts() {
        let battery = watch(.batteryBelow)
        receiver.channels[0].batteryPercent = 15
        for _ in 0..<300 { XCTAssertEqual(check(battery)?.state, .met) }
        receiver.channels[0].batteryPercent = 90
        XCTAssertEqual(check(battery)?.state, .notMet)
    }

    func testAConditionDuringCooldownIsRecordedAsCoolingDown() {
        let battery = watch(.batteryBelow, cooldown: 600)
        receiver.channels[0].batteryPercent = 15
        XCTAssertEqual(check(battery)?.state, .met)
        receiver.channels[0].batteryPercent = 90
        check(battery)
        receiver.channels[0].batteryPercent = 15
        XCTAssertEqual(check(battery)?.state, .coolingDown)
        XCTAssertEqual(check(battery, seconds: 600)?.state, .met, "it fires when the cooldown ends")
    }

    func testDisconnectedNeedsAConnectionFirst() {
        let drop = watch(.disconnected)
        receiver.isConnected = false
        XCTAssertEqual(check(drop, seconds: 60)?.state, .noReading, "never reached, so it can't drop")
        receiver.isConnected = true
        XCTAssertEqual(check(drop)?.state, .notMet)
        receiver.isConnected = false
        XCTAssertEqual(check(drop, seconds: 60)?.state, .met)
    }

    func testATriggerWithNoReceiverIsNotSetUp() {
        XCTAssertEqual(check(watch(.batteryBelow, hasReceiver: false))?.state, .notSetUp)
        XCTAssertEqual(check(watch(.batteryBelow), gone: true)?.state, .notSetUp, "the receiver was removed from Relay")
    }

    /// The runtime doesn't watch a trigger with no receiver, so it reports those itself.
    func testTheRuntimeRecordsATriggerWithNoReceiver() async {
        let action = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: node, groupKey: "moduleGroup.shure"), .init(id: action, groupKey: "action.oscSend")]
        graph.shureTriggerConfigByNodeId[node.uuidString] = Config()
        graph.links = [GraphLink(fromTileId: node, fromPortId: "node:\(node.uuidString)", toTileId: action,
                                 toPortId: "node:\(action.uuidString)", kind: .automation)]
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.history = history
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        // Real time: the runtime also hears Relay's own once-a-second tick.
        for _ in 0..<3 {
            runtime.handleTriggerPoll(Date())
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        history.flush()
        let found = file.records(from: .distantPast, to: .distantFuture)
        XCTAssertEqual(Set(found.map(\.nodeID)), [node])
        XCTAssertEqual(Set(found.compactMap(\.check?.state)), [.notSetUp])
    }

    // MARK: Lines

    private func note(_ state: AutomationCheckState, _ reading: Double? = nil) {
        now += 1
        history.noteChecks([GraphTriggerCheck(
            nodeId: node, groupKey: "moduleGroup.shure", state: state, reading: reading, limit: 25)], at: now)
    }

    private func lines() -> [AutomationHistoryRecord] { file.records(from: midnight, to: midnight + 86_399) }

    /// Every line in the file, before lines about the same stretch are merged.
    private func lineCount() -> Int {
        history.waitForWrites()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap { try? String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
            .reduce(0) { $0 + $1.split(separator: "\n").count }
    }

    func testAnHourOfSameAnswersIsOneSpanWithItsLowestReading() {
        for second in 0..<3600 { note(.notMet, 80 - Double(second * 39 / 3599)) }
        history.flush()
        XCTAssertEqual(lines().compactMap(\.check), [AutomationCheckSpan(
            state: .notMet, from: midnight + 1, to: midnight + 3600, lowest: 41, highest: 80, limit: 25)])
        XCTAssertEqual(lines().first?.nodeID, node)
        XCTAssertEqual(lines().first?.nodeKey, "moduleGroup.shure")
    }

    func testAChangeOfAnswerStartsANewSpan() {
        for _ in 0..<10 { note(.notMet, 30) }
        for _ in 0..<10 { note(.noReading) }
        for _ in 0..<10 { note(.met, 20) }
        history.flush()
        let spans = lines().compactMap(\.check)
        XCTAssertEqual(spans.map(\.state), [.notMet, .noReading, .met])
        XCTAssertEqual(spans.map(\.from), [midnight + 1, midnight + 11, midnight + 21])
        XCTAssertEqual(spans.map(\.lowest), [30, nil, 20])
    }

    func testACrashLosesAtMostTenMinutes() {
        for second in 0..<1500 { note(.notMet, 80 - Double(second) / 100) }
        XCTAssertEqual(lineCount(), 2, "one line every ten minutes while the reading moves")
        XCTAssertEqual(lines().compactMap(\.check).first?.to, midnight + 1201)
    }

    func testAnUnchangingSpanIsNotRewritten() {
        for _ in 0..<86_390 { note(.noReading) }
        XCTAssertEqual(lineCount(), 1)
    }

    func testEachDayStartsItsOwnLine() {
        now = midnight + 86_390
        for _ in 0..<60 { note(.noReading) }
        history.flush()
        XCTAssertEqual(lines().compactMap(\.check?.to), [midnight + 86_399])
        XCTAssertEqual(file.records(from: midnight + 86_400, to: midnight + 90_000).compactMap(\.check?.from), [midnight + 86_400])
    }

    func testTimeRelayDidntCheckIsntCounted() {
        for _ in 0..<10 { note(.notMet, 50) }
        now += 3600 // the Mac slept
        for _ in 0..<10 { note(.notMet, 50) }
        history.flush()
        XCTAssertEqual(lines().compactMap(\.check?.to), [midnight + 10, midnight + 3620])
    }

    func testATriggerThatsGoneEndsItsSpan() {
        for _ in 0..<10 { note(.notMet, 50) }
        history.noteChecks([], at: now + 1)
        XCTAssertEqual(lineCount(), 1)
        XCTAssertEqual(lines().first?.check?.to, midnight + 10)
    }

    /// Clipping and interference can come and go all service.
    func testAnAnswerThatKeepsFlippingDoesNotFillTheDay() {
        for second in 0..<3600 { note(second % 2 == 0 ? .met : .notMet, Double(second % 5)) }
        history.flush()
        XCTAssertLessThan(lineCount(), 90)
        let spans = lines().compactMap(\.check)
        let changing = spans.filter { $0.state == .changing }
        XCTAssertFalse(changing.isEmpty)
        XCTAssertEqual(changing.first?.lowest, 0)
        XCTAssertEqual(changing.first?.highest, 4)
        for (earlier, later) in zip(spans, spans.dropFirst()) {
            XCTAssertEqual(later.from.timeIntervalSince(earlier.to), 1, accuracy: 0.01, "no time goes missing")
        }
    }

    func testNoNameReachesTheFile() throws {
        receiver.channels[0].batteryPercent = 10
        let battery = watch(.batteryBelow, any: true)
        for _ in 0..<5 {
            check(battery)
            history.noteChecks(evaluator.checks, at: now)
        }
        history.flush()
        let text = try String(contentsOf: folder.appendingPathComponent("2026-03-15.jsonl"), encoding: .utf8)
        XCTAssertTrue(text.contains(node.uuidString))
        XCTAssertFalse(text.contains("CANARY"))
    }

    func testThisTestRunKeepsNoHistoryOfItsOwn() {
        XCTAssertNil(AutomationHistory.shared)
    }

    func testChecksAreCheapToRecord() {
        let checks = (0..<200).map { _ in
            GraphTriggerCheck(nodeId: UUID(), groupKey: "moduleGroup.shure", state: .notMet, reading: 50, limit: 25)
        }
        history.noteChecks(checks, at: now)
        let started = CFAbsoluteTimeGetCurrent()
        for second in 1...100 { history.noteChecks(checks, at: now + Double(second)) }
        let milliseconds = (CFAbsoluteTimeGetCurrent() - started) * 10
        print("HISTORY-COST \(milliseconds) ms for 200 checks")
        XCTAssertLessThan(milliseconds, 5, "generous: the plan's limit is 1 ms in a Release build")
    }
}
