import XCTest
import CoreGraphics
import ImageIO
@testable import Relay

@MainActor
final class CoalescedMainActorWorkTests: XCTestCase {

    // MARK: wait()

    func testWaitIsTheFullDelayAtTheStartOfABurst() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            CoalescedMainActorWork.wait(delay: 0.15, maximumDelay: 0.5, burstStartedAt: start, now: start),
            0.15,
            accuracy: 0.0001
        )
    }

    func testWaitIsCutShortNearTheMaximumDelay() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            CoalescedMainActorWork.wait(
                delay: 0.15, maximumDelay: 0.5, burstStartedAt: start, now: start.addingTimeInterval(0.4)
            ),
            0.1,
            accuracy: 0.0001
        )
    }

    func testWaitIsZeroOnceTheMaximumDelayHasPassed() {
        let start = Date(timeIntervalSince1970: 0)
        XCTAssertEqual(
            CoalescedMainActorWork.wait(
                delay: 0.15, maximumDelay: 0.5, burstStartedAt: start, now: start.addingTimeInterval(2)
            ),
            0
        )
    }

    // MARK: schedule / flush / cancel

    /// Waits, without blocking the main actor, until `condition` holds or `timeout` passes.
    /// Use it instead of a fixed sleep before checking that scheduled work ran: the test
    /// host's main thread sometimes stalls for about a third of a second (measured), which
    /// held a 50 ms run past a fixed 300 ms sleep.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    func testABurstOfRequestsRunsOnceWithTheLatestWork() async {
        let work = CoalescedMainActorWork(delay: 0.05, maximumDelay: 1)
        var runs: [Int] = []
        for i in 1...20 {
            work.schedule { runs.append(i) }
        }
        XCTAssertTrue(runs.isEmpty, "Nothing runs until the burst pauses")

        await waitUntil { !work.hasPendingWork }
        XCTAssertEqual(runs, [20])
        XCTAssertFalse(work.hasPendingWork)
    }

    func testContinuousRequestsStillRunByTheMaximumDelay() async {
        let work = CoalescedMainActorWork(delay: 0.1, maximumDelay: 0.25)
        var runCount = 0
        // Keep asking every 30ms for ~0.6s: a pure debounce would never run.
        for _ in 0..<20 {
            work.schedule { runCount += 1 }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertGreaterThanOrEqual(runCount, 1)
        work.cancel()
    }

    func testFlushRunsPendingWorkImmediatelyAndOnlyOnce() async {
        let work = CoalescedMainActorWork(delay: 10, maximumDelay: 10)
        var runCount = 0
        work.schedule { runCount += 1 }
        work.flush()
        XCTAssertEqual(runCount, 1)
        work.flush()
        XCTAssertEqual(runCount, 1, "Nothing pending after a flush")
        XCTAssertFalse(work.hasPendingWork)
    }

    func testCancelDropsPendingWork() async {
        let work = CoalescedMainActorWork(delay: 0.02, maximumDelay: 0.02)
        var runCount = 0
        work.schedule { runCount += 1 }
        work.cancel()
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(runCount, 0)
    }

    func testWorkThatSchedulesAgainIsQueuedForLater() async {
        let work = CoalescedMainActorWork(delay: 10, maximumDelay: 10)
        var runCount = 0
        work.schedule {
            runCount += 1
            work.schedule { runCount += 1 }
        }
        work.flush()
        XCTAssertEqual(runCount, 1)
        XCTAssertTrue(work.hasPendingWork)
        work.flush()
        XCTAssertEqual(runCount, 2)
    }

    // MARK: Thumbnail / LAN render JPEG encode

    func testJPEGDataEncodesADecodableImageOfTheSameSize() throws {
        let width = 64, height = 40
        let context = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())

        let data = try XCTUnwrap(DashboardRootView.jpegData(from: image, compressionQuality: 0.7))
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG start-of-image marker")

        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let decoded = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(decoded.width, width)
        XCTAssertEqual(decoded.height, height)
    }
}
