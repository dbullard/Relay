import XCTest
@testable import Relay

/// Rundown module settings added for My Notes and item-type icons.
@MainActor
final class PCORundownConfigTests: XCTestCase {
    private let newKeys = ["showRundownMyNotesColumn", "rundownMyNotesColumnWidth", "showRundownItemTypeIcons"]

    func testLegacyConfigDefaults() throws {
        let original = PCOModuleConfig.rundownDefault()
        let data = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in newKeys { object.removeValue(forKey: key) }
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: legacy)

        XCTAssertFalse(decoded.showRundownMyNotesColumn)
        XCTAssertEqual(decoded.rundownMyNotesColumnWidth, 200)
        XCTAssertTrue(decoded.showRundownItemTypeIcons)
        XCTAssertEqual(decoded, original)
    }

    func testConfigRoundTripsNewFields() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownMyNotesColumn = true
        config.rundownMyNotesColumnWidth = 260
        config.showRundownItemTypeIcons = false

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: JSONEncoder().encode(config))

        XCTAssertEqual(decoded, config)
    }

    func testItemTypeSymbols() {
        XCTAssertEqual(PCOTileView.rundownItemSymbol(itemType: "song", isHeader: false), "music.note")
        XCTAssertEqual(PCOTileView.rundownItemSymbol(itemType: "Song", isHeader: false), "music.note")
        XCTAssertEqual(PCOTileView.rundownItemSymbol(itemType: "media", isHeader: false), "play.rectangle")
        XCTAssertEqual(PCOTileView.rundownItemSymbol(itemType: "item", isHeader: false), "text.alignleft")
        XCTAssertEqual(PCOTileView.rundownItemSymbol(itemType: "", isHeader: false), "text.alignleft")
        XCTAssertNil(PCOTileView.rundownItemSymbol(itemType: "header", isHeader: true))
    }

    func testMyNotesColumnLetsLiveModeClicksReachTheRundown() {
        var module = DashboardModuleModel(kind: .pcoRundown, order: 0)
        var config = PCOModuleConfig.rundownDefault()
        config.showLiveView = false
        config.showTeamAssignments = false
        config.showRundownMyNotesColumn = false
        module.pcoConfig = config
        XCTAssertFalse(module.allowsInteractionLiveMode)

        config.showRundownMyNotesColumn = true
        module.pcoConfig = config
        XCTAssertTrue(module.allowsInteractionLiveMode)
    }

    func testRundownDefaultValues() {
        let config = PCOModuleConfig.rundownDefault()
        XCTAssertFalse(config.showRundownMyNotesColumn)
        XCTAssertTrue(config.showRundownItemTypeIcons)
        XCTAssertTrue(config.showRundownList)
    }

    // MARK: - Show rundown list

    func testConfigSavedBeforeShowRundownListKeepsTheListVisible() throws {
        let data = try JSONEncoder().encode(PCOModuleConfig.rundownDefault())
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "showRundownList"))
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: legacy)

        XCTAssertTrue(decoded.showRundownList)
        XCTAssertEqual(decoded, PCOModuleConfig.rundownDefault())
    }

    func testShowRundownListOffIsSavedAndLoaded() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownList = false

        let data = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["showRundownList"] as? Bool, false)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: data)
        XCTAssertFalse(decoded.showRundownList)
        XCTAssertEqual(decoded, config)
    }

    func testHiddenListStopsMyNotesFromTakingLiveModeClicks() {
        var module = DashboardModuleModel(kind: .pcoRundown, order: 0)
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownMyNotesColumn = true
        config.showRundownList = false
        module.pcoConfig = config
        XCTAssertFalse(module.allowsInteractionLiveMode)
    }

    // MARK: - Service time cell style

    func testConfigSavedBeforeCellStyleShowsTimesInEveryColumn() throws {
        let data = try JSONEncoder().encode(PCOModuleConfig.rundownDefault())
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNotNil(object.removeValue(forKey: "rundownServiceTimeCellStyle"))
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: legacy)

        XCTAssertEqual(decoded.rundownServiceTimeCellStyle, .timeInEveryColumn)
        XCTAssertEqual(decoded, PCOModuleConfig.rundownDefault())
    }

    func testTimeFirstThenDotsIsSavedAndLoaded() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.rundownServiceTimeCellStyle = .timeFirstThenDots

        let data = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["rundownServiceTimeCellStyle"] as? String, "timeFirstThenDots")

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: data)
        XCTAssertEqual(decoded.rundownServiceTimeCellStyle, .timeFirstThenDots)
        XCTAssertEqual(decoded, config)
    }

    func testUnknownCellStyleFallsBackToTimesWithoutLosingTheModule() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownKeyColumn = false
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["rundownServiceTimeCellStyle"] = "somethingFromANewerVersion"
        let future = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: future)

        XCTAssertEqual(decoded.rundownServiceTimeCellStyle, .timeInEveryColumn)
        XCTAssertFalse(decoded.showRundownKeyColumn)
    }

    func testServiceTimeCells() {
        let row = PCORundownRow(
            id: "1", order: 1, title: "Communion", keyText: "", type: "item",
            lengthText: "6:00", arrangementText: "", bpmText: "", ccliText: "",
            sequenceText: "", notesText: "", noteTextsByCategory: [:],
            timeTextsByLabel: ["9:00 AM": "9:47 AM", "10:30 AM": "11:24 AM"],
            isHeader: false
        )

        // Times in every column (today's behaviour).
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 0, label: "9:00 AM", style: .timeInEveryColumn), .time("9:47 AM"))
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 1, label: "10:30 AM", style: .timeInEveryColumn), .time("11:24 AM"))
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 2, label: "12:00 PM", style: .timeInEveryColumn), .empty)

        // Time first, then dots; blank where the item isn't in that service.
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 0, label: "9:00 AM", style: .timeFirstThenDots), .time("9:47 AM"))
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 1, label: "10:30 AM", style: .timeFirstThenDots), .dot)
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 2, label: "12:00 PM", style: .timeFirstThenDots), .empty)
        XCTAssertEqual(row.serviceTimeCell(columnIndex: 0, label: "12:00 PM", style: .timeFirstThenDots), .empty)
    }
}
