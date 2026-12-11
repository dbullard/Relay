import XCTest
@testable import Relay

final class RowReorderTests: XCTestCase {
    func testDropDestinationCountsRowsAboveThePointer() {
        let mids: [CGFloat?] = [100, 150, 200]
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 50, rowMidYs: mids), 0)
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 120, rowMidYs: mids), 1)
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 260, rowMidYs: mids), 3)
        // Rows scrolled out above keep their place; ones below stop the count.
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 50, rowMidYs: [nil, 100, 150]), 1)
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 500, rowMidYs: [100, 150, nil]), 2)
        XCTAssertEqual(RowReorder.dropDestination(pointerY: 10, rowMidYs: [nil, nil]), 0)
    }

    func testNoOpIsJustAboveOrJustBelowTheRow() {
        XCTAssertTrue(RowReorder.isNoOp(from: 2, destination: 2))
        XCTAssertTrue(RowReorder.isNoOp(from: 2, destination: 3))
        XCTAssertFalse(RowReorder.isNoOp(from: 2, destination: 1))
        XCTAssertFalse(RowReorder.isNoOp(from: 2, destination: 4))
    }

    func testFinalIndexAccountsForTheRowLeavingItsPlace() {
        // Row 0 dropped at the end of 3 rows ends up last (index 2).
        XCTAssertEqual(RowReorder.finalIndex(from: 0, destination: 3), 2)
        // Row 2 dropped before row 0 ends up first.
        XCTAssertEqual(RowReorder.finalIndex(from: 2, destination: 0), 0)
        XCTAssertEqual(RowReorder.finalIndex(from: 1, destination: 3), 2)
    }
}
