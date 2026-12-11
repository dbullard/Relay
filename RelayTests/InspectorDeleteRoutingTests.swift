import XCTest
@testable import Relay

@MainActor
final class InspectorDeleteRoutingTests: XCTestCase {
    func testUnclaimedDeleteFallsThroughToTheCanvas() {
        let routing = InspectorDeleteRouting()
        XCTAssertNil(routing.claimant)
        XCTAssertFalse(routing.performDelete())
    }

    func testClaimantTakesDeleteUntilReleased() {
        let routing = InspectorDeleteRouting()
        let list = UUID()
        var deletes = 0
        routing.claim(owner: list) { deletes += 1; return true }

        XCTAssertTrue(routing.performDelete())
        XCTAssertEqual(deletes, 1)

        routing.release(owner: list)
        XCTAssertFalse(routing.performDelete())
        XCTAssertEqual(deletes, 1)
    }

    func testHandlerWithNothingToDeleteLetsTheCanvasHaveIt() {
        let routing = InspectorDeleteRouting()
        routing.claim(owner: UUID()) { false }
        XCTAssertFalse(routing.performDelete())
    }

    func testReleaseByAnOldOwnerKeepsTheNewClaim() {
        let routing = InspectorDeleteRouting()
        let old = UUID()
        let new = UUID()
        routing.claim(owner: old) { true }
        routing.claim(owner: new) { true }

        routing.release(owner: old)
        XCTAssertEqual(routing.claimant, new)
        XCTAssertTrue(routing.performDelete())
    }
}
