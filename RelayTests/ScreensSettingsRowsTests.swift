//
//  ScreensSettingsRowsTests.swift
//  RelayTests
//

#if os(macOS)
import XCTest
@testable import Relay

final class ScreensSettingsRowsTests: XCTestCase {
    private let builtIn = ScreenDisplayIdentity(uuid: "MAIN", name: "Built-in Retina Display", pixelWidth: 3024, pixelHeight: 1964)
    private let dell = ScreenDisplayIdentity(uuid: "DELL", name: "Dell P2219H", pixelWidth: 1920, pixelHeight: 1080)
    private let asus = ScreenDisplayIdentity(uuid: "ASUS", name: "ASUS VS197", pixelWidth: 1366, pixelHeight: 768)
    private let spl = UUID()

    func testMainWindowRowCantBeChosen() {
        let rows = ScreensSettingsRows.make(connected: [builtIn, dell], assignments: [], mainWindowDisplay: builtIn, tabIDs: [spl])
        XCTAssertEqual(rows.map(\.canChoose), [false, true])
        XCTAssertEqual(rows[0].note, "Relay's main window is here")
        XCTAssertNil(rows[1].note)
    }

    func testMissingRowSaysWillReopen() {
        let rows = ScreensSettingsRows.make(
            connected: [builtIn, dell],
            assignments: [ScreenAssignment(display: asus, tabID: spl)],
            mainWindowDisplay: builtIn, tabIDs: [spl])
        XCTAssertEqual(rows.map(\.display.uuid), ["MAIN", "DELL", "ASUS"], "missing displays come last")
        XCTAssertEqual(rows[2].title, "ASUS VS197 (missing)")
        XCTAssertEqual(rows[2].note, "Not connected. Will reopen when it's plugged in.")
        XCTAssertEqual(rows[2].chosenTabID, spl)
        XCTAssertFalse(rows[2].isConnected)
    }

    func testRenumberedDisplayKeepsItsChoice() {
        let renumbered = ScreenDisplayIdentity(uuid: "DELL-2", name: "Dell P2219H", pixelWidth: 1920, pixelHeight: 1080)
        let rows = ScreensSettingsRows.make(
            connected: [builtIn, renumbered],
            assignments: [ScreenAssignment(display: dell, tabID: spl)],
            mainWindowDisplay: builtIn, tabIDs: [spl])
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[1].chosenTabID, spl)
    }

    func testDeletedAndOtherDashboardNotes() {
        var deleted = ScreenAssignment(display: dell, tabID: spl)
        deleted.tabDeleted = true
        let deletedRows = ScreensSettingsRows.make(connected: [builtIn, dell], assignments: [deleted], mainWindowDisplay: builtIn, tabIDs: [])
        XCTAssertEqual(deletedRows[1].note, "Tab was deleted")
        let otherRows = ScreensSettingsRows.make(
            connected: [builtIn, dell], assignments: [ScreenAssignment(display: dell, tabID: spl)],
            mainWindowDisplay: builtIn, tabIDs: [])
        XCTAssertEqual(otherRows[1].note, "Tab is not in this dashboard")
    }

    func testTitleShowsNameAndSize() {
        let rows = ScreensSettingsRows.make(connected: [dell], assignments: [], mainWindowDisplay: nil, tabIDs: [])
        XCTAssertEqual(rows[0].title, "Dell P2219H (1920×1080)")
    }

    func testNoDisplaysGivesNoRows() {
        XCTAssertTrue(ScreensSettingsRows.make(connected: [], assignments: [], mainWindowDisplay: nil, tabIDs: []).isEmpty)
    }
}
#endif
