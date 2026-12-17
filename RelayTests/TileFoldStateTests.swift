import XCTest
@testable import Relay

@MainActor
final class TileFoldStateTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()

    func test_toggle_opensThenFolds() {
        let state = TileFoldState()
        XCTAssertFalse(state.isOpen(a))
        state.toggle(a)
        XCTAssertTrue(state.isOpen(a))
        state.toggle(a)
        XCTAssertFalse(state.isOpen(a))
    }

    func test_openOrder_isKept_andReopeningMovesToTheEnd() {
        let state = TileFoldState()
        state.toggle(a)
        state.toggle(b)
        state.toggle(a)
        state.toggle(a)
        XCTAssertEqual(state.openTileIDs, [b, a])
    }

    func test_foldLast_onlyFoldsTilesOnThisTab() {
        let state = TileFoldState()
        state.toggle(a)
        state.toggle(b)
        XCTAssertTrue(state.foldLast(on: [a]))
        XCTAssertEqual(state.openTileIDs, [b])
    }

    func test_foldLast_foldsTheLastOneOpened() {
        let state = TileFoldState()
        state.toggle(a)
        state.toggle(b)
        XCTAssertTrue(state.foldLast(on: [a, b]))
        XCTAssertEqual(state.openTileIDs, [a])
    }

    func test_foldLast_withNothingOpen_returnsFalse() {
        XCTAssertFalse(TileFoldState().foldLast(on: [a]))
    }

    func test_foldAll() {
        let state = TileFoldState()
        state.toggle(a)
        state.foldAll()
        XCTAssertEqual(state.openTileIDs, [])
    }
}
