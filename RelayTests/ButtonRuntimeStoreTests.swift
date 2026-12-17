import XCTest
@testable import Relay

@MainActor
final class ButtonRuntimeStoreTests: XCTestCase {
    private let center = NotificationCenter()
    private let module = UUID()
    private let button = UUID()

    private func post(_ name: Notification.Name, button: UUID? = nil, message: String? = nil) {
        var info: [AnyHashable: Any] = [
            ActionNodeUserInfoKeys.nodeId: module,
            "buttonConfigId": button ?? self.button
        ]
        if let message { info[ActionNodeUserInfoKeys.errorMessage] = message }
        center.post(name: name, object: nil, userInfo: info)
    }

    func test_sameButton_sameState() {
        let store = ButtonRuntimeStore(center: center)
        let state = store.state(moduleNodeId: module, buttonId: button)
        XCTAssertTrue(state === store.state(moduleNodeId: module, buttonId: button))
        XCTAssertFalse(state === store.state(moduleNodeId: module, buttonId: UUID()))
        XCTAssertFalse(state === store.state(moduleNodeId: UUID(), buttonId: button))
    }

    func test_failureWithNoViewOnScreen_isKept() {
        let store = ButtonRuntimeStore(center: center)
        post(ActionNodeNotifications.appControlStarted)
        XCTAssertTrue(store.state(moduleNodeId: module, buttonId: button).isRunning)
        post(ActionNodeNotifications.appControlFailed, message: "No reply")
        let state = store.state(moduleNodeId: module, buttonId: button)
        XCTAssertEqual(state.errorMessage, "No reply")
        XCTAssertFalse(state.isRunning)
    }

    func test_failureWithNoMessage_saysActionFailed() {
        let store = ButtonRuntimeStore(center: center)
        post(ActionNodeNotifications.appControlFailed)
        XCTAssertEqual(store.state(moduleNodeId: module, buttonId: button).errorMessage, "Action failed")
    }

    func test_failureForAnotherButton_isIgnored() {
        let store = ButtonRuntimeStore(center: center)
        post(ActionNodeNotifications.appControlFailed, button: UUID(), message: "No reply")
        XCTAssertNil(store.state(moduleNodeId: module, buttonId: button).errorMessage)
    }

    func test_newRun_clearsTheFailure() {
        let state = ButtonRuntimeState()
        state.finish(failure: "x")
        XCTAssertTrue(state.failedRecently)
        state.begin(showsRunning: true, badgeSeconds: nil)
        XCTAssertNil(state.errorMessage)
        XCTAssertFalse(state.failedRecently)
        XCTAssertTrue(state.isRunning)
    }

    func test_success_clearsTheFailure() {
        let state = ButtonRuntimeState()
        state.finish(failure: "x")
        state.finish(failure: nil)
        XCTAssertNil(state.errorMessage)
        XCTAssertTrue(state.succeededRecently)
        XCTAssertFalse(state.failedRecently)
    }

    func test_badge_clearsAfterItsTime() async throws {
        let state = ButtonRuntimeState()
        state.begin(showsRunning: false, badgeSeconds: 0.2)
        state.finish(failure: "x")
        XCTAssertTrue(state.failedRecently)
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertFalse(state.failedRecently)
        XCTAssertFalse(state.succeededRecently)
        XCTAssertEqual(state.errorMessage, "x", "only the badge goes away by itself")
    }

    func test_noBadge_keepsTheResultUntilTheNextRun() async throws {
        let state = ButtonRuntimeState()
        state.begin(showsRunning: false, badgeSeconds: nil)
        state.finish(failure: "x")
        try await Task.sleep(for: .seconds(0.4))
        XCTAssertTrue(state.failedRecently)
    }

    func test_olderBadge_doesNotClearANewerResult() async throws {
        let state = ButtonRuntimeState()
        state.begin(showsRunning: false, badgeSeconds: 0.2)
        state.finish(failure: "x")
        state.begin(showsRunning: false, badgeSeconds: nil)
        state.finish(failure: nil)
        try await Task.sleep(for: .seconds(0.5))
        XCTAssertTrue(state.succeededRecently)
    }

    func test_reset_clearsEverything_andLateResultsDontReturn() {
        let store = ButtonRuntimeStore(center: center)
        let held = store.state(moduleNodeId: module, buttonId: button)
        held.isToggleOn = true
        store.reset()
        held.finish(failure: "late")
        let fresh = store.state(moduleNodeId: module, buttonId: button)
        XCTAssertNil(fresh.errorMessage)
        XCTAssertFalse(fresh.isToggleOn)
    }

    /// Reopening the same dashboard keeps its button views mounted, so a reset has to make
    /// them look their state up again.
    func test_reset_redrawsButtonsStillOnScreen() {
        let store = ButtonRuntimeStore(center: center)
        let changed = expectation(description: "reset is observed")
        withObservationTracking {
            _ = store.state(moduleNodeId: module, buttonId: button)
        } onChange: { changed.fulfill() }
        store.reset()
        wait(for: [changed], timeout: 1)
    }

    /// Pressing one button must not redraw the others.
    func test_newButton_doesNotRedrawOthers() {
        let store = ButtonRuntimeStore(center: center)
        withObservationTracking {
            _ = store.state(moduleNodeId: module, buttonId: button)
        } onChange: { XCTFail("unrelated button caused a redraw") }
        store.state(moduleNodeId: module, buttonId: UUID()).isToggleOn = true
    }

    func test_title_usesTheWordingForItsState() {
        var config = ButtonConfig(title: "Stream")
        XCTAssertEqual(ButtonItemView.title(for: config, isActive: true), "Stream")
        config.statePresentation.activeTitle = " Streaming "
        XCTAssertEqual(ButtonItemView.title(for: config, isActive: true), "Streaming")
        XCTAssertEqual(ButtonItemView.title(for: config, isActive: false), "Stream")
    }
}
