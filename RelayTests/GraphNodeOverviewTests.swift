import XCTest
import Combine
@testable import Relay

final class GraphNodeOverviewTests: XCTestCase {
    private let tabId = UUID()

    private func node(
        _ name: String,
        kind: String = "",
        category: GraphNodeCategory,
        role: GraphLinkNodeRole,
        hidden: Bool = false,
        deletable: Bool = true,
        id: UUID = UUID()
    ) -> GraphNodeOverview.NodeInput {
        GraphNodeOverview.NodeInput(
            id: id, name: name, kindTitle: kind, category: category,
            role: role, isHidden: hidden, isDeletable: deletable
        )
    }

    private func link(_ from: GraphNodeOverview.NodeInput, _ to: GraphNodeOverview.NodeInput, enabled: Bool = true) -> GraphNodeOverview.LinkInput {
        GraphNodeOverview.LinkInput(id: UUID(), fromNodeId: from.id, toNodeId: to.id, isEnabled: enabled)
    }

    private func row(_ snapshot: GraphNodeOverview.Snapshot, _ node: GraphNodeOverview.NodeInput) -> GraphNodeOverview.Row? {
        snapshot.rows.first { $0.id == node.id }
    }

    // MARK: - Connections

    func testConnectionsListLinkedNodeNamesBothWays() {
        let time = node("Service Clock", kind: "Time", category: .triggers, role: .trigger)
        let delay = node("Delay", category: .utility, role: .delay)
        let console = node("FOH Console", kind: "Audio Console", category: .destinations, role: .consoleDestination)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [time, delay, console],
            links: [link(time, delay), link(delay, console)], errors: [:]
        )

        let delayRow = try! XCTUnwrap(row(snapshot, delay))
        XCTAssertEqual(delayRow.inputs, ["Service Clock"])
        XCTAssertEqual(delayRow.outputs, ["FOH Console"])
        XCTAssertEqual(delayRow.connectionLine, "From Service Clock · To FOH Console")
        XCTAssertEqual(row(snapshot, time)?.connectionLine, "To Delay")
        XCTAssertEqual(row(snapshot, console)?.connectionLine, "From Delay")
    }

    func testDisabledLinksAreCountedButNotListed() {
        let trigger = node("Clock", category: .triggers, role: .trigger)
        let action = node("OSC Send", category: .actions, role: .action)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [trigger, action],
            links: [link(trigger, action, enabled: false)], errors: [:]
        )

        let actionRow = try! XCTUnwrap(row(snapshot, action))
        XCTAssertEqual(actionRow.inputs, [])
        XCTAssertEqual(actionRow.disabledLinkCount, 1)
        XCTAssertEqual(actionRow.disabledLinksLine, "1 link off")
        // A switched-off link means the action never runs.
        XCTAssertEqual(actionRow.status, .noInput)
        // The trigger has a link, so it isn't "not connected", even though it's off.
        XCTAssertEqual(row(snapshot, trigger)?.status, .ok)
        XCTAssertNil(row(snapshot, trigger)?.connectionLine)
    }

    func testConnectionSummarySkipsNotConnectedWhenNoInputAlreadySaysIt() {
        let clock = node("Clock", category: .triggers, role: .trigger)
        let loneDelay = node("Lone Delay", category: .utility, role: .delay)
        let feedingDelay = node("Feeding Delay", category: .utility, role: .delay)
        let console = node("FOH Console", category: .destinations, role: .consoleDestination)
        let erroring = node("Broken Send", category: .actions, role: .action)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [clock, loneDelay, feedingDelay, console, erroring],
            links: [link(feedingDelay, console)],
            errors: [erroring.id: "Send failed"]
        )

        // No input and no links: the "No input" line says it, so no second line.
        XCTAssertEqual(row(snapshot, loneDelay)?.status, .noInput)
        XCTAssertNil(row(snapshot, loneDelay)?.connectionSummary)
        // No input but it does feed something: say where it goes.
        XCTAssertEqual(row(snapshot, feedingDelay)?.status, .noInput)
        XCTAssertEqual(row(snapshot, feedingDelay)?.connectionSummary, "To FOH Console")
        // Unlinked trigger and unlinked node with an error still say "Not connected".
        XCTAssertEqual(row(snapshot, clock)?.connectionSummary, "Not connected")
        XCTAssertEqual(row(snapshot, erroring)?.connectionSummary, "Not connected")
        XCTAssertEqual(row(snapshot, console)?.connectionSummary, "From Feeding Delay")
    }

    func testLinksToMissingNodesAndSelfLinksAreIgnored() {
        let trigger = node("Clock", category: .triggers, role: .trigger)
        let ghost = node("Deleted", category: .actions, role: .action)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [trigger],
            links: [link(trigger, ghost), link(trigger, trigger)], errors: [:]
        )

        let triggerRow = try! XCTUnwrap(row(snapshot, trigger))
        XCTAssertEqual(triggerRow.outputs, [])
        XCTAssertEqual(triggerRow.status, .notConnected)
    }

    func testLongConnectionListsAreShortened() {
        XCTAssertEqual(GraphNodeOverview.list(["A", "B"]), "A, B")
        XCTAssertEqual(GraphNodeOverview.list(["A", "B", "C", "D", "E"]), "A, B, C +2")
    }

    // MARK: - Status

    func testErrorWinsOverNoInput() {
        let action = node("Smart Light", category: .actions, role: .actionWithResults)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [action], links: [],
            errors: [action.id: "  No Smart Light connections configured "]
        )
        XCTAssertEqual(row(snapshot, action)?.status, .error("No Smart Light connections configured"))
    }

    func testBlankErrorTextIsNotAnError() {
        let trigger = node("Clock", category: .triggers, role: .trigger)
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [trigger], links: [], errors: [trigger.id: "  "])
        XCTAssertEqual(row(snapshot, trigger)?.status, .notConnected)
    }

    func testReceiversWithoutInputNeedAttentionButTriggersDoNot() {
        let trigger = node("Clock", category: .triggers, role: .trigger)
        let source = node("People", category: .sources, role: .source)
        let variable = node("Song", category: .utility, role: .variable)
        let receivers: [GraphNodeOverview.NodeInput] = [
            node("OSC Send", category: .actions, role: .action),
            node("Console", category: .destinations, role: .consoleDestination),
            node("Vista", category: .destinations, role: .vistaDestination),
            node("Shure Send", category: .destinations, role: .destinationAction),
            node("Delay", category: .utility, role: .delay),
            node("If / Else", category: .utility, role: .condition),
            node("Repeater", category: .utility, role: .repeater),
            node("Merge", category: .utility, role: .merge),
        ]
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [trigger, source, variable] + receivers, links: [], errors: [:]
        )

        for receiver in receivers {
            XCTAssertEqual(row(snapshot, receiver)?.status, .noInput, receiver.name)
        }
        // These start automations (or are set elsewhere), so no input is normal.
        XCTAssertEqual(row(snapshot, trigger)?.status, .notConnected)
        XCTAssertEqual(row(snapshot, source)?.status, .notConnected)
        XCTAssertEqual(row(snapshot, variable)?.status, .notConnected)
        XCTAssertFalse(GraphNodeOverview.Status.notConnected.needsAttention)
    }

    func testConnectedReceiverIsOK() {
        let trigger = node("Clock", category: .triggers, role: .trigger)
        let action = node("OSC Send", category: .actions, role: .action)
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [trigger, action], links: [link(trigger, action)], errors: [:])
        XCTAssertEqual(row(snapshot, action)?.status, .ok)
        XCTAssertEqual(row(snapshot, trigger)?.status, .ok)
    }

    // MARK: - Sections

    func testSectionsFollowCategoryOrderWithAttentionFirstAndNoDuplicates() {
        let clock = node("Clock", category: .triggers, role: .trigger)
        let alarm = node("Alarm", category: .triggers, role: .trigger)
        let console = node("Console", category: .destinations, role: .consoleDestination)
        let osc = node("OSC Send", category: .actions, role: .action)
        let delay = node("Delay", category: .utility, role: .delay)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId,
            nodes: [console, osc, clock, delay, alarm],
            links: [link(clock, delay), link(delay, console)],
            errors: [:]
        )

        XCTAssertEqual(snapshot.sections.map(\.title), ["Needs Attention", "Triggers", "Utility", "Destinations"])
        XCTAssertEqual(snapshot.sections[0].rows.map(\.name), ["OSC Send"])
        // Sorted by name within a section.
        XCTAssertEqual(snapshot.sections[1].rows.map(\.name), ["Alarm", "Clock"])
        // OSC Send needs attention, so there's no Actions section left.
        let allIds = snapshot.sections.flatMap(\.rows).map(\.id)
        XCTAssertEqual(allIds.count, Set(allIds).count)
        XCTAssertEqual(Set(allIds), Set([clock, alarm, console, osc, delay].map(\.id)))
    }

    func testHiddenNodesAreListedAndKeepTheirStatus() {
        let action = node("OSC Send", category: .actions, role: .action, hidden: true)
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [action], links: [], errors: [:])
        let actionRow = try! XCTUnwrap(row(snapshot, action))
        XCTAssertTrue(actionRow.isHidden)
        XCTAssertEqual(actionRow.status, .noInput)
        XCTAssertEqual(snapshot.sections.first?.kind, .needsAttention)
    }

    func testDuplicateNodeIdsKeepTheFirst() {
        let id = UUID()
        let first = node("First", category: .triggers, role: .trigger, id: id)
        let second = node("Second", category: .actions, role: .action, id: id)
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [first, second], links: [], errors: [:])
        XCTAssertEqual(snapshot.rows.map(\.name), ["First"])
    }

    func testEmptyGraphHasNoSections() {
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [], links: [], errors: [:])
        XCTAssertTrue(snapshot.rows.isEmpty)
        XCTAssertTrue(snapshot.sections.isEmpty)
        XCTAssertEqual(snapshot.tabId, tabId)
    }

    // MARK: - Type line

    func testTypeLineAddsKindOnlyWhenItSaysSomethingNew() {
        let console = node("FOH Console", kind: "Audio Console", category: .destinations, role: .consoleDestination)
        let delay = node("Delay", kind: "Delay", category: .utility, role: .delay)
        let trigger = node("Clock", kind: "Trigger", category: .triggers, role: .trigger)
        let blank = node("Thing", kind: "  ", category: .unknown, role: .unknown)
        let snapshot = GraphNodeOverview.build(tabId: tabId, nodes: [console, delay, trigger, blank], links: [], errors: [:])
        XCTAssertEqual(row(snapshot, console)?.typeLine, "Destination · Audio Console")
        XCTAssertEqual(row(snapshot, delay)?.typeLine, "Utility")
        XCTAssertEqual(row(snapshot, trigger)?.typeLine, "Trigger")
        XCTAssertEqual(row(snapshot, blank)?.typeLine, "Node")
    }

    // MARK: - Search

    func testFilterMatchesNameTypeAndConnectionsAndDropsEmptySections() {
        let clock = node("Service Clock", kind: "Time", category: .triggers, role: .trigger)
        let console = node("FOH Console", kind: "Audio Console", category: .destinations, role: .consoleDestination)
        let other = node("Alarm", category: .triggers, role: .trigger)
        let snapshot = GraphNodeOverview.build(
            tabId: tabId, nodes: [clock, console, other], links: [link(clock, console)], errors: [:]
        )

        XCTAssertEqual(GraphNodeOverview.filter(snapshot.sections, query: "  ").map(\.title), snapshot.sections.map(\.title))

        let byName = GraphNodeOverview.filter(snapshot.sections, query: "foh")
        // The console by name, and the clock because it links to the console.
        XCTAssertEqual(Set(byName.flatMap(\.rows).map(\.name)), ["FOH Console", "Service Clock"])

        let byType = GraphNodeOverview.filter(snapshot.sections, query: "audio console")
        XCTAssertEqual(byType.map(\.title), ["Destinations"])
        XCTAssertEqual(byType.first?.rows.map(\.name), ["FOH Console"])

        XCTAssertTrue(GraphNodeOverview.filter(snapshot.sections, query: "zzz").isEmpty)
    }

    // MARK: - Store and commands

    @MainActor
    func testStorePublishesOnlyRealChanges() {
        let store = GraphOverviewStore()
        var publishCount = 0
        let cancellable = store.$snapshot.dropFirst().sink { _ in publishCount += 1 }
        let snapshot = GraphNodeOverview.Snapshot.empty(tabId: tabId)
        store.publish(snapshot)
        store.publish(snapshot)
        XCTAssertEqual(publishCount, 1)
        store.publish(nil)
        XCTAssertEqual(publishCount, 2)
        XCTAssertNil(store.snapshot)

        var selectionCount = 0
        let selectionCancellable = store.$selectedNodeIds.dropFirst().sink { _ in selectionCount += 1 }
        let id = UUID()
        store.publishSelection([id])
        store.publishSelection([id])
        XCTAssertEqual(selectionCount, 1)
        _ = (cancellable, selectionCancellable)
    }

    func testCommandsCarryTheirTab() {
        let id = UUID()
        XCTAssertEqual(GraphOverviewCommand.select(nodeIds: [id], reveal: true, tabId: tabId).tabId, tabId)
        XCTAssertEqual(GraphOverviewCommand.setHidden(nodeIds: [id], hidden: true, tabId: tabId).tabId, tabId)
        XCTAssertEqual(GraphOverviewCommand.delete(nodeIds: [id], tabId: tabId).tabId, tabId)
    }

    // MARK: - Menu titles

    func testTriggerNodeKeysAreFiledUnderTriggers() {
        // These cards say TRIGGER; the panel and the zoomed-out cards must agree.
        for key in ["moduleGroup.appState", "moduleGroup.pcoItemChanged", "moduleGroup.time", "moduleGroup.manualTrigger"] {
            XCTAssertEqual(GraphNodeCategory(nodeKey: key), .triggers, key)
        }
        XCTAssertEqual(GraphNodeCategory(nodeKey: "moduleGroup.pco"), .sources)
    }

    func testOverviewToggleTitleFollowsViewMode() {
        XCTAssertEqual(DashboardMenuTitles.overviewToggle(isVisible: false, isAutomation: false), "Show Tile Overview")
        XCTAssertEqual(DashboardMenuTitles.overviewToggle(isVisible: true, isAutomation: false), "Hide Tile Overview")
        XCTAssertEqual(DashboardMenuTitles.overviewToggle(isVisible: false, isAutomation: true), "Show Node Overview")
        XCTAssertEqual(DashboardMenuTitles.overviewToggle(isVisible: true, isAutomation: true), "Hide Node Overview")
    }
}
