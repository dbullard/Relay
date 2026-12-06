import XCTest
@testable import Relay

/// The Resolume node's place in the automation graph: saved with the graph, older graphs still
/// loading, and listed with the other destinations.
@MainActor
final class ResolumeTriggerNodeTests: XCTestCase {

    func test_graphWithoutResolumeConfigsStillDecodes() throws {
        var graph = DashboardGraph()
        graph.proPresenterTriggerActionConfigByNodeId[UUID().uuidString] = DashboardGraph.ProPresenterTriggerActionConfig()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any])
        json.removeValue(forKey: "resolumeTriggerActionConfigByNodeId")
        let older = try JSONSerialization.data(withJSONObject: json)

        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: older)
        XCTAssertTrue(decoded.resolumeTriggerActionConfigByNodeId.isEmpty)
        XCTAssertEqual(decoded.proPresenterTriggerActionConfigByNodeId.count, 1)
    }

    func test_resolumeConfigRoundTripsInGraph() throws {
        var graph = DashboardGraph()
        let nodeId = UUID().uuidString
        let cfg = DashboardGraph.ResolumeTriggerActionConfig(
            profileId: UUID(), target: .column, columnIndex: 2, targetName: "Service"
        )
        graph.resolumeTriggerActionConfigByNodeId[nodeId] = cfg

        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.resolumeTriggerActionConfigByNodeId[nodeId], cfg)
    }

    func test_resolumeNodeIsADestination() {
        XCTAssertEqual(GraphNodeCategory(nodeKey: "action.resolumeTrigger"), .destinations)
    }

    func test_actionKindTitle() {
        let kind = DashboardActionKind(key: "action.resolumeTrigger")
        XCTAssertEqual(kind?.title, "Resolume")
        XCTAssertEqual(kind?.subtitle, "Fire a Resolume clip or column")
        XCTAssertEqual(kind?.systemImage, "square.grid.3x3.square")
    }
}
