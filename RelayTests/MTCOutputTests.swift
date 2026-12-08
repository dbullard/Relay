import XCTest
import Network
@testable import Relay

private typealias Reading = LinkTimecodeFollowerClock.Reading

/// Drives a generator against a source moving at `framesPerSecond` from `startPosition`,
/// stepping the clock like the engine thread does.
private func generate(
    rate: TimecodeRate,
    framesPerSecond: Double? = nil,
    startPosition: Double,
    startNs: UInt64 = 10_000_000_000,
    durationNs: UInt64,
    stepNs: UInt64 = 3_000_000,
    generator: inout MTCGenerator,
    reading: ((UInt64, Double) -> Reading)? = nil
) -> [MTCGenerator.Message] {
    let fps = framesPerSecond ?? rate.framesPerSecond
    var messages: [MTCGenerator.Message] = []
    var t = startNs
    while t < startNs + durationNs {
        let position = startPosition + Double(t - startNs) / 1e9 * fps
        let r = reading?(t, position) ?? Reading(frame: Int(position), rate: rate, status: .locked, position: position)
        let step = generator.step(reading: r, nowNs: t, horizonNs: t + MTCOutputEngine.lookaheadNs)
        messages += step.messages
        // Wake like the engine: just before the next message, or after `stepNs` at most.
        var next = t + stepNs
        if let due = step.nextDueNs { next = min(next, due - MTCOutputEngine.lookaheadNs) }
        t = max(t + 1, next)
    }
    return messages
}

final class MTCGeneratorTests: XCTestCase {
    func test_encodesQuarterFramesAndFullFrames() {
        let rate = TimecodeRate.fps25
        let frame = TimecodeMath.frameNumber(of: TimecodeValue(hours: 17, minutes: 42, seconds: 35, frames: 19), rate: rate)
        let pieces = (0..<8).map { MTCGenerator.quarterFrame(piece: $0, frame: frame, rate: rate) }
        XCTAssertEqual(pieces.map { $0[0] }, Array(repeating: 0xF1, count: 8))
        // 19 = 0x13, 35 = 0x23, 42 = 0x2A, 17 = 0x11; rate bits 01 for 25 fps.
        XCTAssertEqual(pieces.map { $0[1] }, [0x03, 0x11, 0x23, 0x32, 0x4A, 0x52, 0x61, 0x73])
        XCTAssertEqual(MTCGenerator.fullFrame(frame: frame, rate: rate),
                       [0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x31, 42, 35, 19, 0xF7])
        XCTAssertEqual(MTCGenerator.fullFrame(frame: 0, rate: .fps2997DF)[5], 0x40)
        XCTAssertEqual(MTCGenerator.fullFrame(frame: 0, rate: .fps2997NDF)[5], 0x60)
    }

    func test_quarterFramesAreEvenlySpacedFromFrameStarts() {
        var generator = MTCGenerator()
        let messages = generate(rate: .fps30, startPosition: 1000.3, durationNs: 1_000_000_000, generator: &generator)
        XCTAssertEqual(messages.count, 118, accuracy: 2)
        let first = try! XCTUnwrap(messages.first)
        // The first piece 0 waits for the next frame start (frame 1001, 0.7 frame later).
        XCTAssertEqual(first.bytes, MTCGenerator.quarterFrame(piece: 0, frame: 1001, rate: .fps30))
        XCTAssertEqual(Double(first.timeNs - 10_000_000_000), 0.7 / 30 * 1e9, accuracy: 1_000)
        let gaps = zip(messages.dropFirst(), messages).map { Double($0.timeNs - $1.timeNs) }
        for gap in gaps { XCTAssertEqual(gap, 1e9 / 120, accuracy: 1_000) }
        let pieces = messages.map { Int($0.bytes[1] >> 4) }
        XCTAssertEqual(Array(pieces.prefix(10)), [0, 1, 2, 3, 4, 5, 6, 7, 0, 1])
    }

    /// The generator's output read back by Relay's own MTC reader lands where the source is.
    func test_roundTripsThroughTheMTCReaderAtEveryRate() throws {
        let cases: [(TimecodeRate, Double, TimecodeRate)] = [
            (.fps24, 24, .fps24), (.fps25, 25, .fps25), (.fps2997DF, 30000.0 / 1001, .fps2997DF),
            (.fps30, 30, .fps30), (.fps23976, 24000.0 / 1001, .fps23976), (.fps2997NDF, 30000.0 / 1001, .fps2997NDF),
        ]
        for (rate, fps, expectedRate) in cases {
            var generator = MTCGenerator()
            let start = Double(TimecodeMath.frameNumber(of: TimecodeValue(hours: 1, minutes: 59, seconds: 58, frames: 3), rate: rate))
            let duration: UInt64 = 4_000_000_000
            let messages = generate(rate: rate, framesPerSecond: fps, startPosition: start, durationNs: duration, generator: &generator)
            let tracker = MTCAnchorTracker()
            for message in messages { tracker.ingest(bytes: message.bytes, hostTimeNs: message.timeNs) }
            let anchor = try XCTUnwrap(tracker.anchor, "\(rate)")
            XCTAssertEqual(anchor.state, .running)
            XCTAssertEqual(anchor.rate, expectedRate, "\(rate)")
            let checkNs: UInt64 = 10_000_000_000 + duration
            XCTAssertEqual(anchor.frames(atHostTimeNs: checkNs), start + 4 * fps, accuracy: 0.05, "\(rate)")
        }
    }

    func test_stopSendsOneFullFrameAndLocatesWhileStoppedSendMore() {
        var generator = MTCGenerator()
        let t: UInt64 = 1_000_000_000
        _ = generate(rate: .fps25, startPosition: 500, durationNs: 200_000_000, generator: &generator)
        XCTAssertTrue(generator.isRunning)

        let stopped = Reading(frame: 1000, rate: .fps25, status: .stopped, position: 1000.6)
        let first = generator.step(reading: stopped, nowNs: t, horizonNs: t + 1)
        XCTAssertEqual(first.messages.map(\.bytes), [MTCGenerator.fullFrame(frame: 1000, rate: .fps25)])
        XCTAssertNil(first.nextDueNs)
        XCTAssertFalse(generator.isRunning)
        XCTAssertTrue(generator.step(reading: stopped, nowNs: t + 10, horizonNs: t + 11).messages.isEmpty)

        let located = Reading(frame: 2000, rate: .fps25, status: .stopped, position: 2000)
        XCTAssertEqual(generator.step(reading: located, nowNs: t + 20, horizonNs: t + 21).messages.map(\.bytes),
                       [MTCGenerator.fullFrame(frame: 2000, rate: .fps25)])
    }

    func test_locateWhileRunningRestartsTheSequence() throws {
        var generator = MTCGenerator()
        let start: UInt64 = 10_000_000_000
        // Plays from 100, then jumps to 9000 half a second in.
        let messages = generate(rate: .fps25, startPosition: 100, durationNs: 1_500_000_000, generator: &generator) { t, position in
            let p = t >= start + 500_000_000 ? position - 100 + 9000 - 12.5 : position
            return Reading(frame: Int(p), rate: .fps25, status: .locked, position: p)
        }
        let tracker = MTCAnchorTracker()
        for message in messages { tracker.ingest(bytes: message.bytes, hostTimeNs: message.timeNs) }
        let anchor = try XCTUnwrap(tracker.anchor)
        XCTAssertEqual(anchor.frames(atHostTimeNs: start + 1_500_000_000), 9000 + 25, accuracy: 0.05)
    }

    func test_goesQuietWithoutASignal() {
        var generator = MTCGenerator()
        _ = generate(rate: .fps30, startPosition: 10, durationNs: 100_000_000, generator: &generator)
        for status in [LinkTimecodeFollowerClock.Status.lost, .noSignal, .waiting, .ended] {
            let result = generator.step(reading: Reading(frame: 20, rate: .fps30, status: status, position: 20), nowNs: 1, horizonNs: 2)
            XCTAssertTrue(result.messages.isEmpty, "\(status)")
            XCTAssertNil(result.nextDueNs)
            XCTAssertFalse(generator.isRunning)
        }
        XCTAssertTrue(generator.step(reading: nil, nowNs: 1, horizonNs: 2).messages.isEmpty)
        // Freewheel keeps counting.
        let freewheel = Reading(frame: 20, rate: .fps30, status: .freewheel, position: 20)
        XCTAssertFalse(generator.step(reading: freewheel, nowNs: 1, horizonNs: 100_000_000).messages.isEmpty)
    }

    func test_universalPackets() {
        XCTAssertEqual(MTCGenerator.universalPackets(for: [0xF1, 0x35]), [[0x10F1_3500]])
        let full = MTCGenerator.universalPackets(for: [0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x21, 0x02, 0x03, 0x04, 0xF7])
        XCTAssertEqual(full, [[0x3016_7F7F, 0x0101_2102], [0x3032_0304, 0x0000_0000]])
        XCTAssertTrue(MTCGenerator.universalPackets(for: [0x90, 1, 2]).isEmpty)
    }
}

final class MTCOutSettingTests: XCTestCase {
    func test_storedValuesRoundTrip() {
        for source in [MTCOutSource.off, .link(deviceID: "ABC-123"), .ltc(LTCInputRef(deviceUID: "USB:1:2", channel: 5))] {
            XCTAssertEqual(MTCOutSource(storedValue: source.storedValue), source)
        }
        XCTAssertEqual(MTCOutSource(storedValue: "link:"), .off)
        XCTAssertEqual(MTCOutSource(storedValue: nil), .off)
        for destination in [MTCOutDestination.virtualPort, .midi(-12345)] {
            XCTAssertEqual(MTCOutDestination(storedValue: destination.storedValue), destination)
        }
        XCTAssertEqual(MTCOutDestination(storedValue: "junk"), .virtualPort)
    }
}

@MainActor
final class MTCOutputServiceTests: XCTestCase {
    private final class FakeEngine: MTCOutputDriving, @unchecked Sendable {
        var provider: MTCOutputEngine.ReadingProvider?
        var destination: MTCOutDestination?
        var configureCount = 0
        func configure(provider: MTCOutputEngine.ReadingProvider?, destination: MTCOutDestination) {
            self.provider = provider
            self.destination = destination
            configureCount += 1
        }
        var status: (reading: Reading?, sendFailed: Bool) {
            (provider?(0), false)
        }
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "MTCOutputServiceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func test_sourcesPersistAndLTCIsReleasedWhenSwitching() {
        let defaults = isolatedDefaults()
        let engine = FakeEngine()
        var linkRequests: [String] = []
        var ltcOpened: [LTCInputRef] = []
        var ltcReleased: [LTCInputRef] = []
        let service = MTCOutputService(
            defaults: defaults,
            engine: engine,
            linkReader: { id, _ in
                linkRequests.append(id)
                return { _ in Reading(frame: 5, rate: .fps25, status: .locked, position: 5.5) }
            },
            ltcReader: { ref in
                ltcOpened.append(ref)
                return ({ _ in Reading(frame: nil, rate: nil, status: .noSignal) }, { ltcReleased.append(ref) })
            }
        )
        XCTAssertEqual(service.source, .off)
        XCTAssertNil(engine.provider)
        XCTAssertNil(service.statusLine())

        let ltc = LTCInputRef(deviceUID: "IFACE", channel: 2)
        service.setSource(.ltc(ltc), name: "Interface")
        XCTAssertEqual(ltcOpened, [ltc])
        XCTAssertNotNil(engine.provider)
        XCTAssertEqual(defaults.string(forKey: MTCOutputService.sourceDefaultsKey), "ltc:2:IFACE")
        XCTAssertEqual(service.statusLine(), "No timecode from Interface")

        service.setSource(.link(deviceID: "BOOTH"), name: "Booth Mac")
        XCTAssertEqual(ltcReleased, [ltc])
        XCTAssertEqual(linkRequests, ["BOOTH"])
        XCTAssertEqual(service.statusLine(), "Sending MTC at 25 fps")

        service.setDestination(.midi(77))
        XCTAssertEqual(engine.destination, .midi(77))
        XCTAssertEqual(defaults.string(forKey: MTCOutputService.destinationDefaultsKey), "midi:77")

        // A new service picks the saved setting up again.
        let reloaded = MTCOutputService(defaults: defaults, engine: FakeEngine(),
                                        linkReader: { _, _ in { _ in nil } }, ltcReader: { _ in ({ _ in nil }, {}) })
        XCTAssertEqual(reloaded.source, .link(deviceID: "BOOTH"))
        XCTAssertEqual(reloaded.sourceName, "Booth Mac")
        XCTAssertEqual(reloaded.destination, .midi(77))

        service.setSource(.off, name: nil)
        XCTAssertNil(engine.provider)
    }
}

@MainActor
final class LinkTimecodeOutputReaderTests: XCTestCase {
    private final class FakeLink: LinkTimecodeLink {
        let source: LinkTimecodeSource
        let secret = Data(repeating: 9, count: 32)
        init(source: LinkTimecodeSource) { self.source = source }

        func subscribeToTimecode(deviceID: String) async -> LinkTimecodeSubscription? {
            guard let response = source.createSession(deviceID: "ME", pairingSecret: secret),
                  let id = UInt64(response.sessionID), let nonce = Data(base64Encoded: response.nonce) else { return nil }
            return LinkTimecodeSubscription(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: response.port)!,
                                            sessionID: id, key: LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: nonce))
        }

        func timecodeSharingChanged() {}
    }

    func test_readerFollowsWithoutATileOnScreen() async throws {
        let anchorTime = TimecodeHostClock.nowNs()
        let source = LinkTimecodeSource { _ in
            (TimecodeAnchor(state: .running, rate: .fps30, frameCount: 54_000, hostTimeNs: anchorTime), false)
        }
        let ready = expectation(description: "port")
        source.start { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 3)
        defer { source.stop() }

        let name = "LinkTimecodeOutputReaderTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let hub = LinkTimecodeHub(router: TimecodeService(startsMIDI: false).router, defaults: defaults)
        let link = FakeLink(source: source)
        hub.link = link
        hub.updateAvailableSources([LinkTimecodeSourceInfo(deviceID: "FOH", name: "FOH Mac")])

        let read = hub.outputReader(forDeviceID: "FOH", name: nil)
        var reading = read(TimecodeHostClock.nowNs())
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, reading?.status != .locked {
            try await Task.sleep(nanoseconds: 50_000_000)
            reading = read(TimecodeHostClock.nowNs())
        }
        XCTAssertEqual(reading?.status, .locked)
        XCTAssertEqual(reading?.rate, .fps30)
        let now = TimecodeHostClock.nowNs()
        let expected = 54_000 + Double(now - anchorTime) / 1e9 * 30
        XCTAssertEqual(read(now)?.position ?? 0, expected, accuracy: 1)
    }
}
