import XCTest
@testable import Relay

/// Each Timecode module reads the MIDI stream it chose (one source, or Automatic), through
/// one MTC anchor tracker per stream that Share timecode and MTC out read too.
@MainActor
final class TimecodeSourceRoutingTests: XCTestCase {

    /// The eight quarter frames for 01:02:03:04 at 25 fps.
    private let quarterFrames0102_0304: [UInt8] = [
        0xF1, 0x04, 0xF1, 0x10, // frames 4
        0xF1, 0x23, 0xF1, 0x30, // seconds 3
        0xF1, 0x42, 0xF1, 0x50, // minutes 2
        0xF1, 0x61, 0xF1, 0x72  // hours 1, rate bits 01 = 25 fps
    ]

    /// The eight quarter frames for 10:00:00:00 at 30 fps.
    private let quarterFrames1000_0000: [UInt8] = [
        0xF1, 0x00, 0xF1, 0x10,
        0xF1, 0x20, 0xF1, 0x30,
        0xF1, 0x40, 0xF1, 0x50,
        0xF1, 0x6A, 0xF1, 0x76  // hours 10 (0x0A), rate bits 11 = 30 fps
    ]

    /// Feeds a sequence's eight quarter frames a quarter frame apart, the last one now.
    @discardableResult
    private func feed(_ bytes: [UInt8], fps: Double, sourceID: Int32?, into service: TimecodeService) -> UInt64 {
        let now = TimecodeHostClock.nowNs()
        let spacing = UInt64(1e9 / (fps * 4))
        for piece in 0..<8 {
            let t = now - UInt64(7 - piece) * spacing
            service.ingest(bytes: Array(bytes[(piece * 2)..<(piece * 2 + 2)]), sourceID: sourceID, hostTimeNs: t)
        }
        return now
    }

    private func frame(_ h: Int, _ m: Int, _ s: Int, _ f: Int, _ rate: TimecodeRate) -> Int {
        TimecodeMath.frameNumber(of: TimecodeValue(hours: h, minutes: m, seconds: s, frames: f), rate: rate)
    }

    func test_chosenSource_ignoresOtherSources() {
        let service = TimecodeService(startsMIDI: false)
        let sourceA: Int32 = 1111, sourceB: Int32 = 2222
        feed(quarterFrames1000_0000, fps: 30, sourceID: sourceB, into: service)
        let now = feed(quarterFrames0102_0304, fps: 25, sourceID: sourceA, into: service)

        // Piece 0 named 01:02:03:04; the last piece came 1.75 frames later.
        let reading = service.router.reading(forSourceID: sourceA, nowNs: now)
        XCTAssertEqual(reading.status, .locked)
        XCTAssertEqual(reading.rate, .fps25)
        XCTAssertEqual(reading.position ?? 0, Double(frame(1, 2, 3, 4, .fps25)) + 1.75, accuracy: 0.01)
        XCTAssertEqual(service.router.reading(forSourceID: sourceB, nowNs: now).rate, .fps30)
        XCTAssertEqual(service.router.reading(forSourceID: 3333, nowNs: now).status, .noSignal)
    }

    func test_automatic_hearsEverySource() {
        let service = TimecodeService(startsMIDI: false)
        var now = feed(quarterFrames0102_0304, fps: 25, sourceID: 1111, into: service)
        XCTAssertEqual(service.router.reading(forSourceID: nil, nowNs: now).frame, frame(1, 2, 3, 5, .fps25))

        now = feed(quarterFrames1000_0000, fps: 30, sourceID: 2222, into: service)
        let reading = service.router.reading(forSourceID: nil, nowNs: now)
        XCTAssertEqual(reading.rate, .fps30)
        XCTAssertEqual(reading.frame, frame(10, 0, 0, 1, .fps30))
    }

    func test_sameStoredSource_sharesOneChannel() {
        let service = TimecodeService(startsMIDI: false)
        XCTAssertTrue(service.channel(forStoredSourceID: 42) === service.channel(forStoredSourceID: 42))
        XCTAssertTrue(service.channel(forStoredSourceID: -1) === service.channel(forStoredSourceID: -1))
        XCTAssertFalse(service.channel(forStoredSourceID: 42) === service.channel(forStoredSourceID: -1))
    }

    /// The tile shows the +2 frame value while running, then holds the stop position.
    func test_tileRunsThenShowsStopped() async {
        let service = TimecodeService(startsMIDI: false)
        let channel = service.channel(forStoredSourceID: 1111)
        channel.displayAppeared()
        defer { channel.displayDisappeared() }
        XCTAssertFalse(channel.isLocked)
        XCTAssertEqual(channel.unlockedReason, "No timecode on the saved MIDI input")

        feed(quarterFrames0102_0304, fps: 25, sourceID: 1111, into: service)
        await drainMain { channel.isLocked }
        XCTAssertTrue(channel.isLocked)
        XCTAssertEqual(channel.frameRateLabel, "25")

        // Quarter frames stopped: after four frames the tile says Stopped at the last position.
        await drainMain(timeout: 1.5) { channel.statusNote == "Stopped" }
        XCTAssertEqual(channel.statusNote, "Stopped")
        XCTAssertEqual(channel.timecodeString, "01:02:03:05")
        XCTAssertTrue(channel.isLocked)
    }

    func test_shareAnchorReadsTheSameTrackerAsTiles() {
        let service = TimecodeService(startsMIDI: false)
        service.router.setShare(.midi(1111), onEvent: nil)
        let now = feed(quarterFrames0102_0304, fps: 25, sourceID: 1111, into: service)
        XCTAssertEqual(service.router.shareAnchor(nowNs: now).anchor,
                       service.router.anchor(forSourceID: 1111, nowNs: now).anchor)
        service.router.setShare(.automaticMIDI, onEvent: nil)
        XCTAssertEqual(service.router.shareAnchor(nowNs: now).anchor,
                       service.router.anchor(forSourceID: nil, nowNs: now).anchor)
    }

    func test_stopFoundByATileStillReachesSharing() {
        let service = TimecodeService(startsMIDI: false)
        let events = LockedCounter()
        service.router.setShare(.midi(1111), onEvent: { events.increment() })
        let now = feed(quarterFrames0102_0304, fps: 25, sourceID: 1111, into: service)
        let afterStart = events.value
        XCTAssertGreaterThanOrEqual(afterStart, 1, "start")
        // A tile's tick notices the stop first; sharing still hears about it.
        XCTAssertTrue(service.router.anchor(forSourceID: 1111, nowNs: now + 500_000_000).changed)
        XCTAssertEqual(events.value, afterStart + 1)
        XCTAssertFalse(service.router.shareAnchor(nowNs: now + 600_000_000).changed)
    }

    /// Lets main-queue deliveries run until `done` or the timeout.
    private func drainMain(timeout: TimeInterval = 0.3, until done: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if done() { return }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
