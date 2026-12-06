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
}
