import XCTest
@testable import Relay

/// Two people editing one synced tab at the same moment (finding E3).
final class SyncedTabMergeTests: XCTestCase {

    private let clock = UUID(), title = UUID(), notes = UUID()

    private func tile(_ id: UUID, _ name: String, x: CGFloat = 0) -> DashboardTileModel {
        DashboardTileModel(id: id, name: name, kind: .empty, modules: nil, offset: CGSize(width: x, height: 0))
    }

    private var shared: DashboardTab!

    override func setUp() {
        super.setUp()
        shared = DashboardTab(name: "Stage", tiles: [tile(clock, "Clock"), tile(title, "Title"), tile(notes, "Notes")])
        shared.syncGroupID = "GROUP"
        shared.syncEditStamps = ["FOH": 100, "BOH": 100]
    }

    /// The version both computers had: one tab (one id), three tiles, edited once on each.
    private func base() -> DashboardTab { shared }

    private func edited(_ tab: DashboardTab, by device: String, at stamp: Int, _ change: (inout DashboardTab) -> Void) -> DashboardTab {
        var tab = tab
        change(&tab)
        tab.syncEditStamps[device] = stamp
        tab.syncLastEditedByDeviceID = device
        return tab
    }

    private func move(_ id: UUID, to x: CGFloat) -> (inout DashboardTab) -> Void {
        { tab in
            let i = tab.tiles.firstIndex { $0.id == id }!
            tab.tiles[i].offset = CGSize(width: x, height: 0)
        }
    }

    private func rename(_ id: UUID, _ name: String) -> (inout DashboardTab) -> Void {
        { tab in
            let i = tab.tiles.firstIndex { $0.id == id }!
            tab.tiles[i].name = name
        }
    }

    // MARK: Whether anything would be lost

    func testAnEditMissingFromTheIncomingCopyIsNoticed() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        XCTAssertTrue(SyncedTabMerge.hasOwnWork(mine, missingFrom: theirs, thisDeviceID: "BOH"))
    }

    func testACopyThatHasMyEditLosesNothing() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(mine, by: "FOH", at: 210, rename(title, "Welcome"))
        XCTAssertFalse(SyncedTabMerge.hasOwnWork(mine, missingFrom: theirs, thisDeviceID: "BOH"))
    }

    func testOlderRelaysWithoutEditTimesAreLeftAsTheyWere() {
        var mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        var theirs = base()
        theirs.syncEditStamps = [:]
        XCTAssertFalse(SyncedTabMerge.hasOwnWork(mine, missingFrom: theirs, thisDeviceID: "BOH"))
        mine.syncEditStamps = [:]
        XCTAssertFalse(SyncedTabMerge.hasOwnWork(mine, missingFrom: base(), thisDeviceID: "BOH"))
    }

    // MARK: Combining

    func testChangesToDifferentTilesAreBothKept() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles.map(\.name), ["Clock", "Welcome", "Notes"])
        XCTAssertEqual(result.tab.tiles[0].offset.width, 50)
        XCTAssertTrue(result.replaced.isEmpty)
        XCTAssertTrue(result.keptLocalWork)
        XCTAssertEqual(result.tab.syncEditStamps, ["FOH": 210, "BOH": 200], "It holds both edits")
    }

    func testTheSameTileChangedOnBothTakesTheIncomingVersion() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, move(clock, to: 90))
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles[0].offset.width, 90)
        XCTAssertEqual(result.replaced.tileIDs, [clock])
        XCTAssertFalse(result.replaced.tabSettings)
        XCTAssertFalse(result.keptLocalWork)
    }

    func testTheSameChangeOnBothIsNoConflict() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, move(clock, to: 50))
        XCTAssertTrue(SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs).replaced.isEmpty)
    }

    func testNewTilesFromBothSidesAreKept() {
        let mineNew = UUID(), theirsNew = UUID()
        let mine = edited(base(), by: "BOH", at: 200) { $0.tiles.append(self.tile(mineNew, "Mine")) }
        let theirs = edited(base(), by: "FOH", at: 210) { $0.tiles.append(self.tile(theirsNew, "Theirs")) }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles.map(\.name), ["Clock", "Title", "Notes", "Theirs", "Mine"])
        XCTAssertTrue(result.replaced.isEmpty)
    }

    func testRemovalsFromEitherSideStay() {
        let mine = edited(base(), by: "BOH", at: 200) { $0.tiles.removeAll { $0.id == self.notes } }
        let theirs = edited(base(), by: "FOH", at: 210) { $0.tiles.removeAll { $0.id == self.clock } }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles.map(\.name), ["Title"])
        XCTAssertTrue(result.replaced.isEmpty)
    }

    func testATileRemovedThereWhileChangedHereIsReported() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210) { $0.tiles.removeAll { $0.id == self.clock } }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles.map(\.name), ["Title", "Notes"])
        XCTAssertEqual(result.replaced.tileIDs, [clock])
    }

    func testATabSettingChangedHereIsKept() {
        let mine = edited(base(), by: "BOH", at: 200) { $0.name = "Main Stage" }
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.name, "Main Stage")
        XCTAssertEqual(result.tab.tiles[1].name, "Welcome")
        XCTAssertTrue(result.replaced.isEmpty)
    }

    func testATabSettingChangedOnBothIsReported() {
        let mine = edited(base(), by: "BOH", at: 200) { $0.name = "Main Stage" }
        let theirs = edited(base(), by: "FOH", at: 210) { $0.name = "Sanctuary" }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.name, "Sanctuary")
        XCTAssertTrue(result.replaced.tabSettings)
    }

    // MARK: The last version both had

    func testTheStartingPointIsTheNewestVersionBothHave() {
        var history = SyncedTabHistory()
        let first = base()
        let sent = edited(first, by: "BOH", at: 150, rename(notes, "Notes 2"))
        history.record(first)
        history.record(sent)
        let mine = edited(sent, by: "BOH", at: 200, move(clock, to: 50))
        history.record(mine)
        // FOH had "sent" (BOH 150), not "mine" (BOH 200).
        let theirs = edited(sent, by: "FOH", at: 210, rename(title, "Welcome"))
        XCTAssertEqual(history.base(local: mine, incoming: theirs)?.syncEditStamps["BOH"], 150)

        // A copy that never had any of these: nothing to start from.
        var stranger = base()
        stranger.syncEditStamps = ["FOH": 90]
        XCTAssertNil(SyncedTabHistory().base(local: mine, incoming: stranger))
    }

    func testTheHistoryKeepsOnlyTheLastFewVersions() {
        var history = SyncedTabHistory()
        for stamp in 1...30 { history.record(edited(base(), by: "BOH", at: 100 + stamp) { _ in }) }
        XCTAssertLessThanOrEqual(history.count(for: "GROUP"), SyncedTabHistory.limit)
    }

    // MARK: Undo

    func testUndoPutsBackMyVersionOfTheReplacedTiles() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210) { tab in
            self.move(self.clock, to: 90)(&tab)
            self.rename(self.title, "Welcome")(&tab)
        }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        let undone = SyncedTabMerge.restoring(result.replaced, from: mine, into: result.tab)
        XCTAssertEqual(undone.tiles[0].offset.width, 50)
        XCTAssertEqual(undone.tiles[1].name, "Welcome", "Their other change stays")
    }

    func testUndoBringsBackARemovedTileAndTheTabName() {
        let mine = edited(base(), by: "BOH", at: 200) { tab in
            tab.name = "Main Stage"
            self.move(self.clock, to: 50)(&tab)
        }
        let theirs = edited(base(), by: "FOH", at: 210) { tab in
            tab.name = "Sanctuary"
            tab.tiles.removeAll { $0.id == self.clock }
        }
        let result = SyncedTabMerge.merge(base: base(), local: mine, incoming: theirs)
        let undone = SyncedTabMerge.restoring(result.replaced, from: mine, into: result.tab)
        XCTAssertEqual(undone.name, "Main Stage")
        XCTAssertEqual(undone.tiles.map(\.name), ["Clock", "Title", "Notes"])
    }

    func testUndoOfAWholeTabPutsBackEverything() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        let undone = SyncedTabMerge.restoring(.wholeTab, from: mine, into: theirs)
        XCTAssertEqual(undone.tiles.map(\.name), ["Clock", "Title", "Notes"])
        XCTAssertEqual(undone.tiles[0].offset.width, 50)
        XCTAssertEqual(undone.syncEditStamps, theirs.syncEditStamps, "Still counts as built on theirs")
    }

    // MARK: Two computers

    /// What the dashboard does with another computer's copy (`applyIncomingSyncedSnapshots`).
    private func receive(_ incoming: DashboardTab, into local: DashboardTab, on device: String,
                         ledger: inout SyncRevisionLedger, history: inout SyncedTabHistory) -> (tab: DashboardTab, sendBack: Bool) {
        let newer = SyncedTabVersion(revision: incoming.syncRevision, editedAt: incoming.syncLastEditedAt,
                                     editedByDeviceID: incoming.syncLastEditedByDeviceID)
            > SyncedTabVersion(revision: local.syncRevision, editedAt: local.syncLastEditedAt,
                               editedByDeviceID: local.syncLastEditedByDeviceID)
        guard newer else { return (local, false) }
        ledger.note(incoming.syncRevision, for: "GROUP")
        guard SyncedTabMerge.hasOwnWork(local, missingFrom: incoming, thisDeviceID: device),
              let base = history.base(local: local, incoming: incoming) else {
            history.record(incoming, received: true)
            ledger.hold(incoming)
            return (incoming, false)
        }
        history.record(incoming, received: true)
        let merged = SyncedTabMerge.merge(base: base, local: local, incoming: incoming)
        var tab = merged.tab
        guard merged.keptLocalWork else { ledger.hold(tab); return (tab, false) }
        ledger.stampEdit(&tab, deviceID: device, deviceName: device, at: Date(timeIntervalSince1970: 3000), countsAsEdit: false)
        history.record(tab)
        return (tab, true)
    }

    func testTwoComputersEditingAtOnceEndUpWithBothChanges() {
        var foh = SyncRevisionLedger(), boh = SyncRevisionLedger()
        var fohHistory = SyncedTabHistory(), bohHistory = SyncedTabHistory()
        var start = base()
        start.syncRevision = 5
        foh.hold(start); boh.hold(start)
        fohHistory.record(start, received: true); bohHistory.record(start, received: true)

        // Each moves a different tile before hearing from the other.
        var onFOH = start
        move(clock, to: 50)(&onFOH)
        foh.stampEdit(&onFOH, deviceID: "FOH", deviceName: "FOH", at: Date(timeIntervalSince1970: 2001))
        fohHistory.record(onFOH)
        var onBOH = start
        rename(title, "Welcome")(&onBOH)
        boh.stampEdit(&onBOH, deviceID: "BOH", deviceName: "BOH", at: Date(timeIntervalSince1970: 2000))
        bohHistory.record(onBOH)
        XCTAssertEqual(onFOH.syncRevision, onBOH.syncRevision, "Same number: the edit time decides")

        // FOH's is newer, so FOH keeps its own and BOH combines.
        let atFOH = receive(onBOH, into: onFOH, on: "FOH", ledger: &foh, history: &fohHistory)
        XCTAssertFalse(atFOH.sendBack)
        let atBOH = receive(onFOH, into: onBOH, on: "BOH", ledger: &boh, history: &bohHistory)
        XCTAssertTrue(atBOH.sendBack)
        XCTAssertEqual(atBOH.tab.tiles[0].offset.width, 50)
        XCTAssertEqual(atBOH.tab.tiles[1].name, "Welcome")
        XCTAssertGreaterThan(atBOH.tab.syncRevision, onFOH.syncRevision)

        // FOH takes the combined version as it is, and nothing more is sent.
        let settled = receive(atBOH.tab, into: atFOH.tab, on: "FOH", ledger: &foh, history: &fohHistory)
        XCTAssertFalse(settled.sendBack)
        XCTAssertEqual(settled.tab.syncEditHash(), atBOH.tab.syncEditHash())
        XCTAssertEqual(receive(settled.tab, into: atBOH.tab, on: "BOH", ledger: &boh, history: &bohHistory).tab.syncEditHash(),
                       atBOH.tab.syncEditHash())
    }

    // MARK: While a tile's settings are open (finding E6)

    func testACopyThatChangesTheTileBeingEditedWaits() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, move(clock, to: 90))
        XCTAssertTrue(SyncedTabMerge.waits(theirs, local: mine, base: base(), editingTileID: clock))
    }

    func testACopyThatLeavesTheTileBeingEditedAloneApplies() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        XCTAssertFalse(SyncedTabMerge.waits(theirs, local: mine, base: base(), editingTileID: clock))
        XCTAssertFalse(SyncedTabMerge.waits(theirs, local: mine, base: base(), editingTileID: nil))
    }

    func testWithoutAStartingPointAnyDifferenceInTheTileWaits() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        XCTAssertTrue(SyncedTabMerge.waits(base(), local: mine, base: nil, editingTileID: clock))
        XCTAssertFalse(SyncedTabMerge.waits(mine, local: mine, base: nil, editingTileID: clock))
    }

    func testATileRemovedThereWaitsToo() {
        let theirs = edited(base(), by: "FOH", at: 210) { $0.tiles.removeAll { $0.id == self.clock } }
        XCTAssertTrue(SyncedTabMerge.waits(theirs, local: base(), base: base(), editingTileID: clock))
    }

    // MARK: Planning Center refreshes (finding E8)

    /// A refresh isn't anyone's edit: it adds no edit time.
    private func refreshed(_ tab: DashboardTab, titles: [String], revision: Int) -> DashboardTab {
        var tab = tab
        tab.pcoSnapshotKey = titles.joined(separator: "|")
        tab.syncRevision = revision
        return tab
    }

    func testAPlanningCenterRefreshElsewhereKeepsMyEdit() {
        var history = SyncedTabHistory()
        history.record(base(), received: true)
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        history.record(mine)
        let theirs = refreshed(base(), titles: ["Welcome", "Songs"], revision: 9)
        XCTAssertTrue(SyncedTabMerge.hasOwnWork(mine, missingFrom: theirs, thisDeviceID: "BOH"))
        let result = SyncedTabMerge.merge(base: history.base(local: mine, incoming: theirs)!, local: mine, incoming: theirs)
        XCTAssertEqual(result.tab.tiles[0].offset.width, 50)
        XCTAssertEqual(result.tab.pcoSnapshotKey, "Welcome|Songs")
        XCTAssertTrue(result.replaced.isEmpty, "No notice")
    }

    func testMyPlanningCenterRefreshNeverHoldsUpTheirEdit() {
        let mine = refreshed(base(), titles: ["Welcome"], revision: 9)
        let theirs = edited(base(), by: "FOH", at: 210, rename(title, "Welcome"))
        XCTAssertFalse(SyncedTabMerge.hasOwnWork(mine, missingFrom: theirs, thisDeviceID: "BOH"))
        XCTAssertEqual(mine.syncEditHash(), base().syncEditHash(), "Not counted as a change by a person")
    }

    // MARK: Wording

    func testTheNoticeSaysWhoseChangeAndWhere() {
        let mine = edited(base(), by: "BOH", at: 200, move(clock, to: 50))
        XCTAssertEqual(SharedTabWording.replacedTitle(by: "FOH"), "FOH\u{2019}s change replaced yours")
        XCTAssertEqual(SharedTabWording.replacedDetail(.init(tileIDs: [clock], tabSettings: false), in: mine),
                       "\u{201C}Clock\u{201D} on the Stage tab")
        XCTAssertEqual(SharedTabWording.replacedDetail(.init(tileIDs: [clock, title], tabSettings: false), in: mine),
                       "2 tiles on the Stage tab")
        XCTAssertEqual(SharedTabWording.replacedDetail(.init(tileIDs: [], tabSettings: true), in: mine),
                       "The Stage tab\u{2019}s settings")
        XCTAssertEqual(SharedTabWording.replacedDetail(.wholeTab, in: mine), "The Stage tab")
        XCTAssertEqual(SharedTabWording.replacedTitle(by: " "), "Another computer\u{2019}s change replaced yours")
    }
}
