import XCTest
@testable import Relay

/// How the command palette groups its rows into sections and narrows them to one.
final class CommandPaletteLayoutTests: XCTestCase {
    private typealias Section = CommandPaletteItem.Section

    private func item(_ id: String, _ title: String, _ section: Section, subtitle: String? = nil) -> CommandPaletteItem {
        CommandPaletteItem(id: id, title: title, section: section, systemImage: "circle", subtitle: subtitle) {}
    }

    /// Two commands, then 12 tiles called "Time", then a variable.
    private var items: [CommandPaletteItem] {
        [item("cmd.select", "Select All", .commands), item("cmd.canvas", "Canvas Size…", .commands)]
            + (1...12).map { item("tile.\($0)", "T1-\($0)", .tiles, subtitle: "Time · Tab 1") }
            + [item("variable:clock_local_time", "clock_local_time", .variables)]
    }

    private func describe(_ rows: [CommandPaletteRow]) -> [String] {
        rows.map { row in
            switch row.content {
            case .item(let item): return "\(row.section.rawValue): \(item.title)"
            case .showAll(let total): return "\(row.section.rawValue): show all \(total)"
            }
        }
    }

    func testLongSectionIsCutShortSoOthersStayInSight() {
        let rows = CommandPaletteLayout.layout(items: items, recentIDs: [], query: "time", scope: nil).rows
        XCTAssertEqual(describe(rows), [
            "Tiles: T1-1", "Tiles: T1-2", "Tiles: T1-3", "Tiles: T1-4", "Tiles: T1-5",
            "Tiles: show all 12",
            "Variables: clock_local_time",
        ])
    }

    func testSearchCountsMatchesPerSection() {
        let counts = CommandPaletteLayout.layout(items: items, recentIDs: [], query: "time", scope: nil).matchCounts
        XCTAssertEqual(counts, [.tiles: 12, .variables: 1])
    }

    func testEmptySearchListsRecentsThenSectionsWithoutVariables() {
        let rows = CommandPaletteLayout.layout(items: items, recentIDs: ["cmd.canvas"], query: "", scope: nil).rows
        XCTAssertEqual(describe(rows).first, "Recent: Canvas Size…")
        XCTAssertFalse(rows.contains { $0.section == .variables })
        XCTAssertEqual(describe(rows).last, "Tiles: show all 12")
    }

    func testOneSectionShowsAllOfItsRows() {
        let rows = CommandPaletteLayout.layout(items: items, recentIDs: ["cmd.canvas"], query: "", scope: .tiles).rows
        XCTAssertEqual(rows.count, 12)
        XCTAssertTrue(rows.allSatisfy { $0.section == .tiles && $0.item != nil })
    }

    func testVariablesSectionListsThemWithNothingTyped() {
        let rows = CommandPaletteLayout.layout(items: items, recentIDs: [], query: "", scope: .variables).rows
        XCTAssertEqual(describe(rows), ["Variables: clock_local_time"])
    }

    func testScopesAreTheSectionsWithItemsInDisplayOrder() {
        let shuffled = [items[14], items[3], items[0]]
        XCTAssertEqual(CommandPaletteLayout.scopes(for: shuffled), [.commands, .tiles, .variables])
    }
}
