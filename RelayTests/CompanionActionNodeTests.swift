import XCTest
@testable import Relay

@MainActor
final class CompanionActionNodeTests: XCTestCase {
    private lazy var store: CompanionProfilesStore = {
        let store = CompanionProfilesStore(defaults: TestDefaults.make("CompanionAction", in: self))
        store.profiles = [CompanionProfile(name: "Booth", endpoint: CompanionEndpoint(host: "192.0.2.10"))]
        return store
    }()

    private func config(_ kind: CompanionActionConfig.Kind = .press, button: String = "1/0/3",
                        name: String = "", value: String = "") -> CompanionActionConfig {
        CompanionActionConfig(kind: kind, button: button, variableName: name, variableValue: value)
    }

    private func run(_ config: CompanionActionConfig, _ stub: CompanionTestStub, fill: (String) -> String = { $0 }) async -> GraphActionRunStatus {
        await CompanionActionRunner.run(config, fill: fill, store: store, queue: CompanionCommandQueue(client: stub.client)).value
    }

    // MARK: Saved graphs

    func testOlderGraphHasNoCompanionActions() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(DashboardGraph())) as? [String: Any])
        json.removeValue(forKey: "companionActionConfigByNodeId")
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.companionActionConfigByNodeId.isEmpty)
    }

    func testConfigRoundTripsInGraph() throws {
        var graph = DashboardGraph()
        var cfg = config(.setVariable, name: "stage_msg", value: "#{next}")
        cfg.profileId = UUID()
        graph.companionActionConfigByNodeId["n"] = cfg
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONEncoder().encode(graph))
        XCTAssertEqual(decoded.companionActionConfigByNodeId["n"], cfg)
    }

    func testConfigFromANewerRelayDoesNotBreakTheGraph() throws {
        var graph = DashboardGraph()
        graph.musicActionConfigByNodeId["m"] = MusicActionConfig()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any])
        json["companionActionConfigByNodeId"] = ["n": ["kind": "dance"]]
        let decoded = try JSONDecoder().decode(DashboardGraph.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(decoded.companionActionConfigByNodeId.isEmpty)
        XCTAssertEqual(decoded.musicActionConfigByNodeId.count, 1)
    }

    /// One command this Relay doesn't know must not take the other Companion nodes with it.
    func testACommandFromANewerRelayKeepsTheOthers() throws {
        let known = UUID().uuidString, newer = UUID().uuidString
        var graph = DashboardGraph()
        graph.companionActionConfigByNodeId = [known: config(button: "1/0/1"), newer: config(button: "1/0/2")]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any])
        var configs = try XCTUnwrap(json["companionActionConfigByNodeId"] as? [String: Any])
        var changed = try XCTUnwrap(configs[newer] as? [String: Any])
        changed["kind"] = "somethingNew"
        configs[newer] = changed
        json["companionActionConfigByNodeId"] = configs
        let loaded = try JSONDecoder().decode(DashboardGraph.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(loaded.companionActionConfigByNodeId, [known: config(button: "1/0/1")])
    }

    func testNodeIsADestination() {
        XCTAssertEqual(GraphNodeCategory(nodeKey: "action.companion"), .destinations)
    }

    func testTitleAndSubtitle() {
        let kind = DashboardActionKind(key: "action.companion")
        XCTAssertEqual(kind?.title, "Companion")
        XCTAssertEqual(kind?.subtitle, "Press a Companion button or set a Companion variable")
    }

    // MARK: More than one Companion

    /// An action made while there was one Companion keeps using it when another is added.
    func testAddingASecondCompanionLeavesEarlierActionsWorking() async {
        var action = store.newAction()
        action.button = "1/0/3"
        store.profiles.append(CompanionProfile(name: "Stage", endpoint: CompanionEndpoint(host: "192.0.2.11")))
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(action, stub)
        XCTAssertEqual(status, .succeeded("Pressed 1/0/3 on Booth"))
    }

    func testANewActionDoesNotGuessBetweenTwo() {
        store.profiles.append(CompanionProfile(name: "Stage", endpoint: CompanionEndpoint(host: "192.0.2.11")))
        XCTAssertNil(store.newAction().profileId)
    }

    // MARK: What it sends

    func testEachKindBecomesItsCommand() throws {
        let spot = CompanionLocation(page: 1, row: 0, column: 3)
        let expected: [(CompanionActionConfig.Kind, CompanionCommand)] = [
            (.press, .press(spot)), (.holdDown, .down(spot)), (.release, .up(spot)),
            (.rotateLeft, .rotateLeft(spot)), (.rotateRight, .rotateRight(spot)),
        ]
        for (kind, command) in expected {
            XCTAssertEqual(try config(kind).command { $0 }.get(), command)
        }
    }

    func testButtonPositionAsTyped() {
        XCTAssertEqual(CompanionLocation(text: " 12 / -1 / 4 "), CompanionLocation(page: 12, row: -1, column: 4))
        for text in ["", "1/0", "1/0/3/4", "a/0/1", "0/0/1", "-1/0/0", "1//3"] {
            XCTAssertNil(CompanionLocation(text: text), text)
        }
    }

    func testVariableValueIsFilledIn() throws {
        let command = try config(.setVariable, name: " stage_msg ", value: "Next: #{next}")
            .command { $0.replacingOccurrences(of: "#{next}", with: "Welcome") }.get()
        XCTAssertEqual(command, .setCustomVariable(name: "stage_msg", value: "Next: Welcome"))
    }

    func testSummaryNamesTheButton() {
        XCTAssertEqual(config(.press).summary, "Press 1/0/3")
        XCTAssertEqual(config(.holdDown).summary, "Hold 1/0/3")
        XCTAssertEqual(config(.release).summary, "Release 1/0/3")
        XCTAssertEqual(config(.rotateLeft).summary, "Turn 1/0/3 left")
        XCTAssertEqual(config(.setVariable, name: "stage_msg").summary, "Set stage_msg")
        XCTAssertEqual(CompanionActionConfig().summary, "Press a button")
    }

    // MARK: Running

    func testPressReportsWhichCompanion() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(config(), stub)
        XCTAssertEqual(status, .succeeded("Pressed 1/0/3 on Booth"))
        XCTAssertEqual(stub.paths, ["/api/location/1/0/3/press"])
    }

    /// A new action must not press whatever is on Companion's first button.
    func testANewActionSendsNothing() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(CompanionActionConfig(), stub)
        XCTAssertEqual(status, .failed("Enter the button's position, such as 1/0/3."))
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testAHalfTypedPositionSendsNothing() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(config(button: "1/0"), stub)
        XCTAssertEqual(status, .failed("“1/0” isn't a button position. Use page/row/column, such as 1/0/3."))
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testEmptyVariableNameSendsNothing() async {
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(config(.setVariable, name: "  "), stub)
        XCTAssertEqual(status, .failed("Enter the name of a Companion custom variable."))
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testNoConnectionSendsNothing() async {
        store.profiles = []
        let stub = CompanionTestStub(status: 200, body: "ok")
        let status = await run(config(), stub)
        XCTAssertEqual(status, .failed("Add Companion in Settings › Companion."))
        XCTAssertTrue(stub.requests.isEmpty)
    }

    func testEmptyPositionShowsOnTheNode() async {
        let status = await run(config(), CompanionTestStub(status: 204))
        XCTAssertEqual(status, .failed("There's no button at 1/0/3 in Companion. Check the page, row and column."))
    }

    func testActionsStartedTogetherArriveInOrder() async {
        let stub = CompanionTestStub { request in
            if request.url?.path.contains("custom-variable") == true { try await Task.sleep(for: .milliseconds(30)) }
            return (200, "ok")
        }
        let queue = CompanionCommandQueue(client: stub.client)
        let set = CompanionActionRunner.run(config(.setVariable, name: "a", value: "b"), fill: { $0 }, store: store, queue: queue)
        let press = CompanionActionRunner.run(config(), fill: { $0 }, store: store, queue: queue)
        _ = await press.value
        _ = await set.value
        XCTAssertEqual(stub.paths, ["/api/custom-variable/a/value", "/api/location/1/0/3/press"])
    }
}
