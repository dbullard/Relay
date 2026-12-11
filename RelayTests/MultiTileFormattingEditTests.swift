import XCTest
@testable import Relay

/// Editing several tiles at once seeds the Formatting controls from one tile, then sends
/// every value of a section on each change. Only the field the person changed may reach
/// the other tiles.
final class MultiTileFormattingEditTests: XCTestCase {
    private func tile(radius: CGFloat = 12, opacity: Double = 1) -> DashboardTileModel {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.cornerRadius = radius
        tile.backgroundOpacity = opacity
        return tile
    }

    func test_changingOpacity_leavesTheOtherTilesCornerRadiusAndColour() {
        var edited = tile(radius: 40)
        edited.backgroundOpacity = 0.6
        edited.backgroundCustomColor = CodableColor(red: 0, green: 0, blue: 0, alpha: 1)
        var other = tile(radius: 12)
        other.backgroundCustomColor = CodableColor(red: 1, green: 0, blue: 0, alpha: 1)
        let otherColour = other.backgroundCustomColor

        TileFieldEdit.copy([\DashboardTileModel.backgroundOpacity], from: edited, onto: &other)

        XCTAssertEqual(other.backgroundOpacity, 0.6)
        XCTAssertEqual(other.cornerRadius, 12)
        XCTAssertEqual(other.backgroundCustomColor, otherColour)
    }

    func test_changingFontSize_leavesTheOtherTilesWeight() {
        var edited = tile()
        edited.textFontSize = 48
        edited.textFontWeight = .bold
        var other = tile()
        other.textFontWeight = .regular

        TileFieldEdit.copy([\DashboardTileModel.textFontSize], from: edited, onto: &other)

        XCTAssertEqual(other.textFontSize, 48)
        XCTAssertEqual(other.textFontWeight, .regular)
    }

    func test_changingEdgeSpacing_leavesTheOtherTilesGap() {
        var edited = tile()
        edited.contentPadding = 16
        edited.moduleSpacing = 8
        var other = tile()
        other.moduleSpacing = 20

        TileFieldEdit.copy([\DashboardTileModel.contentPadding], from: edited, onto: &other)

        XCTAssertEqual(other.contentPadding, 16)
        XCTAssertEqual(other.moduleSpacing, 20)
    }

    func test_nothingChanged_copiesNothing() {
        let edited = tile(radius: 40, opacity: 0.5)
        var other = tile(radius: 12, opacity: 1)
        TileFieldEdit.copy([], from: edited, onto: &other)
        XCTAssertEqual(other.cornerRadius, 12)
        XCTAssertEqual(other.backgroundOpacity, 1)
    }
}
