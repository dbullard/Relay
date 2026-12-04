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

    func testRecentValuesOfATabNotInTheOpenDashboardAreKept() {
        // The values file is shared by every dashboard: a tab missing from the open
        // one may live in another, so only age can remove its values.
        let otherDashboardsTab = UUID()
        let values = [
            value("other_dashboard_row", key: "planningcenter:\(otherDashboardsTab):assignment:a:1:person", age: day),
            value("old_other_dashboard_row", key: "planningcenter:\(otherDashboardsTab):assignment:b:1:person", age: 20 * day),
        ]
        let openDashboard = #"[{"id":"\#(UUID().uuidString)","name":"Sunday"}]"#
        XCTAssertEqual(removable(values, text: openDashboard), ["old_other_dashboard_row"])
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
