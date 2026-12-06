import XCTest
@testable import Relay

/// The Resolume tile's counter: time left for clips that play once, "Looping" + time played
/// for everything else, and the estimate used between polls.
final class ResolumeCounterTests: XCTestCase {

    private func clip(positionMs: Double?, durationMs: Double?, speed: Double = 1, paused: Bool = false) -> ResolumeClipSlot {
        ResolumeClipSlot(
            id: 1, layerIndex: 1, clipIndex: 1, name: "C", isEmpty: false, isPlaying: true,
            positionParamID: 9, positionMs: positionMs, durationMs: durationMs,
            speed: speed, isPaused: paused, playsOnce: true, thumbnailPath: nil
        )
    }

    func test_format() {
        XCTAssertEqual(ResolumeTimeFormat.string(ms: 79_000), "1:19")
        XCTAssertEqual(ResolumeTimeFormat.string(ms: 3_600_000), "1:00:00")
        XCTAssertEqual(ResolumeTimeFormat.string(ms: 3_599_999), "59:59")
        XCTAssertEqual(ResolumeTimeFormat.string(ms: 0), "0:00")
    }

    func test_playsOnceShowsTimeLeft() {
        let c = ResolumeCounter.make(positionMs: 288_000, durationMs: 300_000, playsOnce: true)
        XCTAssertEqual(c?.timeLeft, "-0:12")
        XCTAssertEqual(c?.played, "4:48")
        XCTAssertEqual(c?.length, "5:00")
        XCTAssertEqual(c?.isLooping, false)
        XCTAssertEqual(c?.progress ?? 0, 0.96, accuracy: 0.0001)
    }

    func test_timeLeftRoundsUpAndPlayedRoundsDown() {
        let c = ResolumeCounter.make(positionMs: 288_800, durationMs: 300_000, playsOnce: true)
        XCTAssertEqual(c?.timeLeft, "-0:12", "11.2 s left shows as 12")
        XCTAssertEqual(c?.played, "4:48")
    }

    func test_loopingHasNoTimeLeft() {
        let c = ResolumeCounter.make(positionMs: 79_000, durationMs: 240_000, playsOnce: false)
        XCTAssertNil(c?.timeLeft)
        XCTAssertEqual(c?.isLooping, true)
        XCTAssertEqual(c?.played, "1:19")
        XCTAssertEqual(c?.length, "4:00")
    }

    func test_zeroDuration_hasNoCounter() {
        XCTAssertNil(ResolumeCounter.make(positionMs: 0, durationMs: 0, playsOnce: true))
        XCTAssertNil(ResolumeCounter.make(positionMs: 10, durationMs: nil, playsOnce: true))
        XCTAssertNil(ResolumeCounter.make(positionMs: nil, durationMs: 1000, playsOnce: true))
    }

    func test_estimateAdvancesWithSpeedAndClamps() {
        let c = clip(positionMs: 1_000, durationMs: 10_000, speed: 2)
        XCTAssertEqual(c.estimatedPositionMs(sinceSample: 1), 3_000)
        XCTAssertEqual(c.estimatedPositionMs(sinceSample: 60), 10_000)
    }

    func test_estimateHoldsWhenPaused() {
        XCTAssertEqual(clip(positionMs: 1_000, durationMs: 10_000, paused: true).estimatedPositionMs(sinceSample: 5), 1_000)
        XCTAssertNil(clip(positionMs: nil, durationMs: 10_000).estimatedPositionMs(sinceSample: 1))
    }
}
