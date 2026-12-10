import XCTest
@testable import Relay

/// The Variables window reads its counts, sections and rows many times per redraw, and it
/// redraws on every variable change. The search results are worked out once per change.
@MainActor
final class SharedValuesWindowIndexTests: XCTestCase {

    private let joinedTab = UUID()
    private let ownTab = UUID()

    private func values() -> [SharedValue] {
        [
            SharedValue(name: "clock_time", binding: .system(key: "clock:time")),
            SharedValue(name: "mic_1_battery", binding: .shure(deviceID: UUID(), channel: 1, field: .batteryPercent)),
            SharedValue(name: "joined_roster", binding: .system(key: "roster:\(joinedTab):r1:c1")),
            SharedValue(name: "own_roster", binding: .system(key: "roster:\(ownTab):r1:c1")),
            SharedValue(name: "joined_plan", binding: .system(key: "planningcenter:\(joinedTab):plan_title")),
            SharedValue(name: "mic_2_battery", binding: .shure(deviceID: UUID(), channel: 2, field: .batteryPercent)),
            SharedValue(name: "computer_status", binding: .system(key: "computer:group:status")),
        ]
    }

    private func refresh(_ index: SharedValuesWindowIndex, _ values: [SharedValue], query: String = "",
                         matches: @escaping (SharedValue, String) -> Bool = { v, q in v.name.contains(q) }) {
        index.refresh(values: values, query: query, syncedTabNames: [joinedTab: "Weekend"], devices: [], matches: matches)
    }

    func testGroupsByCategoryInOrder() {
        let index = SharedValuesWindowIndex()
        refresh(index, values())
        XCTAssertEqual(index.matching.count, 7)
        XCTAssertEqual(index.values(in: .wireless).map(\.name), ["mic_1_battery", "mic_2_battery"])
        XCTAssertEqual(index.values(in: .clock).map(\.name), ["clock_time"])
        XCTAssertEqual(index.values(in: .rosters).map(\.name), ["joined_roster", "own_roster"])
        XCTAssertEqual(index.values(in: .manual), [])
        XCTAssertEqual(index.synced.map(\.name), ["joined_roster", "joined_plan", "computer_status"],
                       "synced data plus values of tabs joined from another computer")
    }

    func testSameInputsDontRebuild() {
        let index = SharedValuesWindowIndex()
        let values = values()
        refresh(index, values)
        refresh(index, values)
        refresh(index, values)
        XCTAssertEqual(index.builds, 1)
    }

    func testChangedValuesOrQueryRebuild() {
        let index = SharedValuesWindowIndex()
        var values = values()
        refresh(index, values)
        values[0].payload = .text("10:00")
        refresh(index, values)
        XCTAssertEqual(index.builds, 2, "a clock tick is a new value")
        refresh(index, values, query: "battery")
        XCTAssertEqual(index.builds, 3)
        XCTAssertEqual(index.matching.map(\.name), ["mic_1_battery", "mic_2_battery"])
        XCTAssertEqual(index.values(in: .clock), [])
    }

    func testEmptyQueryDoesntSearch() {
        let index = SharedValuesWindowIndex()
        var asked = 0
        refresh(index, values()) { _, _ in asked += 1; return false }
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(index.matching.count, 7)
    }

    func testSyncedTabNameReadsRosterAndPlanningCenterKeys() {
        let names = [joinedTab: "Weekend"]
        func name(_ key: String) -> String? {
            SharedValueSourceCoordinator.syncedTabName(for: SharedValue(name: "x", binding: .system(key: key)), in: names)
        }
        XCTAssertEqual(name("roster:\(joinedTab):r1:c1"), "Weekend")
        XCTAssertEqual(name("planningcenter:\(joinedTab):plan_title"), "Weekend")
        XCTAssertNil(name("roster:\(ownTab):r1:c1"))
        XCTAssertNil(name("clock:\(joinedTab)"))
        XCTAssertNil(name("roster:not-a-uuid"))
    }

    func testSyncedTabNamesSkipOwnedAndUnsyncedTabs() {
        var joined = DashboardTab(name: "Weekend", tiles: [])
        joined.syncGroupID = "group"
        var owned = DashboardTab(name: "Mine", tiles: [])
        owned.syncGroupID = "group2"
        owned.syncIsOwner = true
        let plain = DashboardTab(name: "Plain", tiles: [])
        XCTAssertEqual(SharedValueSourceCoordinator.syncedTabNames(in: [joined, owned, plain]), [joined.id: "Weekend"])
    }
}
