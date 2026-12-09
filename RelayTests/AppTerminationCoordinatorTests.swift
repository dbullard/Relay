#if os(macOS)
import XCTest
@testable import Relay

/// Quit got stuck when the document flow decided inside applicationShouldTerminate(_:)
/// (an untouched blank dashboard): it replied before .terminateLater was returned, so
/// AppKit waited forever. A decision made while still inside must come back as the
/// return value instead of an early reply. Only the paths that don't call NSApp are tested.
@MainActor
final class AppTerminationCoordinatorTests: XCTestCase {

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
}
#endif
