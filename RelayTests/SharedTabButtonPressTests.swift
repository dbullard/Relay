import XCTest
@testable import Relay

/// A Button tile on a joined tab runs the host's automation (audit finding T1).
@MainActor
final class SharedTabButtonPressTests: XCTestCase {
    private let module = UUID(), first = UUID(), second = UUID(), action = UUID()

    private func tab(isHost: Bool = true, buttons: [UUID]? = nil, group: String? = "GROUP") -> DashboardTab {
        let model = ButtonModuleModel(id: module, buttons: (buttons ?? [first, second]).map { ButtonConfig(id: $0, title: "Go") })
        let tile = DashboardTileModel(
            id: UUID(), kind: .empty, modules: [DashboardModuleModel(kind: .button(model), order: 0, id: module)], offset: .zero)
        var tab = DashboardTab(name: "Stage", tiles: [tile])
        tab.automationMode = .universal
        tab.syncGroupID = group
        tab.syncIsOwner = isHost
        return tab
    }

    /// One automation, from the first button.
    private func board(port: String? = nil, isEnabled: Bool = true) -> DashboardGraph {
        var graph = DashboardGraph()
        graph.moduleGroupNodeInstances = [.init(id: action, groupKey: "action.oscSend")]
        var link = GraphLink(
            fromTileId: module, fromPortId: port ?? GraphAutomationTraversal.buttonOutputPortId(nodeId: module, buttonConfigId: first),
            toTileId: action, toPortId: "node:\(action.uuidString)", kind: .automation)
        link.isEnabled = isEnabled
        graph.links = [link]
        return graph
    }

    private func runtime(_ tab: DashboardTab, board: DashboardGraph) -> GraphAutomationRuntime {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.setActiveTabsSnapshot([tab], selectedTabId: tab.id)
        runtime.setUniversalGraph(board)
        return runtime
    }

    private func press(_ button: UUID, group: String = "GROUP", from name: String = "BOH") -> ForwardedButtonPress {
        ForwardedButtonPress(groupID: group, moduleID: module, buttonID: button, fromDeviceName: name)
    }

    private func firesWhile(_ work: () -> Void) -> [[AnyHashable: Any]] {
        var fires: [[AnyHashable: Any]] = []
        let token = NotificationCenter.default.addObserver(
            forName: TriggerNodeNotifications.fired, object: nil, queue: nil
        ) { [module] note in
            guard note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID == module else { return }
            fires.append(note.userInfo ?? [:])
        }
        work()
        NotificationCenter.default.removeObserver(token)
        return fires
    }

    // MARK: On the host

    func testTheHostRunsAPressFromAJoinedComputer() {
        let runtime = runtime(tab(), board: board())
        var answer: ButtonPressAnswer?
        let fires = firesWhile { answer = runtime.receiveForwardedButtonPress(press(first)) }
        XCTAssertEqual(answer, .ran)
        XCTAssertEqual(fires.count, 1)
        XCTAssertEqual(fires.first?["buttonConfigId"] as? UUID, first)
        XCTAssertEqual(fires.first?["forwardedFrom"] as? String, "BOH")
        XCTAssertTrue(OutsideActionPolicy.isPress(userInfo: fires.first ?? [:]), "Counts as a press, like one on the host")
    }

    func testATileWithOneButtonRunsFromItsNode() {
        let runtime = runtime(tab(buttons: [first]), board: board(port: "node:\(module.uuidString)"))
        var answer: ButtonPressAnswer?
        let fires = firesWhile { answer = runtime.receiveForwardedButtonPress(press(first)) }
        XCTAssertEqual(answer, .ran)
        XCTAssertNil(fires.first?["buttonConfigId"])
    }

    func testAButtonWithNoAutomationSaysSo() {
        let runtime = runtime(tab(), board: board())
        XCTAssertTrue(firesWhile { XCTAssertEqual(runtime.receiveForwardedButtonPress(press(second)), .nothingLinked) }.isEmpty)
        let off = self.runtime(tab(), board: board(isEnabled: false))
        XCTAssertEqual(off.receiveForwardedButtonPress(press(first)), .nothingLinked)
    }

    func testOnlyATabThisComputerSharesTakesPresses() {
        for (tab, press) in [
            (tab(isHost: false), press(first)), (tab(group: nil), press(first)),
            (tab(), press(first, group: "OTHER")), (tab(), press(UUID()))
        ] {
            let runtime = runtime(tab, board: board())
            XCTAssertTrue(firesWhile { XCTAssertEqual(runtime.receiveForwardedButtonPress(press), .refused) }.isEmpty)
        }
    }

    func testTheHostKnowsWhichButtonsRunSomething() {
        XCTAssertEqual(runtime(tab(), board: board()).automatedButtonIDs(onSharedTab: "GROUP"), [first])
        XCTAssertEqual(runtime(tab(isHost: false), board: board()).automatedButtonIDs(onSharedTab: "GROUP"), [])
    }

    // MARK: On the joined computer

    func testAPressGoesToTheHostUnlessItRunsHere() {
        XCTAssertTrue(SharedTabButtonPress.goesToHost(tab(isHost: false), hasAutomationHere: false))
        XCTAssertFalse(SharedTabButtonPress.goesToHost(tab(isHost: false), hasAutomationHere: true), "Never twice")
        XCTAssertFalse(SharedTabButtonPress.goesToHost(tab(), hasAutomationHere: false))
        XCTAssertFalse(SharedTabButtonPress.goesToHost(tab(isHost: false, group: nil), hasAutomationHere: false))
        var own = tab(isHost: false)
        own.automationMode = .perTab
        XCTAssertFalse(SharedTabButtonPress.goesToHost(own, hasAutomationHere: false), "Its automation came with the tab")
    }

    func testAPressThatDidntArriveSaysSo() {
        let away = SharedTabButtonPress.result(status: nil, hostName: "FOH", onNetwork: false)
        func message(_ result: SharedTabButtonPress.Result, commands: Bool = false, automated: Bool? = nil) -> String? {
            SharedTabButtonPress.message(for: result, hostName: "FOH", hasOwnCommands: commands, isAutomatedOnHost: automated)
        }
        XCTAssertEqual(message(away), "FOH isn’t on the network. This button’s automation runs there, so it didn’t run.")
        XCTAssertNotNil(message(away, commands: true, automated: true))
        XCTAssertNil(message(away, commands: true), "Its own commands were sent, and nothing more is known to be missing")
        XCTAssertNil(message(away, automated: false))
        XCTAssertNil(message(.ran))
        XCTAssertNil(message(.nothingLinked))
    }

    func testTheHostsAnswers() {
        func result(_ status: Int?) -> SharedTabButtonPress.Result { SharedTabButtonPress.result(status: status, hostName: "FOH") }
        XCTAssertEqual(result(202), .ran)
        XCTAssertEqual(result(200), .nothingLinked)
        XCTAssertEqual(result(nil), .notDelivered("FOH didn’t answer."))
        XCTAssertEqual(result(409), .notDelivered("FOH isn’t sharing this tab right now."))
        XCTAssertEqual(result(404), .notDelivered("FOH has Linked Computers turned off, or runs an older Relay."))
    }
}
