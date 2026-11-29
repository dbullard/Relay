import XCTest
@testable import Relay

@MainActor
final class ProPresenterNextSlideTests: XCTestCase {
    private typealias Identity = ProPresenterService.ProPresenterSlideIdentity
    private typealias GroupRange = ProPresenterService.ProPresenterGroupRange

    /// Verse (slides 1-3, slide 3 disabled), Chorus (slides 4-5).
    private let ranges = [
        GroupRange(start: 1, end: 3, name: "Verse", color: nil, slideTexts: ["a", "b", "c"], slideUUIDs: [], slideEnabled: [true, true, false]),
        GroupRange(start: 4, end: 5, name: "Chorus", color: nil, slideTexts: ["d", "e"], slideUUIDs: [], slideEnabled: [true, true])
    ]

    func testNextSkipsDisabledSlide() {
        // Raw index 1 is Verse slide 2; raw 2 is disabled, so ProPresenter goes to raw 3 (Chorus).
        XCTAssertEqual(Identity.nextEnabledRawIndex(after: 1, ranges: ranges, total: nil), 3)
    }

    func testNextIsPlainIncrementWhenEnabled() {
        XCTAssertEqual(Identity.nextEnabledRawIndex(after: 0, ranges: ranges, total: nil), 1)
    }

    func testNoNextAfterLastSlide() {
        XCTAssertNil(Identity.nextEnabledRawIndex(after: 4, ranges: ranges, total: nil))
    }

    func testNoNextWhenOnlyDisabledSlidesRemain() {
        let tail = [
            GroupRange(start: 1, end: 3, name: "Song", color: nil, slideTexts: [], slideUUIDs: [], slideEnabled: [true, false, false])
        ]
        XCTAssertNil(Identity.nextEnabledRawIndex(after: 0, ranges: tail, total: nil))
    }

    func testRangesWithoutEnabledFlagsTreatEverySlideAsEnabled() {
        let legacy = [
            GroupRange(start: 1, end: 3, name: "Song", color: nil, slideTexts: [], slideUUIDs: [])
        ]
        XCTAssertEqual(Identity.nextEnabledRawIndex(after: 1, ranges: legacy, total: nil), 2)
    }

    func testWithoutRangesUsesTotalAsTheEnd() {
        XCTAssertEqual(Identity.nextEnabledRawIndex(after: 19, ranges: [], total: 21), 20)
        XCTAssertNil(Identity.nextEnabledRawIndex(after: 20, ranges: [], total: 21))
    }

    func testWithoutRangesOrTotalIncrements() {
        XCTAssertEqual(Identity.nextEnabledRawIndex(after: 7, ranges: [], total: nil), 8)
    }

    func testRangeContainingRawIndexIsZeroBased() {
        XCTAssertEqual(Identity.range(containingRawIndex: 0, in: ranges)?.name, "Verse")
        XCTAssertEqual(Identity.range(containingRawIndex: 3, in: ranges)?.name, "Chorus")
        XCTAssertNil(Identity.range(containingRawIndex: 5, in: ranges))
    }

    // MARK: - Trigger snapshot

    func testChangeSnapshotUsesLiveGroupNotTileLabel() {
        var state = ProPresenterService.State()
        state.status.slideLabel = "Next"
        state.status.slideIndex = 4
        state.triggerSlideIndex = 3
        state.triggerGroupName = "Chorus"

        let snapshot = ProPresenterService.changeSnapshot(from: state)

        XCTAssertEqual(snapshot.slideLabel, "Chorus")
        XCTAssertEqual(snapshot.slideIndex, 3)
    }
}
