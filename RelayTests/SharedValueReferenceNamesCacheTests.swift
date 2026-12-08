import XCTest
@testable import Relay

/// A running automation changes the dashboard many times a second (a Counter step, a
/// variable), but rarely the text that names shared values. Reading that text for names is
/// the costly part, so it's skipped when the text is the same as last time.
final class SharedValueReferenceNamesCacheTests: XCTestCase {

    func testTheSameTextIsntReadAgain() {
        var cache = SharedValueReferenceNamesCache()
        var reads = 0
        let parse: (String) -> Set<String> = { reads += 1; return SharedValueWirelessUsage.referencedNames(in: $0) }

        let first = cache.names(for: "Battery #{mic_1_battery}", parse: parse)
        XCTAssertTrue(first.isNew)
        XCTAssertTrue(first.names.contains("mic_1_battery"))

        let second = cache.names(for: "Battery #{mic_1_battery}", parse: parse)
        XCTAssertFalse(second.isNew, "nothing new for the wireless check to work out")
        XCTAssertEqual(second.names, first.names)
        XCTAssertEqual(reads, 1)
    }

    func testAutomationResultsDontChangeTheReferenceText() {
        let counter = UUID(), toggle = UUID(), sequence = UUID(), latch = UUID()
        let graphID = UUID()
        func board(count: Int, on: Bool, step: Int, latched: Bool, threshold: Int = 3) -> DashboardGraph {
            var graph = DashboardGraph()
            graph.id = graphID
            graph.counterNodeConfigByNodeId[counter.uuidString] = .init(id: counter, threshold: threshold, currentCount: count)
            graph.toggleNodeConfigByNodeId[toggle.uuidString] = .init(id: toggle, currentState: on)
            graph.sequenceNodeConfigByNodeId[sequence.uuidString] = .init(id: sequence, currentStep: step)
            graph.latchNodeConfigByNodeId[latch.uuidString] = .init(id: latch, isEnabled: latched)
            return graph
        }
        var tab = DashboardTab(name: "Main", tiles: [])
        tab.graph = board(count: 0, on: false, step: 0, latched: true)
        let before = SharedValueWirelessUsage.referenceText(tabs: [tab], universalGraph: board(count: 0, on: false, step: 0, latched: true), values: [])

        tab.graph = board(count: 7, on: true, step: 2, latched: false)
        let after = SharedValueWirelessUsage.referenceText(tabs: [tab], universalGraph: board(count: 9, on: true, step: 1, latched: false), values: [])
        XCTAssertEqual(before, after, "a Counter step or Toggle flip isn't a new reference")

        let edited = SharedValueWirelessUsage.referenceText(tabs: [tab], universalGraph: board(count: 9, on: true, step: 1, latched: false, threshold: 5), values: [])
        XCTAssertNotEqual(after, edited, "an edit to the automation still counts")
    }

    func testChangedTextIsRead() {
        var cache = SharedValueReferenceNamesCache()
        var reads = 0
        let parse: (String) -> Set<String> = { reads += 1; return SharedValueWirelessUsage.referencedNames(in: $0) }

        _ = cache.names(for: "#{mic_1_battery}", parse: parse)
        let changed = cache.names(for: "#{mic_2_battery}", parse: parse)
        XCTAssertTrue(changed.isNew)
        XCTAssertTrue(changed.names.contains("mic_2_battery"))
        XCTAssertEqual(reads, 2)
    }
}
