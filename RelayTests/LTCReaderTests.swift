import XCTest
@testable import Relay

/// Generates SMPTE LTC audio: 80-bit frames, biphase mark, rounded edges, optional noise.
private struct LTCTestSignal {
    var sampleRate = 48_000.0
    /// How frames are numbered and whether the drop-frame flag is set.
    var rate: TimecodeRate
    /// Real frames per second on the wire.
    var framesPerSecond: Double
    var amplitude: Float = 0.5
    var noise: Float = 0
    var inverted = false
    var userBits: UInt32 = 0
    var colorFrame = false

    init(rate: TimecodeRate, framesPerSecond: Double? = nil) {
        self.rate = rate
        self.framesPerSecond = framesPerSecond ?? rate.framesPerSecond
    }

    func bits(forFrame frame: Int) -> [UInt8] {
        let tc = TimecodeMath.timecode(forFrame: frame, rate: rate)
        var bits = [UInt8](repeating: 0, count: 80)
        func put(_ value: Int, at start: Int, count: Int) {
            for i in 0..<count { bits[start + i] = UInt8((value >> i) & 1) }
        }
        put(tc.frames % 10, at: 0, count: 4)
        put(tc.frames / 10, at: 8, count: 2)
        bits[10] = rate.isDropFrame ? 1 : 0
        bits[11] = colorFrame ? 1 : 0
        put(tc.seconds % 10, at: 16, count: 4)
        put(tc.seconds / 10, at: 24, count: 3)
        put(tc.minutes % 10, at: 32, count: 4)
        put(tc.minutes / 10, at: 40, count: 3)
        put(tc.hours % 10, at: 48, count: 4)
        put(tc.hours / 10, at: 56, count: 2)
        for (group, start) in [4, 12, 20, 28, 36, 44, 52, 60].enumerated() {
            put(Int((userBits >> (group * 4)) & 0xF), at: start, count: 4)
        }
        let sync: [UInt8] = [0, 0, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 1]
        for (i, bit) in sync.enumerated() { bits[64 + i] = bit }
        return bits
    }

    /// Audio for `frames` back to back. Frame `k` ends `(k + 1) * 80 / bitRate` seconds in.
    func samples(frames: [Int], trailingSilence: Double = 0) -> [Float] {
        let allBits = frames.flatMap { bits(forFrame: $0) }
        let bitRate = 80 * framesPerSecond
        let signalSamples = Int((Double(allBits.count) / bitRate * sampleRate).rounded(.up))
        var out = [Float](repeating: 0, count: signalSamples + Int(trailingSilence * sampleRate))
        // Rounded edges, as from a real output stage (about 10 kHz).
        let smoothing = Float(1 - exp(-2 * Double.pi * 10_000 / sampleRate))
        var level: Float = inverted ? -1 : 1
        var lastBit = -1
        var smoothed: Float = 0
        var seed: UInt32 = 12345
        for i in 0..<signalSamples {
            let phase = Double(i) / sampleRate * bitRate
            let bitIndex = min(allBits.count - 1, Int(phase))
            while lastBit < bitIndex {
                // A 1 flipped halfway through: the next bit's start flips from there.
                if lastBit >= 0, allBits[lastBit] == 1 { level = -level }
                lastBit += 1
                level = -level
            }
            var value = level
            if allBits[bitIndex] == 1, phase - Double(bitIndex) >= 0.5 { value = -value }
            smoothed += smoothing * (value - smoothed)
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let jitter = (Float(seed >> 8) / Float(1 << 24) * 2 - 1) * noise
            out[i] = smoothed * amplitude + jitter
        }
        return out
    }
}

private func decode(_ samples: [Float], sampleRate: Double = 48_000, chunk: Int = 512) -> [LTCFrame] {
    let decoder = LTCDecoder(sampleRate: sampleRate)
    var frames: [LTCFrame] = []
    samples.withUnsafeBufferPointer { all in
        var start = 0
        while start < all.count {
            let end = min(all.count, start + chunk)
            decoder.process(UnsafeBufferPointer(rebasing: all[start..<end])) { frames.append($0) }
            start = end
        }
    }
    return frames
}

/// Feeds `samples` to a reader as HAL-sized buffers stamped from `startNs`. Returns how
/// many buffers asked for an urgent send.
@discardableResult
private func feed(_ reader: LTCReader, _ samples: [Float], startNs: UInt64, firstSampleIndex: Int = 0, chunk: Int = 512) -> Int {
    var urgent = 0
    samples.withUnsafeBufferPointer { all in
        var start = 0
        while start < all.count {
            let end = min(all.count, start + chunk)
            let t = startNs + UInt64(Double(firstSampleIndex + start) / reader.sampleRate * 1e9)
            if reader.ingest(UnsafeBufferPointer(rebasing: all[start..<end]), firstSampleHostTimeNs: t) { urgent += 1 }
            start = end
        }
    }
    return urgent
}

final class LTCDecoderTests: XCTestCase {
    private func assertDecodes(_ signal: LTCTestSignal, from first: Int, count: Int = 50, file: StaticString = #filePath, line: UInt = #line) {
        let frames = Array(first..<(first + count))
        let decoded = decode(signal.samples(frames: frames))
        XCTAssertGreaterThanOrEqual(decoded.count, count - 2, "decoded \(decoded.count) of \(count)", file: file, line: line)
        guard let firstDecoded = decoded.first else { return }
        let offset = TimecodeMath.frameNumber(of: firstDecoded.timecode, rate: signal.rate) - first
        XCTAssertLessThanOrEqual(offset, 2, file: file, line: line)
        for (i, frame) in decoded.enumerated() {
            let expected = TimecodeMath.timecode(forFrame: first + offset + i, rate: signal.rate)
            XCTAssertEqual(frame.timecode, expected, "frame \(i)", file: file, line: line)
            XCTAssertEqual(frame.dropFrame, signal.rate.isDropFrame, file: file, line: line)
            XCTAssertEqual(frame.userBits, signal.userBits, file: file, line: line)
            XCTAssertEqual(frame.colorFrame, signal.colorFrame, file: file, line: line)
        }
    }

    func test_decodesEveryRate() {
        let start = TimecodeValue(hours: 1, minutes: 2, seconds: 3, frames: 4)
        for rate in [TimecodeRate.fps24, .fps25, .fps2997DF, .fps30] {
            var signal = LTCTestSignal(rate: rate)
            signal.userBits = 0x1234_ABCD
            assertDecodes(signal, from: TimecodeMath.frameNumber(of: start, rate: rate))
        }
    }

    func test_decodesDropFrameAcrossAMinute() {
        let signal = LTCTestSignal(rate: .fps2997DF)
        let start = TimecodeMath.frameNumber(of: TimecodeValue(hours: 0, minutes: 0, seconds: 59, frames: 20), rate: .fps2997DF)
        let decoded = decode(signal.samples(frames: Array(start..<(start + 20))))
        let labels = decoded.map { TimecodeMath.format($0.timecode, rate: .fps2997DF) }
        XCTAssertTrue(labels.contains("00:00:59;29"), "\(labels)")
        XCTAssertTrue(labels.contains("00:01:00;02"), "\(labels)")
        XCTAssertFalse(labels.contains("00:01:00;00"))
    }

    func test_decodesQuietLoudInvertedAndNoisySignals() {
        var quiet = LTCTestSignal(rate: .fps25)
        quiet.amplitude = 0.01
        quiet.noise = 0.0015
        assertDecodes(quiet, from: 1000)

        var loud = LTCTestSignal(rate: .fps25)
        loud.amplitude = 0.95
        loud.inverted = true
        loud.colorFrame = true
        assertDecodes(loud, from: 1000)

        var noisy = LTCTestSignal(rate: .fps30)
        noisy.noise = 0.08
        assertDecodes(noisy, from: 5000)
    }

    func test_followsPlaySpeedFromHalfToDouble() {
        for speed in [0.5, 0.8, 1.25, 1.6, 2.0] {
            let signal = LTCTestSignal(rate: .fps25, framesPerSecond: 25 * speed)
            assertDecodes(signal, from: 2000, count: 40)
        }
    }

    func test_decodesAt44_1And96kHz() {
        for sampleRate in [44_100.0, 96_000.0] {
            var signal = LTCTestSignal(rate: .fps30)
            signal.sampleRate = sampleRate
            let decoded = decode(signal.samples(frames: Array(300..<340)), sampleRate: sampleRate)
            XCTAssertGreaterThanOrEqual(decoded.count, 38, "\(sampleRate)")
            // A frame completes on the next frame's first edge, so the clip's last frame stays open.
            XCTAssertEqual(decoded.last.map { TimecodeMath.frameNumber(of: $0.timecode, rate: .fps30) }, 338)
        }
    }

    func test_ignoresSilenceAndNoise() {
        XCTAssertTrue(decode([Float](repeating: 0, count: 48_000)).isEmpty)
        var seed: UInt32 = 99
        let noise = (0..<48_000).map { _ -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return (Float(seed >> 8) / Float(1 << 24) * 2 - 1) * 0.3
        }
        XCTAssertTrue(decode(noise).isEmpty)
    }
}

final class LTCReaderTests: XCTestCase {
    private let t0: UInt64 = 5_000_000_000

    func test_namesTheRateFromTheBitRate() {
        for (rate, framesPerSecond) in [(TimecodeRate.fps24, 24.0), (.fps25, 25), (.fps30, 30), (.fps2997DF, 30000.0 / 1001)] {
            let signal = LTCTestSignal(rate: rate, framesPerSecond: framesPerSecond)
            let reader = LTCReader(sampleRate: 48_000)
            feed(reader, signal.samples(frames: Array(100..<130)), startNs: t0)
            XCTAssertEqual(reader.rate, rate, "\(rate)")
        }
    }

    func test_measuresPulledDownRates() {
        // 23.976 sends 24-fps numbers slower; 29.97 non-drop sends 30-fps numbers slower.
        for (numbering, actual, expected) in [(TimecodeRate.fps24, 24000.0 / 1001, TimecodeRate.fps23976),
                                              (.fps30, 30000.0 / 1001, .fps2997NDF)] {
            let signal = LTCTestSignal(rate: numbering, framesPerSecond: actual)
            let reader = LTCReader(sampleRate: 48_000)
            feed(reader, signal.samples(frames: Array(0..<24)), startNs: t0)
            XCTAssertEqual(reader.rate, numbering, "before measuring")
            let frames = Int(actual * 4)
            let full = LTCReader(sampleRate: 48_000)
            feed(full, signal.samples(frames: Array(0..<frames)), startNs: t0)
            XCTAssertEqual(full.rate, expected)
        }
    }

    func test_anchorMatchesTheSignalTiming() throws {
        for (rate, actual) in [(TimecodeRate.fps25, 25.0), (.fps2997DF, 30000.0 / 1001), (.fps24, 24.0)] {
            let signal = LTCTestSignal(rate: rate, framesPerSecond: actual)
            let reader = LTCReader(sampleRate: 48_000)
            let first = 90_000
            let samples = signal.samples(frames: Array(first..<(first + 50)))
            feed(reader, samples, startNs: t0)
            let anchor = try XCTUnwrap(reader.anchor)
            XCTAssertEqual(anchor.state, .running)
            // Frame `first` began at t0; the reader should place every point on that line.
            let checkAt = t0 + 1_500_000_000
            let expected = Double(first) + 1.5 * actual
            XCTAssertEqual(anchor.frames(atHostTimeNs: checkAt), expected, accuracy: 0.05, "\(rate)")
        }
    }

    func test_reportsStartLocateAndStop() throws {
        let signal = LTCTestSignal(rate: .fps25)
        let reader = LTCReader(sampleRate: 48_000)
        let samples = signal.samples(frames: Array(100..<150) + Array(5000..<5050))
        let urgent = feed(reader, samples, startNs: t0)
        XCTAssertGreaterThanOrEqual(urgent, 2, "start and locate")
        let afterLocate = try XCTUnwrap(reader.anchor)
        let endNs = t0 + UInt64(Double(samples.count) / 48_000 * 1e9)
        XCTAssertEqual(afterLocate.frames(atHostTimeNs: endNs), 5050, accuracy: 0.1)

        // Signal ends: stopped at the last position, reported once.
        let late = reader.anchor(nowNs: endNs + 400_000_000)
        XCTAssertTrue(late.changed)
        XCTAssertEqual(late.anchor?.state, .stopped)
        XCTAssertEqual(late.anchor?.frameCount ?? 0, 5050, accuracy: 1)
        XCTAssertFalse(reader.anchor(nowNs: endNs + 600_000_000).changed)

        // Not stopped while frames keep coming.
        let running = LTCReader(sampleRate: 48_000)
        feed(running, signal.samples(frames: Array(0..<25)), startNs: t0)
        XCTAssertFalse(running.anchor(nowNs: t0 + 1_000_000_000).changed)
    }

    func test_restartsAfterSilence() throws {
        let signal = LTCTestSignal(rate: .fps30)
        let reader = LTCReader(sampleRate: 48_000)
        let first = signal.samples(frames: Array(0..<30), trailingSilence: 0.5)
        feed(reader, first, startNs: t0)
        let endOfFirst = t0 + UInt64(Double(first.count) / 48_000 * 1e9)
        XCTAssertEqual(reader.anchor(nowNs: endOfFirst).anchor?.state, .stopped)

        let urgent = feed(reader, signal.samples(frames: Array(9000..<9030)), startNs: t0, firstSampleIndex: first.count)
        XCTAssertGreaterThanOrEqual(urgent, 1)
        let anchor = try XCTUnwrap(reader.anchor)
        XCTAssertEqual(anchor.state, .running)
        XCTAssertEqual(anchor.frames(atHostTimeNs: endOfFirst + 1_000_000_000), 9030, accuracy: 0.1)
    }
}

@MainActor
final class LTCShareSelectionTests: XCTestCase {
    func test_storedValueRoundTripsWithColonsInTheUID() {
        let ref = LTCInputRef(deviceUID: "AppleUSBAudioEngine:Focusrite:Scarlett:14200000:1", channel: 3, deviceName: "Scarlett")
        let selection = TimecodeShareSelection.ltc(ref)
        XCTAssertEqual(selection.storedValue, "ltc:3:AppleUSBAudioEngine:Focusrite:Scarlett:14200000:1")
        XCTAssertEqual(TimecodeShareSelection(storedValue: selection.storedValue), selection)
        XCTAssertFalse(selection.includes(sourceID: nil))
        XCTAssertFalse(selection.isMIDI)
        XCTAssertEqual(TimecodeShareSelection(storedValue: "ltc:x:abc"), .off)
        XCTAssertEqual(TimecodeShareSelection(storedValue: "ltc:1:"), .off)
    }

    func test_refsMatchOnDeviceAndChannelOnly() {
        XCTAssertEqual(LTCInputRef(deviceUID: "A", channel: 1, deviceName: "Old name"),
                       LTCInputRef(deviceUID: "A", channel: 1, deviceName: nil))
        XCTAssertNotEqual(LTCInputRef(deviceUID: "A", channel: 1), LTCInputRef(deviceUID: "A", channel: 2))
    }

    func test_tileConfigDecodesLTCFields() throws {
        let json = #"{"timecodeMIDISourceID":-1,"showHeader":true,"ltcDeviceUID":"DEV","ltcChannel":2,"ltcDeviceName":"Interface"}"#
        let config = try JSONDecoder().decode(TimecodeModuleConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.ltcInput, LTCInputRef(deviceUID: "DEV", channel: 2))
        XCTAssertEqual(config.ltcInput?.deviceName, "Interface")
        let old = try JSONDecoder().decode(TimecodeModuleConfig.self, from: Data(#"{"timecodeMIDISourceID":3}"#.utf8))
        XCTAssertNil(old.ltcInput)
        let roundTrip = try JSONDecoder().decode(TimecodeModuleConfig.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(roundTrip, config)
    }
}

@MainActor
final class LinkTimecodeLTCShareTests: XCTestCase {
    private final class FakeInput: TimecodeShareInput, @unchecked Sendable {
        let ref: LTCInputRef
        var stopped = false
        init(ref: LTCInputRef) { self.ref = ref }
        func shareAnchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
            (TimecodeAnchor(state: .stopped, rate: .fps25, frameCount: 123, hostTimeNs: nowNs), false)
        }
        func stopSharing() { stopped = true }
    }

    private func isolatedDefaults() -> UserDefaults {
        let name = "LinkTimecodeLTCShareTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    func test_ltcSelectionOpensAndReleasesTheInput() async throws {
        var opened: [FakeInput] = []
        let defaults = isolatedDefaults()
        let hub = LinkTimecodeHub(router: TimecodeService(startsMIDI: false).router, defaults: defaults) { ref, _ in
            let input = FakeInput(ref: ref)
            opened.append(input)
            return input
        }
        let a1 = LTCInputRef(deviceUID: "DEV-A", channel: 0)
        hub.setShareSelection(.ltc(a1))
        XCTAssertEqual(defaults.string(forKey: LinkTimecodeHub.shareDefaultsKey), "ltc:0:DEV-A")
        XCTAssertEqual(opened.map(\.ref), [a1])

        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline, !hub.isSharing {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(hub.isSharing)
        XCTAssertNotNil(hub.makeSubscription(for: "PEER", pairingSecret: Data(repeating: 2, count: 32)))

        // Another channel reopens; the same input with a new name does not.
        hub.setShareSelection(.ltc(LTCInputRef(deviceUID: "DEV-A", channel: 0, deviceName: "Renamed")))
        XCTAssertEqual(opened.count, 1)
        let a2 = LTCInputRef(deviceUID: "DEV-A", channel: 1)
        hub.setShareSelection(.ltc(a2))
        XCTAssertEqual(opened.map(\.ref), [a1, a2])
        XCTAssertTrue(opened[0].stopped)
        XCTAssertFalse(opened[1].stopped)

        // Switching to MIDI releases the input; off stops sharing.
        hub.setShareSelection(.automaticMIDI)
        XCTAssertTrue(opened[1].stopped)
        hub.setShareSelection(.off)
        XCTAssertFalse(hub.isSharing)
    }
}
