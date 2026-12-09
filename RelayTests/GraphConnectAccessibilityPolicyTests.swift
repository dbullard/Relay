import XCTest
@testable import Relay

/// "Connect to <node>" accessibility actions are one button per (node, compatible node) pair.
/// On big boards that overflowed SwiftUI's attribute graph and crashed Relay whenever an
/// accessibility client (VoiceOver, screen sharing, remote control) was attached.
@MainActor
final class GraphConnectAccessibilityPolicyTests: XCTestCase {

    func testTypicalShowBoardKeepsActions() {
        // The FOH board: 11 tiles + 7 graph nodes, 7 of them linkable.
        XCTAssertTrue(GraphConnectAccessibilityPolicy.offersActions(nodeCount: 18, targetCount: 7))
        XCTAssertTrue(GraphConnectAccessibilityPolicy.offersActions(nodeCount: 0, targetCount: 0))
    }

    func testBudgetBoundary() {
        let max = GraphConnectAccessibilityPolicy.maxActions
        XCTAssertTrue(GraphConnectAccessibilityPolicy.offersActions(nodeCount: max / 40, targetCount: 40))
        XCTAssertFalse(GraphConnectAccessibilityPolicy.offersActions(nodeCount: max / 40 + 1, targetCount: 40))
        XCTAssertTrue(GraphConnectAccessibilityPolicy.offersActions(nodeCount: max, targetCount: 1))
        XCTAssertFalse(GraphConnectAccessibilityPolicy.offersActions(nodeCount: max + 1, targetCount: 0))
    }

    func testStressBoardThatCrashedHasNoActions() {
        // 6 tabs × 48 tiles + 480 graph nodes: about 370,000 buttons before the cap.
        XCTAssertFalse(GraphConnectAccessibilityPolicy.offersActions(nodeCount: 768, targetCount: 480))
    }

    func testHugeCountsDoNotOverflow() {
        XCTAssertFalse(GraphConnectAccessibilityPolicy.offersActions(nodeCount: .max, targetCount: .max))
        XCTAssertFalse(GraphConnectAccessibilityPolicy.offersActions(nodeCount: .max, targetCount: 2))
    }

    func testCandidateIdsListEachNodeOnceInOrder() {
        // Console nodes are module-group nodes too, so the candidate list named them twice.
        let console = UUID(), delay = UUID(), toggle = UUID()
        let ids = GraphConnectAccessibilityPolicy.uniqueCandidateIds([console, console, delay, toggle, delay])
        XCTAssertEqual(ids, [console, delay, toggle])
    }

    func testMemoWorksOutTheDecisionOncePerRender() {
        let memo = GraphConnectTargetsMemo()
        var calls = 0
        XCTAssertFalse(memo.offersAccessibilityActions { calls += 1; return false })
        XCTAssertFalse(memo.offersAccessibilityActions { calls += 1; return true })
        XCTAssertEqual(calls, 1)

        memo.reset()
        XCTAssertTrue(memo.offersAccessibilityActions { calls += 1; return true })
        XCTAssertEqual(calls, 2)
    }
}
