import XCTest
@testable import Relay

/// Private per-item rundown notes: scoped to one plan, trimmed, and pruned
/// for old plans so a weekly plan never inherits last week's notes.
@MainActor
final class PCOItemNotesTests: XCTestCase {
    private let day: TimeInterval = 24 * 60 * 60

    func testSetAndReadNote() {
        var store = PCOItemNotesStore()
        store.setNote("Sarah solo · HH 4", planID: "p1", itemID: "i1")
        XCTAssertEqual(store.note(planID: "p1", itemID: "i1"), "Sarah solo · HH 4")
        XCTAssertNil(store.note(planID: "p1", itemID: "i2"))
    }

    func testWhitespaceNoteRemovesEntryAndEmptyPlan() {
        var store = PCOItemNotesStore()
        store.setNote("x", planID: "p1", itemID: "i1")
        store.setNote("   \n", planID: "p1", itemID: "i1")
        XCTAssertNil(store.note(planID: "p1", itemID: "i1"))
        XCTAssertNil(store.notesByPlanID["p1"])
    }

    func testNoteIsTrimmed() {
        var store = PCOItemNotesStore()
        store.setNote("  hi \n", planID: "p1", itemID: "i1")
        XCTAssertEqual(store.note(planID: "p1", itemID: "i1"), "hi")
    }

    func testPruneDropsOldOtherPlansOnly() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var store = PCOItemNotesStore()
        store.setNote("a", planID: "old", itemID: "i", now: now - 61 * day)
        store.setNote("b", planID: "recent", itemID: "i", now: now - 10 * day)
        store.setNote("c", planID: "current", itemID: "i", now: now - 90 * day)
        // Re-stamp after the setNote calls above pruned each other.
        store.notesByPlanID = ["old": ["i": "a"], "recent": ["i": "b"], "current": ["i": "c"]]
        store.updatedAtByPlanID = ["old": now - 61 * day, "recent": now - 10 * day, "current": now - 90 * day]

        store.prune(keepingPlanID: "current", now: now)

        XCTAssertEqual(Set(store.notesByPlanID.keys), ["recent", "current"])
        XCTAssertEqual(Set(store.updatedAtByPlanID.keys), ["recent", "current"])
    }

    func testSetNotePrunesOtherOldPlans() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var store = PCOItemNotesStore()
        store.notesByPlanID = ["old": ["i": "a"]]
        store.updatedAtByPlanID = ["old": now - 61 * day]

        store.setNote("new", planID: "p2", itemID: "i", now: now)

        XCTAssertNil(store.notesByPlanID["old"])
        XCTAssertNil(store.updatedAtByPlanID["old"])
        XCTAssertEqual(store.note(planID: "p2", itemID: "i"), "new")
    }

    func testNextWeeksPlanStartsBlank() {
        var store = PCOItemNotesStore()
        store.setNote("Sarah", planID: "p1", itemID: "i1")
        XCTAssertNil(store.note(planID: "p2", itemID: "i1"))
    }

    func testSingleLineCollapsesNewlines() {
        XCTAssertEqual(PCOItemNotesStore.singleLine("Sarah\nHH 4\n\nIEM 2"), "Sarah · HH 4 · IEM 2")
    }

    func testLegacyTabDecodesWithEmptyNotes() throws {
        let tab = DashboardTab(id: UUID(), name: "Sunday", tiles: [])
        let data = try JSONEncoder().encode(tab)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "pcoItemNotes")
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(DashboardTab.self, from: legacy)

        XCTAssertEqual(decoded.pcoItemNotes, PCOItemNotesStore())
    }

    func testSetNoteLeavesOtherTabFieldsAlone() {
        let row = PCORundownRow(
            id: "i", order: 1, title: "Way Maker", keyText: "G", type: "song", lengthText: "5:12",
            arrangementText: "", bpmText: "", ccliText: "", sequenceText: "", notesText: "",
            noteTextsByCategory: [:], timeTextsByLabel: [:], isHeader: false
        )
        var tab = DashboardTab(id: UUID(), name: "Sunday", tiles: [])
        tab.pcoCachedRundownRows = [row]
        tab.pcoSnapshotKey = "k"

        tab.pcoItemNotes.setNote("x", planID: "p", itemID: "i")

        XCTAssertEqual(tab.pcoCachedRundownRows, [row])
        XCTAssertEqual(tab.pcoSnapshotKey, "k")
    }

    func testTabRoundTripsNotes() throws {
        var tab = DashboardTab(id: UUID(), name: "Sunday", tiles: [])
        tab.pcoItemNotes.setNote("Sarah solo", planID: "p1", itemID: "i1")

        let decoded = try JSONDecoder().decode(DashboardTab.self, from: JSONEncoder().encode(tab))

        XCTAssertEqual(decoded.pcoItemNotes, tab.pcoItemNotes)
    }
}
