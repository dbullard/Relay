import XCTest
@testable import Relay

final class TileOverviewModulesTests: XCTestCase {

    private func tile(_ modules: [DashboardModuleModel], size: CGSize? = nil) -> DashboardTileModel {
        DashboardTileModel(name: "Tile", kind: .empty, modules: modules, offset: .zero, size: size)
    }

    func testRowsFollowModuleOrderWithTitlesAndSymbols() {
        let time = DashboardModuleModel(kind: .time, order: 2)
        let shure = DashboardModuleModel(kind: .shureWireless, order: 0)
        let separator = DashboardModuleModel(kind: .separator(SeparatorModuleModel()), order: 1)
        let t = tile([time, shure, separator])

        let rows = TileOverviewModules.rows(for: t)
        XCTAssertEqual(rows.map(\.id), [shure.id, separator.id, time.id])
        XCTAssertEqual(rows.map(\.title), ["Shure Wireless", "Separator", "Time"])
        XCTAssertEqual(rows.map(\.systemImage), ["dot.radiowaves.left.and.right", "line.horizontal.3", "clock"])
        XCTAssertTrue(rows.allSatisfy { $0.tileID == t.id })
        XCTAssertTrue(rows.allSatisfy { $0.detail == nil })
    }

    func testDetailsSayWhatTheModuleShows() throws {
        let person = DashboardModuleModel(kind: .person(PersonTileModel(name: " Alex Doe ", role: "", initials: "AD")), order: 0)
        let unnamed = DashboardModuleModel(kind: .person(PersonTileModel(name: "", role: "", initials: "")), order: 1)

        let headed = DashboardModuleModel(kind: .text(TextModuleModel(header: "Run Sheet", content: AttributedString("Body"))), order: 2)
        let plain = DashboardModuleModel(kind: .text(TextModuleModel(header: "  ", content: AttributedString("First line\nSecond"))), order: 3)

        var page = WebpageModuleModel()
        page.urlString = "https://example.com/stream?x=1"
        let webpage = DashboardModuleModel(kind: .webpage(page), order: 4)
        let blankPage = DashboardModuleModel(kind: .webpage(WebpageModuleModel()), order: 5)

        var image = ImageModuleModel()
        image.displayName = "Logo.png"
        let imageModule = DashboardModuleModel(kind: .image(image), order: 6)

        let rows = TileOverviewModules.rows(for: tile([person, unnamed, headed, plain, webpage, blankPage, imageModule]))
        XCTAssertEqual(rows.map(\.detail), ["Alex Doe", nil, "Run Sheet", "First line", "example.com", nil, "Logo.png"])
    }

    func testButtonDetailListsButtonTitles() throws {
        var model = ButtonModuleModel()
        var first = try XCTUnwrap(model.buttons.first)
        first.title = "Start"
        var second = first
        second.id = UUID()
        second.title = "  "
        var third = first
        third.id = UUID()
        third.title = "Stop"
        model.buttons = [first, second, third]

        let rows = TileOverviewModules.rows(for: tile([DashboardModuleModel(kind: .button(model), order: 0)]))
        XCTAssertEqual(rows.first?.detail, "Start, Stop")
    }

    func testLongTextFirstLineIsShortened() {
        let long = String(repeating: "a", count: 80)
        let module = DashboardModuleModel(kind: .text(TextModuleModel(header: nil, content: AttributedString(long))), order: 0)
        let detail = TileOverviewModules.rows(for: tile([module])).first?.detail
        XCTAssertEqual(detail, String(repeating: "a", count: 60) + "…")
    }

    func testTileWithoutModulesHasNoRows() {
        XCTAssertTrue(TileOverviewModules.rows(for: tile([])).isEmpty)
        let noModules = DashboardTileModel(name: "Empty", kind: .empty, modules: nil, offset: .zero)
        XCTAssertTrue(TileOverviewModules.rows(for: noModules).isEmpty)
    }

    func testSearchMatchesModuleKindsAndDetails() {
        var page = WebpageModuleModel()
        page.urlString = "https://example.com"
        let t = tile([
            DashboardModuleModel(kind: .webpage(page), order: 0),
            DashboardModuleModel(kind: .dbReader(DbReaderModuleModel()), order: 1),
        ])
        XCTAssertTrue(TileOverviewModules.matches(t, query: "EXAMPLE"))
        XCTAssertTrue(TileOverviewModules.matches(t, query: "spl meter"))
        XCTAssertTrue(TileOverviewModules.matches(t, query: "  "))
        XCTAssertFalse(TileOverviewModules.matches(t, query: "shure"))
    }

    func testSummaryStillNamesTheFirstThreeModules() {
        let modules = [
            DashboardModuleModel(kind: .person(PersonTileModel(name: "Sam", role: "", initials: "S")), order: 0),
            DashboardModuleModel(kind: .shureWireless, order: 1),
            DashboardModuleModel(kind: .time, order: 2),
            DashboardModuleModel(kind: .timecode, order: 3),
        ]
        let t = tile(modules, size: CGSize(width: 520, height: 300))
        let tab = DashboardTab(name: "Tab", tiles: [t])
        XCTAssertEqual(tileSummaryStatic(for: t, in: tab), "Person: Sam, Shure Wireless, Time · 520×300 pt")
    }
}
