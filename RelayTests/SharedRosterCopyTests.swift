import XCTest
@testable import Relay

/// A Roster Team Assignments tile on a shared tab shows the same people everywhere (finding T4).
@MainActor
final class SharedRosterCopyTests: XCTestCase {
    private let host = "FOH", joined = "BOH"
    private let nameColumn = DashboardRosterColumn(title: "Name")

    private func roster(_ title: String, _ people: [String], id: UUID = UUID(), kind: DashboardRosterKind = .people) -> DashboardRoster {
        DashboardRoster(id: id, name: title, kind: kind, columns: [nameColumn],
                        rows: people.map { DashboardRosterRow(values: [nameColumn.id.uuidString: $0]) })
    }

    private func tab(_ selection: UUID?, isHost: Bool, group: String? = "GROUP", copy: SharedRosterCopy? = nil, id: UUID = UUID()) -> DashboardTab {
        var module = DashboardModuleModel(kind: .rosterTeamAssignments, order: 0, id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)
        module.rosterTeamAssignmentsConfig = RosterTeamAssignmentsConfig(selectedRosterID: selection)
        module.rosterTeamAssignmentsConfig?.rosterCopy = copy
        var tab = DashboardTab(name: "Stage", tiles: [DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)])
        tab.id = id
        tab.syncGroupID = group
        tab.syncIsOwner = isHost
        return tab
    }

    private func config(_ tab: DashboardTab) -> RosterTeamAssignmentsConfig { tab.tiles[0].modules![0].rosterTeamAssignmentsConfig! }
    private func copy(_ tab: DashboardTab) -> SharedRosterCopy? { config(tab).rosterCopy }

    private func refresh(_ tab: DashboardTab, was previous: DashboardTab? = nil, rosters: [DashboardRoster], on device: String) -> DashboardTab {
        SharedRosterCopy.refreshed(in: [tab], previous: [previous ?? tab], rosters: rosters, thisDeviceID: device)[0]
    }

    private func shown(_ tab: DashboardTab, rosters: [DashboardRoster]) -> String? {
        RosterTeamAssignmentsResolver.resolveRoster(config: config(tab), tab: tab, sharedRosters: rosters)?.name
    }

    // MARK: Which people a tile shows

    func testAJoinedComputerShowsTheHostsPeople() {
        let band = roster("Band", ["Ann"]), kids = roster("Kids", ["Zoe"])
        for selection in [band.id, nil] {
            let sent = refresh(tab(selection, isHost: true), rosters: [band], on: host)
            var arrived = sent
            arrived.syncIsOwner = false
            XCTAssertEqual(shown(arrived, rosters: [kids]), "Band")
            XCTAssertEqual(shown(arrived, rosters: []), "Band")
        }
    }

    func testARosterThatIsGoneIsNeverSwappedForAnother() {
        let kids = roster("Kids", ["Zoe"])
        XCTAssertNil(shown(tab(UUID(), isHost: false), rosters: [kids]))
        XCTAssertNil(shown(tab(UUID(), isHost: false, group: nil), rosters: [kids]))
        XCTAssertEqual(shown(tab(nil, isHost: false, group: nil), rosters: [kids]), "Kids", "The default is still the first")
    }

    func testTheMissingRosterNoteFitsViewAndEdit() {
        XCTAssertEqual(RosterTeamAssignmentsModuleView.missingRosterHint(isViewOnly: false),
                       "Choose another in the tile’s settings.")
        XCTAssertEqual(RosterTeamAssignmentsModuleView.missingRosterHint(isViewOnly: true),
                       "Switch this tab to Edit, then choose another in the tile’s settings.", "Settings can't be opened in View")
    }

    func testLeavingTheTabKeepsItsPeople() {
        let band = roster("Band", ["Ann"]), kids = roster("Kids", ["Zoe"])
        for selection in [band.id, nil] {
            var arrived = refresh(tab(selection, isHost: true), rosters: [band], on: host)
            arrived.syncIsOwner = false
            XCTAssertEqual(shown(arrived.leavingSyncGroup(), rosters: [kids]), "Band")
        }
    }

    // MARK: Keeping the copy current

    func testTheHostsRosterEditsTravel() {
        let band = roster("Band", ["Ann"])
        let shared = refresh(tab(band.id, isHost: true), rosters: [band], on: host)
        let edited = roster("Band", ["Ann", "Bob"], id: band.id)
        XCTAssertEqual(copy(refresh(shared, rosters: [edited], on: host))?.roster, edited)
    }

    func testAJoinedComputerWithTheSameRosterLeavesTheHostsCopyAlone() {
        let band = roster("Band", ["Ann"]), older = roster("Band", ["Old"], id: band.id)
        var arrived = refresh(tab(band.id, isHost: true), rosters: [band], on: host)
        arrived.syncIsOwner = false
        XCTAssertEqual(refresh(arrived, rosters: [older], on: joined), arrived)
        // From a Relay that sends no copy: not an edit made here either.
        let plain = tab(band.id, isHost: false)
        XCTAssertEqual(refresh(plain, rosters: [older], on: joined), plain)
    }

    func testARosterChosenOnAJoinedComputerTravels() {
        let band = roster("Band", ["Ann"]), kids = roster("Kids", ["Zoe"])
        let id = UUID()
        let before = tab(band.id, isHost: false, copy: SharedRosterCopy(selection: band.id, roster: band, madeBy: host), id: id)
        let chosen = tab(kids.id, isHost: false, copy: copy(before), id: id)
        let sent = refresh(chosen, was: before, rosters: [kids], on: joined)
        XCTAssertEqual(copy(sent), SharedRosterCopy(selection: kids.id, roster: kids, madeBy: joined))

        // The host doesn't have it: it shows the copy, and the joined computer keeps it current.
        var atHost = sent
        atHost.syncIsOwner = true
        atHost = refresh(atHost, rosters: [band], on: host)
        XCTAssertEqual(shown(atHost, rosters: [band]), "Kids")
        let edited = roster("Kids", ["Zoe", "Max"], id: kids.id)
        XCTAssertEqual(copy(refresh(sent, rosters: [edited], on: joined))?.roster, edited)
    }

    func testAFirstChoiceOnAJoinedComputerTravels() {
        let kids = roster("Kids", ["Zoe"]), id = UUID()
        let sent = refresh(tab(kids.id, isHost: false, id: id), was: tab(nil, isHost: false, id: id), rosters: [kids], on: joined)
        XCTAssertEqual(copy(sent)?.roster, kids)
    }

    func testATabThatIsntSharedCarriesNoCopy() {
        let band = roster("Band", ["Ann"])
        let plain = tab(band.id, isHost: false, group: nil)
        XCTAssertEqual(refresh(plain, rosters: [band], on: host), plain)
    }

    /// Both computers changing while apart asks a person which to keep. A roster copy brought up
    /// to date isn't such a change.
    func testRefreshingACopyIsntAnEditByAPerson() {
        let band = roster("Band", ["Ann"])
        let plain = tab(band.id, isHost: true)
        let shared = refresh(plain, rosters: [band], on: host)
        XCTAssertNotEqual(shared.syncContentHash(), plain.syncContentHash(), "It still has to be sent")
        XCTAssertEqual(shared.syncEditHash(), plain.syncEditHash())
    }

    func testACopySurvivesSavingAndOlderFilesOpen() throws {
        let band = roster("Band", ["Ann"])
        let shared = refresh(tab(band.id, isHost: true), rosters: [band], on: host)
        let opened = try JSONDecoder().decode(DashboardTab.self, from: JSONEncoder().encode(shared))
        XCTAssertEqual(copy(opened)?.roster, band)
    }
}
