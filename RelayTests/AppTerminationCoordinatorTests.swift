#if os(macOS)
import XCTest
@testable import Relay

/// Quit got stuck when the document flow decided inside applicationShouldTerminate(_:)
/// (an untouched blank dashboard): it replied before .terminateLater was returned, so
/// AppKit waited forever. A decision made while still inside must come back as the
/// return value instead of an early reply. Only the paths that don't call NSApp are tested.
@MainActor
final class AppTerminationCoordinatorTests: XCTestCase {

    /// The Dock's Quit, logging out and scripts were refused by AppKit while Home (a sheet)
    /// was open, so they go through Relay's own Quit, which closes the sheet first.
    func testQuitFromOutsideWithASheetOpenUsesRelaysOwnQuit() {
        XCTAssertEqual(AppTerminationCoordinator.routeForQuitFromOutside(sheetOpen: true), .relayQuit)
    }

    func testQuitFromOutsideWithNoSheetUsesAppKitsQuit() {
        XCTAssertEqual(AppTerminationCoordinator.routeForQuitFromOutside(sheetOpen: false), .appKitQuit)
    }

    func testQuitDecidedInsideShouldTerminateIsReturnedNotReplied() {
        let coordinator = AppTerminationCoordinator()
        coordinator.beginInteractiveTermination()
        let decision = coordinator.runInsideShouldTerminate {
            coordinator.continueTermination()
        }
        XCTAssertEqual(decision, true)
        XCTAssertFalse(coordinator.isAwaitingReply)
    }

    func testCancelDecidedInsideShouldTerminateIsReturned() {
        let coordinator = AppTerminationCoordinator()
        coordinator.beginInteractiveTermination()
        let decision = coordinator.runInsideShouldTerminate {
            coordinator.cancelTermination()
        }
        XCTAssertEqual(decision, false)
        XCTAssertFalse(coordinator.isAwaitingReply)
    }

    func testNoDecisionYetMeansTerminateLater() {
        let coordinator = AppTerminationCoordinator()
        coordinator.beginInteractiveTermination()
        let decision = coordinator.runInsideShouldTerminate {
            // The flow shows a "Save changes?" alert and replies later.
        }
        XCTAssertNil(decision)
        XCTAssertTrue(coordinator.isAwaitingReply)
    }

    /// AppKit quits on a terminate(_:) made while the delegate's own quit warning is
    /// still open, without asking the delegate again, so Cmd+Q (or Relay's Quit) pressed
    /// over "Quit Relay while sharing … with a DiGiCo iPad?" quit even if Cancel came next.
    func testQuitAskedForWhileQuitWarningIsOpenIsDropped() {
        let coordinator = AppTerminationCoordinator()
        var terminations = 0
        coordinator.terminate = { terminations += 1 }

        let quit = coordinator.confirmQuit {
            XCTAssertTrue(coordinator.isConfirmingQuit)
            coordinator.continueTermination() // Cmd+Q while the warning is up
            return false // then Cancel
        }

        XCTAssertFalse(quit)
        XCTAssertEqual(terminations, 0)
        XCTAssertFalse(coordinator.shouldAllowImmediateTermination)
        XCTAssertFalse(coordinator.isConfirmingQuit)

        // Once the warning has closed, Relay's own Quit works again.
        coordinator.continueTermination()
        XCTAssertEqual(terminations, 1)
        XCTAssertTrue(coordinator.shouldAllowImmediateTermination)
    }

    func testQuitWarningAnswerIsReturned() {
        let coordinator = AppTerminationCoordinator()
        XCTAssertTrue(coordinator.confirmQuit { true })
        XCTAssertFalse(coordinator.confirmQuit { false })
    }

    /// An update waiting to install used to quit before the iPad warning was asked.
    func testUpdateWaitingStillAsksTheQuitWarningFirst() {
        let coordinator = AppTerminationCoordinator()
        var asked = 0

        XCTAssertEqual(coordinator.answerBeforeDocumentFlow(updateWaiting: true, ask: { asked += 1; return false }), .terminateCancel)
        XCTAssertEqual(asked, 1)

        XCTAssertEqual(coordinator.answerBeforeDocumentFlow(updateWaiting: true, ask: { asked += 1; return true }), .terminateNow)
        XCTAssertEqual(asked, 2)
    }

    func testNoUpdateWaitingGoesOnToTheDocumentFlow() {
        let coordinator = AppTerminationCoordinator()
        XCTAssertNil(coordinator.answerBeforeDocumentFlow(updateWaiting: false, ask: { true }))
        XCTAssertEqual(coordinator.answerBeforeDocumentFlow(updateWaiting: false, ask: { false }), .terminateCancel)
    }

    func testCancelledWarningClearsAnEarlierQuitGoAhead() {
        let coordinator = AppTerminationCoordinator()
        coordinator.terminate = {}
        coordinator.continueTermination() // Relay's Quit: answer .terminateNow next time
        XCTAssertTrue(coordinator.shouldAllowImmediateTermination)
        _ = coordinator.answerBeforeDocumentFlow(updateWaiting: false, ask: { false })
        XCTAssertFalse(coordinator.shouldAllowImmediateTermination)
    }
}

/// Sparkle's relaunch retried NSApp.terminate every second. With the iPad warning asked
/// first, a retry while it's open would quit without its answer, and one after Cancel
/// would ask again and again.
final class SparkleRelaunchCoordinatorTests: XCTestCase {

    func testRelaunchQuitsWhenNoWarningIsOpen() {
        let sparkle = SparkleRelaunchCoordinator()
        sparkle.markRelaunchRequested()
        XCTAssertTrue(sparkle.isUpdateWaitingToQuit)
        XCTAssertEqual(sparkle.nextRelaunchQuitStep(attempt: 0, isConfirmingQuit: false), .quit)
    }

    func testRelaunchWaitsWhileTheWarningIsOpen() {
        let sparkle = SparkleRelaunchCoordinator()
        sparkle.markRelaunchRequested()
        XCTAssertEqual(sparkle.nextRelaunchQuitStep(attempt: 3, isConfirmingQuit: true), .wait)
    }

    func testCancelAtTheWarningStopsTheRelaunch() {
        let sparkle = SparkleRelaunchCoordinator()
        sparkle.markRelaunchRequested()
        sparkle.cancelRelaunch()
        XCTAssertEqual(sparkle.nextRelaunchQuitStep(attempt: 1, isConfirmingQuit: false), .stop)
        // The update still installs at the next quit.
        XCTAssertTrue(sparkle.isUpdateWaitingToQuit)

        // A new relaunch from Sparkle starts trying again.
        sparkle.markRelaunchRequested()
        XCTAssertEqual(sparkle.nextRelaunchQuitStep(attempt: 0, isConfirmingQuit: false), .quit)
    }

    func testCancelWithoutARelaunchChangesNothing() {
        let sparkle = SparkleRelaunchCoordinator()
        sparkle.cancelRelaunch()
        XCTAssertFalse(sparkle.isRelaunchCancelled)
        XCTAssertFalse(sparkle.isUpdateWaitingToQuit)
    }

    func testRelaunchGivesUpAfterTwentyAttempts() {
        let sparkle = SparkleRelaunchCoordinator()
        sparkle.markRelaunchRequested()
        XCTAssertEqual(sparkle.nextRelaunchQuitStep(attempt: 20, isConfirmingQuit: false), .stop)
    }
}
#endif
