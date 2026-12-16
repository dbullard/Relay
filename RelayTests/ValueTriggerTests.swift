import XCTest
@testable import Relay

/// When the Value trigger fires, with made-up values and a made-up clock.
@MainActor
final class ValueTriggerTests: XCTestCase {
    private typealias Config = DashboardGraph.ValueTriggerConfig
    private let node = UUID()
    private var evaluator = ValueTriggerEvaluator()
    private var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private var value: ValueTriggerReading?

    override func setUp() {
        super.setUp()
        evaluator = ValueTriggerEvaluator()
        value = nil
    }

    private func config(_ rule: Config.Rule, _ comparison: String = "", hold: Double = 0, cooldown: Double = 0) -> Config {
        Config(id: node, token: "#{x}", rule: rule, comparison: comparison, holdSeconds: hold, cooldownSeconds: cooldown)
    }

    /// Runs the once-a-second check with the value set to `payload`, and returns what it fired with.
    @discardableResult
    private func run(_ config: Config, _ payload: SharedValuePayload?, seconds: Int = 1,
                     _ freshness: ValueTriggerReading.Freshness = .current) -> [String] {
        value = payload.map { ValueTriggerReading(payload: $0, freshness: freshness) }
        var fired: [String] = []
        for _ in 0..<seconds {
            now += 1
            fired += evaluator.evaluate([.init(nodeID: node, config: config)], now: now) { _ in self.value }
                .map(\.payload.displayValue)
        }
        return fired
    }

    // MARK: Crossing a number

    func testGoesBelowFiresOnceWhenItCrosses() {
        let low = config(.below, "120")
        XCTAssertEqual(run(low, .number(130), seconds: 5), [])
        XCTAssertEqual(run(low, .number(119)), ["119"])
        XCTAssertEqual(run(low, .number(90), seconds: 30), [], "still below isn't news")
        XCTAssertEqual(run(low, .number(120)), [], "120 isn't below 120")
        XCTAssertEqual(run(low, .number(119)), ["119"])
    }

    func testGoesAboveReadsNumbersInText() {
        let loud = config(.above, " 95.5 ")
        run(loud, .text("95"))
        XCTAssertEqual(run(loud, .text("96")), ["96"])
    }

    func testTheFirstReadingNeverFires() {
        XCTAssertEqual(run(config(.below, "120"), .number(5), seconds: 60), [])
        XCTAssertEqual(run(config(.equals, "true"), .boolean(true), seconds: 60), [])
        XCTAssertEqual(run(config(.changes), .text("a"), seconds: 60), [])
    }

    func testTextThatIsntANumberNeverCrosses() {
        let low = config(.below, "120")
        run(low, .number(130))
        XCTAssertEqual(run(low, .text("--"), seconds: 5), [])
        XCTAssertEqual(run(low, .number(130), seconds: 5), [])
        XCTAssertEqual(run(low, .number(100)), ["100"])
    }

    // MARK: Is, is not, changes

    func testIsMatchesTextNumbersAndYesOrNo() {
        for (rule, from, to) in [
            ("Doors", SharedValuePayload.text("Walk-in"), SharedValuePayload.text(" doors ")),
            ("5", .number(4), .number(5)),
            ("5.0", .text("4"), .text("5")),
            ("true", .boolean(false), .boolean(true)),
            ("Off", .boolean(true), .boolean(false)),
        ] {
            evaluator = ValueTriggerEvaluator()
            run(config(.equals, rule), from)
            XCTAssertEqual(run(config(.equals, rule), to).count, 1, rule)
        }
    }

    func testIsNotFiresWhenItStopsMatching() {
        let left = config(.notEquals, "Live")
        run(left, .text("Live"))
        XCTAssertEqual(run(left, .text("Break"), seconds: 5), ["Break"])
        XCTAssertEqual(run(left, .text("Off"), seconds: 5), [], "still not Live")
    }

    func testChangesFiresForEachNewValue() {
        let any = config(.changes)
        run(any, .text("a"))
        XCTAssertEqual(run(any, .text("b"), seconds: 5), ["b"])
        XCTAssertEqual(run(any, .text("a"), seconds: 5), ["a"])
    }

    // MARK: Staying that way

    func testItMustStayThatWay() {
        let offline = config(.equals, "false", hold: 5)
        run(offline, .boolean(true))
        XCTAssertEqual(run(offline, .boolean(false), seconds: 4), [])
        XCTAssertEqual(run(offline, .boolean(true), seconds: 4), [], "a blip")
        XCTAssertEqual(run(offline, .boolean(false), seconds: 5), [], "counting starts again")
        XCTAssertEqual(run(offline, .boolean(false), seconds: 60), ["false"])
    }

    func testChangesWaitsForTheValueToSettle() {
        let settled = config(.changes, hold: 3)
        run(settled, .number(0))
        for step in 1...10 { XCTAssertEqual(run(settled, .number(Double(step))), []) }
        XCTAssertEqual(run(settled, .number(10), seconds: 20), ["10"])
    }

    // MARK: Cooldown

    func testTheCooldownStopsALoop() {
        let any = config(.changes, cooldown: 5)
        run(any, .number(0))
        var fired: [String] = []
        for step in 1...60 { fired += run(any, .number(Double(step))) }
        XCTAssertEqual(fired.count, 12)
    }

    /// The last change is never lost: it fires when the cooldown ends.
    func testAChangeDuringTheCooldownFiresAfterIt() {
        let any = config(.changes, cooldown: 10)
        run(any, .text("a"))
        XCTAssertEqual(run(any, .text("b")), ["b"])
        XCTAssertEqual(run(any, .text("c"), seconds: 9), [])
        XCTAssertEqual(run(any, .text("c"), seconds: 30), ["c"])
    }

    func testAProblemThatClearsDuringTheCooldownDoesntFireLate() {
        let low = config(.below, "10", cooldown: 10)
        run(low, .number(20))
        XCTAssertEqual(run(low, .number(5)), ["5"])
        run(low, .number(20))
        run(low, .number(5), seconds: 3)
        XCTAssertEqual(run(low, .number(20), seconds: 30), [])
    }

    // MARK: Values that are out of date

    func testAnOutOfDateValueDoesntFire() {
        let offline = config(.equals, "false")
        run(offline, .boolean(true))
        XCTAssertEqual(run(offline, .boolean(false), seconds: 30, .outOfDate), [])
        XCTAssertEqual(run(offline, nil, seconds: 5), [])
    }

    func testAShortGapDoesntHideACrossing() {
        let low = config(.below, "120")
        run(low, .number(130))
        run(low, .number(130), seconds: 20, .outOfDate)
        XCTAssertEqual(run(low, .number(100)), ["100"])
    }

    /// Leaving Live Mode and coming back later isn't a change.
    func testALongGapStartsFresh() {
        let offline = config(.equals, "false")
        run(offline, .boolean(true))
        run(offline, .boolean(true), seconds: 120, .outOfDate)
        XCTAssertEqual(run(offline, .boolean(false), seconds: 30), [])
    }

    func testAMacWakingFromSleepStartsFresh() {
        let any = config(.changes)
        run(any, .text("a"))
        now += 8 * 3600
        XCTAssertEqual(run(any, .text("b"), seconds: 5), [])
    }

    /// OSC counts as out of date after 30 quiet seconds, but a message an hour later is a change.
    func testAQuietSourceStillCounts() {
        let any = config(.changes)
        XCTAssertEqual(run(any, .number(0), seconds: 5, .quiet), [], "left over from before Relay opened")
        XCTAssertEqual(run(any, .number(1), seconds: 5), [], "so the first message isn't a change")
        run(any, .number(1), seconds: 300, .quiet)
        XCTAssertEqual(run(any, .number(2)), ["2"])
    }

    // MARK: Settings

    func testChangingTheSettingsStartsFresh() {
        run(config(.below, "10"), .number(20))
        XCTAssertEqual(run(config(.below, "30"), .number(20), seconds: 5), [])
    }

    func testWhatItNeedsBeforeItCanRun() {
        XCTAssertFalse(Config().isComplete)
        XCTAssertTrue(Config(token: "#{x}").isComplete)
        XCTAssertFalse(Config(token: "#{x}", rule: .equals, comparison: " ").isComplete)
        XCTAssertFalse(Config(token: "#{x}", rule: .above, comparison: "loud").isComplete)
        XCTAssertTrue(Config(token: "#{x}", rule: .above, comparison: "-12.5").isComplete)
        XCTAssertEqual(Config(token: "#{x_y}").valueName, "x_y")
    }

    func testGraphsRoundTripAndANewerRulesTriggerStaysQuiet() throws {
        var graph = DashboardGraph()
        let key = UUID().uuidString
        graph.valueTriggerConfigByNodeId[key] = Config(token: "#{x}", rule: .above, comparison: "5", holdSeconds: 3, cooldownSeconds: 9)
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.valueTriggerConfigByNodeId, graph.valueTriggerConfigByNodeId)

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DashboardGraph())) as? [String: Any])
        old.removeValue(forKey: "valueTriggerConfigByNodeId")
        XCTAssertNoThrow(try JSONDecoder().decode(DashboardGraph.self, from: JSONSerialization.data(withJSONObject: old)))

        let newer = try JSONDecoder().decode(Config.self, from: Data(##"{"token":"#{x}","rule":"somethingNew"}"##.utf8))
        XCTAssertFalse(newer.isComplete)
        XCTAssertEqual(newer.cooldownSeconds, 5)
        XCTAssertEqual(GraphNodeCategory(nodeKey: DashboardGraph.valueTriggerGroupKey), .triggers)
    }

    /// The Variables window adds what's picked to the text that's there.
    func testPickingAnotherValueReplacesTheFirst() {
        XCTAssertEqual(Config.keepingOneToken(in: "#{a}#{shared:b}", replacing: "#{a}"), "#{shared:b}")
        XCTAssertEqual(Config.keepingOneToken(in: "#{shared:b}#{a}", replacing: "#{a}"), "#{shared:b}")
        XCTAssertEqual(Config.keepingOneToken(in: "#{a}#{a}", replacing: "#{a}"), "#{a}")
        XCTAssertEqual(Config.keepingOneToken(in: "typed#{b}", replacing: "typed"), "#{b}")
        XCTAssertEqual(Config.keepingOneToken(in: "#{cl", replacing: "#{c"), "#{cl")
        XCTAssertEqual(Config(token: "#{shared:b}").valueName, "b")
    }

    /// Being picked in a trigger counts as a use, so a receiver's value keeps updating.
    func testTheValueCountsAsUsed() throws {
        var graph = DashboardGraph()
        graph.valueTriggerConfigByNodeId[UUID().uuidString] = Config(token: "#{rack_ch_1_battery}")
        let text = SharedValueWirelessUsage.referenceText(tabs: [], universalGraph: graph, values: [])
        XCTAssertTrue(SharedValueWirelessUsage.referencedNames(in: text).contains("rack_ch_1_battery"))
    }
}

/// What counts as a current reading.
@MainActor
final class ValueTriggerReadingTests: XCTestCase {
    private let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))

    private func freshness(_ name: String) -> ValueTriggerReading.Freshness? {
        SharedValueResolver(store: store).reading(token: "#{\(name)}")?.freshness
    }

    func testManualAndUpdatingValuesAreCurrent() async throws {
        let manual = try await store.create(name: "cue", binding: .manual)
        await store.setManualValue(id: manual.id, payload: .number(3))
        await store.syncCatalog([.init(key: "clock:time", name: "clock_local_time", payload: .text("10:00"))])
        XCTAssertEqual(SharedValueResolver(store: store).reading(token: "#{cue}"), .init(payload: .number(3)))
        XCTAssertEqual(freshness("clock_local_time"), .current)
        XCTAssertNil(freshness("nothing_by_this_name"))
    }

    func testAValueItsSourceStoppedReportingIsOutOfDate() async {
        await store.syncCatalog([.init(key: "integration:a:online", name: "a_online", payload: .boolean(true))])
        await store.syncCatalog([])
        XCTAssertEqual(freshness("a_online"), .outOfDate)
    }

    func testAnOSCValueThatWentQuietStillCounts() async throws {
        let osc = try await store.create(name: "level", binding: .osc(address: "/level", payloadType: .number))
        await store.update(id: osc.id, payload: .number(1), at: Date().addingTimeInterval(-60))
        await store.markStaleOSCValues()
        XCTAssertEqual(freshness("level"), .quiet)
    }

    /// A formula is only as fresh as what it's made from, or it would fire on old values
    /// when Relay opens.
    func testAComputedValueIsAsFreshAsItsParts() async throws {
        await store.syncCatalog([.init(key: "integration:a:level", name: "part", payload: .number(2))])
        _ = try await store.create(name: "double", binding: .computed(expression: "#{part} * 2", payloadType: .number))
        await store.recomputeComputedValues()
        XCTAssertEqual(freshness("double"), .current)
        await store.syncCatalog([])
        XCTAssertEqual(freshness("double"), .outOfDate)
    }

    /// "Connected" reads false outside Live Mode only because Relay hung up.
    func testAReceiverRelayIsntReadingIsOutOfDate() async throws {
        let value = try await store.create(name: "rack_connected", binding: .shure(deviceID: UUID(), channel: 1, field: .connected))
        await store.update(id: value.id, payload: .boolean(false))
        XCTAssertEqual(freshness("rack_connected"), .outOfDate)
    }
}

/// Values read from Companion, through the same steps the running app uses.
@MainActor
final class ValueTriggerCompanionTests: XCTestCase {
    private let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
    private let program = CompanionVariable.connection(label: "atem", name: "pgm")
    private var evaluator = ValueTriggerEvaluator()
    private var now = Date(timeIntervalSinceReferenceDate: 1_000_000)

    /// One check after Companion said `text`, or after it stopped answering.
    private func check(_ config: DashboardGraph.ValueTriggerConfig, says text: String?) async -> [String] {
        let profile = CompanionProfile(id: config.id, name: "", endpoint: CompanionEndpoint(host: "192.0.2.10"), watchedValues: [program])
        let reading = CompanionReading(link: text == nil ? .failed(.noAnswer) : .connected,
                                       values: [program: CompanionValueParser.payload(from: text ?? "1")])
        await store.syncCatalog(SharedValueCatalog.companionObservations(profile: profile, reading: reading))
        now += 1
        let resolver = SharedValueResolver(store: store)
        return evaluator.evaluate([.init(nodeID: config.id, config: config)], now: now) { resolver.reading(token: $0) }
            .map(\.payload.displayValue)
    }

    func testItFiresForACompanionValueButNotWhenCompanionDrops() async {
        let config = DashboardGraph.ValueTriggerConfig(token: "#{companion_atem_pgm}", rule: .equals, comparison: "1", cooldownSeconds: 0)
        var fired: [[String]] = []
        for text in ["2", nil, "2", "1", "1"] { fired.append(await check(config, says: text)) }
        XCTAssertEqual(fired, [[], [], [], ["1"], []])
    }

    func testItFiresWhenCompanionStopsAnswering() async {
        let config = DashboardGraph.ValueTriggerConfig(token: "#{companion_connected}", rule: .equals, comparison: "false", cooldownSeconds: 0)
        var fired: [[String]] = []
        for text in ["2", nil, nil] { fired.append(await check(config, says: text)) }
        XCTAssertEqual(fired, [[], ["false"], []])
    }
}

/// The online/offline value for each device Relay watches.
@MainActor
final class OnlineValueTests: XCTestCase {
    private typealias Center = ConnectionHealthCenter
    private let id = UUID()
    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    private func entry(_ state: ConnectionHealthState, id: String) -> ConnectionHealthEntry {
        ConnectionHealthEntry(id: id, name: "Booth Rack", kind: "", systemImage: "", state: state)
    }

    func testOnlineAndOfflineButNothingWhileConnecting() {
        func payload(_ state: ConnectionHealthState) -> SharedValuePayload? {
            SharedValueCatalog.onlineObservations([entry(state, id: "klang.\(id)")]).first?.payload
        }
        XCTAssertEqual(payload(.online), .boolean(true))
        XCTAssertEqual(payload(.offline), .boolean(false))
        XCTAssertEqual(payload(.stale), .boolean(false))
        XCTAssertNil(payload(.connecting))
    }

    func testItsNamedLikeTheDevicesOtherValuesAndOwnedByTheDevice() throws {
        let value = try XCTUnwrap(SharedValueCatalog.onlineObservations([entry(.online, id: "klang.\(id)")]).first)
        XCTAssertEqual(normalizeSharedValueName(value.name), "integration_booth_rack_online")
        XCTAssertEqual(SharedValuePruning.ownerID(ofKey: value.key), id)
    }

    /// Picking a receiver's online value keeps Relay watching it, like its battery does.
    func testAUsedOnlineValueKeepsItsReceiverConnected() {
        func value(_ entryID: String, _ name: String) -> SharedValue {
            let key = SharedValueCatalog.onlineObservations([entry(.online, id: entryID)]).first?.key ?? ""
            return SharedValue(name: name, binding: .system(key: key), origin: .suggested)
        }
        let values = [value("shure.\(id)", "rack_online"), value("shure.\(UUID())", "other_online"),
                      value("sennheiser.\(UUID())", "ew_online"), value("klang.\(UUID())", "klang_online")]
        XCTAssertEqual(SharedValueWirelessUsage.shureDeviceIDs(values: values, referencedNames: ["rack_online", "klang_online"]), [id])
        XCTAssertFalse(SharedValueWirelessUsage.needsSennheiser(values: values, referencedNames: ["rack_online", "klang_online"]))
        XCTAssertTrue(SharedValueWirelessUsage.needsSennheiser(values: values, referencedNames: ["ew_online"]))
    }

    /// Relay hangs up on receivers when Live Mode ends. That isn't a fault, and used to show
    /// as offline half a minute later.
    func testAReceiverRelayHungUpOnIsntOffline() {
        let store = ExternalDevicesStore.shared
        let savedDevices = store.devices
        defer { store.devices = savedDevices }
        var device = ExternalDeviceConfig(name: "Rack 1", kind: .shureWireless, host: "127.0.0.1", port: 1)
        device.shureModelIdentifier = "P10T"
        store.devices = [device]
        XCTAssertFalse(ShureWirelessService.shared(for: device.id).liveModeEnabled)

        let center = Center()
        center.refresh(now: t0)
        center.refresh(now: t0.addingTimeInterval(60))
        XCTAssertEqual(center.entries.map(\.name), [])
    }

    /// Most Sennheiser receivers use UDP, which is "connected" with nothing at the other end.
    func testASennheiserReceiverIsOnlineOnlyWhileItAnswers() {
        func state(heard: Date?) -> ConnectionHealthState? {
            Center.sennheiserEntry(id: id, name: "EW", state: .connected, lastError: nil, answers: .init(lastHeardAt: heard, now: t0))?.state
        }
        XCTAssertEqual(state(heard: nil), .connecting)
        XCTAssertEqual(state(heard: t0.addingTimeInterval(-5)), .online)
        XCTAssertEqual(state(heard: t0.addingTimeInterval(-60)), .stale)
    }

    /// A frozen receiver can accept the connection and never answer.
    func testAShureReceiverIsOnlineOnlyWhileItAnswers() {
        func state(heard: Date?) -> ConnectionHealthState {
            Center.shureEntry(id: id, name: "RX", isConnected: true, lastError: nil, answers: .init(lastHeardAt: heard, now: t0)).state
        }
        XCTAssertEqual(state(heard: nil), .connecting)
        XCTAssertEqual(state(heard: t0.addingTimeInterval(-5)), .online)
        XCTAssertEqual(state(heard: t0.addingTimeInterval(-60)), .stale)
    }

    /// The Resolume tile's own connection counts. Relay used to look at one nothing starts.
    func testARunningResolumeTileShowsUp() async {
        var fails = false
        var clock = t0
        let monitor = ResolumePlaybackMonitor(
            fetchComposition: { _ in if fails { throw URLError(.cannotConnectToHost) } else { return [:] } },
            makeSocket: { SilentSocket() }, now: { clock })
        func states() -> [ConnectionHealthState] {
            Center.resolumeEntries(monitors: [monitor], profiles: [.init(id: id, name: "Arena", endpoint: .init(host: "192.0.2.20"))]).map(\.state)
        }
        XCTAssertEqual(states(), [], "not in use")
        monitor.prepare(endpoint: .init(host: "192.0.2.20"))
        XCTAssertTrue(ResolumePlaybackMonitor.running.contains { $0 === monitor })
        XCTAssertEqual(states(), [.connecting])
        await monitor.pollOnce()
        XCTAssertEqual(states(), [.online])
        fails = true
        for _ in 0..<3 { await monitor.pollOnce() }
        XCTAssertEqual(states(), [.stale])
        clock += 31
        XCTAssertEqual(states(), [.offline])
        let entry = Center.resolumeEntries(monitors: [monitor], profiles: [.init(id: id, name: "Arena", endpoint: .init(host: "192.0.2.20"))]).first
        XCTAssertEqual(entry?.id, "resolume.\(id.uuidString)")
        XCTAssertEqual(entry?.name, "Arena")
        monitor.stop()
        XCTAssertFalse(ResolumePlaybackMonitor.running.contains { $0 === monitor })
    }

    private final class SilentSocket: ResolumeSocketing {
        func connect(url: URL, onMessage: @escaping (String) -> Void, onClose: @escaping (Error?) -> Void) {}
        func send(_ text: String) {}
        func close() {}
    }
}

/// The whole path in the running automations, with a manual value.
final class ValueTriggerFlowTests: FlowTestCase {
    func testALinkedValueTriggerRunsItsFlowAndCarriesTheValue() async throws {
        let store = SharedValueStore.shared
        let name = "value_trigger_flow_test_\(UUID().uuidString.prefix(8))"
        let value = try await store.create(name: name, binding: .manual)
        await store.setManualValue(id: value.id, payload: .number(130))

        var graph = board([(first, "action.oscSend")], links: [link(trigger, to: first)])
        graph.valueTriggerConfigByNodeId[trigger.uuidString] = .init(token: value.token, rule: .below, comparison: "120", cooldownSeconds: 0)
        let unlinked = UUID()
        graph.valueTriggerConfigByNodeId[unlinked.uuidString] = .init(token: value.token, rule: .changes)
        let runtime = liveRuntime(graph), recorder = Recorder()
        var fires: [(id: UUID?, text: String?, number: Double?)] = []
        let token = NotificationCenter.default.addObserver(forName: TriggerNodeNotifications.fired, object: nil, queue: nil) { note in
            fires.append((note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID,
                          note.userInfo?[TriggerNodeUserInfoKeys.payloadText] as? String,
                          note.userInfo?[TriggerNodeUserInfoKeys.payloadNumber] as? Double))
        }
        defer { NotificationCenter.default.removeObserver(token) }

        var now = Date()
        func check() async { now += 1; runtime.handleTriggerPoll(now); await pause(50) }
        await check()
        await store.setManualValue(id: value.id, payload: .number(90))
        await check()
        await check()
        await pause(200)
        XCTAssertEqual(fires.map(\.id), [trigger], "once, and not for a trigger linked to nothing")
        XCTAssertEqual(fires.first?.text, "90")
        XCTAssertEqual(fires.first?.number, 90)
        XCTAssertEqual(recorder.sends(of: first), 1)
        await store.delete(id: value.id)
    }
}
