import XCTest
@testable import Relay

/// Display-only modules (Text, Image, Document, NDI, Webpage, Separator, Roster Team
/// Assignments, Roster Picker) no longer get an Automation node. These tests pin that,
/// and that dashboards saved with those nodes still load with everything else intact.
@MainActor
final class RetiredCanvasNodeTests: XCTestCase {

    // MARK: - Which modules get a node

    /// One sample of every module kind. `caseName` switches over the enum without a
    /// default, so adding a module kind fails to compile here until it is classified.
    private static let allModuleKinds: [DashboardModuleKind] = [
        .person(PersonTileModel(name: "Alex", role: "", initials: "A")),
        .pcoRundown, .pcoTeamAssignments, .rosterTeamAssignments,
        .shureWireless, .shureOverview, .sennheiserWireless,
        .proPresenter, .resolume(ResolumeModuleModel()),
        .time, .timecode, .dawTransport,
        .rosterPicker(RosterPickerModuleModel()),
        .text(TextModuleModel()), .image(ImageModuleModel()), .document(DocumentModuleModel()),
        .ndi(NDIModuleModel()), .webpage(WebpageModuleModel()),
        .youtubeStreamMonitor(YouTubeStreamMonitorModuleModel()),
        .separator(SeparatorModuleModel()),
        .liveTranscription(LiveTranscriptionModuleModel()),
        .dbReader(DbReaderModuleModel()), .button(ButtonModuleModel()),
        .rta(RTAModuleModel()), .spectrograph(SpectrogramModuleModel()),
        .consoleMeters(ConsoleMetersModuleModel()),
        .klangCue(KLANGCueModuleModel()),
        .musicPlayer(MusicPlayerModuleModel()),
        .pcoLive(PCOLiveModuleModel()),
        .unsupported(UnsupportedModulePayload(rawModule: .object([:])))
    ]

    private static func caseName(_ kind: DashboardModuleKind) -> String {
        switch kind {
        case .person: return "person"
        case .pcoRundown: return "pcoRundown"
        case .pcoTeamAssignments: return "pcoTeamAssignments"
        case .rosterTeamAssignments: return "rosterTeamAssignments"
        case .shureWireless: return "shureWireless"
        case .shureOverview: return "shureOverview"
        case .sennheiserWireless: return "sennheiserWireless"
        case .proPresenter: return "proPresenter"
        case .resolume: return "resolume"
        case .time: return "time"
        case .timecode: return "timecode"
        case .dawTransport: return "dawTransport"
        case .rosterPicker: return "rosterPicker"
        case .text: return "text"
        case .image: return "image"
        case .document: return "document"
        case .ndi: return "ndi"
        case .webpage: return "webpage"
        case .youtubeStreamMonitor: return "youtubeStreamMonitor"
        case .separator: return "separator"
        case .liveTranscription: return "liveTranscription"
        case .dbReader: return "dbReader"
        case .button: return "button"
        case .rta: return "rta"
        case .spectrograph: return "spectrograph"
        case .consoleMeters: return "consoleMeters"
        case .klangCue: return "klangCue"
        case .musicPlayer: return "musicPlayer"
        case .pcoLive: return "pcoLive"
        case .unsupported: return "unsupported"
        }
    }

    func testSampleListCoversEveryModuleKind() {
        let names = Self.allModuleKinds.map(Self.caseName)
        XCTAssertEqual(Set(names).count, names.count, "duplicate sample")
        XCTAssertEqual(names.count, 30, "add the new module kind to allModuleKinds")
    }

    /// Fails if a module with no automation surface gets a node again. To give a module a
    /// node, first give it something the graph acts on and add its key to
    /// `ModuleGraphNodeCatalog.automatedNodeKeys`.
    func testOnlyModulesWithAnAutomationSurfaceGetANode() {
        let allowed = ModuleGraphNodeCatalog.automatedNodeKeys
            .union(ModuleGraphNodeCatalog.keptForPlannedAutomationNodeKeys)
        for kind in Self.allModuleKinds {
            guard let key = ModuleGraphNodeCatalog.nodeKey(for: kind) else { continue }
            XCTAssertTrue(allowed.contains(key), "\(Self.caseName(kind)) gets node \(key), which nothing in the graph acts on")
            XCTAssertFalse(ModuleGraphNodeCatalog.retiredCanvasNodeKeys.contains(key), "\(key) is retired")
        }
    }

    func testDisplayOnlyModulesGetNoNode() {
        let displayOnly = ["text", "image", "document", "ndi", "webpage", "separator",
                           "rosterTeamAssignments", "rosterPicker"]
        for kind in Self.allModuleKinds where displayOnly.contains(Self.caseName(kind)) {
            XCTAssertNil(ModuleGraphNodeCatalog.nodeKey(for: kind), Self.caseName(kind))
        }
    }

    func testModulesWithAutomationKeepTheirNodes() {
        let expected: [String: String] = [
            "person": "moduleGroup.person", "shureWireless": "moduleGroup.shure",
            "shureOverview": "moduleGroup.shure", "sennheiserWireless": "moduleGroup.sennheiser",
            "pcoRundown": "moduleGroup.pco", "pcoTeamAssignments": "moduleGroup.pco",
            "time": "moduleGroup.time", "timecode": "moduleGroup.time",
            "dbReader": "moduleGroup.dbThreshold", "liveTranscription": "moduleGroup.transcription",
            "youtubeStreamMonitor": "moduleGroup.youtube", "resolume": "moduleGroup.resolume"
        ]
        for kind in Self.allModuleKinds {
            XCTAssertEqual(ModuleGraphNodeCatalog.nodeKey(for: kind), expected[Self.caseName(kind)], Self.caseName(kind))
        }
    }

    func testKeySetsDontOverlap() {
        XCTAssertTrue(ModuleGraphNodeCatalog.retiredCanvasNodeKeys.isDisjoint(with: ModuleGraphNodeCatalog.automatedNodeKeys))
        XCTAssertTrue(ModuleGraphNodeCatalog.retiredCanvasNodeKeys.isDisjoint(with: ModuleGraphNodeCatalog.keptForPlannedAutomationNodeKeys))
    }

    /// The id must match the one GraphDashboardView gives canvas-backed nodes; the
    /// expected value was found as a saved layout key in a real dashboard file.
    func testCanvasGroupNodeIdMatchesSavedFiles() throws {
        let tabId = try XCTUnwrap(UUID(uuidString: "00000000-0000-0000-0000-000000000001"))
        XCTAssertEqual(
            ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabId, groupKey: "moduleGroup.separator").uuidString,
            "58D83A90-91DB-BBF0-AE42-74A4C28FCB8F"
        )
        XCTAssertEqual(
            ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabId, groupKey: "moduleGroup.person").uuidString,
            "93180C14-4561-00BB-41F3-4399E61DB2F3"
        )
    }

    // MARK: - Loading old dashboards

    private func nodeId(_ tabId: UUID, _ key: String) -> UUID {
        ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabId, groupKey: key)
    }

    private func link(_ from: UUID, _ to: UUID, kind: LinkKind = .patch) -> GraphLink {
        GraphLink(fromTileId: from, fromPortId: "node:\(from.uuidString)",
                  toTileId: to, toPortId: "node:\(to.uuidString)", kind: kind)
    }

    /// A graph as an older build saved it: retired nodes have layouts, a hidden flag and
    /// links, next to working nodes that must come through untouched.
    private struct OldGraph {
        var graph: DashboardGraph
        var keptLinks: [GraphLink] = []
        var keptLayoutIds: [UUID] = []
        var keptInstanceIds: [UUID] = []
        var retiredIds: [UUID] = []
    }

    private func makeOldGraph(tabId: UUID) -> OldGraph {
        var old = OldGraph(graph: DashboardGraph())
        let separator = nodeId(tabId, "moduleGroup.separator")
        let text = nodeId(tabId, "moduleGroup.text")
        let roster = nodeId(tabId, "moduleGroup.roster")
        let person = nodeId(tabId, "moduleGroup.person")
        let time = nodeId(tabId, "moduleGroup.time")
        let youtube = nodeId(tabId, "moduleGroup.youtube")

        let console = DashboardGraph.ModuleGroupNodeInstance(groupKey: "destination.console")
        let variable = DashboardGraph.ModuleGroupNodeInstance(groupKey: "utility.variable")
        let delay = DashboardGraph.ModuleGroupNodeInstance(groupKey: "utility.delay")
        let strayPicker = DashboardGraph.ModuleGroupNodeInstance(groupKey: "moduleGroup.rosterPicker")
        old.graph.moduleGroupNodeInstances = [console, variable, delay, strayPicker]
        old.keptInstanceIds = [console.id, variable.id, delay.id]
        old.retiredIds = [separator, text, roster, strayPicker.id]

        for id in [separator, text, roster, person, time, youtube, console.id, variable.id, delay.id, strayPicker.id] {
            old.graph.tileLayouts[id] = TileGraphLayout(position: CGPoint(x: 10, y: 20))
        }
        old.keptLayoutIds = [person, time, youtube, console.id, variable.id, delay.id]
        old.graph.hiddenNodeIds = [text, delay.id]

        old.keptLinks = [
            link(person, console.id),
            link(time, delay.id, kind: .automation),
            link(delay.id, console.id, kind: .automation)
        ]
        // A retired link written with a port id the graph maps to the node.
        let mappedPort = "legacy.text.port"
        old.graph.nodeIdByPortId[mappedPort] = text
        let mappedLink = GraphLink(fromTileId: UUID(), fromPortId: mappedPort,
                                   toTileId: variable.id, toPortId: "node:\(variable.id.uuidString)", kind: .patch)
        old.graph.links = [
            old.keptLinks[0],
            link(separator, variable.id),
            old.keptLinks[1],
            link(roster, console.id),
            mappedLink,
            link(strayPicker.id, variable.id),
            old.keptLinks[2]
        ]
        old.graph.enabledModuleGroupKeys = ["moduleGroup.person", "moduleGroup.separator"]
        return old
    }

    private func assertCleaned(_ graph: DashboardGraph?, _ old: OldGraph, file: StaticString = #filePath, line: UInt = #line) throws {
        let graph = try XCTUnwrap(graph, file: file, line: line)
        XCTAssertEqual(graph.links, old.keptLinks, "other links survive, in order", file: file, line: line)
        XCTAssertEqual(graph.moduleGroupNodeInstances.map(\.id), old.keptInstanceIds, file: file, line: line)
        XCTAssertEqual(Set(graph.tileLayouts.keys), Set(old.keptLayoutIds), file: file, line: line)
        XCTAssertEqual(graph.hiddenNodeIds, [old.keptInstanceIds[2]], file: file, line: line)
        XCTAssertTrue(graph.nodeIdByPortId.isEmpty, file: file, line: line)
        XCTAssertEqual(graph.enabledModuleGroupKeys, ["moduleGroup.person"], file: file, line: line)
        for id in old.retiredIds {
            XCTAssertNil(graph.tileLayouts[id], file: file, line: line)
        }
    }

    private func tiles() -> [DashboardTileModel] {
        let modules = [
            DashboardModuleModel(kind: .separator(SeparatorModuleModel()), order: 0),
            DashboardModuleModel(kind: .text(TextModuleModel()), order: 1),
            DashboardModuleModel(kind: .person(PersonTileModel(name: "Alex", role: "", initials: "A")), order: 2),
            DashboardModuleModel(kind: .time, order: 3)
        ]
        return [DashboardTileModel(name: "Tile", kind: .empty, modules: modules, offset: .zero)]
    }

    func testPerTabGraphDropsRetiredNodesOnLoad() throws {
        var tab = DashboardTab(name: "Old", tiles: tiles())
        let old = makeOldGraph(tabId: tab.id)
        tab.graph = old.graph

        let decoded = try JSONDecoder().decode(DashboardTab.self, from: JSONEncoder().encode(tab))

        try assertCleaned(decoded.graph, old)
        XCTAssertEqual(decoded.tiles, tab.tiles, "canvas modules are untouched")
    }

    func testUniversalGraphDropsRetiredNodesFromAnyTabOnLoad() throws {
        let first = DashboardTab(name: "One", tiles: tiles())
        let second = DashboardTab(name: "Two", tiles: [])
        // Edited while the second tab was selected, so its ids come from that tab.
        let old = makeOldGraph(tabId: second.id)
        var payload = DashboardDocument.Payload(version: 5, tabs: [first, second], rosters: [], selectedTabIndex: 0)
        payload.universalGraph = old.graph

        let decoded = try JSONDecoder().decode(DashboardDocument.Payload.self, from: JSONEncoder().encode(payload))

        try assertCleaned(decoded.universalGraph, old)
        XCTAssertEqual(decoded.tabs.map(\.id), [first.id, second.id])
    }

    func testCleanGraphIsLeftAlone() {
        let tabId = UUID()
        var graph = makeOldGraph(tabId: tabId).graph
        XCTAssertTrue(graph.removeRetiredCanvasNodes(tabIds: [tabId]))
        let cleaned = graph
        XCTAssertFalse(graph.removeRetiredCanvasNodes(tabIds: [tabId]))
        XCTAssertEqual(graph, cleaned)

        var empty = DashboardGraph()
        XCTAssertFalse(empty.removeRetiredCanvasNodes(tabIds: [tabId]))
        XCTAssertFalse(empty.removeRetiredCanvasNodes(tabIds: []))
    }

    func testGraphHoldingOnlyRetiredStateLoadsEmpty() throws {
        var tab = DashboardTab(name: "Only retired", tiles: [])
        let separator = nodeId(tab.id, "moduleGroup.separator")
        let webpage = nodeId(tab.id, "moduleGroup.webpage")
        var graph = DashboardGraph()
        graph.tileLayouts[separator] = TileGraphLayout(position: .zero)
        graph.hiddenNodeIds = [webpage]
        graph.links = [link(separator, webpage)]
        tab.graph = graph

        let decoded = try JSONDecoder().decode(DashboardTab.self, from: JSONEncoder().encode(tab))
        let loaded = try XCTUnwrap(decoded.graph)
        XCTAssertTrue(loaded.links.isEmpty)
        XCTAssertTrue(loaded.tileLayouts.isEmpty)
        XCTAssertTrue(loaded.hiddenNodeIds.isEmpty)
    }

    /// The shape an older build wrote to disk, by hand: a layout for the Separator node
    /// keyed by its id, and a link from it.
    func testHandWrittenOldFileLoads() throws {
        let json = """
        {
          "id": "00000000-0000-0000-0000-000000000001",
          "name": "Old",
          "tiles": [],
          "graph": {
            "tileLayouts": [
              "58D83A90-91DB-BBF0-AE42-74A4C28FCB8F",
              {"position": {"x": 40, "y": 80}, "pinned": false, "collapsed": false, "collapsedSnapshots": false},
              "93180C14-4561-00BB-41F3-4399E61DB2F3",
              {"position": {"x": 0, "y": 0}, "pinned": true, "collapsed": false, "collapsedSnapshots": false}
            ],
            "links": [
              {
                "id": "00000000-0000-0000-0000-0000000000AA",
                "fromTileId": "58D83A90-91DB-BBF0-AE42-74A4C28FCB8F",
                "fromPortId": "node:58D83A90-91DB-BBF0-AE42-74A4C28FCB8F",
                "toTileId": "00000000-0000-0000-0000-0000000000BB",
                "toPortId": "node:00000000-0000-0000-0000-0000000000BB",
                "kind": "patch",
                "isEnabled": true
              },
              {
                "id": "00000000-0000-0000-0000-0000000000CC",
                "fromTileId": "93180C14-4561-00BB-41F3-4399E61DB2F3",
                "fromPortId": "node:93180C14-4561-00BB-41F3-4399E61DB2F3",
                "toTileId": "00000000-0000-0000-0000-0000000000BB",
                "toPortId": "node:00000000-0000-0000-0000-0000000000BB",
                "kind": "patch",
                "isEnabled": true
              }
            ]
          }
        }
        """
        let tab = try JSONDecoder().decode(DashboardTab.self, from: Data(json.utf8))
        let graph = try XCTUnwrap(tab.graph)
        XCTAssertEqual(graph.links.map(\.id.uuidString), ["00000000-0000-0000-0000-0000000000CC"])
        XCTAssertEqual(graph.tileLayouts.keys.map(\.uuidString), ["93180C14-4561-00BB-41F3-4399E61DB2F3"])
        XCTAssertEqual(graph.tileLayouts.values.first?.pinned, true)
    }
}
