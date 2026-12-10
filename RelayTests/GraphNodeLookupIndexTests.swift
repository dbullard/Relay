import XCTest
@testable import Relay

@MainActor
final class GraphNodeLookupIndexTests: XCTestCase {

    // MARK: - ArrayStorageToken / ArrayDerivedCache

    func testCacheReusesValueWhileArrayIsUnchanged() {
        let cache = ArrayDerivedCache<Int>()
        let numbers = [1, 2, 3]
        var builds = 0

        let first = cache.value(sources: [ArrayStorageToken(numbers)]) { builds += 1; return numbers.reduce(0, +) }
        let copy = numbers // a copy shares storage until either side is edited
        let second = cache.value(sources: [ArrayStorageToken(copy)]) { builds += 1; return copy.reduce(0, +) }

        XCTAssertEqual(first, 6)
        XCTAssertEqual(second, 6)
        XCTAssertEqual(builds, 1)
    }

    func testCacheRebuildsAfterInPlaceEdit() {
        let cache = ArrayDerivedCache<Int>()
        var numbers = [1, 2, 3]
        var builds = 0

        _ = cache.value(sources: [ArrayStorageToken(numbers)]) { builds += 1; return numbers.reduce(0, +) }
        numbers[0] = 10 // same count; the cache's hold on the old storage forces a copy
        let after = cache.value(sources: [ArrayStorageToken(numbers)]) { builds += 1; return numbers.reduce(0, +) }

        XCTAssertEqual(after, 15)
        XCTAssertEqual(builds, 2)
    }

    func testCacheRebuildsWhenAnySourceOrExtraKeyChanges() {
        let cache = ArrayDerivedCache<String>()
        let a = ["a"]
        var b = ["b"]
        var builds = 0
        func read(_ extra: String) -> String {
            cache.value(sources: [ArrayStorageToken(a), ArrayStorageToken(b)], extra: extra) {
                builds += 1
                return (a + b).joined() + extra
            }
        }

        XCTAssertEqual(read("1"), "ab1")
        XCTAssertEqual(read("1"), "ab1")
        XCTAssertEqual(builds, 1)

        b.append("c")
        XCTAssertEqual(read("1"), "abc1")
        XCTAssertEqual(builds, 2)

        XCTAssertEqual(read("2"), "abc2")
        XCTAssertEqual(builds, 3)
    }

    func testEmptyArraysMatch() {
        let empty: [Int] = []
        XCTAssertTrue(ArrayStorageToken(empty).matches(ArrayStorageToken([Int]())))
        XCTAssertFalse(ArrayStorageToken(empty).matches(ArrayStorageToken([1])))
    }

    // MARK: - GraphNodeLookupIndex builders

    func testGroupKeysByIdKeepsEveryKeyInOrder() {
        let shared = UUID()
        let other = DashboardGraph.ModuleGroupNodeInstance(groupKey: "utility.delay")
        let instances = [
            DashboardGraph.ModuleGroupNodeInstance(id: shared, groupKey: "utility.repeater"),
            other,
            DashboardGraph.ModuleGroupNodeInstance(id: shared, groupKey: "utility.toggle"),
        ]

        let keys = GraphNodeLookupIndex.groupKeysById(instances)

        XCTAssertEqual(keys[shared], ["utility.repeater", "utility.toggle"])
        XCTAssertEqual(keys[other.id], ["utility.delay"])
        XCTAssertNil(keys[UUID()])
    }

    func testLinkCountsMatchThePerNodeFilter() {
        let a = UUID(), b = UUID(), c = UUID(), unrelated = UUID()
        func link(_ from: UUID, _ fromPort: String, _ to: UUID, _ toPort: String, enabled: Bool = true) -> GraphLink {
            GraphLink(fromTileId: from, fromPortId: fromPort, toTileId: to, toPortId: toPort, kind: .automation, isEnabled: enabled)
        }
        let links = [
            link(a, "node:\(a.uuidString)", b, "node:\(b.uuidString)"),         // a -> b
            link(a, "out:1", c, "in:1"),                                        // a -> c, plain ports
            link(a, "node:\(a.uuidString)", b, "node:\(b.uuidString)", enabled: false),
            link(unrelated, "node:\(c.uuidString)", unrelated, "node:\(b.uuidString)"), // ports name c and b
            link(b, "node:\(b.uuidString.lowercased())", c, "x"),              // lowercase port: tile only
        ]

        let counts = GraphNodeLookupIndex.linkCountsByNodeId(links)

        // The old filter, for comparison.
        func expected(_ id: UUID) -> GraphNodeLookupIndex.LinkCounts {
            let port = "node:\(id.uuidString)"
            let enabled = links.filter(\.isEnabled)
            return .init(
                inbound: enabled.filter { $0.toTileId == id || $0.toPortId == port }.count,
                outbound: enabled.filter { $0.fromTileId == id || $0.fromPortId == port }.count
            )
        }
        for id in [a, b, c, unrelated] {
            XCTAssertEqual(counts[id] ?? .init(), expected(id), "node \(id)")
        }
        XCTAssertEqual(counts[a], .init(inbound: 0, outbound: 2))
        XCTAssertEqual(counts[b], .init(inbound: 2, outbound: 1))
    }
}
