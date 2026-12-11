import XCTest
import SwiftUI
@testable import Relay

/// Follow-ups to tile names and the shortcut pass: the in-place editor lines up with the
/// name it edits, a name typed in the inspector survives a tab switch, and a dashboard
/// with automation but no tiles isn't treated as blank (so closing it asks to save).
final class TileNamesFollowUpTests: XCTestCase {
    // MARK: - In-place editor alignment

    /// The header and the in-place editor read one mapping, so the text doesn't jump
    /// sideways when a double-click turns the name into a field.
    func test_nameAlignment_mapsEachChoice() {
        XCTAssertEqual(TileTitleHeader.frameAlignment(for: .leading), .leading)
        XCTAssertEqual(TileTitleHeader.frameAlignment(for: .center), .center)
        XCTAssertEqual(TileTitleHeader.frameAlignment(for: .trailing), .trailing)
        XCTAssertEqual(TileTitleHeader.textAlignment(for: .leading), .leading)
        XCTAssertEqual(TileTitleHeader.textAlignment(for: .center), .center)
        XCTAssertEqual(TileTitleHeader.textAlignment(for: .trailing), .trailing)
    }

    // MARK: - Rename after a tab switch

    /// The inspector commits a typed name when it goes away, which on a tab switch is
    /// after the other tab is selected: the rename must find the tile's own tab.
    func test_tileTab_isFoundWhenAnotherTabIsSelected() {
        let tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        let first = DashboardTab(name: "First", tiles: [tile])
        let second = DashboardTab(name: "Second", tiles: [])

        XCTAssertEqual(
            DashboardTabIdentityMutation.tabID(containingTile: tile.id, preferring: second.id, in: [first, second]),
            first.id
        )
    }

    /// A tile id found in the selected tab is that tab's, even if another tab has it too.
    func test_tileTab_prefersTheSelectedTab() {
        let tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        let first = DashboardTab(name: "First", tiles: [tile])
        let second = DashboardTab(name: "Second", tiles: [tile])

        XCTAssertEqual(
            DashboardTabIdentityMutation.tabID(containingTile: tile.id, preferring: second.id, in: [first, second]),
            second.id
        )
        XCTAssertNil(DashboardTabIdentityMutation.tabID(containingTile: UUID(), preferring: first.id, in: [first, second]))
    }

    // MARK: - Blank dashboard

    private func emptyTileTab() -> DashboardTab {
        DashboardTab(name: "Tab 1", tiles: [DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)])
    }

    private func graphWithANode() -> DashboardGraph {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(groupKey: "moduleGroup.appState")]
        return graph
    }

    func test_blank_oneTabOfEmptyTilesAndNoAutomation() {
        XCTAssertTrue(DashboardBlankDocument.isBlank(hasAssociatedFile: false, tabs: [emptyTileTab()], universalGraph: nil))
        XCTAssertTrue(DashboardBlankDocument.isBlank(hasAssociatedFile: false, tabs: [emptyTileTab()], universalGraph: DashboardGraph()))
    }

    /// Automation nodes are work too: quitting or closing must ask to save them.
    func test_notBlank_withAutomationNodes() {
        XCTAssertFalse(DashboardBlankDocument.isBlank(hasAssociatedFile: false, tabs: [emptyTileTab()], universalGraph: graphWithANode()))

        var tab = emptyTileTab()
        tab.graph = graphWithANode()
        XCTAssertFalse(DashboardBlankDocument.isBlank(hasAssociatedFile: false, tabs: [tab], universalGraph: nil))
    }

    func test_notBlank_withAFileTabsOrContent() {
        XCTAssertFalse(DashboardBlankDocument.isBlank(hasAssociatedFile: true, tabs: [emptyTileTab()], universalGraph: nil))
        XCTAssertFalse(DashboardBlankDocument.isBlank(hasAssociatedFile: false, tabs: [emptyTileTab(), emptyTileTab()], universalGraph: nil))

        let tile = DashboardTileModel(id: UUID(), kind: .time, offset: .zero)
        XCTAssertFalse(DashboardBlankDocument.isBlank(
            hasAssociatedFile: false,
            tabs: [DashboardTab(name: "Tab 1", tiles: [tile])],
            universalGraph: nil
        ))
    }
}
