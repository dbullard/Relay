import XCTest
@testable import Relay

/// Where the tile loads a clip's thumbnail from. Matches Resolume's REST docs (7.23) and its
/// example app: `/api/v1/composition/clips/by-id/<id>/thumbnail/<last_update>`, with nothing to
/// load for clips that only have Resolume's shared default image.
final class ResolumeThumbnailURLTests: XCTestCase {
    private let base = URL(string: "http://192.0.2.20:8080")!

    private func clip(id: Int64? = 101, lastUpdate: String? = nil, isDefault: Bool = false, empty: Bool = false) -> ResolumeClipSlot {
        ResolumeClipSlot(
            id: id, layerIndex: 1, clipIndex: 1, name: "C", isEmpty: empty, isPlaying: true,
            positionParamID: nil, positionMs: nil, durationMs: nil,
            thumbnailLastUpdate: lastUpdate, thumbnailIsDefault: isDefault
        )
    }

    func test_lastUpdateIsPartOfTheURL_soANewThumbnailIsFetched() {
        XCTAssertEqual(clip(lastUpdate: "1733400000000").thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/101/thumbnail/1733400000000")
    }

    func test_withoutLastUpdate_usesTheLatestThumbnail() {
        XCTAssertEqual(clip().thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/101/thumbnail")
        XCTAssertEqual(clip(lastUpdate: " ").thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/101/thumbnail")
    }

    func test_noThumbnailForDefaultImagesEmptySlotsOrUnknownClips() {
        XCTAssertNil(clip(lastUpdate: "5", isDefault: true).thumbnailURL(base: base))
        XCTAssertNil(clip(empty: true).thumbnailURL(base: base))
        XCTAssertNil(clip(id: nil).thumbnailURL(base: base))
        XCTAssertNil(clip().thumbnailURL(base: nil))
    }
}
