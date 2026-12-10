import XCTest
@testable import Relay

/// What the Held / Also on badge beside the Live button says.
final class HeldActionsBadgeReasonTests: XCTestCase {
    func testEditingOnTheRunningComputerStillNamesTheOtherComputer() {
        let reason = HeldActionsBadgeReason.make(
            decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]),
            isLive: false,
            policy: .holdOutsideLiveMode
        )
        XCTAssertEqual(reason, .editing(alsoOpenOn: ["FOH’s Mac mini"]))
    }

    func testEditingAloneNamesNoOne() {
        let reason = HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: false, policy: .holdOutsideLiveMode)
        XCTAssertEqual(reason, .editing(alsoOpenOn: []))
    }

    func testLiveRunningComputerShowsAlsoOn() {
        let reason = HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]), isLive: true, policy: .holdOutsideLiveMode)
        XCTAssertEqual(reason, .alsoOpenOn(["FOH’s Mac mini"]))
    }

    func testAlwaysSendWhileEditingShowsAlsoOn() {
        let reason = HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: ["FOH’s Mac mini"]), isLive: false, policy: .alwaysSend)
        XCTAssertEqual(reason, .alsoOpenOn(["FOH’s Mac mini"]))
    }

    func testNothingToSayWhenLiveAndAlone() {
        XCTAssertNil(HeldActionsBadgeReason.make(decision: .runs(alsoOpenOn: []), isLive: true, policy: .holdOutsideLiveMode))
    }

    func testHeldByAnotherComputerWins() {
        let reason = HeldActionsBadgeReason.make(decision: .heldBy("Media Manager"), isLive: false, policy: .holdOutsideLiveMode)
        XCTAssertEqual(reason, .otherComputerRuns("Media Manager"))
    }

    func testEditingHelpTextNamesTheOtherComputer() {
        XCTAssertEqual(
            HeldActionsBadgeReason.editing(alsoOpenOn: ["FOH’s Mac mini"]).help,
            "Live Mode is off: automation sends wait until it\u{2019}s on; also open on FOH’s Mac mini, which holds its sends"
        )
        XCTAssertEqual(HeldActionsBadgeReason.editing(alsoOpenOn: []).help, "Live Mode is off: automation sends wait until it\u{2019}s on")
    }
}
