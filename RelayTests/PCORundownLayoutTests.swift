import XCTest
@testable import Relay

/// Column order, width modes, wrapping, the overflow picker and the extra columns of the
/// PCO rundown tile.
final class PCORundownLayoutTests: XCTestCase {

    // MARK: - Saved settings

    private let layoutKeys = [
        "rundownColumnOrder", "rundownColumnWidthModes", "rundownWrappedColumns",
        "rundownShownExtraColumns", "rundownExtraColumnWidths", "rundownRowDensity",
        "rundownSectionHeaderStyle", "rundownOverflowBehavior", "rundownMinimumScale"
    ]

    func testConfigSavedBeforeLayoutSettingsKeepsTodaysLook() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownLeaderColumn = true
        config.showRundownKeyColumn = false
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in layoutKeys { object.removeValue(forKey: key) }
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: legacy)

        XCTAssertNil(decoded.rundownColumnOrder)
        XCTAssertEqual(decoded.rundownColumnOrderKeys, PCORundownColumnWidthKey.defaultOrder)
        XCTAssertTrue(decoded.rundownColumnWidthModes.isEmpty)
        for column in PCORundownColumnWidthKey.allCases {
            XCTAssertEqual(decoded.rundownColumnWidthMode(column), .fixed, "\(column)")
            XCTAssertFalse(decoded.rundownColumnWraps(column), "\(column)")
        }
        XCTAssertFalse(decoded.isRundownColumnShown(.itemDescription))
        XCTAssertFalse(decoded.isRundownColumnShown(.people))
        XCTAssertFalse(decoded.isRundownColumnShown(.author))
        XCTAssertFalse(decoded.isRundownColumnShown(.meter))
        XCTAssertEqual(decoded.rundownRowDensity, .comfortable)
        XCTAssertEqual(decoded.rundownSectionHeaderStyle, .fullRow)
        XCTAssertEqual(decoded.rundownOverflowBehavior, .shrink)
        XCTAssertEqual(decoded.rundownShrinkMinimumScale, 0.55, accuracy: 0.0001)
        XCTAssertTrue(decoded.showRundownLeaderColumn)
        XCTAssertFalse(decoded.showRundownKeyColumn)
        XCTAssertEqual(decoded, config)
    }

    func testUntouchedTileSavesNoColumnOrder() throws {
        let config = PCOModuleConfig.rundownDefault()
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
        XCTAssertNil(object["rundownColumnOrder"])
    }

    func testLayoutSettingsAreSavedAndLoaded() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnOrder([.item, .key, .leader])
        config.setRundownColumnWidthMode(.fill, for: .item)
        config.setRundownColumnWidthMode(.auto, for: .time)
        config.setRundownColumnWraps(true, for: .item)
        config.setRundownColumnShown(true, for: .people)
        config.setRundownColumnWidth(260, for: .people)
        config.rundownRowDensity = .compact
        config.rundownSectionHeaderStyle = .hidden
        config.rundownOverflowBehavior = .startAtCurrent
        config.rundownMinimumScale = 0.4

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: JSONEncoder().encode(config))

        XCTAssertEqual(decoded, config)
        XCTAssertEqual(Array(decoded.rundownColumnOrderKeys.prefix(3)), [.item, .key, .leader])
        XCTAssertEqual(decoded.rundownColumnWidthMode(.item), .fill)
        XCTAssertEqual(decoded.rundownColumnWidthMode(.time), .auto)
        XCTAssertTrue(decoded.rundownColumnWraps(.item))
        XCTAssertTrue(decoded.isRundownColumnShown(.people))
        XCTAssertEqual(decoded.rundownColumnWidth(.people), 260)
        XCTAssertEqual(decoded.rundownOverflowBehavior, .startAtCurrent)
        XCTAssertEqual(decoded.rundownShrinkMinimumScale, 0.4, accuracy: 0.0001)
    }

    func testUnknownLayoutValuesFallBackWithoutLosingTheModule() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownKeyColumn = false
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["rundownColumnOrder"] = ["fromTheFuture", "key", "key", "item"]
        object["rundownColumnWidthModes"] = ["item": "stretchy", "key": "auto"]
        object["rundownRowDensity"] = "tiny"
        object["rundownSectionHeaderStyle"] = 7
        object["rundownOverflowBehavior"] = "marquee"
        object["rundownMinimumScale"] = "small"
        object["rundownShownExtraColumns"] = "people"
        let future = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: future)

        XCTAssertEqual(Array(decoded.rundownColumnOrderKeys.prefix(2)), [.key, .item])
        XCTAssertEqual(decoded.rundownColumnOrderKeys.count, PCORundownColumnWidthKey.allCases.count)
        XCTAssertEqual(decoded.rundownColumnWidthMode(.item), .fixed)
        XCTAssertEqual(decoded.rundownColumnWidthMode(.key), .auto)
        XCTAssertEqual(decoded.rundownRowDensity, .comfortable)
        XCTAssertEqual(decoded.rundownSectionHeaderStyle, .fullRow)
        XCTAssertEqual(decoded.rundownOverflowBehavior, .shrink)
        XCTAssertEqual(decoded.rundownShrinkMinimumScale, 0.55, accuracy: 0.0001)
        XCTAssertFalse(decoded.isRundownColumnShown(.people))
        XCTAssertFalse(decoded.showRundownKeyColumn)
    }

    func testDefaultSettingsAreNotStored() {
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnWidthMode(.fill, for: .item)
        config.setRundownColumnWidthMode(.fixed, for: .item)
        XCTAssertTrue(config.rundownColumnWidthModes.isEmpty)

        config.setRundownColumnOrder([.leader, .item])
        XCTAssertNotNil(config.rundownColumnOrder)
        config.setRundownColumnOrder(PCORundownColumnWidthKey.defaultOrder)
        XCTAssertNil(config.rundownColumnOrder)

        config.setRundownColumnWidth(300, for: .itemDescription)
        XCTAssertEqual(config.rundownExtraColumnWidths["itemDescription"], 300)
        config.setRundownColumnWidth(CGFloat(PCORundownColumnWidthKey.itemDescription.defaultWidth), for: .itemDescription)
        XCTAssertTrue(config.rundownExtraColumnWidths.isEmpty)
    }

    func testWrapOnlyAppliesToTextColumns() {
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnWraps(true, for: .key)
        config.setRundownColumnWraps(true, for: .notes)
        XCTAssertFalse(config.rundownColumnWraps(.key))
        XCTAssertTrue(config.rundownColumnWraps(.notes))
        config.setRundownColumnWraps(false, for: .notes)
        XCTAssertFalse(config.rundownColumnWraps(.notes))
        XCTAssertTrue(config.rundownWrappedColumns.filter { $0 == "notes" }.isEmpty)
    }

    func testExtraColumnsShowAndHide() {
        var config = PCOModuleConfig.rundownDefault()
        config.setRundownColumnShown(true, for: .author)
        config.setRundownColumnShown(true, for: .author)
        XCTAssertEqual(config.rundownShownExtraColumns, ["author"])
        config.setRundownColumnShown(false, for: .author)
        XCTAssertFalse(config.isRundownColumnShown(.author))
        XCTAssertTrue(config.isRundownColumnShown(.item))
    }

    func testMinimumScaleIsClamped() {
        XCTAssertEqual(PCOModuleConfig.clampedRundownMinimumScale(0.1), 0.3, accuracy: 0.0001)
        XCTAssertEqual(PCOModuleConfig.clampedRundownMinimumScale(4), 1, accuracy: 0.0001)
        XCTAssertEqual(PCOModuleConfig.clampedRundownMinimumScale(.nan), 0.55, accuracy: 0.0001)
        XCTAssertEqual(PCOModuleConfig.clampedRundownMinimumScale(0.45), 0.45, accuracy: 0.0001)
    }

    // MARK: - Column order

    func testNormalizedOrderDropsUnknownsAndRepeatsAndAddsMissing() {
        let order = PCORundownColumnLayout.normalizedOrder(["length", "bogus", "item", "length"])
        XCTAssertEqual(Array(order.prefix(2)), [.length, .item])
        XCTAssertEqual(Set(order), Set(PCORundownColumnWidthKey.allCases))
        XCTAssertEqual(order.count, PCORundownColumnWidthKey.allCases.count)
        XCTAssertEqual(PCORundownColumnLayout.normalizedOrder(nil), PCORundownColumnWidthKey.defaultOrder)
    }

    func testDefaultOrderListsEveryColumnOnce() {
        XCTAssertEqual(Set(PCORundownColumnWidthKey.defaultOrder), Set(PCORundownColumnWidthKey.allCases))
        XCTAssertEqual(PCORundownColumnWidthKey.defaultOrder.count, PCORundownColumnWidthKey.allCases.count)
    }

    func testDroppingTakesTheTargetsPlace() {
        let order: [PCORundownColumnWidthKey] = [.time, .item, .leader, .key]
        // Dragged down: lands after the target.
        XCTAssertEqual(PCORundownColumnLayout.dropping(.time, onto: .leader, in: order), [.item, .leader, .time, .key])
        // Dragged up: lands before the target.
        XCTAssertEqual(PCORundownColumnLayout.dropping(.key, onto: .item, in: order), [.time, .key, .item, .leader])
        // Onto the last column.
        XCTAssertEqual(PCORundownColumnLayout.dropping(.time, onto: .key, in: order), [.item, .leader, .key, .time])
        // Onto itself.
        XCTAssertEqual(PCORundownColumnLayout.dropping(.item, onto: .item, in: order), order)
    }

    func testShiftingMovesOnePlaceAndStopsAtTheEnds() {
        let order: [PCORundownColumnWidthKey] = [.time, .item, .leader]
        XCTAssertEqual(PCORundownColumnLayout.shifting(.item, by: -1, in: order), [.item, .time, .leader])
        XCTAssertEqual(PCORundownColumnLayout.shifting(.item, by: 1, in: order), [.time, .leader, .item])
        XCTAssertEqual(PCORundownColumnLayout.shifting(.time, by: -1, in: order), order)
        XCTAssertEqual(PCORundownColumnLayout.shifting(.leader, by: 1, in: order), order)
        XCTAssertEqual(PCORundownColumnLayout.shifting(.key, by: 1, in: order), order)
    }

    // MARK: - Widths

    func testAutoWidthFitsContentWithinLimits() {
        let padding = PCORundownColumnResize.autoFitPadding
        XCTAssertEqual(PCORundownColumnLayout.autoWidth(contentWidths: [20, 37.2], column: .key),
                       max((37.2 + padding).rounded(.up), PCORundownColumnWidthKey.key.hardMinWidth))
        XCTAssertEqual(PCORundownColumnLayout.autoWidth(contentWidths: [], column: .key),
                       PCORundownColumnWidthKey.key.hardMinWidth)
        XCTAssertEqual(PCORundownColumnLayout.autoWidth(contentWidths: [5000], column: .item),
                       PCORundownColumnWidthKey.item.maxWidth)
    }

    func testWithoutFillSpareRoomStaysEmpty() {
        let preferred: [PCORundownColumnWidthKey: CGFloat] = [.item: 300, .key: 50]
        let widths = PCORundownColumnLayout.resolveWidths(
            available: 600,
            drawnCounts: [.item: 1, .key: 1],
            preferred: preferred,
            minimums: [.item: 200, .key: 40],
            hardMinimums: [.item: 100, .key: 30]
        )
        XCTAssertEqual(widths, preferred)
    }

    func testFillColumnsShareSpareRoomPerDrawnColumn() {
        let widths = PCORundownColumnLayout.resolveWidths(
            available: 700,
            drawnCounts: [.item: 1, .key: 1, .time: 2],
            preferred: [.item: 300, .key: 50, .time: 50],
            minimums: [.item: 200, .key: 40, .time: 40],
            hardMinimums: [.item: 100, .key: 30, .time: 30],
            fill: [.item, .time]
        )
        // 700 - 450 = 250 spare, split three ways (Item once, two time columns).
        XCTAssertEqual(widths[.item]!, 300 + 250 / 3, accuracy: 0.001)
        XCTAssertEqual(widths[.time]!, 50 + 250 / 3, accuracy: 0.001)
        XCTAssertEqual(widths[.key], 50)
    }

    func testNarrowTileCompressesTowardMinimums() {
        let widths = PCORundownColumnLayout.resolveWidths(
            available: 300,
            drawnCounts: [.item: 1, .key: 1],
            preferred: [.item: 300, .key: 50],
            minimums: [.item: 200, .key: 40],
            hardMinimums: [.item: 100, .key: 30],
            fill: [.item]
        )
        let total = widths[.item]! + widths[.key]!
        XCTAssertEqual(total, 300, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(widths[.item]!, 200)
        XCTAssertGreaterThanOrEqual(widths[.key]!, 40)
    }

    // MARK: - Rows

    private func row(_ id: String, header: Bool = false, notes: String = "", description: String = "",
                     categories: [String: [String]] = [:], leaders: [PCOItemLeaders.Leader] = [],
                     author: String = "", meter: String = "") -> PCORundownRow {
        PCORundownRow(
            id: id, order: nil, title: id, keyText: "G", type: header ? "header" : "item",
            lengthText: "3:00", arrangementText: "", bpmText: "", ccliText: "", sequenceText: "",
            notesText: notes, noteTextsByCategory: categories, timeTextsByLabel: [:], isHeader: header,
            leaders: leaders, descriptionText: description, authorText: author, meterText: meter
        )
    }

    func testStartAtCurrentItemKeepsItsSectionHeader() {
        let rows = [row("h1", header: true), row("a"), row("h2", header: true), row("b"), row("c")]
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: "b", showsSectionHeaders: true).map(\.id),
                       ["h2", "b", "c"])
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: "c", showsSectionHeaders: true).map(\.id),
                       ["c"])
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: "b", showsSectionHeaders: false).map(\.id),
                       ["b", "c"])
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: "gone", showsSectionHeaders: true).map(\.id),
                       rows.map(\.id))
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: nil, showsSectionHeaders: false).map(\.id),
                       ["a", "b", "c"])
        // A header id isn't an item to start at.
        XCTAssertEqual(PCORundownRowWindow.visibleRows(rows, startingAt: "h2", showsSectionHeaders: true).count, 5)
    }

    func testDividersSitBetweenItemRowsOnly() {
        let rows = [row("h1", header: true), row("a"), row("b"), row("h2", header: true), row("c")]
        XCTAssertEqual(PCORundownRowWindow.rowIDsWithDivider(rows), ["a"])
    }

    func testScrollAnchorIsTheRowBeforeTheCurrentItem() {
        let rows = [row("a"), row("h", header: true), row("b")]
        XCTAssertEqual(PCORundownRowWindow.scrollAnchorID(for: "b", in: rows), "h")
        XCTAssertEqual(PCORundownRowWindow.scrollAnchorID(for: "a", in: rows), "a")
        XCTAssertNil(PCORundownRowWindow.scrollAnchorID(for: "gone", in: rows))
        XCTAssertNil(PCORundownRowWindow.scrollAnchorID(for: nil, in: rows))
    }

    func testDescriptionColumnTakesTheDescriptionOutOfNotes() {
        let item = row("a", notes: "Lights down", description: "Lights down",
                       categories: ["General": ["Lights down", "Hold for applause"], "Audio": ["Mic 4"]])
        XCTAssertEqual(item.filteredNotesText(visibleCategories: nil),
                       "Lights down • Hold for applause • Audio: Mic 4")
        XCTAssertEqual(item.filteredNotesText(visibleCategories: nil, excludingDescription: true),
                       "Hold for applause • Audio: Mic 4")

        let onlyDescription = row("b", notes: "Lights down", description: "Lights down")
        XCTAssertEqual(onlyDescription.filteredNotesText(visibleCategories: nil), "Lights down")
        XCTAssertEqual(onlyDescription.filteredNotesText(visibleCategories: nil, excludingDescription: true), "")
    }

    func testRowsSavedBeforeExtraColumnsDecode() throws {
        let item = row("a", description: "Intro", author: "John Rutter", meter: "6/8")
        let data = try JSONEncoder().encode(item)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(try JSONDecoder().decode(PCORundownRow.self, from: data).authorText, "John Rutter")

        for key in ["descriptionText", "authorText", "meterText"] { object.removeValue(forKey: key) }
        object["meterText"] = 4
        let legacy = try JSONDecoder().decode(PCORundownRow.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.descriptionText, "")
        XCTAssertEqual(legacy.authorText, "")
        XCTAssertEqual(legacy.meterText, "")
        XCTAssertEqual(legacy.title, "a")
    }

    // MARK: - Narrow tiles

    func testExtraColumnsMoveUnderTheTitleWithTheOtherDetails() {
        let stacked = PCORundownFit(step: .stackDetails)
        for column in [PCORundownColumnWidthKey.itemDescription, .people, .author, .meter] {
            XCTAssertTrue(PCORundownFit.full.keepsColumn(column), "\(column)")
            XCTAssertFalse(stacked.keepsColumn(column), "\(column)")
        }

        var config = PCOModuleConfig.rundownDefault()
        config.showRundownKeyColumn = false
        config.showRundownLengthColumn = false
        config.setRundownColumnShown(true, for: .itemDescription)
        config.setRundownColumnShown(true, for: .people)
        config.setRundownColumnShown(true, for: .meter)
        let item = row("a", description: "Intro", leaders: [.init(name: "Dana Reyes", role: "Vocals")],
                       author: "John Rutter", meter: "6/8")
        XCTAssertEqual(
            item.stackedDetails(fit: stacked, config: config, serviceTimeLabels: [], notesText: ""),
            ["Intro", "Dana Reyes (Vocals)", "6/8"]
        )
        XCTAssertEqual(item.stackedDetails(fit: .full, config: config, serviceTimeLabels: [], notesText: ""), [])
    }

    // MARK: - People

    func testPeopleTextShowsPositions() {
        let leaders: [PCOItemLeaders.Leader] = [
            .init(name: "Dana Reyes", role: "Worship Leader / Vocals"),
            .init(name: "Jordan Hale"),
            .init(name: "Host", isUnfilledPosition: true, role: "Host"),
            .init(name: "Pat", role: "pat")
        ]
        XCTAssertEqual(PCOItemLeaders.Leader.peopleText(for: leaders),
                       "Dana Reyes (Worship Leader / Vocals), Jordan Hale, Host, Pat")
    }

    func testLeadersSavedWithoutRolesDecode() throws {
        let legacy = Data(#"{"name":"Dana Reyes","photoURL":null}"#.utf8)
        let leader = try JSONDecoder().decode(PCOItemLeaders.Leader.self, from: legacy)
        XCTAssertNil(leader.role)
        XCTAssertEqual(leader.name, "Dana Reyes")

        let withRole = PCOItemLeaders.Leader(name: "Dana Reyes", role: "Vocals")
        XCTAssertEqual(try JSONDecoder().decode(PCOItemLeaders.Leader.self, from: JSONEncoder().encode(withRole)), withRole)
    }

    // MARK: - Shrink with wrapping

    func testShrinkLockOnlyShrinksUntilTheTileChanges() {
        let lock = PCORundownShrinkLock()
        let context = PCORundownShrinkLock.Context(availableWidth: 600, availableHeight: 400, minimumScale: 0.55, contentKey: 1)
        XCTAssertEqual(lock.scale(target: 0.8, context: context), 0.8)
        XCTAssertEqual(lock.scale(target: 0.7, context: context), 0.7)
        // Shrinking unwrapped a line and the content now "fits" bigger: stay put.
        XCTAssertEqual(lock.scale(target: 0.9, context: context), 0.7)

        var taller = context
        taller.availableHeight = 800
        XCTAssertEqual(lock.scale(target: 0.9, context: taller), 0.9)

        var newRows = taller
        newRows.contentKey = 2
        XCTAssertEqual(lock.scale(target: 1, context: newRows), 1)
    }
}
