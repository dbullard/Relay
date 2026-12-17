import XCTest
@testable import Relay

/// The copy of the dashboard AI Access works from.
@MainActor
final class AIFactsBuilderTests: XCTestCase {
    private typealias F = AIFactsFixture

    func testBuildingFactsCreatesNoShureService() {
        XCTAssertNil(ShureWirelessService.existing(for: F.shure))
        _ = F.facts()
        XCTAssertNil(ShureWirelessService.existing(for: F.shure))
    }

    func testADeviceRelayIsNotReadingIsUnknownNotOffline() {
        let facts = F.facts(health: [])
        XCTAssertEqual(facts.devices.first { $0.deviceID == F.shure }?.health, .notBeingRead)
    }

    func testASwitchedOffDeviceSaysSo() {
        var devices = F.devices()
        devices[0].isEnabled = false
        let device = F.facts(devices: devices).devices.first { $0.deviceID == F.shure }
        XCTAssertEqual(device?.health, .switchedOff)
        XCTAssertEqual(device?.isEnabled, false)
    }

    func testAConnectionThatIsNotInTheDeviceListIsListed() {
        let entry = ConnectionHealthEntry(id: "resolume.1", name: "Arena", kind: "Resolume", systemImage: "play", state: .stale)
        let device = F.facts(health: [entry]).devices.first { $0.id == "resolume.1" }
        XCTAssertEqual(device?.name, "Arena")
        XCTAssertEqual(device?.health, .notHeardFrom)
        XCTAssertNil(device?.deviceID)
    }

    func testRevisionChangesWithTheGraphAndNotWithValues() {
        let tabs = F.tabs()
        var graph = F.graph()
        let before = F.facts(tabs: tabs, graph: graph).revision
        XCTAssertEqual(F.facts(tabs: tabs, graph: graph, values: [], health: []).revision, before)
        graph.links.removeLast()
        XCTAssertNotEqual(F.facts(tabs: tabs, graph: graph).revision, before)
        var renamed = tabs
        renamed[0].name = "RF"
        XCTAssertNotEqual(F.facts(tabs: renamed, graph: graph).revision, F.facts(tabs: tabs, graph: graph).revision)
    }

    func testNodeRolesMatchTheAutomationView() {
        let expected: [(GraphLinkNodeRole, [String])] = [
            (.trigger, ["moduleGroup.time", "moduleGroup.shure", "moduleGroup.sennheiser", "moduleGroup.oscReceive",
                        "moduleGroup.midiReceive", "moduleGroup.transcription", "moduleGroup.wordTrigger",
                        "moduleGroup.dbThreshold", "moduleGroup.manualTrigger", "moduleGroup.keystrokeTrigger",
                        "moduleGroup.pcoItemChanged", "moduleGroup.musicPlayer", "moduleGroup.appState",
                        "moduleGroup.timecodeTrigger", "moduleGroup.button", "moduleGroup.proPresenterTrigger",
                        "moduleGroup.valueTrigger", DashboardGraph.dawTransportTriggerGroupKey]),
            (.source, ["moduleGroup.person", "moduleGroup.pco", "source.roster", "source.consoleImport",
                       "source.wirelessImport", "source.staticLabel", "source.currentTime"]),
            (.consoleDestination, ["destination.console"]), (.vistaDestination, ["destination.vista"]),
            (.repeater, ["utility.repeater", "utility.toggle", "utility.counter", "utility.sequence", "utility.latch"]),
            (.delay, ["utility.delay"]), (.condition, ["utility.condition"]), (.variable, ["utility.variable"]),
            (.merge, ["utility.merge"]), (.actionWithResults, ["action.smartLightControl"]),
            (.destinationAction, ["action.shureSend", "action.sennheiserSend", "action.proPresenterTrigger",
                                  "action.resolumeTrigger"]),
            (.action, ["action.oscSend", "action.midiSend", "action.notify", "action.lanNotify", "action.appControl",
                       "action.httpRequest", "action.setVariable", "action.klang", "action.musicPlayer",
                       "action.companion", "action.sendAllConsoles"]),
            (.unknown, ["something.new"])
        ]
        for (role, keys) in expected {
            for key in keys { XCTAssertEqual(AIFactsBuilder.role(of: key), role, key) }
        }
    }

    func testATriggersSettingsAreCopied() {
        let trigger = F.facts().nodes.first { $0.id == F.battery }
        XCTAssertEqual(trigger?.kind, "Shure")
        XCTAssertEqual(trigger?.deviceID, F.shure)
        XCTAssertEqual(trigger?.channel, 1)
        XCTAssertEqual(trigger?.watch, .init(kind: "batteryBelow", limit: 25, anyChannel: false,
                                             watchesReceiver: false, cooldownSeconds: 60))
        XCTAssertEqual(trigger?.isTrigger, true)
    }

    func testAlertsOfAWirelessOverview() {
        let alerts = F.facts().tabs[0].tiles.first { $0.id == F.overview }?.modules.first?.alerts
        XCTAssertEqual(alerts?.isOn, true)
        XCTAssertTrue(alerts?.kinds.contains("battery") == true)
    }

    /// A tile's own step has no saved entry: it exists because the tile does.
    func testATilesOwnStepIsIncludedAndMarked() {
        let tabs = F.tabs()
        let id = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabs[0].id, groupKey: "moduleGroup.shure")
        let node = F.facts(tabs: tabs).nodes.first { $0.id == id }
        XCTAssertEqual(node?.isAutomatic, true)
        XCTAssertEqual(node?.tabID, tabs[0].id)
    }

    /// Its tile was removed, but the automation still links to it.
    func testALinkedStepWhoseTileIsGoneIsIncluded() {
        var tabs = F.tabs()
        let id = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabs[0].id, groupKey: "moduleGroup.dbThreshold")
        tabs[0].tiles = []
        var graph = F.graph()
        graph.links.append(F.link(id, to: F.notify))
        XCTAssertEqual(F.facts(tabs: tabs, graph: graph).nodes.first { $0.id == id }?.key, "moduleGroup.dbThreshold")
        XCTAssertFalse(F.facts(tabs: tabs).nodes.contains { $0.id == id })
    }

    func testATabWithItsOwnAutomationsUsesThem() {
        var tab = DashboardTab(name: "Own", tiles: [])
        tab.automationMode = .perTab
        let delay = UUID()
        var own = DashboardGraph()
        own.moduleGroupNodeInstances = [.init(id: delay, groupKey: "utility.delay")]
        own.delayActionConfigByNodeId[delay.uuidString] = .init(id: delay, delayMs: 300)
        tab.graph = own
        let node = F.facts(tabs: [tab]).nodes.first { $0.id == delay }
        XCTAssertEqual(node?.tabID, tab.id)
        XCTAssertEqual(node?.settings, [.init(name: "delay", value: "300 ms")])
    }

    /// The computer that shares it runs its automations.
    func testASyncedTabsOwnAutomationsAreLeftOut() {
        var tab = F.tabs()[1]
        tab.automationMode = .perTab
        let delay = UUID()
        var own = DashboardGraph()
        own.moduleGroupNodeInstances = [.init(id: delay, groupKey: "utility.delay")]
        tab.graph = own
        let facts = F.facts(tabs: [tab])
        XCTAssertFalse(facts.nodes.contains { $0.id == delay })
        XCTAssertEqual(facts.tabs.first?.isSynced, true)
    }

    func testOnlyTheAskedForPartsAreCopied() {
        let facts = F.facts(parts: [.devices])
        XCTAssertTrue(facts.tabs.isEmpty && facts.nodes.isEmpty && facts.links.isEmpty && facts.variables.isEmpty)
        XCTAssertFalse(facts.devices.isEmpty)
    }

    func testABigDashboardIsCopiedQuickly() {
        let tabs = (1...20).map { number in
            DashboardTab(name: "Tab \(number)", tiles: (1...40).map { tile in
                var module = DashboardModuleModel(kind: .shureWireless, order: 0)
                module.shureConfig = ShureModuleConfig(selectedChannel: .init(deviceID: F.shure, channelIndex: 1))
                return DashboardTileModel(name: "Tile \(tile)", kind: .empty, modules: [module], offset: .zero)
            })
        }
        var graph = DashboardGraph()
        let ids = (1...400).map { _ in UUID() }
        for (index, id) in ids.enumerated() {
            graph.moduleGroupNodeInstances.append(.init(id: id, groupKey: index.isMultiple(of: 2) ? "moduleGroup.shure" : "action.oscSend"))
            graph.shureTriggerConfigByNodeId[id.uuidString] = .init(deviceID: F.shure, channelIndex: 1)
        }
        graph.links = zip(ids, ids.dropFirst()).map { F.link($0, to: $1) }
        let values = (1...1500).map {
            SharedValue(name: "value_\($0)", binding: .system(key: "console:1:input:\($0):name"), payload: .text("x"), status: .live)
        }
        let devices = F.devices()
        _ = F.facts(tabs: tabs, graph: graph, devices: devices, values: values)
        let start = ContinuousClock.now
        let facts = F.facts(tabs: tabs, graph: graph, devices: devices, values: values)
        let took = ContinuousClock.now - start
        print("AIFacts: big dashboard copied in \(took)")
        XCTAssertGreaterThanOrEqual(facts.nodes.count, 400)
        #if DEBUG
        XCTAssertLessThan(took, .milliseconds(150))
        #else
        XCTAssertLessThan(took, .milliseconds(10))
        #endif
    }
}
