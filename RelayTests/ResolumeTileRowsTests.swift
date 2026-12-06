import XCTest
@testable import Relay

/// Which rows the Resolume tile draws for "All layers" or one chosen layer.
final class ResolumeTileRowsTests: XCTestCase {

    /// Layers 1 and 3 are playing; layer 2 is only previewing.
    private let threeLayers = ResolumeComposition.parse(ResolumeCompositionParserTests.json("""
    {"layers":[
      {"name":{"value":"Background"},"clips":[{"id":1,"name":{"value":"Loop"},"connected":{"value":"Connected"}}]},
      {"name":{"value":"Countdown"},"clips":[{"id":2,"name":{"value":"Five"},"connected":{"value":"Previewing"}}]},
      {"name":{"value":"Lower Thirds"},"clips":[{"id":3,"name":{"value":"Pastor"},"connected":{"value":"Connected"}}]}]}
    """))

    private let fixture = ResolumeComposition.parse(ResolumeCompositionParserTests.fixture)

    func test_rows_allShowsOnlyPlayingLayersTopFirst() {
        let rows = ResolumeTileRows.rows(for: threeLayers, selection: .all)
        XCTAssertEqual(rows.map(\.layerIndex), [3, 1])
        XCTAssertEqual(rows.map(\.layerName), ["Lower Thirds", "Background"])
        XCTAssertEqual(rows.map { $0.clip?.name }, ["Pastor", "Loop"])
    }

    func test_rows_allWithNothingPlayingIsEmpty() {
        let idle = ResolumeComposition.parse(ResolumeCompositionParserTests.json(
            #"{"layers":[{"name":{"value":"A"},"clips":[{"id":1,"connected":{"value":"Disconnected"}}]}]}"#
        ))
        XCTAssertEqual(ResolumeTileRows.rows(for: idle, selection: .all), [])
    }

    func test_rows_singleLayerWithNothingPlaying() {
        let rows = ResolumeTileRows.rows(for: fixture, selection: .layer(index: 2, name: "Countdown"))
        XCTAssertEqual(rows, [ResolumeTileRow(layerIndex: 2, layerName: "Countdown", clip: nil)])
    }

    func test_rows_savedLayerRenamedUsesIndex() {
        let rows = ResolumeTileRows.rows(for: fixture, selection: .layer(index: 1, name: "Old"))
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.layerName, "Background")
        XCTAssertEqual(rows.first?.clip?.name, "Walk-in Loop")
    }

    func test_rows_savedLayerMissing() {
        let rows = ResolumeTileRows.rows(for: fixture, selection: .layer(index: 7, name: "Gone"))
        XCTAssertEqual(rows, [ResolumeTileRow(layerIndex: 7, layerName: "Layer 7 (not found)", clip: nil)])
    }

    func test_layerLabel() {
        XCTAssertEqual(ResolumeTileRows.layerLabel(for: .all, in: fixture), "All layers")
        XCTAssertEqual(ResolumeTileRows.layerLabel(for: .layer(index: 1, name: "Old"), in: fixture), "Background")
        XCTAssertEqual(ResolumeTileRows.layerLabel(for: .layer(index: 7, name: "Gone"), in: fixture), "Layer 7 (not found)")
        XCTAssertEqual(ResolumeTileRows.layerLabel(for: .layer(index: 2, name: "Countdown"), in: nil), "Countdown",
                       "before anything has loaded, the saved name is shown")
    }
}
