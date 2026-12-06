import XCTest
@testable import Relay

/// Where the tile loads a clip's thumbnail from. Resolume's REST API lives under /api/v1, and
/// not every version puts a path in the clip's thumbnail object.
final class ResolumeThumbnailURLTests: XCTestCase {
    private let base = URL(string: "http://192.0.2.20:8080")!

    private func clip(id: Int64? = 101, path: String?, empty: Bool = false) -> ResolumeClipSlot {
        ResolumeClipSlot(
            id: id, layerIndex: 1, clipIndex: 1, name: "C", isEmpty: empty, isPlaying: true,
            positionParamID: nil, positionMs: nil, durationMs: nil, thumbnailPath: path
        )
    }

    func test_givenPathIsServedUnderTheAPI() {
        XCTAssertEqual(clip(path: "/composition/layers/1/clips/1/thumbnail").thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/layers/1/clips/1/thumbnail")
        XCTAssertEqual(clip(path: "/api/v1/composition/clips/by-id/7/thumbnail").thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/7/thumbnail")
    }

    func test_noPath_usesTheClipsByIDThumbnail() {
        XCTAssertEqual(clip(id: 101, path: nil).thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/101/thumbnail")
        XCTAssertEqual(clip(id: 101, path: "  ").thumbnailURL(base: base)?.absoluteString,
                       "http://192.0.2.20:8080/api/v1/composition/clips/by-id/101/thumbnail")
    }

    func test_noThumbnailForPlaceholdersEmptySlotsOrUnknownClips() {
        XCTAssertNil(clip(path: "/composition/thumbnail/dummy").thumbnailURL(base: base))
        XCTAssertNil(clip(path: nil, empty: true).thumbnailURL(base: base))
        XCTAssertNil(clip(id: nil, path: nil).thumbnailURL(base: base))
    }
}
