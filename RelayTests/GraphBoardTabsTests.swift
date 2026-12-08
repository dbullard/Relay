import XCTest
@testable import Relay

/// A dashboard has one automation board. Nodes that come from tiles appear for every tab,
/// each labelled with its tab, and canvas Buttons on any tab are triggers in the shared graph.
final class GraphBoardTabsTests: XCTestCase {

    // MARK: - Helpers

    private func tile(_ kind: DashboardModuleKind, name: String = "Tile") -> DashboardTileModel {
        DashboardTileModel(id: UUID(), name: name, kind: .empty, modules: [DashboardModuleModel(kind: kind, order: 0)], offset: .zero)
    }

    private func buttonTile() -> (tile: DashboardTileModel, buttonId: UUID) {
        let model = ButtonModuleModel(buttons: [ButtonConfig()])
        return (tile(.button(model)), model.id)
    }

    private func transcriptionTile() -> DashboardTileModel {
        tile(.liveTranscription(LiveTranscriptionModuleModel()), name: "Pastor")
    }

    private func follower(_ name: String, tiles: [DashboardTileModel] = []) -> DashboardTab {
        var tab = DashboardTab(name: name, tiles: tiles)
        tab.syncGroupID = "group"
        tab.syncIsOwner = false
        return tab
    }

    // MARK: - Which tabs share the board

    func testOtherTabsAreEveryOtherTabInOrder() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let second = DashboardTab(name: "Tab 2", tiles: [])
        let third = DashboardTab(name: "Tab 3", tiles: [])

        let others = GraphBoardTabs.others(in: [main, second, third], selectedTabId: second.id)

        XCTAssertEqual(others.map(\.name), ["MAIN", "Tab 3"])
        XCTAssertEqual(others.first?.tiles, main.tiles)
    }

    func testTabsSyncedFromAnotherComputerAndMirroredTabsAreLeftOff() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        var mirrored = DashboardTab(name: "Mirror", tiles: [])
        mirrored.lanMirrorShareId = "share"

        let others = GraphBoardTabs.others(in: [main, follower("Synced"), mirrored], selectedTabId: main.id)

        XCTAssertTrue(others.isEmpty)
    }

    func testSyncedTabWithItsOwnAutomationShowsOnlyItself() {
        var synced = follower("Synced")
        synced.automationMode = .perTab
        let main = DashboardTab(name: "MAIN", tiles: [])

        XCTAssertTrue(GraphBoardTabs.others(in: [main, synced], selectedTabId: synced.id).isEmpty)
    }

    // MARK: - Standalone Word Trigger nodes

    func testWordTriggerRulesLiveOnTheFirstTabWithATranscriptionTile() {
        let empty = DashboardTab(name: "Lobby", tiles: [])
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 3", tiles: [transcriptionTile()])

        let id = GraphBoardTabs.wordTriggerConfigTabId(in: [empty, main, other], selectedTabId: other.id)

        XCTAssertEqual(id, main.id, "the same node on every tab, whichever tab is selected")
    }

    func testWordTriggerRulesLiveOnTheSelectedTabWhenNoTabHasTranscription() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        let other = DashboardTab(name: "Tab 2", tiles: [])

        XCTAssertEqual(GraphBoardTabs.wordTriggerConfigTabId(in: [main, other], selectedTabId: other.id), other.id)
    }

    func testWordTriggerRulesStayOnThePinnedTabWhenTabsAreReordered() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 3", tiles: [transcriptionTile()])
        var graph = DashboardGraph()
        graph.wordTriggerConfigTabId = main.id

        let id = GraphBoardTabs.wordTriggerConfigTabId(in: [other, main], selectedTabId: other.id, universalGraph: graph)

        XCTAssertEqual(id, main.id)
    }

    func testPinnedTabThatIsGoneFallsBackToTheFirstTabWithTranscription() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        var graph = DashboardGraph()
        graph.wordTriggerConfigTabId = UUID()

        XCTAssertEqual(GraphBoardTabs.wordTriggerConfigTabId(in: [main], selectedTabId: main.id, universalGraph: graph), main.id)
    }

    func testWordTriggerTabIsPinnedInTheSharedGraph() {
        let lobby = DashboardTab(name: "Lobby", tiles: [])
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])

        let graph = try! XCTUnwrap(GraphBoardTabs.pinningWordTriggerTab(tabs: [lobby, main], universalGraph: nil))

        XCTAssertEqual(graph.wordTriggerConfigTabId, main.id)
        XCTAssertNil(GraphBoardTabs.pinningWordTriggerTab(tabs: [main, lobby], universalGraph: graph), "already pinned")
    }

    func testPinMovesOnlyWhenItsTabLeavesTheBoard() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        let other = DashboardTab(name: "Tab 3", tiles: [transcriptionTile()])
        var graph = DashboardGraph()
        graph.wordTriggerConfigTabId = main.id

        XCTAssertNil(GraphBoardTabs.pinningWordTriggerTab(tabs: [main, other], universalGraph: graph),
                     "MAIN keeps the rules even after its transcription tile is removed")
        XCTAssertEqual(GraphBoardTabs.pinningWordTriggerTab(tabs: [other], universalGraph: graph)?.wordTriggerConfigTabId, other.id)
    }

    func testRulesSavedBeforeAnyTranscriptionTileMoveToTheFirstTabThatGetsOne() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        let other = DashboardTab(name: "Tab 2", tiles: [transcriptionTile()])
        let mainNode = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: main.id, groupKey: "moduleGroup.transcription")
        let otherNode = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: other.id, groupKey: "moduleGroup.transcription")
        let rule = DashboardGraph.WordTriggerRule(phrase: "amen")
        let target = UUID()
        let oldPort = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: mainNode, ruleId: rule.id)
        var graph = DashboardGraph()
        graph.wordTriggerConfigByNodeId[mainNode.uuidString] = .init(rules: [rule])
        graph.nodeIdByPortId[oldPort] = mainNode
        graph.links = [GraphLink(id: UUID(), fromTileId: mainNode, fromPortId: oldPort, toTileId: target,
                                 toPortId: "node:\(target.uuidString)", kind: .patch)]

        let pinned = try! XCTUnwrap(GraphBoardTabs.pinningWordTriggerTab(tabs: [main, other], universalGraph: graph))

        let newPort = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: otherNode, ruleId: rule.id)
        XCTAssertEqual(pinned.wordTriggerConfigTabId, other.id)
        XCTAssertNil(pinned.wordTriggerConfigByNodeId[mainNode.uuidString])
        XCTAssertEqual(pinned.wordTriggerConfigByNodeId[otherNode.uuidString]?.rules.map(\.phrase), ["amen"])
        XCTAssertEqual(pinned.links.first?.fromPortId, newPort)
        XCTAssertEqual(pinned.nodeIdByPortId[newPort], otherNode, "the rule fires before the Automation view is opened")
    }

    func testAnotherTranscriptionTabKeepsItsOwnRulesWhenThePinIsSet() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [transcriptionTile()])
        let otherNode = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: other.id, groupKey: "moduleGroup.transcription")
        var graph = DashboardGraph()
        graph.wordTriggerConfigByNodeId[otherNode.uuidString] = .init(rules: [.init(phrase: "hello")])

        let pinned = try! XCTUnwrap(GraphBoardTabs.pinningWordTriggerTab(tabs: [main, other], universalGraph: graph))

        XCTAssertEqual(pinned.wordTriggerConfigTabId, main.id)
        XCTAssertEqual(pinned.wordTriggerConfigByNodeId[otherNode.uuidString]?.rules.map(\.phrase), ["hello"])
    }

    func testNoPinWithoutATranscriptionTile() {
        XCTAssertNil(GraphBoardTabs.pinningWordTriggerTab(tabs: [DashboardTab(name: "MAIN", tiles: [])], universalGraph: nil))
    }

    // MARK: - Standalone Word Trigger with nothing listening

    private func board(_ tab: DashboardTab) -> GraphBoardTab {
        GraphBoardTab(id: tab.id, name: tab.name, tiles: tab.tiles)
    }

    func testNoWarningWhileTheRulesTabHasATranscriptionTile() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [])

        XCTAssertNil(GraphBoardTabs.standaloneWordTriggerWarning(board: [board(other), board(main)], configTabId: main.id))
    }

    func testWarningNamesTheRulesTabWhenItHasNoTranscriptionTile() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        let other = DashboardTab(name: "Tab 2", tiles: [transcriptionTile()])

        let warning = try! XCTUnwrap(GraphBoardTabs.standaloneWordTriggerWarning(
            board: [board(other), board(main)], configTabId: main.id))

        XCTAssertTrue(warning.contains("MAIN"))
        XCTAssertTrue(warning.contains("won\u{2019}t fire"))
    }

    func testWarningOnABoardWithOneTabSaysThisTab() {
        let main = DashboardTab(name: "MAIN", tiles: [])

        let warning = try! XCTUnwrap(GraphBoardTabs.standaloneWordTriggerWarning(board: [board(main)], configTabId: main.id))

        XCTAssertTrue(warning.contains("This tab"))
        XCTAssertFalse(warning.contains("MAIN"))
    }

    // MARK: - Word rules left behind

    func testEachTabsTranscriptionRulesAreKeptWhenTheBoardTidiesWordRules() {
        let mainNode = UUID(), otherNode = UUID(), standalone = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: standalone, groupKey: "moduleGroup.wordTrigger")]
        graph.wordTriggerConfigByNodeId[mainNode.uuidString] = .init(rules: [.init(phrase: "amen")])
        graph.wordTriggerConfigByNodeId[otherNode.uuidString] = .init(rules: [.init(phrase: "hello")])
        graph.wordTriggerConfigByNodeId[standalone.uuidString] = .init(rules: [.init(phrase: "pray")])

        graph.mergeOrphanedWordTriggerConfigs(into: mainNode, keeping: [otherNode])

        XCTAssertEqual(graph.wordTriggerConfigByNodeId[mainNode.uuidString]?.rules.map(\.phrase), ["amen"])
        XCTAssertEqual(graph.wordTriggerConfigByNodeId[otherNode.uuidString]?.rules.map(\.phrase), ["hello"])
        XCTAssertEqual(graph.wordTriggerConfigByNodeId[standalone.uuidString]?.rules.map(\.phrase), ["pray"])
    }

    func testLeftoverWordRulesMoveOntoTheNodeAndKeepTheirLinks() {
        let canonical = UUID(), gone = UUID(), target = UUID()
        let rule = DashboardGraph.WordTriggerRule(phrase: "amen")
        var graph = DashboardGraph()
        graph.wordTriggerConfigByNodeId[gone.uuidString] = .init(rules: [rule])
        let oldPort = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: gone, ruleId: rule.id)
        graph.links = [GraphLink(id: UUID(), fromTileId: gone, fromPortId: oldPort, toTileId: target,
                                 toPortId: "node:\(target.uuidString)", kind: .patch)]

        graph.mergeOrphanedWordTriggerConfigs(into: canonical, keeping: [])

        XCTAssertNil(graph.wordTriggerConfigByNodeId[gone.uuidString])
        XCTAssertEqual(graph.wordTriggerConfigByNodeId[canonical.uuidString]?.rules.map(\.phrase), ["amen"])
        XCTAssertEqual(graph.links.first?.fromPortId,
                       GraphAutomationTraversal.wordTriggerRulePortId(nodeId: canonical, ruleId: rule.id))
    }

    // MARK: - Nodes from other tabs

    func testOtherTabNodesCarryTheirTabAndNodeId() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile(), tile(.time)])
        let board = GraphBoardTabs.others(in: [main, DashboardTab(name: "Tab 2", tiles: [])], selectedTabId: UUID())

        let groups = GraphDashboardView.otherTabModuleGroups(board.filter { $0.id == main.id })

        let transcription = try! XCTUnwrap(groups.first { $0.key == "moduleGroup.transcription" })
        XCTAssertEqual(transcription.tabName, "MAIN")
        XCTAssertEqual(transcription.tabId, main.id)
        XCTAssertEqual(transcription.nodeId,
                       ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: main.id, groupKey: "moduleGroup.transcription"))
        XCTAssertTrue(groups.allSatisfy(\.isCanvasBacked))
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count)
    }

    func testTheSameKindOnTwoTabsGivesTwoNodes() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 3", tiles: [transcriptionTile()])
        let board = GraphBoardTabs.others(in: [main, other], selectedTabId: UUID())

        let groups = GraphDashboardView.otherTabModuleGroups(board).filter { $0.key == "moduleGroup.transcription" }

        XCTAssertEqual(groups.count, 2)
        XCTAssertNotEqual(groups[0].id, groups[1].id)
        XCTAssertNotEqual(groups[0].nodeId, groups[1].nodeId)
    }

    // MARK: - Canvas Buttons

    func testButtonsOnEveryTabBecomeTriggersInTheSharedGraph() {
        let first = buttonTile()
        let second = buttonTile()
        let tabs = [DashboardTab(name: "MAIN", tiles: [first.tile]), DashboardTab(name: "Tab 2", tiles: [second.tile])]

        let graph = try! XCTUnwrap(GraphBoardTabs.reconciledButtonTriggers(tabs: tabs, universalGraph: nil))

        let buttonNodes = graph.moduleGroupNodeInstances.filter { $0.groupKey == DashboardGraph.buttonTriggerGroupKey }
        XCTAssertEqual(Set(buttonNodes.map(\.id)), [first.buttonId, second.buttonId])
        XCTAssertNotNil(graph.tileLayouts[first.buttonId])
    }

    func testDeletedButtonsTriggerIsRemovedFromTheSharedGraph() {
        let kept = buttonTile()
        var shared = DashboardGraph()
        let goneId = UUID()
        shared.moduleGroupNodeInstances = [
            .init(id: kept.buttonId, groupKey: DashboardGraph.buttonTriggerGroupKey),
            .init(id: goneId, groupKey: DashboardGraph.buttonTriggerGroupKey),
            .init(id: UUID(), groupKey: "trigger.word")
        ]

        let graph = try! XCTUnwrap(GraphBoardTabs.reconciledButtonTriggers(
            tabs: [DashboardTab(name: "MAIN", tiles: [kept.tile])], universalGraph: shared))

        XCTAssertFalse(graph.moduleGroupNodeInstances.contains { $0.id == goneId })
        XCTAssertTrue(graph.moduleGroupNodeInstances.contains { $0.id == kept.buttonId })
        XCTAssertEqual(graph.moduleGroupNodeInstances.count, 2)
    }

    func testButtonTriggersAlreadyInPlaceChangeNothing() {
        let button = buttonTile()
        let tabs = [DashboardTab(name: "MAIN", tiles: [button.tile])]
        let once = GraphBoardTabs.reconciledButtonTriggers(tabs: tabs, universalGraph: nil)

        XCTAssertNil(GraphBoardTabs.reconciledButtonTriggers(tabs: tabs, universalGraph: once))
    }

    func testButtonsOnASyncedTabWithItsOwnAutomationStayOutOfTheSharedGraph() {
        let button = buttonTile()
        var synced = follower("Synced", tiles: [button.tile])
        synced.automationMode = .perTab

        XCTAssertNil(GraphBoardTabs.reconciledButtonTriggers(tabs: [synced], universalGraph: nil))
    }

    func testSharedTabDoesNotGrowAGraphOfItsOwnForButtons() {
        var tab = DashboardTab(name: "MAIN", tiles: [buttonTile().tile])

        tab.reconcileButtonTriggerNodes()

        XCTAssertNil(tab.graph)
    }

    // MARK: - Duplicate Tab

    private func canvasId(_ tabId: UUID, _ key: String) -> UUID {
        ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabId, groupKey: key)
    }

    private func link(_ from: UUID, _ fromPort: String? = nil, to: UUID) -> GraphLink {
        GraphLink(id: UUID(), fromTileId: from, fromPortId: fromPort ?? "node:\(from.uuidString)",
                  toTileId: to, toPortId: "node:\(to.uuidString)", kind: .patch)
    }

    func testCopysTranscriptionNodeGetsTheOriginalsRulesAndLinks() {
        let oldTab = UUID(), newTab = UUID()
        let oldNode = canvasId(oldTab, "moduleGroup.transcription")
        let newNode = canvasId(newTab, "moduleGroup.transcription")
        let rule = DashboardGraph.WordTriggerRule(phrase: "amen")
        let osc = DashboardGraph.ModuleGroupNodeInstance(id: UUID(), groupKey: "action.oscSend")
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [osc]
        graph.wordTriggerConfigByNodeId[oldNode.uuidString] = .init(rules: [rule])
        let oldPort = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: oldNode, ruleId: rule.id)
        graph.nodeIdByPortId[oldPort] = oldNode
        graph.links = [link(oldNode, oldPort, to: osc.id)]

        let copied = try! XCTUnwrap(GraphBoardTabs.copyingTabAutomation(
            from: oldTab, to: newTab, tileIdMap: [:], moduleIdMap: [:], in: graph))

        let newPort = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: newNode, ruleId: rule.id)
        XCTAssertEqual(copied.wordTriggerConfigByNodeId[newNode.uuidString]?.rules.map(\.phrase), ["amen"])
        XCTAssertEqual(copied.nodeIdByPortId[newPort], newNode)
        XCTAssertTrue(copied.links.contains { $0.fromTileId == newNode && $0.fromPortId == newPort && $0.toTileId == osc.id },
                      "the copy fires the same action")
        XCTAssertTrue(copied.links.contains { $0.fromTileId == oldNode && $0.toTileId == osc.id }, "the original keeps its link")
        XCTAssertEqual(copied.moduleGroupNodeInstances, [osc], "actions aren't copied")
        XCTAssertEqual(Set(copied.links.map(\.id)).count, copied.links.count)
    }

    func testCopysButtonTriggerGetsTheOriginalsLinks() {
        let oldButton = UUID(), newButton = UUID()
        let osc = DashboardGraph.ModuleGroupNodeInstance(id: UUID(), groupKey: "action.oscSend")
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: oldButton, groupKey: DashboardGraph.buttonTriggerGroupKey), osc]
        graph.links = [link(oldButton, to: osc.id)]

        let copied = try! XCTUnwrap(GraphBoardTabs.copyingTabAutomation(
            from: UUID(), to: UUID(), tileIdMap: [:], moduleIdMap: [oldButton: newButton], in: graph))

        XCTAssertTrue(copied.moduleGroupNodeInstances.contains { $0.id == newButton && $0.groupKey == DashboardGraph.buttonTriggerGroupKey })
        XCTAssertTrue(copied.links.contains { $0.fromTileId == newButton && $0.fromPortId == "node:\(newButton.uuidString)" && $0.toTileId == osc.id })
        XCTAssertEqual(copied.links.count, 2)
    }

    func testLinkBetweenTwoOfTheTabsNodesJoinsTheirCopies() {
        let oldTab = UUID(), newTab = UUID(), oldTile = UUID(), newTile = UUID()
        let oldNode = canvasId(oldTab, "moduleGroup.dbThreshold")
        var graph = DashboardGraph()
        graph.links = [link(oldTile, to: oldNode)]

        let copied = try! XCTUnwrap(GraphBoardTabs.copyingTabAutomation(
            from: oldTab, to: newTab, tileIdMap: [oldTile: newTile], moduleIdMap: [:], in: graph))

        XCTAssertTrue(copied.links.contains { $0.fromTileId == newTile && $0.toTileId == canvasId(newTab, "moduleGroup.dbThreshold") })
    }

    func testOtherTabsNodesAreLeftAlone() {
        let oldTab = UUID(), otherTab = UUID()
        let otherNode = canvasId(otherTab, "moduleGroup.time")
        let osc = DashboardGraph.ModuleGroupNodeInstance(id: UUID(), groupKey: "action.oscSend")
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [osc]
        graph.links = [link(otherNode, to: osc.id)]
        graph.tileLayouts[otherNode] = TileGraphLayout(position: CGPoint(x: 0, y: 0))

        XCTAssertNil(GraphBoardTabs.copyingTabAutomation(from: oldTab, to: UUID(), tileIdMap: [:], moduleIdMap: [:], in: graph))
    }

    func testCopiesSitBelowTheBoardInTheOriginalsArrangement() {
        let oldTab = UUID(), newTab = UUID()
        let time = canvasId(oldTab, "moduleGroup.time"), people = canvasId(oldTab, "moduleGroup.person")
        let other = UUID()
        var graph = DashboardGraph()
        graph.tileLayouts[time] = TileGraphLayout(position: CGPoint(x: 100, y: 0))
        graph.tileLayouts[people] = TileGraphLayout(position: CGPoint(x: 300, y: 50))
        graph.tileLayouts[other] = TileGraphLayout(position: CGPoint(x: 0, y: 900))

        let copied = try! XCTUnwrap(GraphBoardTabs.copyingTabAutomation(
            from: oldTab, to: newTab, tileIdMap: [:], moduleIdMap: [:], in: graph))

        let newTime = try! XCTUnwrap(copied.tileLayouts[canvasId(newTab, "moduleGroup.time")]?.position)
        let newPeople = try! XCTUnwrap(copied.tileLayouts[canvasId(newTab, "moduleGroup.person")]?.position)
        XCTAssertGreaterThan(newTime.y, 900)
        XCTAssertEqual(newTime.x, 100)
        XCTAssertEqual(newPeople.y - newTime.y, 50)
        XCTAssertEqual(copied.tileLayouts[time]?.position.y, 0, "originals stay put")
    }
}
