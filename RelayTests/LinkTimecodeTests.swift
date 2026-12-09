import XCTest
import Network
import CryptoKit
@testable import Relay

// MARK: - Frame maths

final class TimecodeMathTests: XCTestCase {
    func test_dropFrame_skipsTwoFrameNumbersEachMinuteExceptTenths() {
        let rate = TimecodeRate.fps2997DF
        XCTAssertEqual(TimecodeMath.format(frame: 1799, rate: rate), "00:00:59;29")
        XCTAssertEqual(TimecodeMath.format(frame: 1800, rate: rate), "00:01:00;02")
        XCTAssertEqual(TimecodeMath.format(frame: 17981, rate: rate), "00:09:59;29")
        XCTAssertEqual(TimecodeMath.format(frame: 17982, rate: rate), "00:10:00;00")
        XCTAssertEqual(TimecodeMath.frameNumber(of: TimecodeValue(hours: 1, minutes: 0, seconds: 0, frames: 0), rate: rate), 107_892)
    }

    func test_dropFrame_roundTripsEveryFrameOverTwentyMinutes() {
        let rate = TimecodeRate.fps2997DF
        for frame in 0..<(2 * 17982 + 10) {
            let tc = TimecodeMath.timecode(forFrame: frame, rate: rate)
            XCTAssertFalse(tc.seconds == 0 && tc.frames < 2 && tc.minutes % 10 != 0, "frame \(frame) used a dropped number")
            XCTAssertEqual(TimecodeMath.frameNumber(of: tc, rate: rate), frame)
        }
    }

    func test_nonDropRates_roundTripAndWrapAtMidnight() {
        for rate in [TimecodeRate.fps23976, .fps24, .fps25, .fps2997NDF, .fps30] {
            let perDay = TimecodeMath.framesPerDay(rate)
            for frame in [0, 1, 59, 3_600 * rate.nominalFramesPerSecond + 7, perDay - 1] {
                XCTAssertEqual(TimecodeMath.frameNumber(of: TimecodeMath.timecode(forFrame: frame, rate: rate), rate: rate), frame)
            }
            XCTAssertEqual(TimecodeMath.format(frame: perDay, rate: rate), "00:00:00:00")
            XCTAssertEqual(TimecodeMath.format(frame: -1, rate: rate).prefix(9), "23:59:59:")
        }
    }

    func test_realFrameRates() {
        XCTAssertEqual(TimecodeRate.fps2997NDF.framesPerSecond, 29.970_029_97, accuracy: 1e-6)
        XCTAssertEqual(TimecodeRate.fps23976.framesPerSecond, 23.976_023_98, accuracy: 1e-6)
        XCTAssertEqual(TimecodeRate.fromMTCRateBits(2), .fps2997DF)
    }
}

// MARK: - Packets

final class LinkTimecodeCodecTests: XCTestCase {
    private let key = SymmetricKey(data: Data(repeating: 7, count: 32))

    func test_everyMessageRoundTrips() {
        let messages: [LinkTimecodeMessage] = [
            .anchor(TimecodeAnchor(state: .running, rate: .fps2997DF, frameCount: 123_456.75, hostTimeNs: 987_654_321_000)),
            .anchor(TimecodeAnchor(state: .noSignal, rate: .fps25, frameCount: 0, hostTimeNs: 1)),
            .ping(t1: 42),
            .pong(t1: 1, t2: UInt64.max, t3: 3),
            .bye
        ]
        for (index, message) in messages.enumerated() {
            let packet = LinkTimecodePacket(sessionID: 0xDEAD_BEEF_0000_0001, sequence: UInt32(index + 1), message: message)
            let data = LinkTimecodeCodec.encode(packet, key: key)
            XCTAssertEqual(LinkTimecodeCodec.decode(data, key: key), packet)
            XCTAssertEqual(LinkTimecodeCodec.peekSessionID(data), packet.sessionID)
        }
    }

    func test_tamperedOrWrongKeyPacketsAreRejected() {
        let packet = LinkTimecodePacket(sessionID: 5, sequence: 9, message: .ping(t1: 100))
        var data = LinkTimecodeCodec.encode(packet, key: key)
        XCTAssertNil(LinkTimecodeCodec.decode(data, key: SymmetricKey(data: Data(repeating: 8, count: 32))))
        data[data.count - 20] ^= 0x01
        XCTAssertNil(LinkTimecodeCodec.decode(data, key: key))
        XCTAssertNil(LinkTimecodeCodec.decode(Data("nonsense".utf8), key: key))
    }

    func test_sessionKeyDependsOnSecretAndNonce() {
        let secret = Data(repeating: 1, count: 32)
        let a = LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: Data([1, 2, 3]))
        let b = LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: Data([1, 2, 4]))
        let packet = LinkTimecodePacket(sessionID: 1, sequence: 1, message: .bye)
        XCTAssertNotNil(LinkTimecodeCodec.decode(LinkTimecodeCodec.encode(packet, key: a), key: a))
        XCTAssertNil(LinkTimecodeCodec.decode(LinkTimecodeCodec.encode(packet, key: a), key: b))
    }
}

// MARK: - Follower clock

final class LinkTimecodeClockTests: XCTestCase {
    /// Source clock runs 5 s ahead of the local one.
    private let trueOffset: Int64 = 5_000_000_000
    private func source(_ local: UInt64) -> UInt64 { UInt64(Int64(local) + trueOffset) }

    /// A round trip with the given one-way delays (ms).
    private func pong(_ clock: inout LinkTimecodeFollowerClock, at t1: UInt64, out: Double, back: Double) {
        let t2 = source(t1 + UInt64(out * 1e6))
        let t3 = t2 + 50_000
        let t4 = UInt64(Int64(t3) - trueOffset) + UInt64(back * 1e6)
        clock.receivePong(t1: t1, t2: t2, t3: t3, atLocalNs: t4)
    }

    func test_estimator_prefersTheFastestRoundTrip() {
        var estimator = TimecodeOffsetEstimator()
        let start: UInt64 = 10_000_000_000
        // Slow, lopsided samples (Wi-Fi power save) and one quick symmetric one.
        for (index, delays) in [(40.0, 2.0), (3.0, 90.0), (1.0, 1.0), (25.0, 25.0)].enumerated() {
            let t1 = start + UInt64(index) * 1_000_000_000
            let t2 = source(t1 + UInt64(delays.0 * 1e6))
            let t3 = t2 + 10_000
            let t4 = UInt64(Int64(t3) - trueOffset) + UInt64(delays.1 * 1e6)
            XCTAssertTrue(estimator.add(t1: t1, t2: t2, t3: t3, t4: t4))
        }
        XCTAssertEqual(Double(estimator.offsetNs!), Double(trueOffset), accuracy: 100_000)
        XCTAssertEqual(Double(estimator.bestDelayNs!), 2_000_000, accuracy: 10_000)
        XCTAssertFalse(estimator.add(t1: 10, t2: 0, t3: 0, t4: 5), "negative delay is impossible")
    }

    func test_lockedClockCountsFromTheAnchor() {
        var clock = LinkTimecodeFollowerClock()
        let t0: UInt64 = 100_000_000_000
        pong(&clock, at: t0, out: 1, back: 1)
        clock.receive(anchor: TimecodeAnchor(state: .running, rate: .fps30, frameCount: 1000, hostTimeNs: source(t0)), atLocalNs: t0)
        let reading = clock.reading(atLocalNs: t0 + 1_000_000_000)
        XCTAssertEqual(reading.status, .locked)
        XCTAssertEqual(reading.frame, 1030)
    }

    func test_smallCorrectionsSlewWithoutGoingBackwards_bigOnesJump() {
        var clock = LinkTimecodeFollowerClock()
        let t0: UInt64 = 100_000_000_000
        pong(&clock, at: t0, out: 1, back: 1)
        clock.receive(anchor: TimecodeAnchor(state: .running, rate: .fps30, frameCount: 1000, hostTimeNs: source(t0)), atLocalNs: t0)

        // A refreshed anchor one frame behind: the display must not step back.
        let t1 = t0 + 500_000_000
        let before = clock.displayedFrames(atLocalNs: t1)!
        clock.receive(anchor: TimecodeAnchor(state: .running, rate: .fps30, frameCount: 1014, hostTimeNs: source(t1)), atLocalNs: t1)
        XCTAssertEqual(clock.displayedFrames(atLocalNs: t1)!, before, accuracy: 1e-6)
        var last = before
        for step in 1...30 {
            let value = clock.displayedFrames(atLocalNs: t1 + UInt64(step) * 40_000_000)!
            XCTAssertGreaterThan(value, last)
            last = value
        }
        XCTAssertEqual(clock.displayedFrames(atLocalNs: t1 + 1_500_000_000)!, 1014 + 45, accuracy: 1e-6, "correction fully slewed out")

        // A locate jumps straight there.
        let t2 = t1 + 2_000_000_000
        clock.receive(anchor: TimecodeAnchor(state: .running, rate: .fps30, frameCount: 50_000, hostTimeNs: source(t2)), atLocalNs: t2)
        XCTAssertEqual(clock.displayedFrames(atLocalNs: t2)!, 50_000, accuracy: 1e-6)
    }

    func test_statusesWhenThePacketsStop() {
        var clock = LinkTimecodeFollowerClock()
        let t0: UInt64 = 100_000_000_000
        XCTAssertEqual(clock.reading(atLocalNs: t0).status, .waiting)
        pong(&clock, at: t0, out: 1, back: 1)
        clock.receive(anchor: TimecodeAnchor(state: .running, rate: .fps25, frameCount: 0, hostTimeNs: source(t0)), atLocalNs: t0)

        XCTAssertEqual(clock.reading(atLocalNs: t0 + 1_000_000_000).status, .locked)
        let freewheel = clock.reading(atLocalNs: t0 + 3_000_000_000)
        XCTAssertEqual(freewheel.status, .freewheel)
        XCTAssertEqual(freewheel.frame, 75, "still counting")
        let lost = clock.reading(atLocalNs: t0 + 20_000_000_000)
        XCTAssertEqual(lost.status, .lost)
        XCTAssertEqual(lost.frame, Int(6.5 * 25), "frozen where freewheel ended")

        let t1 = t0 + 30_000_000_000
        clock.receive(anchor: TimecodeAnchor(state: .stopped, rate: .fps25, frameCount: 400, hostTimeNs: source(t1)), atLocalNs: t1)
        XCTAssertEqual(clock.reading(atLocalNs: t1 + 1_000_000_000), .init(frame: 400, rate: .fps25, status: .stopped, position: 400))

        clock.receiveBye(atLocalNs: t1 + 2_000_000_000)
        XCTAssertEqual(clock.reading(atLocalNs: t1 + 3_000_000_000).status, .ended)
    }
}

// MARK: - MTC → anchors

final class MTCAnchorTrackerTests: XCTestCase {
    /// The 8 quarter frames that start at `frame`, one every quarter frame from `start`.
    private func sequence(frame: Int, rate: TimecodeRate, rateBits: UInt8, start: Double, jitterNs: Double = 0)
        -> [(bytes: [UInt8], timeNs: UInt64)] {
        let tc = TimecodeMath.timecode(forFrame: frame, rate: rate)
        let values: [Int] = [
            tc.frames & 0xF, tc.frames >> 4,
            tc.seconds & 0xF, tc.seconds >> 4,
            tc.minutes & 0xF, tc.minutes >> 4,
            tc.hours & 0xF, (tc.hours >> 4) | Int(rateBits << 1)
        ]
        let quarterNs = 1e9 / rate.framesPerSecond / 4
        return values.enumerated().map { piece, value in
            let jitter = jitterNs == 0 ? 0 : Double.random(in: -jitterNs...jitterNs)
            return ([0xF1, UInt8(piece << 4 | value)], UInt64(start + Double(piece) * quarterNs + jitter))
        }
    }

    /// Plays MTC from `frame` for `seconds`; returns the time after the last quarter frame.
    @discardableResult
    private func play(_ tracker: MTCAnchorTracker, from frame: Int, seconds: Double, rate: TimecodeRate,
                      rateBits: UInt8, startNs: Double, jitterNs: Double = 0, urgentCount: inout Int) -> Double {
        let frameNs = 1e9 / rate.framesPerSecond
        var f = frame
        var t = startNs
        while t < startNs + seconds * 1e9 {
            for qf in sequence(frame: f, rate: rate, rateBits: rateBits, start: t, jitterNs: jitterNs) {
                if tracker.ingest(bytes: qf.bytes, hostTimeNs: qf.timeNs) { urgentCount += 1 }
            }
            f += 2
            t += 2 * frameNs
        }
        return t
    }

    func test_runningAnchorMatchesTheMTCPosition() {
        let tracker = MTCAnchorTracker()
        var urgent = 0
        let start = 1e12
        let end = play(tracker, from: 108_000, seconds: 2, rate: .fps30, rateBits: 3, startNs: start, jitterNs: 1_000_000, urgentCount: &urgent)
        XCTAssertEqual(urgent, 1, "the start is urgent; nothing else while it plays smoothly")
        let anchor = tracker.anchor!
        XCTAssertEqual(anchor.state, .running)
        XCTAssertEqual(anchor.rate, .fps30)
        // At `end` the next sequence would start at 108000 + frames played.
        let expected = 108_000 + (end - start) / 1e9 * 30
        XCTAssertEqual(anchor.frames(atHostTimeNs: UInt64(end)), expected.rounded(), accuracy: 0.1)
    }

    func test_stopIsDetectedAfterAFewFramesOfSilence() {
        let tracker = MTCAnchorTracker()
        var urgent = 0
        let end = play(tracker, from: 0, seconds: 1, rate: .fps25, rateBits: 1, startNs: 1e12, urgentCount: &urgent)
        XCTAssertFalse(tracker.tick(nowNs: UInt64(end + 50_000_000)))
        XCTAssertTrue(tracker.tick(nowNs: UInt64(end + 200_000_000)))
        XCTAssertEqual(tracker.anchor?.state, .stopped)
        XCTAssertEqual(tracker.anchor!.frameCount, 25 * 1, accuracy: 2)
    }

    func test_locateIsUrgent() {
        let tracker = MTCAnchorTracker()
        var urgent = 0
        let end = play(tracker, from: 0, seconds: 1, rate: .fps25, rateBits: 1, startNs: 1e12, urgentCount: &urgent)
        urgent = 0
        play(tracker, from: 90_000, seconds: 0.5, rate: .fps25, rateBits: 1, startNs: end, urgentCount: &urgent)
        XCTAssertEqual(urgent, 1)
        XCTAssertEqual(tracker.anchor!.frames(atHostTimeNs: UInt64(end)), 90_000, accuracy: 0.1)
    }

    func test_measuredSpeedSettles2997NonDropFrom30() {
        let tracker = MTCAnchorTracker()
        var urgent = 0
        play(tracker, from: 0, seconds: 4, rate: .fps2997NDF, rateBits: 3, startNs: 1e12, urgentCount: &urgent)
        XCTAssertEqual(tracker.rate, .fps2997NDF)

        let real30 = MTCAnchorTracker()
        play(real30, from: 0, seconds: 4, rate: .fps30, rateBits: 3, startNs: 1e12, urgentCount: &urgent)
        XCTAssertEqual(real30.rate, .fps30)
    }

    func test_fullFrameMessageLocatesWhileStopped() {
        let tracker = MTCAnchorTracker()
        // 01:02:03:04 at 25 fps (rate bits 01 in hours byte bits 5-6).
        XCTAssertTrue(tracker.ingest(bytes: [0xF0, 0x7F, 0x7F, 0x01, 0x01, 0x21, 0x02, 0x03, 0x04, 0xF7], hostTimeNs: 5))
        XCTAssertEqual(tracker.anchor?.state, .stopped)
        XCTAssertEqual(tracker.anchor?.rate, .fps25)
        XCTAssertEqual(tracker.anchor.map { TimecodeMath.format(frame: Int($0.frameCount), rate: $0.rate) }, "01:02:03:04")
    }

    func test_routerFeedsOnlyTheSharedSource() {
        let router = TimecodeSourceRouter()
        router.setShare(.midi(7), onEvent: nil)
        for qf in sequence(frame: 100, rate: .fps30, rateBits: 3, start: 1e12) {
            router.handle(bytes: qf.bytes, sourceID: 8, hostTimeNs: qf.timeNs)
        }
        XCTAssertNil(router.shareAnchor(nowNs: UInt64(1e12)).anchor)
        for qf in sequence(frame: 100, rate: .fps30, rateBits: 3, start: 1e12) {
            router.handle(bytes: qf.bytes, sourceID: 7, hostTimeNs: qf.timeNs)
        }
        XCTAssertEqual(router.shareAnchor(nowNs: UInt64(1e12)).anchor?.state, .running)
        router.setShare(.off, onEvent: nil)
        XCTAssertNil(router.shareAnchor(nowNs: UInt64(1e12)).anchor)
    }
}

// MARK: - Loopback (source and follower in this process, 127.0.0.1)

final class LinkTimecodeLoopbackTests: XCTestCase {
    private let secret = Data(repeating: 3, count: 32)

    private func waitUntil(_ timeout: TimeInterval = 3, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !condition() {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private func startedSource(anchor: @escaping @Sendable (UInt64) -> TimecodeAnchor?) async -> LinkTimecodeSource {
        let source = LinkTimecodeSource { now in (anchor(now), false) }
        let ready = expectation(description: "port")
        source.start { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 3)
        return source
    }

    private func follower(for response: LinkTimecodeSubscribeResponse) -> LinkTimecodeFollower {
        LinkTimecodeFollower(
            host: "127.0.0.1",
            port: NWEndpoint.Port(rawValue: response.port)!,
            sessionID: UInt64(response.sessionID)!,
            key: LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: Data(base64Encoded: response.nonce)!)
        ) {}
    }

    func test_followerLocksToTheSourceWithinAFrame() async throws {
        let anchorTime = TimecodeHostClock.nowNs()
        let source = await startedSource { _ in
            TimecodeAnchor(state: .running, rate: .fps2997DF, frameCount: 107_892, hostTimeNs: anchorTime)
        }
        defer { source.stop() }
        let response = try XCTUnwrap(source.createSession(deviceID: "FOLLOWER", pairingSecret: secret))
        let follower = follower(for: response)
        follower.start()
        defer { follower.cancel() }

        await waitUntil { follower.reading().status == .locked }
        XCTAssertEqual(follower.reading().status, .locked)
        // Same machine, same clock: the offset is ~0 and the frame matches the anchor.
        let offset = try XCTUnwrap(follower.offsetEstimate)
        XCTAssertLessThan(abs(offset.offsetNs), 5_000_000)
        let now = TimecodeHostClock.nowNs()
        let expected = TimecodeAnchor(state: .running, rate: .fps2997DF, frameCount: 107_892, hostTimeNs: anchorTime)
            .frames(atHostTimeNs: now)
        XCTAssertEqual(Double(try XCTUnwrap(follower.reading(atLocalNs: now).frame)), expected, accuracy: 1.0)
        XCTAssertEqual(source.sessionCount, 1)
    }

    func test_packetsSignedWithAnotherKeyAreIgnored() async throws {
        let source = await startedSource { now in TimecodeAnchor(state: .running, rate: .fps25, frameCount: 0, hostTimeNs: now) }
        defer { source.stop() }
        let response = try XCTUnwrap(source.createSession(deviceID: "FOLLOWER", pairingSecret: secret))
        let impostor = LinkTimecodeFollower(
            host: "127.0.0.1",
            port: NWEndpoint.Port(rawValue: response.port)!,
            sessionID: UInt64(response.sessionID)!,
            key: LinkTimecodeCodec.sessionKey(pairingSecret: Data(repeating: 4, count: 32), nonce: Data(base64Encoded: response.nonce)!)
        ) {}
        impostor.start()
        defer { impostor.cancel() }
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(impostor.reading().status, .waiting)
    }

    func test_followerHearsStopsAndTheEndOfSharing() async throws {
        let state = Locked(TimecodeAnchor.State.running)
        let source = await startedSource { now in TimecodeAnchor(state: state.value, rate: .fps25, frameCount: 500, hostTimeNs: now) }
        let response = try XCTUnwrap(source.createSession(deviceID: "FOLLOWER", pairingSecret: secret))
        let follower = follower(for: response)
        follower.start()
        defer { follower.cancel() }
        await waitUntil { follower.reading().status == .locked }

        state.value = .stopped
        source.anchorChanged()
        await waitUntil { follower.reading().status == .stopped }
        XCTAssertEqual(follower.reading().frame, 500)

        source.stop()
        await waitUntil { follower.reading().status == .ended }
        XCTAssertEqual(follower.reading().status, .ended)
    }

    func test_oneSubscriptionPerDevice() async throws {
        let source = await startedSource { _ in nil }
        defer { source.stop() }
        _ = source.createSession(deviceID: "A", pairingSecret: secret)
        _ = source.createSession(deviceID: "A", pairingSecret: secret)
        _ = source.createSession(deviceID: "B", pairingSecret: secret)
        XCTAssertEqual(source.sessionCount, 2)
    }
}

// MARK: - Hub + channel (the path a Timecode tile uses)

@MainActor
final class LinkTimecodeHubTests: XCTestCase {
    private final class FakeLink: LinkTimecodeLink {
        let source: LinkTimecodeSource
        let secret = Data(repeating: 6, count: 32)
        var sharingChanges = 0
        init(source: LinkTimecodeSource) { self.source = source }

        func subscribeToTimecode(deviceID: String) async -> LinkTimecodeSubscription? {
            guard let response = source.createSession(deviceID: "ME", pairingSecret: secret),
                  let id = UInt64(response.sessionID), let nonce = Data(base64Encoded: response.nonce) else { return nil }
            return LinkTimecodeSubscription(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: response.port)!,
                                            sessionID: id, key: LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: nonce))
        }

        func timecodeSharingChanged() { sharingChanges += 1 }
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "LinkTimecodeHubTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func test_tileChannelLocksAndShowsTheSourcesTimecode() async throws {
        let anchorTime = TimecodeHostClock.nowNs()
        let source = LinkTimecodeSource { _ in
            (TimecodeAnchor(state: .running, rate: .fps25, frameCount: 90_000, hostTimeNs: anchorTime), false)
        }
        let ready = expectation(description: "port")
        source.start { _ in ready.fulfill() }
        await fulfillment(of: [ready], timeout: 3)
        defer { source.stop() }

        let hub = LinkTimecodeHub(router: TimecodeService(startsMIDI: false).router, defaults: isolatedDefaults())
        let link = FakeLink(source: source)
        hub.link = link
        hub.updateAvailableSources([LinkTimecodeSourceInfo(deviceID: "BOOTH", name: "Booth Mac")])

        let channel = hub.channel(forDeviceID: "BOOTH", name: nil)
        channel.displayAppeared()
        defer { channel.displayDisappeared() }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline, !channel.isLocked {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertTrue(channel.isLocked)
        XCTAssertEqual(channel.frameRateLabel, "25")
        XCTAssertTrue(channel.timecodeString.hasPrefix("01:00:0"), channel.timecodeString)
        XCTAssertNil(channel.statusNote)
    }

    func test_shareSelectionPersistsAndStartsTheSocket() async throws {
        let defaults = isolatedDefaults()
        let hub = LinkTimecodeHub(router: TimecodeService(startsMIDI: false).router, defaults: defaults)
        XCTAssertEqual(hub.shareSelection, .off)
        XCTAssertNil(hub.makeSubscription(for: "X", pairingSecret: Data(repeating: 1, count: 32)))

        hub.setShareSelection(.midi(42))
        XCTAssertEqual(defaults.string(forKey: LinkTimecodeHub.shareDefaultsKey), "midi:42")
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !hub.isSharing {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(hub.isSharing)
        XCTAssertNotNil(hub.makeSubscription(for: "X", pairingSecret: Data(repeating: 1, count: 32)))

        hub.setShareSelection(.off)
        XCTAssertFalse(hub.isSharing)
        XCTAssertEqual(TimecodeShareSelection(storedValue: "auto"), .automaticMIDI)
        XCTAssertEqual(TimecodeShareSelection(storedValue: "garbage"), .off)
    }
}

// MARK: - Subscribe route

@MainActor
final class LinkTimecodeSubscribeRouteTests: XCTestCase {
    private let deviceId = "TIMECODE-CLIENT"
    private let secret = Data(repeating: 9, count: 32)

    private func request(signed: Bool) -> String {
        let target = "/timecode/subscribe"
        var s = "POST \(target) HTTP/1.1\r\nHost: relay.local\r\nX-Relay-Device-Id: \(deviceId)\r\n"
        if signed {
            let t = Int(Date().timeIntervalSince1970)
            let nonce = UUID().uuidString
            let sig = LANRequestSigner.signature(secret: secret, method: "POST", target: target, timestamp: t, nonce: nonce, body: Data())
            s += "X-Relay-Timestamp: \(t)\r\nX-Relay-Nonce: \(nonce)\r\nX-Relay-Signature: \(sig)\r\n"
        }
        return s + "Content-Length: 0\r\n\r\n"
    }

    private func status(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
    }

    func test_unsignedIsRefused_signedGetsNotFoundWhileNotSharing() {
        let d = TestDefaults.make("LinkTimecodeLAN", in: self)
        for k in ["lan_sharing_enabled", "lan_allow_unpaired_read", "lan_browser_view_only_enabled", "lan_allow_legacy_unsigned"] {
            d.removeObject(forKey: k)
        }
        DevicePairingStore.save(DevicePairingStore.setEnabled(true, deviceId: deviceId, deviceName: "C", deviceKind: nil, in: [:]), to: d)
        let store = InMemoryPairingSecretStore()
        store.setSecret(secret, for: deviceId)
        let service = LANSharedTabsService(pairingSecretStore: store, defaults: d)
        XCTAssertTrue(status(service.route(request: request(signed: false))).contains("401"))
        if LinkTimecodeHub.shared.shareSelection == .off {
            XCTAssertTrue(status(service.route(request: request(signed: true))).contains("404"))
        }
    }
}

/// A value shared with a `@Sendable` closure in tests.
private final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
