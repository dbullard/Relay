import SwiftUI
import XCTest
@testable import Relay

/// A tile is one button while editing, and a group in Live Mode so VoiceOver can reach
/// the module's own controls inside it.
final class DashboardTileAccessibilityModifierTests: XCTestCase {

    func testEditModeTileIsAButton() {
        let traits = DashboardTileAccessibilityModifier.traits(isSelected: false, isLiveMode: false)
        XCTAssertTrue(traits.contains(.isButton))
        XCTAssertFalse(traits.contains(.isSelected))
    }

    func testSelectedEditModeTileIsASelectedButton() {
        let traits = DashboardTileAccessibilityModifier.traits(isSelected: true, isLiveMode: false)
        XCTAssertTrue(traits.contains(.isButton))
        XCTAssertTrue(traits.contains(.isSelected))
    }

    func testLiveModeTileIsNotAButton() {
        XCTAssertFalse(DashboardTileAccessibilityModifier.traits(isSelected: false, isLiveMode: true).contains(.isButton))
        XCTAssertFalse(DashboardTileAccessibilityModifier.traits(isSelected: true, isLiveMode: true).contains(.isButton))
    }
}
