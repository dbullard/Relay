import XCTest
@testable import Relay

@MainActor
final class SharedValuePruningTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    private func value(
        _ name: String,
        key: String,
        status: SharedValueStatus = .stale,
        age: TimeInterval,
        origin: SharedValueOrigin? = .suggested
    ) -> SharedValue {
        SharedValue(
            name: name,
            binding: .system(key: key),
            payload: .text("x"),
            lastUpdatedAt: now.addingTimeInterval(-age),
            status: status,
            origin: origin
        )
    }

    private func removable(_ values: [SharedValue], text: String = "", ignoringAge: Bool = false) -> Set<String> {
        let ids = SharedValuePruning.removableIDs(
            values: values,
            referencedNames: SharedValueWirelessUsage.referencedNames(in: text),
            now: now,
            ignoringAge: ignoringAge
        )
        let names = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0.name) })
        return Set(ids.compactMap { names[$0] })
    }

    /// What the automatic prune removes with `openTabs` as the open document.
    private func autoRemovable(_ values: [SharedValue], openTabs: [DashboardTab]) -> Set<String> {
        let ids = SharedValuePruning.removableIDs(values: values, openTabs: openTabs, universalGraph: nil, now: now)
        let names = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0.name) })
        return Set(ids.compactMap { names[$0] })
    }

    func testOldUnusedStaleSuggestedValuesAreRemoved() {
        let values = [
            value("old", key: "propresenter:A:slide", age: 15 * day),
            value("recent", key: "propresenter:A:title", age: 2 * day),
        ]
        XCTAssertEqual(removable(values), ["old"])
    }

    func testValuesThatAreUsedLiveOrUserMadeAreKept() {
        let values = [
            value("used_by_tile", key: "propresenter:A:slide", age: 30 * day),
            value("live", key: "clock:time", status: .live, age: 30 * day),
            value("never_received", key: "roster:B:x", status: .neverReceived, age: 30 * day),
            value("custom", key: "propresenter:A:notes", age: 30 * day, origin: .custom),
            value("legacy_no_origin", key: "propresenter:A:next", age: 30 * day, origin: nil),
        ]
        let tileText = #"{"text":"Now: #{used_by_tile}"}"#
        XCTAssertEqual(removable(values, text: tileText), [])
    }

    func testValuesOfATabNotInTheOpenDashboardAreKeptAtAnyAge() {
        // The values file is shared by every dashboard: a tab missing from the open one
        // may live in another, whose tiles this process can't check for references.
        let otherDashboardsTab = UUID()
        let values = [
            value("other_dashboard_row", key: "planningcenter:\(otherDashboardsTab):assignment:a:1:person", age: day),
            value("old_other_dashboard_row", key: "planningcenter:\(otherDashboardsTab):assignment:b:1:person", age: 20 * day),
        ]
        let openDashboard = DashboardTab(name: "Sunday", tiles: [])
        XCTAssertEqual(autoRemovable(values, openTabs: [openDashboard]), [])
    }

    func testOldUnusedValuesOfTheOpenDashboardAreStillRemoved() {
        let openDashboard = DashboardTab(name: "Sunday", tiles: [])
        let values = [
            value("old_open_row", key: "planningcenter:\(openDashboard.id):assignment:a:1:person", age: 20 * day),
            value("recent_open_row", key: "planningcenter:\(openDashboard.id):assignment:b:1:person", age: day),
            value("old_ownerless", key: "clock:weekday", age: 20 * day),
        ]
        XCTAssertEqual(autoRemovable(values, openTabs: [openDashboard]), ["old_open_row"])
    }

    func testOwnerIDIsTheKeysSecondSegment() {
        let id = UUID()
        XCTAssertEqual(SharedValuePruning.ownerID(ofKey: "planningcenter:\(id):assignment:x:1:person"), id)
        XCTAssertEqual(SharedValuePruning.ownerID(ofKey: "console:\(id):input:1:name"), id)
        XCTAssertNil(SharedValuePruning.ownerID(ofKey: "clock:time"))
        XCTAssertNil(SharedValuePruning.ownerID(ofKey: "propresenter:A:slide"))
        XCTAssertEqual(SharedValuePruning.uuids(in: #"{"id":"\#(id.uuidString.lowercased())"}"#), [id])
    }

    func testValuesWithNoUpdateTimeAreKept() {
        var value = value("no_timestamp", key: "propresenter:A:slide", age: 0)
        value.lastUpdatedAt = nil
        XCTAssertEqual(removable([value]), [])
    }

    func testIgnoringAgeRemovesEveryUnusedStaleSuggestedValue() {
        let values = [
            value("recent", key: "propresenter:A:title", age: 60),
            value("used", key: "propresenter:A:slide", age: 60),
        ]
        XCTAssertEqual(removable(values, text: "#{used}", ignoringAge: true), ["recent"])
    }

    /// 2026-12-07: a test copy of Relay with one document open pruned the shared values
    /// file from 2,995 to 1,574 values. Every value stale for 14+ days was dropped, including
    /// other dashboards' Planning Center values, because the open document didn't mention them.
    func testPruneWithOnlyDashboardBOpenKeepsDashboardAValues() async throws {
        let dashboardATab = UUID()
        let dashboardB = DashboardTab(name: "B", tiles: [])
        let seeded = [
            value("a_old_person", key: "planningcenter:\(dashboardATab):assignment:x:1:person", age: 20 * day),
            value("a_old_rundown", key: "planningcenter:\(dashboardATab):rundown:item:1:title", age: 30 * day),
            value("a_recent", key: "planningcenter:\(dashboardATab):plan_date", age: day),
            value("b_old_unused", key: "planningcenter:\(dashboardB.id):assignment:y:1:person", age: 20 * day),
        ]
        let storage = InMemorySharedValueStorage()
        await storage.save(try JSONEncoder().encode(seeded))
        let registry = SharedValueRegistry(storage: storage)
        await registry.load()

        let removable = SharedValuePruning.removableIDs(
            values: await registry.snapshot().values,
            openTabs: [dashboardB],
            universalGraph: nil,
            now: now
        )
        _ = await registry.delete(ids: removable)
        await registry.persistNow()

        let reloaded = SharedValueRegistry(storage: storage)
        await reloaded.load()
        let survivors = await reloaded.snapshot().values
        XCTAssertEqual(Set(survivors.map(\.name)), ["a_old_person", "a_old_rundown", "a_recent"])
        let seededIDs = Dictionary(uniqueKeysWithValues: seeded.map { ($0.name, $0.id) })
        for survivor in survivors {
            XCTAssertEqual(survivor.id, seededIDs[survivor.name], "\(survivor.name) kept its id")
        }
    }

    func testBatchDeleteRemovesAndSavesOnce() async throws {
        let storage = InMemorySharedValueStorage()
        let registry = SharedValueRegistry(storage: storage)
        let a = try await registry.create(name: "a", binding: .manual)
        let b = try await registry.create(name: "b", binding: .manual)
        _ = try await registry.create(name: "c", binding: .manual)

        let removed = await registry.delete(ids: [a.id, b.id, UUID()])

        XCTAssertEqual(removed, 2)
        let names = await registry.snapshot().values.map(\.name)
        XCTAssertEqual(names, ["c"])
    }
}
