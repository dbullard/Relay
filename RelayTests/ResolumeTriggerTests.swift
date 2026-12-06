import XCTest
@testable import Relay

/// The Resolume node: finding the saved clip or column in the open composition, and firing it.
/// No network: fetch and send are fakes.
@MainActor
final class ResolumeTriggerTests: XCTestCase {
    typealias Config = DashboardGraph.ResolumeTriggerActionConfig

    /// Layer 1 "Background": Walk-in Loop, (empty). Layer 2 "Countdown": Countdown 5.
    /// Columns: Walk-in, Service.
    private let fixture = ResolumeComposition.parse(ResolumeCompositionParserTests.fixture)

    private func clip(layer: Int?, clip: Int?, name: String) -> Config {
        Config(target: .clip, layerIndex: layer, clipIndex: clip, targetName: name)
    }

    func test_samePositionSameName_firesSavedPosition() {
        XCTAssertEqual(ResolumeTriggerResolver.path(for: clip(layer: 1, clip: 1, name: "Walk-in Loop"), in: fixture),
                       .success("/api/v1/composition/layers/1/clips/1/connect"))
    }

    func test_emptySavedName_usesPosition() {
        XCTAssertEqual(ResolumeTriggerResolver.path(for: clip(layer: 2, clip: 1, name: ""), in: fixture),
                       .success("/api/v1/composition/layers/2/clips/1/connect"))
    }

    func test_movedClip_isFoundByName() {
        XCTAssertEqual(ResolumeTriggerResolver.path(for: clip(layer: 2, clip: 1, name: "Walk-in Loop"), in: fixture),
                       .success("/api/v1/composition/layers/1/clips/1/connect"))
    }

    func test_missingClip_notFound() {
        let result = ResolumeTriggerResolver.path(for: clip(layer: 1, clip: 2, name: "Gone"), in: fixture)
        XCTAssertEqual(result, .failure(.notFound("Clip ‘Gone’")))
        if case .failure(let error) = result {
            XCTAssertEqual(error.message, "Clip ‘Gone’ not found. Check the deck that's open in Resolume.")
        }
    }

    func test_duplicateName_ambiguous() {
        let twoHymns = ResolumeComposition.parse(ResolumeCompositionParserTests.json("""
        {"layers":[
          {"clips":[{"id":1,"name":{"value":"Hymn"},"connected":{"value":"Disconnected"}}]},
          {"clips":[{"id":2,"name":{"value":"Hymn"},"connected":{"value":"Disconnected"}}]}]}
        """))
        let result = ResolumeTriggerResolver.path(for: clip(layer: 3, clip: 1, name: "Hymn"), in: twoHymns)
        XCTAssertEqual(result, .failure(.ambiguous("Clip ‘Hymn’")))
        if case .failure(let error) = result {
            XCTAssertEqual(error.message, "Clip ‘Hymn’ is in more than one place.")
        }
    }

    func test_column_path() {
        let config = Config(target: .column, columnIndex: 2, targetName: "Service")
        XCTAssertEqual(ResolumeTriggerResolver.path(for: config, in: fixture), .success("/api/v1/composition/columns/2/connect"))
        let moved = Config(target: .column, columnIndex: 1, targetName: "Service")
        XCTAssertEqual(ResolumeTriggerResolver.path(for: moved, in: fixture), .success("/api/v1/composition/columns/2/connect"))
        let gone = Config(target: .column, columnIndex: 1, targetName: "Encore")
        XCTAssertEqual(ResolumeTriggerResolver.path(for: gone, in: fixture), .failure(.notFound("Column ‘Encore’")))
    }

    func test_nothingChosen_notChosen() {
        XCTAssertEqual(ResolumeTriggerResolver.path(for: Config(), in: fixture), .failure(.notChosen))
        XCTAssertEqual(ResolumeTriggerError.notChosen.message, "Choose a clip or column first.")
    }

    // MARK: Firing

    private var sent: [(ResolumeEndpoint, String)] = []
    private var fetchCount = 0

    private func fire(_ config: Config, host: String, fetchFails: Bool = false) async -> GraphActionRunStatus {
        await ResolumeTriggerService.fire(
            config: config,
            endpoint: ResolumeEndpoint(host: host, port: 8080),
            fetchComposition: { [unowned self] _ in
                self.fetchCount += 1
                if fetchFails { throw URLError(.timedOut) }
                return ResolumeCompositionParserTests.fixture
            },
            send: { [unowned self] endpoint, path in self.sent.append((endpoint, path)) }
        )
    }

    func test_fire_unreachable_failsWithMessage() async {
        let status = await fire(clip(layer: 1, clip: 1, name: "Walk-in Loop"), host: "192.0.2.31", fetchFails: true)
        guard case .failed(let message) = status else { return XCTFail("expected .failed, got \(status)") }
        XCTAssertTrue(message.contains("Resolume"), message)
        XCTAssertTrue(sent.isEmpty)
    }

    func test_fire_success_reportsFired() async {
        let status = await fire(clip(layer: 1, clip: 1, name: "Walk-in Loop"), host: "192.0.2.32")
        XCTAssertEqual(status, .succeeded("Fired Clip ‘Walk-in Loop’"))
        XCTAssertEqual(sent.map(\.1), ["/api/v1/composition/layers/1/clips/1/connect"])
        XCTAssertEqual(sent.first?.0.host, "192.0.2.32")
    }

    func test_fire_notFound_doesNotSend() async {
        let status = await fire(clip(layer: 1, clip: 1, name: "Gone"), host: "192.0.2.34")
        XCTAssertEqual(status, .failed("Clip ‘Gone’ not found. Check the deck that's open in Resolume."))
        XCTAssertTrue(sent.isEmpty)
    }

    func test_compositionReusedWithinOneSecond() async {
        _ = await fire(clip(layer: 1, clip: 1, name: "Walk-in Loop"), host: "192.0.2.33")
        _ = await fire(Config(target: .column, columnIndex: 2, targetName: "Service"), host: "192.0.2.33")
        XCTAssertEqual(fetchCount, 1)
        XCTAssertEqual(sent.count, 2)
    }

    func test_configDecodesFromEmptyObject() throws {
        let config = try JSONDecoder().decode(Config.self, from: Data("{}".utf8))
        XCTAssertEqual(config.target, .clip)
        XCTAssertNil(config.layerIndex)
        XCTAssertEqual(config.targetName, "")
        let unknownTarget = try JSONDecoder().decode(Config.self, from: Data(#"{"target":"deck","columnIndex":3}"#.utf8))
        XCTAssertEqual(unknownTarget.target, .clip)
        XCTAssertEqual(unknownTarget.columnIndex, 3)
        let roundTrip = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(clip(layer: 2, clip: 4, name: "X")))
        XCTAssertEqual(roundTrip.layerIndex, 2)
        XCTAssertEqual(roundTrip.clipIndex, 4)
        XCTAssertEqual(roundTrip.targetName, "X")
    }
}
