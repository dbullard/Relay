import XCTest
@testable import Relay

/// Reading a document for the shared-value names it mentions means encoding it and scanning
/// every character. On a big board that ran whenever any tab changed, so names are kept per
/// tab and only changed tabs are read again. A running automation's results (a Counter step,
/// a Toggle flip) aren't references, so they don't cause a read either.
@MainActor
final class SharedValueReferenceIndexTests: XCTestCase {

    private func tab(_ name: String) -> DashboardTab { DashboardTab(name: name, tiles: []) }
    /// A graph keeps its id across edits, as the document's graphs do.
    private let graphID = UUID()

    private func counterGraph(count: Int, threshold: Int = 3, node: UUID) -> DashboardGraph {
        var graph = DashboardGraph()
        graph.id = graphID
        graph.counterNodeConfigByNodeId[node.uuidString] = .init(id: node, threshold: threshold, currentCount: count)
        return graph
    }

    func testNamesMatchReadingTheWholeDocument() {
        var main = tab("Battery #{mic_1_battery}")
        main.graph = counterGraph(count: 2, node: UUID())
        let side = tab("RF {{shared:mic_2_rf}}")
        var universal = DashboardGraph()
        universal.counterNodeConfigByNodeId[UUID().uuidString] = .init(id: UUID(), threshold: 4, currentCount: 1)
        let expressions = ["mic_3_audio * 2"]
        let values = [SharedValue(name: "doubled", binding: .computed(expression: expressions[0], payloadType: .number))]

        var index = SharedValueReferenceIndex()
        let names = index.names(tabs: [main, side], universalGraph: universal, expressions: expressions).names
        let whole = SharedValueWirelessUsage.referencedNames(in: SharedValueWirelessUsage.referenceText(
            tabs: [main, side], universalGraph: universal, values: values
        ))
        XCTAssertEqual(names, whole)
        XCTAssertTrue(names.isSuperset(of: ["mic_1_battery", "mic_2_rf", "mic_3_audio"]))
    }

    func testUnchangedTabsArentReadAgain() {
        let tabs = [tab("Battery #{mic_1_battery}"), tab("RF #{mic_2_rf}")]
        var index = SharedValueReferenceIndex()
        let first = index.names(tabs: tabs, universalGraph: nil, expressions: [])
        XCTAssertTrue(first.isNew)
        XCTAssertEqual(index.reads, 2)

        let second = index.names(tabs: tabs, universalGraph: nil, expressions: [])
        XCTAssertFalse(second.isNew, "nothing new for the wireless check to work out")
        XCTAssertEqual(second.names, first.names)
        XCTAssertEqual(index.reads, 2)
    }

    func testOnlyTheEditedTabIsRead() {
        var tabs = [tab("Battery #{mic_1_battery}"), tab("RF #{mic_2_rf}")]
        var index = SharedValueReferenceIndex()
        _ = index.names(tabs: tabs, universalGraph: nil, expressions: [])

        tabs[1].name = "Audio #{mic_9_audio}"
        let edited = index.names(tabs: tabs, universalGraph: nil, expressions: [])
        XCTAssertEqual(index.reads, 3, "the other tab is reused")
        XCTAssertTrue(edited.isNew)
        XCTAssertTrue(edited.names.contains("mic_9_audio"))
        XCTAssertFalse(edited.names.contains("mic_2_rf"))
        XCTAssertTrue(edited.names.contains("mic_1_battery"))
    }

    func testAnEditThatKeepsTheSameNamesIsntNew() {
        var tabs = [tab("Battery #{mic_1_battery}")]
        var index = SharedValueReferenceIndex()
        _ = index.names(tabs: tabs, universalGraph: nil, expressions: [])
        tabs[0].name = "#{mic_1_battery} battery"
        let result = index.names(tabs: tabs, universalGraph: nil, expressions: [])
        XCTAssertFalse(result.isNew)
    }

    func testAutomationResultsDontCauseARead() {
        let node = UUID()
        var main = tab("Main")
        main.graph = counterGraph(count: 0, node: node)
        var index = SharedValueReferenceIndex()
        _ = index.names(tabs: [main], universalGraph: counterGraph(count: 0, node: node), expressions: [])
        XCTAssertEqual(index.reads, 2)

        main.graph = counterGraph(count: 7, node: node)
        let counted = index.names(tabs: [main], universalGraph: counterGraph(count: 9, node: node), expressions: [])
        XCTAssertFalse(counted.isNew)
        XCTAssertEqual(index.reads, 2, "a Counter step isn't a new reference")

        main.graph = counterGraph(count: 7, threshold: 5, node: node)
        _ = index.names(tabs: [main], universalGraph: counterGraph(count: 9, node: node), expressions: [])
        XCTAssertEqual(index.reads, 3, "an edit to the automation still counts")
    }

    func testRemovedTabsAndExpressionsDropTheirNames() {
        let tabs = [tab("Battery #{mic_1_battery}"), tab("RF #{mic_2_rf}")]
        var index = SharedValueReferenceIndex()
        _ = index.names(tabs: tabs, universalGraph: nil, expressions: ["mic_3_audio"])
        let result = index.names(tabs: [tabs[0]], universalGraph: nil, expressions: [])
        XCTAssertTrue(result.isNew)
        XCTAssertTrue(result.names.contains("mic_1_battery"))
        XCTAssertFalse(result.names.contains("mic_2_rf"))
        XCTAssertFalse(result.names.contains("mic_3_audio"))
    }

    /// Pruning still reads the whole document as one text.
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
}
