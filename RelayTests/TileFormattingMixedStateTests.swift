import SwiftUI
import XCTest
@testable import Relay

/// With several tiles selected, the inspector shows one tile's values and marks the ones
/// that differ as "Mixed". A setting left at its default must match the same value set
/// explicitly, or every untouched tile would read as Mixed.
final class TileFormattingMixedStateTests: XCTestCase {
    private let defaultSize = CGSize(width: 260, height: 200)

    private func tile(_ change: (inout DashboardTileModel) -> Void = { _ in }) -> DashboardTileModel {
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        change(&tile)
        return tile
    }

    private func state(_ tiles: [DashboardTileModel]) -> TileFormattingMixedState {
        TileFormattingMixedState(tiles: tiles, defaultTileSize: defaultSize)
    }

    func test_oneTile_hasNothingMixed() {
        let mixed = state([tile { $0.cornerRadius = 40 }])
        XCTAssertTrue(mixed.fields.isEmpty)
        XCTAssertFalse(mixed.isWidthMixed)
        XCTAssertFalse(mixed.isHeightMixed)
    }

    func test_matchingTiles_haveNothingMixed() {
        XCTAssertTrue(state([tile(), tile()]).fields.isEmpty)
    }

    func test_differentCornerRadius_marksOnlyCornerRadius() {
        let mixed = state([tile { $0.cornerRadius = 12 }, tile { $0.cornerRadius = 40 }])
        XCTAssertEqual(mixed.fields, [\DashboardTileModel.cornerRadius])
    }

    func test_collapse_marksMixedWhenTilesDiffer() {
        XCTAssertEqual(state([tile { $0.collapse = .down }, tile()]).fields, [\DashboardTileModel.collapse])
        XCTAssertEqual(state([tile { $0.collapse = .down }, tile { $0.collapse = .up }]).fields, [\DashboardTileModel.collapse])
        XCTAssertTrue(state([tile { $0.collapse = .up }, tile { $0.collapse = .up }]).fields.isEmpty)
    }

    func test_defaultFontSize_matchesTheSameSizeSetExplicitly() {
        XCTAssertFalse(state([tile(), tile { $0.textFontSize = 24 }]).contains(\DashboardTileModel.textFontSize))
        XCTAssertTrue(state([tile(), tile { $0.textFontSize = 30 }]).contains(\DashboardTileModel.textFontSize))
    }

    func test_defaultTextStyles_matchTheirExplicitDefaults() {
        let explicit = tile {
            $0.textFontWeight = .semibold
            $0.textCapitalization = .normal
            $0.textJustification = .leading
            $0.textVerticalAlignment = .top
        }
        XCTAssertTrue(state([tile(), explicit]).fields.isEmpty)
    }

    func test_customBackgroundColour_differsFromTheStyleColour() {
        let red = CodableColor(red: 1, green: 0, blue: 0, alpha: 1)
        XCTAssertTrue(state([tile(), tile { $0.backgroundCustomColor = red }]).contains(\DashboardTileModel.backgroundCustomColor))
        XCTAssertFalse(state([tile { $0.backgroundCustomColor = red }, tile { $0.backgroundCustomColor = red }])
            .contains(\DashboardTileModel.backgroundCustomColor))
    }

    /// Saving an appearance change stores the style's colour as a custom colour; a tile
    /// edited that way still looks like an untouched one.
    func test_styleColourSavedAsCustom_matchesTheUntouchedStyle() {
        let untouched = tile()
        let edited = tile { $0.backgroundCustomColor = CodableColor($0.backgroundStyle.color) }
        XCTAssertFalse(state([untouched, edited]).contains(\DashboardTileModel.backgroundCustomColor))
    }

    func test_defaultTextColour_matchesWhiteSetExplicitly() {
        XCTAssertFalse(state([tile(), tile { $0.textColor = CodableColor(.white) }]).contains(\DashboardTileModel.textColor))
        XCTAssertTrue(state([tile(), tile { $0.textColor = CodableColor(red: 1, green: 0, blue: 0) }])
            .contains(\DashboardTileModel.textColor))
    }

    func test_showTileNameAndLayout_canBeMixed() {
        let mixed = state([
            tile { $0.showsTitle = true; $0.moduleLayout = .vertical },
            tile { $0.showsTitle = false; $0.moduleLayout = .horizontal }
        ])
        XCTAssertTrue(mixed.contains(\DashboardTileModel.showsTitle))
        XCTAssertTrue(mixed.contains(\DashboardTileModel.moduleLayout))
    }

    func test_differentWidths_markOnlyWidth() {
        let mixed = state([
            tile { $0.size = CGSize(width: 260, height: 200) },
            tile { $0.size = CGSize(width: 400, height: 200) }
        ])
        XCTAssertTrue(mixed.isWidthMixed)
        XCTAssertFalse(mixed.isHeightMixed)
    }
}

/// The inspector keeps the tab last picked by hand as you move between tiles, except
/// where the Modules tab is wanted.
final class TileInspectorTabChoiceTests: XCTestCase {
    func test_keepsTheLastPickedTab() {
        XCTAssertEqual(
            TileInspectorTabChoice.initialTab(isMultiTileEdit: false, hasModules: true, wantsModules: false, lastPicked: .formatting),
            .formatting
        )
        XCTAssertEqual(
            TileInspectorTabChoice.initialTab(isMultiTileEdit: false, hasModules: true, wantsModules: false, lastPicked: .modules),
            .modules
        )
    }

    func test_emptyTile_opensOnModules() {
        XCTAssertEqual(
            TileInspectorTabChoice.initialTab(isMultiTileEdit: false, hasModules: false, wantsModules: false, lastPicked: .formatting),
            .modules
        )
    }

    func test_moduleChosenToEdit_opensOnModules() {
        XCTAssertEqual(
            TileInspectorTabChoice.initialTab(isMultiTileEdit: false, hasModules: true, wantsModules: true, lastPicked: .formatting),
            .modules
        )
    }

    func test_severalTiles_openOnFormatting() {
        XCTAssertEqual(
            TileInspectorTabChoice.initialTab(isMultiTileEdit: true, hasModules: true, wantsModules: true, lastPicked: .modules),
            .formatting
        )
    }
}
