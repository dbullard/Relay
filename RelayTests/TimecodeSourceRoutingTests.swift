import XCTest
@testable import Relay

/// A Timecode module's "MIDI input" choice used to be saved and then ignored: the service
/// merged every source into one stream. Each module now reads the stream it chose.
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

    func test_parser_readsFullTimecodeAndRateFromBytes() {
        let parser = MIDITimecodeParser()
        var last: MIDITimecodeUpdate?
        parser.onUpdate = { last = $0 }
        parser.handle(bytes: quarterFrames0102_0304)
        XCTAssertEqual(last?.formatted, "01:02:03:04")
        XCTAssertEqual(last?.frameRateLabel, "25")
    }

    func test_chosenSource_ignoresOtherSources() async {
        let service = TimecodeService(startsMIDI: false)
        let sourceA: Int32 = 1111
        let sourceB: Int32 = 2222
        let channelA = service.channel(forStoredSourceID: Int(sourceA))

        service.ingest(bytes: quarterFrames1000_0000, sourceID: sourceB)
        service.ingest(bytes: quarterFrames0102_0304, sourceID: sourceA)
        await drainMain { channelA.timecodeString == "01:02:03:04" }

        XCTAssertEqual(channelA.timecodeString, "01:02:03:04")
        XCTAssertEqual(channelA.frameRateLabel, "25")
        XCTAssertTrue(channelA.isLocked)

        // More from B must not move A.
        service.ingest(bytes: quarterFrames1000_0000, sourceID: sourceB)
        await drainMain { false }
        XCTAssertEqual(channelA.timecodeString, "01:02:03:04")
    }

    func test_automatic_hearsEverySource() async {
        let service = TimecodeService(startsMIDI: false)
        let automatic = service.channel(forStoredSourceID: -1)

        service.ingest(bytes: quarterFrames0102_0304, sourceID: 1111)
        await drainMain { automatic.timecodeString == "01:02:03:04" }
        XCTAssertEqual(automatic.timecodeString, "01:02:03:04")

        service.ingest(bytes: quarterFrames1000_0000, sourceID: 2222)
        await drainMain { automatic.timecodeString == "10:00:00:00" }
        XCTAssertEqual(automatic.timecodeString, "10:00:00:00")
        XCTAssertEqual(automatic.frameRateLabel, "30")
    }

    func test_sameStoredSource_sharesOneChannel() {
        let service = TimecodeService(startsMIDI: false)
        XCTAssertTrue(service.channel(forStoredSourceID: 42) === service.channel(forStoredSourceID: 42))
        XCTAssertTrue(service.channel(forStoredSourceID: -1) === service.channel(forStoredSourceID: -1))
        XCTAssertFalse(service.channel(forStoredSourceID: 42) === service.channel(forStoredSourceID: -1))
    }

    func test_lockDropsWhenFramesStop() async {
        let channel = TimecodeChannel()
        channel.apply(MIDITimecodeUpdate(formatted: "00:00:01:00", frameRateLabel: "30"))
        XCTAssertTrue(channel.isLocked)
        await drainMain(timeout: TimecodeChannel.lockTimeout + 1) { !channel.isLocked }
        XCTAssertFalse(channel.isLocked)
        XCTAssertEqual(channel.timecodeString, "00:00:01:00", "the last value stays, dimmed by the tile")
        XCTAssertNotNil(channel.lastFrameAt)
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
