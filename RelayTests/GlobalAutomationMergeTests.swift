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
        let firstNode = node()
        first.moduleGroupNodeInstances = [firstNode]
        var second = DashboardGraph()
        let secondNode = node()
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
        let incoming = node()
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
