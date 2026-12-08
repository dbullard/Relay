import XCTest
@testable import Relay

/// The shared automation graph runs whichever tab is showing. A tile-backed node (a tab's
/// Live Transcription or dB Reader node) hears the tiles on its own tab, from any tab.
@MainActor
final class GlobalAutomationRuntimeTests: XCTestCase {

    // MARK: - Helpers

    private func transcriptionTile() -> DashboardTileModel {
        let module = DashboardModuleModel(kind: .liveTranscription(LiveTranscriptionModuleModel()), order: 0)
        return DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
    }

    private func dbReaderTile() -> DashboardTileModel {
        let module = DashboardModuleModel(kind: .dbReader(DbReaderModuleModel()), order: 0)
        return DashboardTileModel(id: UUID(), kind: .empty, modules: [module], offset: .zero)
    }

    private func canvasNode(_ tab: DashboardTab, _ key: String) -> UUID {
        ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tab.id, groupKey: key)
    }

    private func runtime(tabs: [DashboardTab], showing: DashboardTab, graph: DashboardGraph) -> GraphAutomationRuntime {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.setUniversalGraph(graph)
        runtime.setActiveTabsSnapshot(tabs, selectedTabId: showing.id)
        return runtime
    }

    private func transcriptionPublish(tileId: UUID, text: String) -> Notification {
        let entry = TranscriptEntry(id: UUID(), timestamp: Date(), sourceId: UUID(), sourceDisplayName: "MD",
                                    rawText: text, displayText: text, isFinal: true, confidence: 1)
        var payload = TranscriptOutputPayload(latestEntry: entry, window: [entry], inputLevel: 0)
        payload.changedEntries = [entry]
        return Notification(name: .liveTranscriptionDidPublish, object: nil,
                            userInfo: ["tileId": tileId, "payload": payload])
    }

    private func dbPublish(tileId: UUID, spl: Double) -> Notification {
        var payload = DbReaderOutputPayload.empty
        payload.spl = spl
        payload.isStale = false
        return Notification(name: .dbReaderDidPublish, object: nil,
                            userInfo: ["tileId": tileId, "payload": payload])
    }

    /// Node ids that fired while `body` ran.
    private func firedNodeIds(during body: () -> Void) -> [UUID] {
        var fired: [UUID] = []
        let token = NotificationCenter.default.addObserver(forName: TriggerNodeNotifications.fired, object: nil, queue: nil) { note in
            if let id = note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID { fired.append(id) }
        }
        body()
        NotificationCenter.default.removeObserver(token)
        return fired
    }

    // MARK: - Word triggers

    func testTranscriptionNodeHearsItsOwnTabWhileAnotherTabIsShowing() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [])
        var graph = DashboardGraph()
        let node = canvasNode(main, "moduleGroup.transcription")
        graph.wordTriggerConfigByNodeId[node.uuidString] = .init(rules: [.init(phrase: "David")])
        let runtime = runtime(tabs: [main, other], showing: other, graph: graph)

        let fired = firedNodeIds {
            runtime.handleLiveTranscriptionPublish(transcriptionPublish(tileId: main.tiles[0].id, text: "Thanks David"))
        }

        XCTAssertEqual(fired, [node])
    }

    func testTranscriptionNodeDoesNotHearAnotherTabsTranscription() {
        let main = DashboardTab(name: "MAIN", tiles: [transcriptionTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [transcriptionTile()])
        var graph = DashboardGraph()
        let otherNode = canvasNode(other, "moduleGroup.transcription")
        graph.wordTriggerConfigByNodeId[otherNode.uuidString] = .init(rules: [.init(phrase: "David")])
        let runtime = runtime(tabs: [main, other], showing: other, graph: graph)

        let fired = firedNodeIds {
            runtime.handleLiveTranscriptionPublish(transcriptionPublish(tileId: main.tiles[0].id, text: "Thanks David"))
        }

        XCTAssertEqual(fired, [])
    }

    // MARK: - dB threshold triggers

    func testDbThresholdNodeFiresForItsOwnTabWhileAnotherTabIsShowing() {
        let main = DashboardTab(name: "MAIN", tiles: [dbReaderTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [])
        var graph = DashboardGraph()
        let node = canvasNode(main, "moduleGroup.dbThreshold")
        var config = DashboardGraph.DbThresholdTriggerConfig()
        config.comparison = .above
        config.threshold = 50
        graph.dbThresholdConfigByNodeId[node.uuidString] = config
        let runtime = runtime(tabs: [main, other], showing: other, graph: graph)

        let fired = firedNodeIds {
            runtime.handleDbReaderPublish(dbPublish(tileId: main.tiles[0].id, spl: 90))
        }

        XCTAssertEqual(fired, [node])
    }

    func testDbThresholdNodeIgnoresAnotherTabsMeter() {
        let main = DashboardTab(name: "MAIN", tiles: [dbReaderTile()])
        let other = DashboardTab(name: "Tab 2", tiles: [dbReaderTile()])
        var graph = DashboardGraph()
        let otherNode = canvasNode(other, "moduleGroup.dbThreshold")
        var config = DashboardGraph.DbThresholdTriggerConfig()
        config.comparison = .above
        config.threshold = 50
        graph.dbThresholdConfigByNodeId[otherNode.uuidString] = config
        let runtime = runtime(tabs: [main, other], showing: other, graph: graph)

        let fired = firedNodeIds {
            runtime.handleDbReaderPublish(dbPublish(tileId: main.tiles[0].id, spl: 90))
        }

        // MAIN's own dB node (default settings) may fire; Tab 2's must not.
        XCTAssertFalse(fired.contains(otherNode))
    }

    // MARK: - Which graphs run

    func testSharedGraphKeepsRunningWhileASyncedTabWithItsOwnAutomationIsShowing() {
        var follower = DashboardTab(name: "Synced", tiles: [], automationMode: .perTab)
        follower.graph = DashboardGraph()
        follower.syncGroupID = "group"
        let main = DashboardTab(name: "MAIN", tiles: [])
        let runtime = runtime(tabs: [follower, main], showing: follower, graph: DashboardGraph())

        let ids = runtime.tabsToProcess().map(\.id)

        XCTAssertEqual(ids, [follower.id, main.id])
    }

    func testOnlyTheShowingTabRunsWhenItIsShared() {
        let main = DashboardTab(name: "MAIN", tiles: [])
        let other = DashboardTab(name: "Tab 2", tiles: [])
        let runtime = runtime(tabs: [main, other], showing: other, graph: DashboardGraph())

        XCTAssertEqual(runtime.tabsToProcess().map(\.id), [other.id], "the shared graph runs once")
    }

    // MARK: - Values from tiles on other tabs

    func testLinkedValueFromATileOnAnotherTabResolves() {
        let person = DashboardTileModel(name: "Alex", kind: .person(PersonTileModel(name: "Alex Doe", role: "", initials: "AD")),
                                        modules: [], offset: .zero)
        let main = DashboardTab(name: "MAIN", tiles: [person])
        let other = DashboardTab(name: "Tab 2", tiles: [])
        let destination = UUID()
        var graph = DashboardGraph()
        graph.links = [GraphLink(fromTileId: person.id, fromPortId: "person.name",
                                 toTileId: destination, toPortId: "node:\(destination.uuidString)", kind: .patch)]
        let runtime = runtime(tabs: [main, other], showing: other, graph: graph)

        let context = runtime.makeExecutionContext(tab: other, graph: graph)

        XCTAssertEqual(context.linkedSourceTextForDestinationNode?(destination, graph), "Alex Doe")
    }
}
