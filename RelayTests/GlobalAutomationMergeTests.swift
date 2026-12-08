import XCTest
@testable import Relay

/// A dashboard has one automation graph for all its tabs. Tabs that still have their own
/// automation are folded into the shared graph when the dashboard opens.
final class GlobalAutomationMergeTests: XCTestCase {

    // MARK: - Helpers

    private func node(_ key: String = "trigger.word", id: UUID = UUID()) -> DashboardGraph.ModuleGroupNodeInstance {
        DashboardGraph.ModuleGroupNodeInstance(id: id, groupKey: key)
    }

    private func link(from: UUID, to: UUID, id: UUID = UUID()) -> GraphLink {
        GraphLink(id: id, fromTileId: from, fromPortId: "node:\(from.uuidString)",
                  toTileId: to, toPortId: "node:\(to.uuidString)", kind: .patch)
    }

    private func perTabTab(_ name: String, graph: DashboardGraph?) -> DashboardTab {
        var tab = DashboardTab(name: name, tiles: [], automationMode: .perTab)
        tab.graph = graph
        return tab
    }

    // MARK: - Nothing to merge

    func testDashboardWithOnlySharedTabsIsUnchanged() {
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [node()]
        let tabs = [DashboardTab(name: "A", tiles: []), DashboardTab(name: "B", tiles: [])]

        let result = GlobalAutomationMerge.merged(tabs: tabs, universalGraph: shared)

        XCTAssertEqual(result.tabs, tabs)
        XCTAssertEqual(result.universalGraph, shared)
    }

    // MARK: - Folding tab graphs in

    func testTabGraphMovesIntoTheSharedGraphAndEveryTabBecomesShared() {
        let trigger = node()
        let action = node("action.oscSend")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [trigger, action]
        tabGraph.wordTriggerConfigByNodeId[trigger.id.uuidString] = .init()
        tabGraph.links = [link(from: trigger.id, to: action.id)]
        let tabs = [perTabTab("MAIN", graph: tabGraph), DashboardTab(name: "Tab 2", tiles: [])]

        let result = GlobalAutomationMerge.merged(tabs: tabs, universalGraph: nil)

        XCTAssertTrue(result.tabs.allSatisfy { $0.automationMode == .universal })
        XCTAssertTrue(result.tabs.allSatisfy { $0.graph == nil })
        let shared = try! XCTUnwrap(result.universalGraph)
        XCTAssertEqual(Set(shared.moduleGroupNodeInstances.map(\.id)), [trigger.id, action.id])
        XCTAssertNotNil(shared.wordTriggerConfigByNodeId[trigger.id.uuidString])
        XCTAssertEqual(shared.links.count, 1)
    }

    func testTwoTabGraphsAndTheExistingSharedGraphAllEndUpTogether() {
        var shared = DashboardGraph()
        let sharedNode = node()
        shared.moduleGroupNodeInstances = [sharedNode]
        var first = DashboardGraph()
        let firstNode = node("trigger.time")
        first.moduleGroupNodeInstances = [firstNode]
        var second = DashboardGraph()
        let secondNode = node("action.oscSend")
        second.moduleGroupNodeInstances = [secondNode]
        let tabs = [perTabTab("Current Sunday", graph: first), perTabTab("Christmas Week 1", graph: second)]

        let result = GlobalAutomationMerge.merged(tabs: tabs, universalGraph: shared)

        XCTAssertEqual(result.universalGraph?.id, shared.id)
        XCTAssertEqual(Set(result.universalGraph?.moduleGroupNodeInstances.map(\.id) ?? []),
                       [sharedNode.id, firstNode.id, secondNode.id])
    }

    func testPerTabTabWithoutAGraphJustBecomesShared() {
        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("A", graph: nil)], universalGraph: nil)

        XCTAssertEqual(result.tabs.first?.automationMode, .universal)
        XCTAssertNil(result.universalGraph)
    }

    func testTabSyncedFromAnotherComputerKeepsItsOwnAutomation() {
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [node()]
        var follower = perTabTab("Synced", graph: tabGraph)
        follower.syncGroupID = "group"
        follower.syncIsOwner = false

        let result = GlobalAutomationMerge.merged(tabs: [follower], universalGraph: nil)

        XCTAssertEqual(result.tabs, [follower], "the owning computer's next sync would bring it back anyway")
        XCTAssertNil(result.universalGraph)
    }

    // MARK: - Clashing ids

    func testNodeIdAlreadyInTheSharedGraphIsRenamedEverywhereInTheTabGraph() {
        let clashingId = UUID()
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [node(id: clashingId)]
        shared.wordTriggerConfigByNodeId[clashingId.uuidString] = .init(rules: [])

        let action = node("action.oscSend")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [node(id: clashingId), action]
        tabGraph.wordTriggerConfigByNodeId[clashingId.uuidString] = .init()
        tabGraph.links = [link(from: clashingId, to: action.id)]

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("A", graph: tabGraph)], universalGraph: shared)
        let merged = try! XCTUnwrap(result.universalGraph)

        let triggerIds = merged.moduleGroupNodeInstances.filter { $0.groupKey == "trigger.word" }.map(\.id)
        XCTAssertEqual(triggerIds.count, 2)
        let renamed = try! XCTUnwrap(triggerIds.first { $0 != clashingId })
        XCTAssertEqual(merged.wordTriggerConfigByNodeId[clashingId.uuidString]?.rules.count, 0, "shared node keeps its settings")
        XCTAssertEqual(merged.wordTriggerConfigByNodeId[renamed.uuidString]?.rules.count, 1, "tab node keeps its settings under the new id")
        XCTAssertEqual(merged.links.first?.fromTileId, renamed)
        XCTAssertEqual(merged.links.first?.fromPortId, "node:\(renamed.uuidString)")
    }

    func testLinkIdAlreadyInTheSharedGraphIsRenamed() {
        let linkId = UUID()
        var shared = DashboardGraph()
        shared.links = [link(from: UUID(), to: UUID(), id: linkId)]
        var tabGraph = DashboardGraph()
        tabGraph.links = [link(from: UUID(), to: UUID(), id: linkId)]

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("A", graph: tabGraph)], universalGraph: shared)

        let ids = result.universalGraph?.links.map(\.id) ?? []
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(Set(ids).count, 2)
    }

    func testTileAndCanvasNodeIdsAreNeverRenamed() {
        let tab = perTabTab("A", graph: nil)
        let canvasNodeId = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tab.id, groupKey: "moduleGroup.transcription")
        let tileId = UUID()
        var shared = DashboardGraph()
        shared.tileLayouts[canvasNodeId] = TileGraphLayout(position: CGPoint(x: 10, y: 10))
        shared.links = [link(from: tileId, to: canvasNodeId)]
        var tabGraph = DashboardGraph()
        tabGraph.tileLayouts[canvasNodeId] = TileGraphLayout(position: CGPoint(x: 50, y: 50))
        tabGraph.links = [link(from: tileId, to: canvasNodeId)]
        var withGraph = tab
        withGraph.graph = tabGraph

        let result = GlobalAutomationMerge.merged(tabs: [withGraph], universalGraph: shared)
        let merged = try! XCTUnwrap(result.universalGraph)

        XCTAssertNotNil(merged.tileLayouts[canvasNodeId])
        XCTAssertTrue(merged.links.allSatisfy { $0.fromTileId == tileId && $0.toTileId == canvasNodeId })
    }

    // MARK: - Layout and names

    func testMergedNodesSitBelowTheSharedGraphsNodes() {
        let existing = node()
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [existing]
        shared.tileLayouts[existing.id] = TileGraphLayout(position: CGPoint(x: 0, y: 400))
        let incoming = node("action.oscSend")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [incoming]
        tabGraph.tileLayouts[incoming.id] = TileGraphLayout(position: CGPoint(x: 30, y: 0))

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("A", graph: tabGraph)], universalGraph: shared)
        let position = try! XCTUnwrap(result.universalGraph?.tileLayouts[incoming.id]?.position)

        XCTAssertEqual(position.x, 30)
        XCTAssertGreaterThan(position.y, 400)
        XCTAssertEqual(result.universalGraph?.tileLayouts[existing.id]?.position.y, 400)
    }

    func testVariableWhoseNameIsTakenGetsTheTabNameAdded() {
        let sharedVariable = node("utility.variable")
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [sharedVariable]
        shared.variableNodeConfigByNodeId[sharedVariable.id.uuidString] = .init(id: sharedVariable.id, name: "Song")
        let tabVariable = node("utility.variable")
        let otherVariable = node("utility.variable")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [tabVariable, otherVariable]
        tabGraph.variableNodeConfigByNodeId[tabVariable.id.uuidString] = .init(id: tabVariable.id, name: "song")
        tabGraph.variableNodeConfigByNodeId[otherVariable.id.uuidString] = .init(id: otherVariable.id, name: "Key")

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("Christmas Week 1", graph: tabGraph)], universalGraph: shared)
        let variables = try! XCTUnwrap(result.universalGraph?.variableNodeConfigByNodeId)

        XCTAssertEqual(variables[sharedVariable.id.uuidString]?.name, "Song")
        XCTAssertEqual(variables[tabVariable.id.uuidString]?.name, "song (Christmas Week 1)")
        XCTAssertEqual(variables[otherVariable.id.uuidString]?.name, "Key")
    }

    // MARK: - Copies of the same chain

    private func variable(_ name: String, id: UUID = UUID(), text: String = "") -> (DashboardGraph.ModuleGroupNodeInstance, DashboardGraph.VariableNodeConfig) {
        (node("utility.variable", id: id), .init(id: id, name: name, manualTextValue: text))
    }

    /// A trigger feeding a variable, with its own settings, as a graph of its own. Copies of a
    /// tab's graph keep the ids inside node settings and links; only node ids change.
    private func chainGraph(variableName: String, linkId: UUID = UUID(), ruleId: UUID = UUID(), configId: UUID = UUID()) -> DashboardGraph {
        let trigger = node("moduleGroup.wordTrigger")
        let (variableNode, variableConfig) = variable(variableName)
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [trigger, variableNode]
        graph.wordTriggerConfigByNodeId[trigger.id.uuidString] = .init(id: configId, rules: [.init(id: ruleId, phrase: "amen")])
        graph.variableNodeConfigByNodeId[variableNode.id.uuidString] = variableConfig
        graph.links = [link(from: trigger.id, to: variableNode.id, id: linkId)]
        return graph
    }

    func testCopyOfAChainTheSharedGraphAlreadyHasIsLeftOut() {
        let linkId = UUID(), ruleId = UUID(), configId = UUID()
        let shared = chainGraph(variableName: "Song", linkId: linkId, ruleId: ruleId, configId: configId)
        let copy = chainGraph(variableName: "Song", linkId: linkId, ruleId: ruleId, configId: configId)

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("MAIN Copy", graph: copy)], universalGraph: shared)
        let merged = try! XCTUnwrap(result.universalGraph)

        XCTAssertEqual(Set(merged.moduleGroupNodeInstances.map(\.id)), Set(shared.moduleGroupNodeInstances.map(\.id)))
        XCTAssertEqual(merged.links.count, 1)
        XCTAssertEqual(merged.variableNodeConfigByNodeId.values.map(\.name), ["Song"], "no \"Song (MAIN Copy)\"")
        XCTAssertEqual(merged.wordTriggerConfigByNodeId.count, 1)
    }

    func testDuplicatedTabsChainsDoNotRunTwiceAfterMerging() {
        let original = perTabTab("MAIN", graph: chainGraph(variableName: "Song"))
        var duplicate = perTabTab("MAIN Copy", graph: nil)
        duplicate.graph = original.graph?.duplicatedForTab(oldTabId: original.id, newTabId: duplicate.id, tileIdMap: [:], moduleIdMap: [:])

        let result = GlobalAutomationMerge.merged(tabs: [original, duplicate], universalGraph: nil)

        XCTAssertEqual(result.universalGraph?.moduleGroupNodeInstances.count, 2)
        XCTAssertEqual(result.universalGraph?.links.count, 1)
    }

    func testCopyThatAnotherNodesSettingsPointAtIsKept() {
        let variableId = UUID()
        let (sharedNode, sharedConfig) = variable("Song")
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [sharedNode]
        shared.variableNodeConfigByNodeId[sharedNode.id.uuidString] = .init(id: sharedNode.id, name: sharedConfig.name)
        let (tabNode, _) = variable("Song", id: variableId)
        let condition = node("utility.condition")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [tabNode, condition]
        tabGraph.variableNodeConfigByNodeId[variableId.uuidString] = .init(id: variableId, name: "Song")
        tabGraph.conditionNodeConfigByNodeId[condition.id.uuidString] = .init(
            id: condition.id, sourceKind: .variable, operator: .isTrue, variableNodeId: variableId)

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("Tab 2", graph: tabGraph)], universalGraph: shared)

        XCTAssertTrue(result.universalGraph?.moduleGroupNodeInstances.contains { $0.id == variableId } ?? false,
                      "the condition still has its variable")
    }

    func testChainWithADifferentSettingIsKept() {
        let linkId = UUID(), ruleId = UUID(), configId = UUID()
        let shared = chainGraph(variableName: "Song", linkId: linkId, ruleId: ruleId, configId: configId)
        let different = chainGraph(variableName: "Key", linkId: linkId, ruleId: ruleId, configId: configId)

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("Tab 2", graph: different)], universalGraph: shared)

        XCTAssertEqual(result.universalGraph?.moduleGroupNodeInstances.count, 4)
        XCTAssertEqual(result.universalGraph?.links.count, 2)
    }

    func testChainLinkedToATileOrCanvasNodeIsAlwaysKept() {
        let tileId = UUID()
        func graph() -> DashboardGraph {
            let action = node("action.oscSend")
            var graph = DashboardGraph()
            graph.moduleGroupNodeInstances = [action]
            graph.links = [link(from: tileId, to: action.id)]
            return graph
        }

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("Tab 2", graph: graph())], universalGraph: graph())

        XCTAssertEqual(result.universalGraph?.moduleGroupNodeInstances.count, 2)
    }

    // MARK: - Renamed variables

    private func textTile(_ text: String) -> DashboardTileModel {
        DashboardTileModel(id: UUID(), name: "Notes", kind: .empty,
                           modules: [DashboardModuleModel(kind: .text(TextModuleModel(content: AttributedString(text))), order: 0)],
                           offset: .zero)
    }

    private func text(of tab: DashboardTab) -> String {
        guard case .text(let model)? = tab.tiles.first?.modules?.first?.kind else { return "" }
        return String(model.content.characters)
    }

    func testTextOnTheTabFollowsItsRenamedVariable() {
        let (sharedNode, sharedConfig) = variable("Song")
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [sharedNode]
        shared.variableNodeConfigByNodeId[sharedNode.id.uuidString] = sharedConfig
        let (tabNode, tabConfig) = variable("Song", text: "tab value")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [tabNode]
        tabGraph.variableNodeConfigByNodeId[tabNode.id.uuidString] = tabConfig
        var tab = perTabTab("Tab 2", graph: tabGraph)
        tab.tiles = [textTile("Now: #{Song} / #song / {graph:SONG} / #Songs / #{Key}")]
        var other = DashboardTab(name: "MAIN", tiles: [textTile("Now: #{Song}")])
        other.automationMode = .universal

        let result = GlobalAutomationMerge.merged(tabs: [other, tab], universalGraph: shared)

        XCTAssertEqual(text(of: result.tabs[1]),
                       "Now: #{Song (Tab 2)} / #{Song (Tab 2)} / {graph:Song (Tab 2)} / #Songs / #{Key}")
        XCTAssertEqual(text(of: result.tabs[0]), "Now: #{Song}", "other tabs keep the shared graph's Song")
    }

    func testNodeSettingsInTheTabGraphFollowARenamedVariable() {
        let (sharedNode, sharedConfig) = variable("Song")
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [sharedNode]
        shared.variableNodeConfigByNodeId[sharedNode.id.uuidString] = sharedConfig
        let (songNode, songConfig) = variable("Song", text: "tab value")
        let (labelNode, labelConfig) = variable("Label", text: "Playing #{Song}")
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [songNode, labelNode]
        tabGraph.variableNodeConfigByNodeId[songNode.id.uuidString] = songConfig
        tabGraph.variableNodeConfigByNodeId[labelNode.id.uuidString] = labelConfig

        let result = GlobalAutomationMerge.merged(tabs: [perTabTab("Tab 2", graph: tabGraph)], universalGraph: shared)

        XCTAssertEqual(result.universalGraph?.variableNodeConfigByNodeId[labelNode.id.uuidString]?.manualTextValue,
                       "Playing #{Song (Tab 2)}")
    }

    // MARK: - Opening a file

    func testOpeningADashboardWithAPerTabTabMergesIt() throws {
        let trigger = node()
        var tabGraph = DashboardGraph()
        tabGraph.moduleGroupNodeInstances = [trigger]
        let payload = DashboardDocument.Payload(
            version: 5,
            tabs: [perTabTab("MAIN", graph: tabGraph)],
            rosters: [],
            selectedTabIndex: 0
        )

        let decoded = try JSONDecoder().decode(DashboardDocument.Payload.self, from: JSONEncoder().encode(payload))

        XCTAssertEqual(decoded.tabs.first?.automationMode, .universal)
        XCTAssertNil(decoded.tabs.first?.graph)
        XCTAssertEqual(decoded.universalGraph?.moduleGroupNodeInstances.map(\.id), [trigger.id])
    }
}
