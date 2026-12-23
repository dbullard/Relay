import XCTest
@testable import Relay

/// What AI Access calls wrong with a dashboard, and what it leaves alone.
final class AIProblemFinderTests: XCTestCase {
    private let receiver = UUID(), trigger = UUID(), action = UUID(), tab = UUID(), tile = UUID()

    private func module(_ kind: String, device: UUID? = nil, alerts: AIFacts.OverviewAlerts? = nil, problem: String? = nil) -> AIFacts.Module {
        .init(kind: kind, title: kind, deviceID: device, channel: device == nil ? nil : 1, alerts: alerts, problem: problem)
    }

    private func node(_ id: UUID, _ key: String, role: String, device: UUID? = nil, isAutomatic: Bool = false) -> AIFacts.Node {
        .init(id: id, key: key, name: "Step \(key)", kind: key, role: role, needsInput: role != "trigger" && role != "source",
              isHidden: false, isAutomatic: isAutomatic, deviceID: device, channel: device == nil ? nil : 1,
              watch: device == nil ? nil : .init(kind: "batteryBelow", limit: 25, anyChannel: false, watchesReceiver: false, cooldownSeconds: 60))
    }

    private func device(_ health: AIFacts.Device.Health = .online) -> AIFacts.Device {
        .init(id: receiver.uuidString, deviceID: receiver, name: "Rack A", kind: "shureWireless", kindTitle: "Shure Wireless",
              isEnabled: health != .switchedOff, health: health)
    }

    /// A Shure tile, and a battery trigger linked to an action.
    private func healthy(_ modules: [AIFacts.Module]? = nil, triggerKey: String = "moduleGroup.shure") -> AIFacts {
        var facts = AIFacts()
        facts.app.isLive = true
        facts.devices = [device()]
        facts.tabs = [.init(id: tab, name: "RF", position: 1, isSynced: false, tiles: [
            .init(id: tile, name: "Mic 1", isHidden: false, modules: modules ?? [module("shureWireless", device: receiver)])
        ])]
        facts.nodes = [node(trigger, triggerKey, role: "trigger", device: triggerKey == "moduleGroup.shure" ? receiver : nil),
                       node(action, "action.notify", role: "action")]
        facts.links = [.init(id: UUID(), from: trigger, to: action, isOn: true)]
        return facts
    }

    private func codes(_ facts: AIFacts) -> [String] { AIProblemFinder.problems(in: facts).map(\.code) }

    func testAHealthyDashboardHasNoProblems() {
        XCTAssertEqual(codes(healthy()), [])
    }

    func testATileThatIsNotSetUp() {
        let problems = AIProblemFinder.problems(in: healthy([module("shureWireless", problem: "its receiver was removed")]))
        XCTAssertEqual(problems.map(\.code), ["tile_setup"])
        XCTAssertEqual(problems.first?.summary, "Mic 1 on RF: shureWireless, its receiver was removed.")
        XCTAssertEqual(problems.first?.fix, "Pick a receiver and channel in the tile's settings.")
        XCTAssertEqual(problems.first?.tileID, tile)
    }

    func testARemovedDevice() {
        var facts = healthy([])
        facts.devices = []
        XCTAssertEqual(codes(facts), ["device_removed"])
    }

    func testASwitchedOffDevice() {
        var facts = healthy()
        facts.devices = [device(.switchedOff)]
        XCTAssertEqual(codes(facts), ["device_disabled", "device_disabled"], "the tile and the trigger")
    }

    func testAWirelessTriggerWithNoReceiver() {
        var facts = healthy()
        facts.nodes[0].deviceID = nil
        XCTAssertEqual(codes(facts), ["trigger_not_set_up"])
        facts.nodes[0].deviceID = receiver
        facts.nodes[0].channel = nil
        XCTAssertEqual(codes(facts), ["trigger_not_set_up"])
        facts.nodes[0].watch?.anyChannel = true
        XCTAssertEqual(codes(facts), [])
    }

    func testAStepNothingLeadsTo() {
        var facts = healthy()
        facts.links = []
        XCTAssertEqual(codes(facts), ["node_no_input", "trigger_not_linked"])
    }

    func testALinkThatIsOff() {
        var facts = healthy()
        facts.links[0].isOn = false
        XCTAssertEqual(Set(codes(facts)), ["node_no_input", "link_off", "trigger_not_linked"])
    }

    func testALinkToADeletedStep() {
        var facts = healthy()
        facts.links.append(.init(id: UUID(), from: trigger, to: UUID(), isOn: true))
        XCTAssertEqual(codes(facts), ["link_dangling"])
    }

    /// Every Shure tile has a step in the Automation view, linked or not.
    func testATilesOwnUnlinkedStepIsNotAProblem() {
        var facts = healthy()
        facts.nodes.append(node(UUID(), "moduleGroup.shure", role: "trigger", isAutomatic: true))
        XCTAssertEqual(codes(facts), [])
    }

    func testDevicesThatDoNotAnswer() {
        var facts = healthy()
        facts.devices = [device(.offline)]
        XCTAssertEqual(codes(facts), ["device_offline"])
        facts.devices = [device(.notHeardFrom)]
        XCTAssertEqual(codes(facts), ["device_offline"])
        facts.devices = [device(.notBeingRead)]
        XCTAssertEqual(codes(facts), [], "not being read isn't offline")
    }

    func testSendsThatAreHeld() {
        var facts = healthy()
        facts.app.isLive = false
        XCTAssertEqual(codes(facts), ["outside_live_mode"])
        facts.app.holdsWhenNotLive = false
        XCTAssertEqual(codes(facts), [])
        facts.app.isHeld = true
        XCTAssertEqual(codes(facts), ["automations_held"])
        facts.app.isHeld = false
        facts.app.isSandboxed = true
        XCTAssertEqual(codes(facts), ["sandbox_mode"])
        facts.app.isSandboxed = false
        facts.app.runner = .anotherComputer
        XCTAssertEqual(codes(facts), ["runs_elsewhere"])
    }

    func testWirelessOverviewAlerts() {
        func alerts(_ isOn: Bool) -> AIFacts.OverviewAlerts { .init(isOn: isOn, kinds: ["battery"], lowBatteryPercent: 30, criticalBatteryPercent: 15) }
        XCTAssertEqual(codes(healthy([module("wirelessOverview", alerts: alerts(false))])), ["overview_alerts_off"])
        XCTAssertEqual(codes(healthy([module("wirelessOverview", alerts: alerts(true))])), ["overview_alerts_tab"])
    }

    // MARK: What feeds a trigger

    func testTriggersThatHearThroughATile() {
        for (key, kind) in [("moduleGroup.dbThreshold", "dbReader"), ("moduleGroup.wordTrigger", "liveTranscription"),
                            ("moduleGroup.transcription", "liveTranscription"), ("moduleGroup.proPresenterTrigger", "proPresenter"),
                            (DashboardGraph.dawTransportTriggerGroupKey, "dawTransport")] {
            XCTAssertEqual(codes(healthy([], triggerKey: key)), ["trigger_no_source"], key)
            XCTAssertEqual(codes(healthy([module(kind)], triggerKey: key)), [], key)
        }
    }

    func testADAWTriggerOnlyMayNeedItsTile() {
        let summary = AIProblemFinder.problems(in: healthy([], triggerKey: DashboardGraph.dawTransportTriggerGroupKey)).first?.summary
        XCTAssertTrue(summary?.contains("may have nothing") == true)
    }

    /// A linked wireless trigger keeps its own receiver connected in Live Mode.
    func testTriggersThatNeedNoTile() {
        for key in ["moduleGroup.shure", "moduleGroup.musicPlayer", "moduleGroup.pcoItemChanged", "moduleGroup.timecodeTrigger",
                    "moduleGroup.midiReceive", "moduleGroup.oscReceive", "moduleGroup.time", "moduleGroup.button", "moduleGroup.keystrokeTrigger"] {
            XCTAssertEqual(codes(healthy([], triggerKey: key)), [], key)
        }
    }

    func testAHiddenTileDoesNotFeedATrigger() {
        var facts = healthy([module("dbReader")], triggerKey: "moduleGroup.dbThreshold")
        facts.tabs[0].tiles[0].isHidden = true
        XCTAssertEqual(codes(facts), ["trigger_no_source"])
    }

    func testASyncedTabsTileDoesNotFeedATrigger() {
        var facts = healthy([module("dbReader")], triggerKey: "moduleGroup.dbThreshold")
        facts.tabs[0].isSynced = true
        XCTAssertEqual(codes(facts), ["trigger_no_source"])
    }

    func testTheWorstComeFirst() {
        var facts = healthy([module("shureWireless", problem: "no channel chosen")])
        facts.app.isLive = false
        facts.devices = [device(.offline)]
        XCTAssertEqual(AIProblemFinder.problems(in: facts).map(\.severity), [.broken, .warning, .note])
    }
}
