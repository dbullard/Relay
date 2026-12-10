import XCTest
@testable import Relay

/// What the badge beside the Live button says. It shows only when where sends come from isn't
/// what the Live button says, and it names the computer that sends.
final class HeldActionsBadgeReasonTests: XCTestCase {
    func testEditingShowsNoBadgeEvenWithTheDashboardOpenElsewhere() {
        XCTAssertNil(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: false, policy: .holdOutsideLiveMode))
        XCTAssertNil(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]), isLive: false, policy: .holdOutsideLiveMode))
    }

    func testSendingWhileEditingIsTheOneEditModeBadge() {
        XCTAssertEqual(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: false, policy: .alwaysSend), .sendingWhileEditing)
        XCTAssertEqual(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]), isLive: false, policy: .alwaysSend), .sendingWhileEditing)
        XCTAssertNil(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: true, policy: .alwaysSend))
    }

    func testLiveRunningComputerSaysItSends() {
        let reason = HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]), isLive: true, policy: .holdOutsideLiveMode)
        XCTAssertEqual(reason, .alsoOpenOn(["FOH’s Mac mini"]))
        XCTAssertEqual(reason?.title, "Sends from Here")
    }

    func testNothingToSayWhenLiveAndAlone() {
        XCTAssertNil(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: true, policy: .holdOutsideLiveMode))
    }

    func testAnotherComputerSendingIsNamedLiveOrNot() {
        for isLive in [true, false] {
            for policy in OutsideActionPolicy.allCases {
                let reason = HeldActionsBadgeReason.make(decision: .heldBy("Media Manager"), isLive: isLive, policy: policy)
                XCTAssertEqual(reason, .otherComputerRuns("Media Manager"))
                XCTAssertEqual(reason?.title, "Media Manager Sends")
            }
        }
    }

    func testLookingShowsWhileFindingLinkedComputers() {
        XCTAssertEqual(HeldActionsBadgeReason.make(decision: .looking, isLive: false, policy: .holdOutsideLiveMode)?.title,
                       "Finding Linked Computers\u{2026}")
    }

    func testTheTooltipsSayWhoSends() {
        XCTAssertEqual(HeldActionsBadgeReason.otherComputerRuns("FOH").help,
                       "FOH sends this dashboard\u{2019}s automations; this computer doesn\u{2019}t")
        XCTAssertEqual(HeldActionsBadgeReason.alsoOpenOn(["FOH"]).help,
                       "This computer sends this dashboard\u{2019}s automations; FOH doesn\u{2019}t")
        XCTAssertEqual(HeldActionsBadgeReason.alsoOpenOn(["FOH", "BOH"]).help,
                       "This computer sends this dashboard\u{2019}s automations; FOH and BOH don\u{2019}t")
        XCTAssertEqual(HeldActionsBadgeReason.sendingWhileEditing.help,
                       "Live Mode is off, but automations still send to your gear")
    }

    func testNoBadgeSaysHeld() {
        let all: [HeldActionsBadgeReason] = [
            .otherComputerRuns("FOH"), .alsoOpenOn(["FOH"]), .looking, .sendingWhileEditing,
            .triggersNotReaching("FOH", problem: "FOH didn\u{2019}t answer."),
            .differentVersion(["FOH"], thisComputerRuns: true),
        ]
        for reason in all {
            XCTAssertFalse(reason.title.localizedCaseInsensitiveContains("held"), "\(reason): \(reason.title)")
            XCTAssertFalse(reason.help.localizedCaseInsensitiveContains("held"), "\(reason): \(reason.help)")
        }
    }

    func testNodesSayNotSentAndWhy() {
        XCTAssertEqual(GraphActionRunStatus.heldOutsideLiveMode, .held("Live Mode is off"))
        XCTAssertEqual(AutomationRunnerDecision.heldBy("FOH").holdReason, "FOH sends instead")
        XCTAssertEqual(AutomationRunnerDecision.looking.holdReason, "Finding linked computers")
    }

    func testTheSettingIsNamedForWhatItDoes() {
        XCTAssertEqual(OutsideActionPolicy.holdOutsideLiveMode.label, "Don\u{2019}t Send")
        XCTAssertEqual(OutsideActionPolicy.alwaysSend.label, "Send Anyway")
    }
}
