import XCTest
@testable import Relay

/// Outside Live mode, automations keep running but actions that leave this computer wait,
/// so editing a dashboard can't send to a console. Pressing Fire or a Button tile is on
/// purpose and still sends.
final class OutsideActionPolicyTests: XCTestCase {

    // MARK: - When a firing may send outside

    func testHoldingSendsOnlyInLiveModeOrOnPurpose() {
        let hold = OutsideActionPolicy.holdOutsideLiveMode
        XCTAssertFalse(hold.sendsOutside(isLiveMode: false, isDeliberate: false), "edit mode, from a trigger")
        XCTAssertTrue(hold.sendsOutside(isLiveMode: false, isDeliberate: true), "edit mode, Fire or Button")
        XCTAssertTrue(hold.sendsOutside(isLiveMode: true, isDeliberate: false), "Live mode")
    }

    func testAlwaysSendIsTodaysBehavior() {
        XCTAssertTrue(OutsideActionPolicy.alwaysSend.sendsOutside(isLiveMode: false, isDeliberate: false))
    }

    func testHoldingIsTheDefault() {
        let defaults = UserDefaults(suiteName: "OutsideActionPolicyTests-\(UUID().uuidString)")!
        XCTAssertEqual(OutsideActionPolicy.current(defaults: defaults), .holdOutsideLiveMode)
        defaults.set(OutsideActionPolicy.alwaysSend.rawValue, forKey: OutsideActionPolicy.storageKey)
        XCTAssertEqual(OutsideActionPolicy.current(defaults: defaults), .alwaysSend)
    }

    // MARK: - Which firings are on purpose

    func testFireButtonAndButtonTilesAreOnPurpose() {
        XCTAssertTrue(OutsideActionPolicy.isDeliberate(userInfo: ["eventKind": "manual.trigger"]))
        XCTAssertTrue(OutsideActionPolicy.isDeliberate(userInfo: [TriggerNodeUserInfoKeys.source: "canvas.button"]))
    }

    func testEnteringAndLeavingLiveModeAreOnPurpose() {
        // Exit Live Mode triggers fire just after Live mode turns off; pressing Live is on purpose.
        XCTAssertTrue(OutsideActionPolicy.isDeliberate(userInfo: [TriggerNodeUserInfoKeys.source: "runtime.appState.exitLiveMode"]))
        XCTAssertTrue(OutsideActionPolicy.isDeliberate(userInfo: [TriggerNodeUserInfoKeys.source: "runtime.appState.enterLiveMode"]))
        XCTAssertFalse(OutsideActionPolicy.isDeliberate(userInfo: [TriggerNodeUserInfoKeys.source: "runtime.appState.tabSwitch"]))
        XCTAssertFalse(OutsideActionPolicy.isDeliberate(userInfo: [TriggerNodeUserInfoKeys.source: "runtime.appState.appLaunch"]))
    }

    func testTriggersFromOutsideAreNotOnPurpose() {
        XCTAssertFalse(OutsideActionPolicy.isDeliberate(userInfo: ["eventKind": "keystroke.trigger"]))
        XCTAssertFalse(OutsideActionPolicy.isDeliberate(userInfo: ["matchedRuleId": UUID()]))
        XCTAssertFalse(OutsideActionPolicy.isDeliberate(userInfo: [:]))
    }

    // MARK: - Which actions leave this computer

    func testActionsThatLeaveThisComputerAreHeld() {
        for key in ["action.sendAllConsoles", "action.oscSend", "action.midiSend", "action.httpRequest",
                    "action.klang", "action.proPresenterTrigger", "action.resolumeTrigger",
                    "action.shureSend", "action.sennheiserSend", "action.smartLightControl",
                    "action.appControl", "action.lanNotify"] {
            XCTAssertTrue(OutsideActionPolicy.leavesThisComputer(actionKey: key), key)
        }
    }

    func testActionsThatStayOnThisComputerRun() {
        XCTAssertFalse(OutsideActionPolicy.leavesThisComputer(actionKey: "action.setVariable"))
        XCTAssertFalse(OutsideActionPolicy.leavesThisComputer(actionKey: "action.notify"))
    }

    func testCompanionIsHeldOutsideLiveMode() {
        XCTAssertTrue(OutsideActionPolicy.leavesThisComputer(actionKey: "action.companion"))
    }

    func testAnUnknownActionIsHeldToBeSafe() {
        XCTAssertTrue(OutsideActionPolicy.leavesThisComputer(actionKey: "action.somethingNew"))
    }
}
