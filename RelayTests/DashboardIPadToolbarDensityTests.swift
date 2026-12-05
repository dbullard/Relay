import XCTest
@testable import Relay

/// The iPad floating toolbar sits beside the tile overview when it is open. On a
/// 13-inch iPad in portrait that left ~810 pt: the tab strip was squeezed to
/// "Dashbo" and, in Automation, the fixed-size scope pill pushed Live off screen.
/// The bar now gives up width in steps instead.
final class DashboardIPadToolbarDensityTests: XCTestCase {
    func testUnmeasuredWidthKeepsTheFullBar() {
        XCTAssertEqual(DashboardIPadToolbarDensity.forAvailableWidth(0), .regular)
    }

    func testThirteenInchPortraitWithoutSidebarIsRegular() {
        XCTAssertEqual(DashboardIPadToolbarDensity.forAvailableWidth(1032), .regular)
    }

    func testThirteenInchPortraitWithSidebarIsCompact() {
        // 1032 pt screen minus the 220 pt tile overview.
        let density = DashboardIPadToolbarDensity.forAvailableWidth(1032 - 220)
        XCTAssertEqual(density, .compact)
        XCTAssertTrue(density.showsViewSwitchIcons)
        XCTAssertTrue(density.showsCommandPaletteButton)
    }

    func testElevenInchPortraitWithSidebarIsTight() {
        // 834 pt screen minus the 220 pt tile overview.
        let density = DashboardIPadToolbarDensity.forAvailableWidth(834 - 220)
        XCTAssertEqual(density, .tight)
        XCTAssertTrue(density.showsViewSwitchIcons)
        XCTAssertFalse(density.showsCommandPaletteButton)
    }

    func testThresholdsAreInclusive() {
        XCTAssertEqual(
            DashboardIPadToolbarDensity.forAvailableWidth(DashboardIPadToolbarDensity.regularMinWidth),
            .regular
        )
        XCTAssertEqual(
            DashboardIPadToolbarDensity.forAvailableWidth(DashboardIPadToolbarDensity.compactMinWidth),
            .compact
        )
        XCTAssertEqual(
            DashboardIPadToolbarDensity.forAvailableWidth(DashboardIPadToolbarDensity.compactMinWidth - 1),
            .tight
        )
    }

    func testRegularShowsWordsAndTheCommandPaletteButton() {
        XCTAssertFalse(DashboardIPadToolbarDensity.regular.showsViewSwitchIcons)
        XCTAssertTrue(DashboardIPadToolbarDensity.regular.showsCommandPaletteButton)
    }
}
