import XCTest
@testable import Relay

/// Duplicate, Paste and reveal-from-search replace the tile selection. An open inspector
/// must follow, or it keeps editing a tile that is no longer selected.
final class InspectorTileFollowTests: XCTestCase {
    private let a = UUID(), b = UUID(), aCopy = UUID(), bCopy = UUID()

    func test_duplicate_editsTheCopyOfTheTileBeingEdited() {
        let id = InspectorTileFollow.editingTile(
            selection: [aCopy, bCopy], previous: b, copyOf: [a: aCopy, b: bCopy]
        )
        XCTAssertEqual(id, bCopy)
    }

    func test_newSelection_withoutACopy_editsItsFirstTile() {
        XCTAssertEqual(InspectorTileFollow.editingTile(selection: [aCopy, bCopy], previous: UUID()), aCopy)
    }

    func test_tileStillSelected_staysBeingEdited() {
        XCTAssertEqual(InspectorTileFollow.editingTile(selection: [a, b], previous: b), b)
    }

    func test_emptySelection_closesTheInspector() {
        XCTAssertNil(InspectorTileFollow.editingTile(selection: [], previous: a))
    }
}
