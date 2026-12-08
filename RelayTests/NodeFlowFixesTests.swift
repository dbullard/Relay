import XCTest
@testable import Relay

/// Fix groups A, B and C from docs/node-ui-and-flow-audit.md:
/// A — console actions follow only the output that fired (R1, R15);
/// B — shared automation reads its sources from the graph that is running (R2);
/// C — the People source mode is saved, and Duplicate Tab keeps every node (R3, R4).
final class NodeFlowFixesTests: XCTestCase {

    // MARK: - Helpers

    /// Counts `consoleActionFailed` posts per console node. A console whose Qu actions are set
    /// but which is linked to no device posts "Not linked to a console device" each time its
    /// actions run, so the count is how many times the runtime tried to run them.
    private final class ConsoleRunRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [UUID: Int] = [:]
        private var token: NSObjectProtocol?

        init() {
            token = NotificationCenter.default.addObserver(
                forName: ActionNodeNotifications.consoleActionFailed,
                object: nil,
                queue: nil
            ) { [weak self] note in
                guard let self, let id = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
                self.lock.lock()
                self.counts[id, default: 0] += 1
                self.lock.unlock()
            }
        }

        func runs(of nodeId: UUID) -> Int {
            lock.lock()
            defer { lock.unlock() }
            return counts[nodeId] ?? 0
        }

        deinit {
            if let token { NotificationCenter.default.removeObserver(token) }
        }
    }

    private func link(_ fromNode: UUID, _ fromPort: String, to toNode: UUID, kind: LinkKind = .automation) -> GraphLink {
        GraphLink(
            fromTileId: fromNode,
            fromPortId: fromPort,
            toTileId: toNode,
            toPortId: "node:\(toNode.uuidString)",
            kind: kind
        )
    }

    private func nodePort(_ id: UUID) -> String { "node:\(id.uuidString)" }

    private func consoleWithQuActions(_ id: UUID, in graph: inout DashboardGraph) {
        graph.moduleGroupNodeInstances.append(.init(id: id, groupKey: "destination.console"))
        graph.quConsoleActionsByNodeId[id.uuidString] = [DashboardGraph.QuConsoleAction(kind: .sceneRecall)]
    }

    @MainActor
    private func runFlow(
        _ runtime: GraphAutomationRuntime,
        from nodeId: UUID,
        sourcePortId: String? = nil,
        graph: inout DashboardGraph
    ) async {
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.automationMode = .perTab
        tab.graph = graph
        let context = runtime.makeExecutionContext(tab: tab, graph: graph)
        await runtime.executeGraphFlow(
            from: nodeId,
            sourcePortId: sourcePortId,
            payload: GraphTriggerPayload(sourceNodeId: nodeId),
            graph: &graph,
            tab: tab,
            context: context,
            visited: []
        )
        // Console runners finish in their own main-actor tasks.
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    // MARK: - A: console actions follow the output that fired

    @MainActor
    func testIfElseRunsOnlyTheConsoleOnTheBranchTaken() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let conditionId = UUID(), consoleA = UUID(), consoleB = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: conditionId, groupKey: "utility.condition")]
        consoleWithQuActions(consoleA, in: &graph)
        consoleWithQuActions(consoleB, in: &graph)
        let truePort = GraphAutomationTraversal.conditionOutputPortId(nodeId: conditionId, branch: .true)
        let falsePort = GraphAutomationTraversal.conditionOutputPortId(nodeId: conditionId, branch: .false)
        graph.links = [
            link(conditionId, truePort, to: consoleA),
            link(conditionId, falsePort, to: consoleB)
        ]

        let recorder = ConsoleRunRecorder()
        await runFlow(runtime, from: conditionId, sourcePortId: truePort, graph: &graph)

        XCTAssertEqual(recorder.runs(of: consoleA), 1)
        XCTAssertEqual(recorder.runs(of: consoleB), 0, "the false branch's console must not run")
    }

    @MainActor
    func testToggleRunsOnlyTheConsoleOnTheActiveOutput() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let triggerId = UUID(), toggleId = UUID(), onConsole = UUID(), offConsole = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: triggerId, groupKey: "trigger.manual"),
            .init(id: toggleId, groupKey: "utility.toggle")
        ]
        consoleWithQuActions(onConsole, in: &graph)
        consoleWithQuActions(offConsole, in: &graph)
        graph.links = [
            link(triggerId, nodePort(triggerId), to: toggleId),
            link(toggleId, GraphAutomationTraversal.toggleOutputPortId(nodeId: toggleId, isOn: true), to: onConsole),
            link(toggleId, GraphAutomationTraversal.toggleOutputPortId(nodeId: toggleId, isOn: false), to: offConsole)
        ]

        let recorder = ConsoleRunRecorder()
        // Starts off, so the first fire turns it on.
        await runFlow(runtime, from: triggerId, graph: &graph)

        XCTAssertEqual(recorder.runs(of: onConsole), 1)
        XCTAssertEqual(recorder.runs(of: offConsole), 0)
    }

    @MainActor
    func testRepeaterRunsAConsoleOncePerRepeatOnItsOwnOutput() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let triggerId = UUID(), repeaterId = UUID(), firstConsole = UUID(), secondConsole = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: triggerId, groupKey: "trigger.manual"),
            .init(id: repeaterId, groupKey: "utility.repeater")
        ]
        graph.repeaterActionConfigByNodeId[repeaterId.uuidString] = .init(
            id: repeaterId, outputCount: 2, repeatCount: 1, delayMs: 0
        )
        consoleWithQuActions(firstConsole, in: &graph)
        graph.moduleGroupNodeInstances.append(.init(id: secondConsole, groupKey: "destination.console"))
        graph.links = [
            link(triggerId, nodePort(triggerId), to: repeaterId),
            link(repeaterId, GraphAutomationTraversal.repeaterOutputPortId(nodeId: repeaterId, index: 0), to: firstConsole),
            link(repeaterId, GraphAutomationTraversal.repeaterOutputPortId(nodeId: repeaterId, index: 1), to: secondConsole)
        ]

        let recorder = ConsoleRunRecorder()
        await runFlow(runtime, from: triggerId, graph: &graph)

        XCTAssertEqual(recorder.runs(of: firstConsole), 1, "one repeat must run output 1's console once, not once per output")
    }

    @MainActor
    func testConsoleLinkedIntoANodeDoesNotRunWhenThatNodeFires() async {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let consoleId = UUID(), delayId = UUID()
        var graph = DashboardGraph()
        consoleWithQuActions(consoleId, in: &graph)
        graph.moduleGroupNodeInstances.append(.init(id: delayId, groupKey: "utility.delay"))
        // A link that ends at the firing node is upstream of it, whatever is at its start.
        graph.links = [link(consoleId, nodePort(consoleId), to: delayId)]

        let recorder = ConsoleRunRecorder()
        await runFlow(runtime, from: delayId, graph: &graph)

        XCTAssertEqual(recorder.runs(of: consoleId), 0)
    }

    // MARK: - B: shared automation reads its sources from the running graph

    @MainActor
    func testSharedAutomationResolvesALinkedSourceFromTheSharedGraph() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let sourceId = UUID(), destinationId = UUID()
        var shared = DashboardGraph()
        shared.moduleGroupNodeInstances = [
            .init(id: sourceId, groupKey: "source.staticLabel"),
            .init(id: destinationId, groupKey: "action.shureSend")
        ]
        shared.staticLabelSourceConfigByNodeId[sourceId.uuidString] = .init(id: sourceId, label: "Lead Vocal")
        shared.links = [link(sourceId, nodePort(sourceId), to: destinationId, kind: .patch)]

        var tab = DashboardTab(name: "Sunday", tiles: [])
        tab.automationMode = .universal
        tab.graph = DashboardGraph() // The tab's own graph has none of the shared nodes.

        let context = runtime.makeExecutionContext(tab: tab, graph: shared)

        XCTAssertEqual(context.linkedSourceTextForDestinationNode?(destinationId, shared), "Lead Vocal")
        XCTAssertEqual(context.linkedSourceTextsForDestinationNode?(destinationId, shared), ["Lead Vocal"])
    }

    @MainActor
    func testLinkedSourceSeesValuesChangedEarlierInTheSameFlow() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        let sourceId = UUID(), destinationId = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: sourceId, groupKey: "source.staticLabel"),
            .init(id: destinationId, groupKey: "action.shureSend")
        ]
        graph.staticLabelSourceConfigByNodeId[sourceId.uuidString] = .init(id: sourceId, label: "Before")
        graph.links = [link(sourceId, nodePort(sourceId), to: destinationId, kind: .patch)]
        var tab = DashboardTab(name: "Test", tiles: [])
        tab.graph = graph

        let context = runtime.makeExecutionContext(tab: tab, graph: graph)
        graph.staticLabelSourceConfigByNodeId[sourceId.uuidString]?.label = "After"

        XCTAssertEqual(context.linkedSourceTextForDestinationNode?(destinationId, graph), "After")
    }

    // MARK: - C: saving

    func testPeopleSourceModeSurvivesSaveAndLoad() throws {
        let nodeId = UUID()
        var graph = DashboardGraph()
        graph.peopleSourceByNodeId[nodeId.uuidString] = "custom"

        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))

        XCTAssertEqual(decoded.peopleSourceByNodeId[nodeId.uuidString], "custom")
    }

    /// Guards against a new stored property that is never written to the file (as the People
    /// source mode was). Every stored property must appear as a key in the encoded graph.
    func testEveryStoredGraphPropertyIsSaved() throws {
        let graph = DashboardGraph()
        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any]
        )
        let optionalAndAbsentWhenNil: Set<String> = ["name", "wordTriggerConfigTabId"]
        let stored = Mirror(reflecting: graph).children.compactMap(\.label)
        XCTAssertFalse(stored.isEmpty)
        for label in stored where !optionalAndAbsentWhenNil.contains(label) {
            XCTAssertNotNil(json[label], "DashboardGraph.\(label) is not saved")
        }
    }

    // MARK: - C: Duplicate Tab

    func testDuplicateKeepsAutomationOnlyNodesLinksLayoutsAndSettings() throws {
        let oldTab = UUID(), newTab = UUID()
        let trigger = UUID(), delay = UUID(), condition = UUID(), variable = UUID(), console = UUID()
        let deviceId = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: trigger, groupKey: "trigger.osc"),
            .init(id: delay, groupKey: "utility.delay"),
            .init(id: condition, groupKey: "utility.condition"),
            .init(id: variable, groupKey: "utility.variable"),
            .init(id: console, groupKey: "destination.console")
        ]
        graph.delayActionConfigByNodeId[delay.uuidString] = .init(id: delay, delayMs: 1500)
        graph.variableNodeConfigByNodeId[variable.uuidString] = .init(id: variable, name: "song_key")
        graph.conditionNodeConfigByNodeId[condition.uuidString] = .init(
            id: condition, sourceKind: .variable, operator: .isTrue, variableNodeId: variable
        )
        graph.quConsoleActionsByNodeId[console.uuidString] = [DashboardGraph.QuConsoleAction(kind: .sceneRecall)]
        graph.consoleDeviceIdByNodeId[console.uuidString] = deviceId
        graph.consoleTriggerSendConfigByNodeId[console.uuidString] = .init(assignmentsTriggerNodeId: trigger)
        let truePort = GraphAutomationTraversal.conditionOutputPortId(nodeId: condition, branch: .true)
        graph.links = [
            link(trigger, nodePort(trigger), to: delay),
            link(delay, nodePort(delay), to: condition),
            link(condition, truePort, to: console)
        ]
        graph.nodeIdByPortId[truePort] = condition
        graph.tileLayouts[delay] = TileGraphLayout(position: CGPoint(x: 120, y: 40))
        graph.hiddenNodeIds = [variable]

        let copy = graph.duplicatedForTab(oldTabId: oldTab, newTabId: newTab, tileIdMap: [:], moduleIdMap: [:])

        // Nothing in the copy may still point at the original's nodes.
        let encoded = try XCTUnwrap(String(data: JSONEncoder().encode(copy), encoding: .utf8))
        for oldId in [trigger, delay, condition, variable, console, graph.id] {
            XCTAssertFalse(encoded.contains(oldId.uuidString), "copy still refers to \(oldId)")
        }
        // Device ids are not node ids and stay as they are.
        XCTAssertTrue(encoded.contains(deviceId.uuidString))

        func newId(_ key: String) throws -> UUID {
            try XCTUnwrap(copy.moduleGroupNodeInstances.first { $0.groupKey == key }?.id)
        }
        let newTrigger = try newId("trigger.osc"), newDelay = try newId("utility.delay")
        let newCondition = try newId("utility.condition"), newVariable = try newId("utility.variable")
        let newConsole = try newId("destination.console")

        XCTAssertEqual(copy.links.count, 3)
        XCTAssertEqual(copy.links[0].fromTileId, newTrigger)
        XCTAssertEqual(copy.links[0].toTileId, newDelay)
        XCTAssertEqual(copy.links[2].fromPortId,
                       GraphAutomationTraversal.conditionOutputPortId(nodeId: newCondition, branch: .true))
        XCTAssertEqual(copy.links[2].toPortId, "node:\(newConsole.uuidString)")
        XCTAssertEqual(copy.nodeIdByPortId[copy.links[2].fromPortId], newCondition)

        XCTAssertEqual(copy.delayActionConfigByNodeId[newDelay.uuidString]?.delayMs, 1500)
        XCTAssertEqual(copy.variableNodeConfigByNodeId[newVariable.uuidString]?.name, "song_key")
        XCTAssertEqual(copy.conditionNodeConfigByNodeId[newCondition.uuidString]?.variableNodeId, newVariable)
        XCTAssertEqual(copy.quConsoleActionsByNodeId[newConsole.uuidString]?.count, 1)
        XCTAssertEqual(copy.consoleDeviceIdByNodeId[newConsole.uuidString], deviceId)
        XCTAssertEqual(copy.consoleTriggerSendConfigByNodeId[newConsole.uuidString]?.assignmentsTriggerNodeId, newTrigger)
        XCTAssertEqual(copy.tileLayouts[newDelay]?.position.cgPoint, CGPoint(x: 120, y: 40))
        XCTAssertEqual(copy.hiddenNodeIds, [newVariable])
        XCTAssertNotEqual(copy.id, graph.id)
    }

    func testDuplicateMovesButtonTriggerNodesToTheCopiedButtonModules() throws {
        let oldModule = UUID(), newModule = UUID(), buttonConfig = UUID(), action = UUID()
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [
            .init(id: oldModule, groupKey: DashboardGraph.buttonTriggerGroupKey),
            .init(id: action, groupKey: "action.notify")
        ]
        let buttonPort = GraphAutomationTraversal.buttonOutputPortId(nodeId: oldModule, buttonConfigId: buttonConfig)
        graph.links = [link(oldModule, buttonPort, to: action)]

        let copy = graph.duplicatedForTab(
            oldTabId: UUID(), newTabId: UUID(), tileIdMap: [:], moduleIdMap: [oldModule: newModule]
        )

        let buttonNode = try XCTUnwrap(copy.moduleGroupNodeInstances.first { $0.groupKey == DashboardGraph.buttonTriggerGroupKey })
        XCTAssertEqual(buttonNode.id, newModule, "a button trigger node's id is its button module's id")
        XCTAssertEqual(copy.links.first?.fromTileId, newModule)
        XCTAssertEqual(copy.links.first?.fromPortId,
                       GraphAutomationTraversal.buttonOutputPortId(nodeId: newModule, buttonConfigId: buttonConfig))
    }

    func testCopiedButtonModuleReportsTheIdsItsTriggerNodeUses() throws {
        let original = ButtonModuleModel(buttons: [ButtonConfig(), ButtonConfig()])
        let kind = DashboardModuleKind.button(original)
        let copy = kind.duplicatedForCanvasCopy()
        guard case .button(let copied) = copy else { return XCTFail("copy is not a Button module") }

        let ids = kind.idsCarried(to: copy)

        XCTAssertNotEqual(copied.id, original.id)
        XCTAssertEqual(ids[original.id], copied.id)
        XCTAssertEqual(ids[original.buttons[0].id], copied.buttons[0].id)
        XCTAssertEqual(ids[original.buttons[1].id], copied.buttons[1].id)
        XCTAssertTrue(DashboardModuleKind.text(TextModuleModel()).idsCarried(to: .text(TextModuleModel())).isEmpty)
    }

    func testDuplicateMovesCanvasBackedNodesToTheNewTab() {
        let oldTab = UUID(), newTab = UUID(), action = UUID(), tile = UUID(), newTile = UUID()
        let oldCanvasNode = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: oldTab, groupKey: "moduleGroup.pco")
        let newCanvasNode = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: newTab, groupKey: "moduleGroup.pco")
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: action, groupKey: "action.notify")]
        graph.pcoItemChangedConfigByNodeId[oldCanvasNode.uuidString] = .init(id: oldCanvasNode, titleFilter: "Sermon")
        graph.links = [
            link(oldCanvasNode, nodePort(oldCanvasNode), to: action),
            GraphLink(fromTileId: tile, fromPortId: "tile:\(tile.uuidString)",
                      toTileId: action, toPortId: nodePort(action), kind: .automation)
        ]
        graph.tileLayouts[oldCanvasNode] = TileGraphLayout(position: CGPoint(x: -300, y: 0))
        graph.tileLayouts[tile] = TileGraphLayout(position: CGPoint(x: 10, y: 10))

        let copy = graph.duplicatedForTab(oldTabId: oldTab, newTabId: newTab, tileIdMap: [tile: newTile], moduleIdMap: [:])

        XCTAssertEqual(copy.pcoItemChangedConfigByNodeId[newCanvasNode.uuidString]?.titleFilter, "Sermon")
        XCTAssertNil(copy.pcoItemChangedConfigByNodeId[oldCanvasNode.uuidString])
        XCTAssertEqual(copy.links.count, 2, "links from canvas nodes and tiles into automation-only nodes are kept")
        XCTAssertEqual(copy.links[0].fromTileId, newCanvasNode)
        XCTAssertEqual(copy.links[1].fromTileId, newTile)
        XCTAssertEqual(copy.links[1].fromPortId, "tile:\(newTile.uuidString)")
        XCTAssertNotNil(copy.tileLayouts[newCanvasNode])
        XCTAssertNotNil(copy.tileLayouts[newTile])
        XCTAssertNil(copy.tileLayouts[tile])
    }
}
