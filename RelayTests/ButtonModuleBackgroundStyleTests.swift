import XCTest
@testable import Relay

/// Button modules draw Liquid Glass only when nothing asks for the flat fill.
final class ButtonModuleBackgroundStyleTests: XCTestCase {

    func testGlassWhenNothingAsksForTheFlatFill() {
        XCTAssertTrue(ButtonModuleBackgroundStyle.usesGlass(
            reduceTransparency: false, reduceGlassSetting: false, isLANSnapshotRendering: false
        ))
    }

    func testReduceTransparencyTurnsGlassOff() {
        XCTAssertFalse(ButtonModuleBackgroundStyle.usesGlass(
            reduceTransparency: true, reduceGlassSetting: false, isLANSnapshotRendering: false
        ))
    }

    func testTheSettingTurnsGlassOff() {
        XCTAssertFalse(ButtonModuleBackgroundStyle.usesGlass(
            reduceTransparency: false, reduceGlassSetting: true, isLANSnapshotRendering: false
        ))
    }

    func testLANSnapshotsStayFlat() {
        XCTAssertFalse(ButtonModuleBackgroundStyle.usesGlass(
            reduceTransparency: false, reduceGlassSetting: false, isLANSnapshotRendering: true
        ))
    }

    func testOnlyIntelMacsStartWithTheFlatFill() {
        #if os(macOS) && arch(x86_64)
        XCTAssertTrue(ButtonModuleBackgroundStyle.reducesGlassByDefault)
        #else
        XCTAssertFalse(ButtonModuleBackgroundStyle.reducesGlassByDefault)
        #endif
    }

    func testSettingKeyIsStable() {
        // Changing the key would silently reset everyone's choice.
        XCTAssertEqual(ButtonModuleBackgroundStyle.reduceGlassKey, "dashboard_reduceButtonGlass")
    }
}
