import XCTest
import SwiftUI
@testable import Relay

/// A tile gradient can run in four directions. Gradients saved before directions existed
/// run top to bottom, and top to bottom still saves exactly as it did.
final class TileGradientDirectionTests: XCTestCase {
    private let red = CodableColor(red: 1, green: 0, blue: 0)
    private let blue = CodableColor(red: 0, green: 0, blue: 1)

    func test_olderGradient_runsTopToBottom() throws {
        let old = try JSONEncoder().encode(["startColor": red, "endColor": blue])
        let gradient = try JSONDecoder().decode(TileGradientBackground.self, from: old)

        XCTAssertEqual(gradient.direction, .down)
        XCTAssertEqual(gradient.startColor, red)
        XCTAssertEqual(gradient.endColor, blue)
    }

    func test_topToBottom_savesWithoutADirection() throws {
        let data = try JSONEncoder().encode(TileGradientBackground(startColor: red, endColor: blue))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("direction"))
    }

    func test_everyDirection_survivesSaving() throws {
        for direction in TileGradientDirection.allCases {
            let gradient = TileGradientBackground(startColor: red, endColor: blue, direction: direction)
            let data = try JSONEncoder().encode(gradient)
            XCTAssertEqual(try JSONDecoder().decode(TileGradientBackground.self, from: data), gradient)
        }
    }

    /// A direction from a newer app falls back to top to bottom instead of losing the tile.
    func test_unknownDirection_fallsBackToTopToBottom() throws {
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(TileGradientBackground(startColor: red, endColor: blue))
            ) as? [String: Any]
        )
        json["direction"] = "spiral"
        let data = try JSONSerialization.data(withJSONObject: json)

        XCTAssertEqual(try JSONDecoder().decode(TileGradientBackground.self, from: data).direction, .down)
    }

    func test_directions_runFromStartToEnd() {
        XCTAssertEqual(TileGradientDirection.down.startPoint, .top)
        XCTAssertEqual(TileGradientDirection.down.endPoint, .bottom)
        XCTAssertEqual(TileGradientDirection.right.startPoint, .leading)
        XCTAssertEqual(TileGradientDirection.right.endPoint, .trailing)
        XCTAssertEqual(TileGradientDirection.downRight.startPoint, .topLeading)
        XCTAssertEqual(TileGradientDirection.downRight.endPoint, .bottomTrailing)
        XCTAssertEqual(TileGradientDirection.downLeft.startPoint, .topTrailing)
        XCTAssertEqual(TileGradientDirection.downLeft.endPoint, .bottomLeading)
    }

    /// With several tiles selected, gradients that differ only in direction show "Mixed".
    func test_differentDirections_areMixed() {
        var a = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        a.backgroundGradient = TileGradientBackground(startColor: red, endColor: blue, direction: .down)
        var b = a
        b.backgroundGradient?.direction = .right

        let mixed = TileFormattingMixedState(tiles: [a, b], defaultTileSize: CGSize(width: 260, height: 200))

        XCTAssertTrue(mixed.contains(\DashboardTileModel.backgroundGradient))
    }

    func test_copiedStyle_keepsTheDirection() {
        var source = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        source.backgroundGradient = TileGradientBackground(startColor: red, endColor: blue, direction: .downLeft)
        var target = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)

        TileStyle(tile: source).apply(to: &target)

        XCTAssertEqual(target.backgroundGradient?.direction, .downLeft)
    }
}
