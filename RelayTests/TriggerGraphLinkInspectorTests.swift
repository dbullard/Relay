import XCTest
@testable import Relay

@MainActor
final class TriggerGraphLinkInspectorTests: XCTestCase {

    private var savedDevices: [ExternalDeviceConfig] = []

    override func setUp() {
        super.setUp()
        savedDevices = ExternalDevicesStore.shared.devices
    }

    override func tearDown() {
        ExternalDevicesStore.shared.devices = savedDevices
        super.tearDown()
    }

    /// Mirrors how enableConsoleDestinationNode actually creates a console node: a random
    /// (non-deterministic) node id, recorded in consoleDeviceIdByNodeId. The node's groupKey
    /// here deliberately does NOT contain "console" -- unlike real production nodes (whose
    /// groupKey is always "destination.console") -- so this test can only pass via the
    /// consoleDeviceIdByNodeId dictionary lookup, not via the looksLikeConsoleNodeKey string
    /// fallback that masks the bug in production today.
    func testDirectLinkedConsoleExternalDeviceIdsFindsDeviceViaConsoleDeviceIdByNodeId() {
        let consoleDevice = ExternalDeviceConfig(name: "Test Console", kind: .audioConsole, host: "127.0.0.1", port: 0)
        ExternalDevicesStore.shared.devices = [consoleDevice]

        var graph = DashboardGraph()
        let triggerNodeId = UUID()
        let consoleNodeInstance = DashboardGraph.ModuleGroupNodeInstance(groupKey: "mixerNodeUniqueGroupKey")
        graph.moduleGroupNodeInstances.append(consoleNodeInstance)
        graph.consoleDeviceIdByNodeId[consoleNodeInstance.id.uuidString] = consoleDevice.id

        graph.links.append(
            GraphLink(
                fromTileId: triggerNodeId,
                fromPortId: "node:\(triggerNodeId.uuidString)",
                toTileId: consoleNodeInstance.id,
                toPortId: "node:\(consoleNodeInstance.id.uuidString)",
                kind: .automation
            )
        )

        let result = TriggerGraphLinkInspector.directLinkedConsoleExternalDeviceIds(graph: graph, nodeId: triggerNodeId)

        XCTAssertEqual(result, [consoleDevice.id])
    }

    func testIsDirectlyLinkedToConsoleNodeTrueViaConsoleDeviceIdByNodeId() {
        let consoleDevice = ExternalDeviceConfig(name: "Test Console", kind: .audioConsole, host: "127.0.0.1", port: 0)
        ExternalDevicesStore.shared.devices = [consoleDevice]

        var graph = DashboardGraph()
        let triggerNodeId = UUID()
        let consoleNodeInstance = DashboardGraph.ModuleGroupNodeInstance(groupKey: "mixerNodeUniqueGroupKey")
        graph.moduleGroupNodeInstances.append(consoleNodeInstance)
        graph.consoleDeviceIdByNodeId[consoleNodeInstance.id.uuidString] = consoleDevice.id

        graph.links.append(
            GraphLink(
                fromTileId: triggerNodeId,
                fromPortId: "node:\(triggerNodeId.uuidString)",
                toTileId: consoleNodeInstance.id,
                toPortId: "node:\(consoleNodeInstance.id.uuidString)",
                kind: .automation
            )
        )

        XCTAssertTrue(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: triggerNodeId))
    }

    // MARK: - Typed reads (replaced a Mirror walk; these pin the same answers)

    private func link(_ from: UUID, _ to: UUID, enabled: Bool = true) -> GraphLink {
        GraphLink(
            fromTileId: from,
            fromPortId: "node:\(from.uuidString)",
            toTileId: to,
            toPortId: "node:\(to.uuidString)",
            kind: .automation,
            isEnabled: enabled
        )
    }

    func testNoGraphOrNoLinksIsNotLinked() {
        let trigger = UUID()
        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: nil, nodeId: trigger, devices: []))
        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: DashboardGraph(), nodeId: trigger, devices: []))
    }

    func testDestinationConsoleGroupKeyCountsInEitherLinkDirection() {
        let trigger = UUID()
        var graph = DashboardGraph()
        let console = DashboardGraph.ModuleGroupNodeInstance(groupKey: "destination.console")
        graph.moduleGroupNodeInstances.append(console)

        graph.links = [link(trigger, console.id)]
        XCTAssertTrue(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: []))

        graph.links = [link(console.id, trigger)]
        XCTAssertTrue(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: []))
    }

    func testDisabledLinkIsIgnored() {
        let trigger = UUID()
        var graph = DashboardGraph()
        let console = DashboardGraph.ModuleGroupNodeInstance(groupKey: "destination.console")
        graph.moduleGroupNodeInstances.append(console)
        graph.links = [link(trigger, console.id, enabled: false)]

        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: []))
        XCTAssertEqual(TriggerGraphLinkInspector.enabledNeighborIds(of: trigger, in: graph), [])
    }

    func testActionNodesAreNotConsoles() {
        let trigger = UUID()
        var graph = DashboardGraph()
        let action = DashboardGraph.ModuleGroupNodeInstance(groupKey: "action.sendAllConsoles")
        let notify = DashboardGraph.ModuleGroupNodeInstance(groupKey: "action.notify")
        graph.moduleGroupNodeInstances += [action, notify]
        graph.links = [link(trigger, action.id), link(trigger, notify.id)]

        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: []))
    }

    func testLinksBetweenOtherNodesDoNotCount() {
        let trigger = UUID()
        let other = UUID()
        var graph = DashboardGraph()
        let console = DashboardGraph.ModuleGroupNodeInstance(groupKey: "destination.console")
        graph.moduleGroupNodeInstances.append(console)
        graph.links = [link(other, console.id)]

        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: []))
    }

    func testConsoleDeviceIdOnlyCountsForConsoleDevices() {
        let shure = ExternalDeviceConfig(name: "Rack", kind: .shureWireless, host: "192.0.2.1", port: 0)
        let trigger = UUID()
        var graph = DashboardGraph()
        let node = DashboardGraph.ModuleGroupNodeInstance(groupKey: "mixerNodeUniqueGroupKey")
        graph.moduleGroupNodeInstances.append(node)
        graph.consoleDeviceIdByNodeId[node.id.uuidString] = shure.id
        graph.links = [link(trigger, node.id)]

        XCTAssertFalse(TriggerGraphLinkInspector.isDirectlyLinkedToConsoleNode(graph: graph, nodeId: trigger, devices: [shure]))
    }

    func testLooksLikeConsoleNodeKey() {
        XCTAssertTrue(TriggerGraphLinkInspector.looksLikeConsoleNodeKey("destination.console"))
        XCTAssertTrue(TriggerGraphLinkInspector.looksLikeConsoleNodeKey("console"))
        XCTAssertFalse(TriggerGraphLinkInspector.looksLikeConsoleNodeKey("action.sendAllConsoles"))
        XCTAssertFalse(TriggerGraphLinkInspector.looksLikeConsoleNodeKey("moduleGroup.wordTrigger"))
        XCTAssertFalse(TriggerGraphLinkInspector.looksLikeConsoleNodeKey("utility.delay"))
    }
}
