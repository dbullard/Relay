import XCTest
@testable import Relay

/// The bookkeeping that lets parallel test processes share one settings snapshot. Pure:
/// nothing here reads or writes real settings or files.
final class TestSettingsLedgerTests: XCTestCase {
    private typealias Ledger = TestSettingsLedger
    private let clean = Ledger.Snapshot(domain: Data("clean".utf8))
    private let dirty = Ledger.Snapshot(domain: Data("test data".utf8))

    func testFirstProcessTakesTheSnapshot() {
        let joined = Ledger.joining(nil, processID: 1, isAlive: { _ in true }, currentDomain: { clean })
        XCTAssertEqual(joined.ledger, Ledger(processIDs: [1], snapshot: clean))
        XCTAssertNil(joined.restoreFirst)
    }

    func testLaterProcessKeepsTheFirstSnapshotEvenAfterTestsWroteData() {
        let first = Ledger(processIDs: [1], snapshot: clean)
        // By now process 1's tests have written test data into the domain.
        let joined = Ledger.joining(first, processID: 2, isAlive: { _ in true }, currentDomain: { dirty })
        XCTAssertEqual(joined.ledger, Ledger(processIDs: [1, 2], snapshot: clean))
        XCTAssertNil(joined.restoreFirst)
    }

    func testOnlyTheLastProcessToFinishRestores() {
        let both = Ledger(processIDs: [1, 2], snapshot: clean)
        let firstOut = Ledger.leaving(both, processID: 1, isAlive: { _ in true })
        XCTAssertEqual(firstOut.ledger, Ledger(processIDs: [2], snapshot: clean))
        XCTAssertNil(firstOut.restore)

        let lastOut = Ledger.leaving(firstOut.ledger!, processID: 2, isAlive: { _ in true })
        XCTAssertNil(lastOut.ledger)
        XCTAssertEqual(lastOut.restore, clean)
    }

    func testProcessThatDiedDoesNotHoldUpTheRestore() {
        let both = Ledger(processIDs: [1, 2], snapshot: clean)
        let left = Ledger.leaving(both, processID: 2, isAlive: { $0 != 1 })
        XCTAssertNil(left.ledger)
        XCTAssertEqual(left.restore, clean)
    }

    func testLedgerLeftByACrashedRunIsRestoredBeforeANewRunStarts() {
        let leftOver = Ledger(processIDs: [7, 8], snapshot: clean)
        let joined = Ledger.joining(leftOver, processID: 20, isAlive: { _ in false }, currentDomain: { dirty })
        XCTAssertEqual(joined.restoreFirst, clean)
        XCTAssertEqual(joined.ledger, Ledger(processIDs: [20], snapshot: clean))
    }

    func testMissingDomainIsRememberedAsMissing() {
        let joined = Ledger.joining(nil, processID: 1, isAlive: { _ in true }, currentDomain: { Ledger.Snapshot(domain: nil) })
        let left = Ledger.leaving(joined.ledger, processID: 1, isAlive: { _ in true })
        XCTAssertEqual(left.restore, Ledger.Snapshot(domain: nil))
    }
}
