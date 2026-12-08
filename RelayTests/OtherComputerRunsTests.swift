import XCTest
@testable import Relay

/// Automations that belong to another computer don't send from this one: a tab joined from a
/// computer that keeps its own automation, and a dashboard another computer is running.
/// Pressing Fire or a Button tile here is on purpose and still runs.
final class OtherComputerRunsTests: XCTestCase {

    // MARK: - A tab joined from another computer

    private func tab(mode: DashboardTab.AutomationMode, groupID: String?, isOwner: Bool) -> DashboardTab {
        var tab = DashboardTab(name: "Synced", tiles: [])
        tab.automationMode = mode
        tab.syncGroupID = groupID
        tab.syncIsOwner = isOwner
        return tab
    }

    func testAJoinedTabsOwnAutomationRunsOnlyOnItsComputer() {
        let joined = tab(mode: .perTab, groupID: "G", isOwner: false)
        XCTAssertFalse(GraphAutomationRuntime.runsHere(joined, isDeliberate: false), "timer, words, shortcuts")
        XCTAssertTrue(GraphAutomationRuntime.runsHere(joined, isDeliberate: true), "Fire or a Button tile pressed here")
    }

    func testTabsThisComputerOwnsRunHere() {
        XCTAssertTrue(GraphAutomationRuntime.runsHere(tab(mode: .perTab, groupID: "G", isOwner: true), isDeliberate: false))
        XCTAssertTrue(GraphAutomationRuntime.runsHere(tab(mode: .perTab, groupID: nil, isOwner: false), isDeliberate: false))
    }

    func testAJoinedTabOnTheSharedBoardRunsThisComputersBoard() {
        // Its tiles aren't on this computer's board; the board's own triggers keep running.
        XCTAssertTrue(GraphAutomationRuntime.runsHere(tab(mode: .universal, groupID: "G", isOwner: false), isDeliberate: false))
    }

    // MARK: - A dashboard another computer is running

    func testSendsAreHeldWhileAnotherComputerRunsTheDashboard() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .alwaysSend }
        runtime.setLiveMode(true)

        runtime.setOtherComputerRunning("FOH Mac")
        XCTAssertFalse(runtime.allowsOutsideSends(userInfo: ["eventKind": "keystroke.trigger"]))
        XCTAssertEqual(runtime.outsideSendHold(userInfo: [:]), .held("FOH Mac runs automations"))
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: ["eventKind": "manual.trigger"]), "Fire pressed here")

        runtime.setOtherComputerRunning(nil)
        XCTAssertTrue(runtime.allowsOutsideSends(userInfo: [:]))
    }

    func testEditModeHoldStillSaysLiveModeIsOff() {
        let runtime = GraphAutomationRuntime.makeForTesting()
        runtime.outsideActionPolicy = { .holdOutsideLiveMode }
        runtime.setLiveMode(false)
        XCTAssertEqual(runtime.outsideSendHold(userInfo: [:]), .heldOutsideLiveMode)
        XCTAssertNil(runtime.outsideSendHold(userInfo: ["eventKind": "manual.trigger"]))
    }
}
