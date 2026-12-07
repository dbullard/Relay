//
//  LTCDecoder.swift
//  Relay
//
//  SMPTE linear timecode (LTC) from audio samples. Each frame is 80 bits sent as biphase
//  mark: every bit starts with a level change, and a 1 has a second change halfway through.
//  The frame ends with the sync word 0011 1111 1111 1101.
//

import Foundation

/// One decoded LTC frame.
nonisolated struct LTCFrame: Equatable, Sendable {
    var timecode: TimecodeValue
    var dropFrame: Bool
    var colorFrame: Bool
    /// The eight user-bit groups, group 1 in the lowest nibble.
    var userBits: UInt32
    /// Sample position (counted from the decoder's first sample, with sub-sample precision)
    /// where the frame's last bit ended: the start of the next frame.
    var endSample: Double
    var samplesPerBit: Double
}

/// Not thread-safe: one capture feeds one decoder from one queue.
nonisolated final class LTCDecoder {
    static let syncWord: UInt16 = 0b0011_1111_1111_1101

    let sampleRate: Double

    /// Samples fed so far; also the position of the next sample.
    private(set) var samplesProcessed: Int64 = 0

    private var previous: Float = 0
    private var envelope: Float = 0
    private let envelopeDecay: Float
    private var isHigh = false
    private var crossing: Double?
    private var lastTransition: Double?
    private var samplesPerBit: Double
    private let minSamplesPerBit: Double
    private let maxSamplesPerBit: Double
    private var pendingHalf: Double?
    private var bits = [UInt8](repeating: 0, count: 80)
    private var writeIndex = 0
    private var sync: UInt16 = 0
    private var bitsSinceSync = 0
    /// Bits since the last frame that decoded; past two frames' worth the bit length is
    /// found again from recent transitions.
    private var bitsSinceValidFrame = Int.max / 2
    /// Recent transition intervals. Any 40 in a row include a whole bit (a 0): the longest
    /// run of 1s in a frame is the sync word's twelve, 24 half-bit intervals.
    private var recentIntervals = [Double](repeating: 0, count: 40)
    private var recentIndex = 0

    /// Below this level the input counts as silent.
    static let silenceLevel: Float = 0.003

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        // Start between 24 and 30 fps (80 bits a frame); the estimate tracks the real speed.
        samplesPerBit = sampleRate / (80 * 27)
        // 0.3× to 2.5× play speed.
        minSamplesPerBit = sampleRate / (80 * 30 * 2.5)
        maxSamplesPerBit = sampleRate / (80 * 24 * 0.3)
        envelopeDecay = Float(exp(-1 / (0.05 * sampleRate)))
    }

    func process(_ samples: UnsafeBufferPointer<Float>, onFrame: (LTCFrame) -> Void) {
        for sample in samples {
            let index = samplesProcessed
            samplesProcessed += 1
            let magnitude = abs(sample)
            envelope = max(magnitude, envelope * envelopeDecay)
            defer { previous = sample }

            guard envelope >= Self.silenceLevel else {
                if lastTransition != nil {
                    // Signal gone: whatever comes back may run at another speed.
                    lastTransition = nil
                    pendingHalf = nil
                    crossing = nil
                    bitsSinceValidFrame = Int.max / 2
                    for i in recentIntervals.indices { recentIntervals[i] = 0 }
                }
                continue
            }
            if (sample >= 0) != (previous >= 0), index > 0 {
                // Where the line between the two samples crosses zero.
                let fraction = Double(previous / (previous - sample))
                crossing = Double(index - 1) + (fraction.isFinite ? fraction : 1)
            }
            let threshold = max(Self.silenceLevel, 0.15 * envelope)
            if !isHigh, sample > threshold {
                isHigh = true
                transition(at: crossing ?? Double(index), onFrame: onFrame)
            } else if isHigh, sample < -threshold {
                isHigh = false
                transition(at: crossing ?? Double(index), onFrame: onFrame)
            }
        }
    }

    // MARK: - Bits

    private func transition(at position: Double, onFrame: (LTCFrame) -> Void) {
        defer { lastTransition = position }
        guard let last = lastTransition else { return }
        let interval = position - last
        guard interval > 0 else { return }

        recentIntervals[recentIndex] = interval
        recentIndex = (recentIndex + 1) % recentIntervals.count
        if bitsSinceValidFrame > 160, let longest = recentIntervals.max(), longest > 0 {
            // Not locked: the longest recent interval is a whole bit, whatever the speed.
            samplesPerBit = min(maxSamplesPerBit, max(minSamplesPerBit, longest))
        }

        if interval > 1.5 * samplesPerBit {
            // Longer than any bit at the current estimate: the estimate was too short.
            samplesPerBit = min(maxSamplesPerBit, interval)
            pendingHalf = nil
            bit(0, at: position, onFrame: onFrame)
        } else if interval >= 0.75 * samplesPerBit {
            samplesPerBit += 0.1 * (interval - samplesPerBit)
            pendingHalf = nil
            bit(0, at: position, onFrame: onFrame)
        } else if let firstHalf = pendingHalf {
            pendingHalf = nil
            samplesPerBit += 0.1 * ((firstHalf + interval) - samplesPerBit)
            bit(1, at: position, onFrame: onFrame)
        } else {
            pendingHalf = interval
        }
        samplesPerBit = min(maxSamplesPerBit, max(minSamplesPerBit, samplesPerBit))
    }

    private func bit(_ value: UInt8, at position: Double, onFrame: (LTCFrame) -> Void) {
        bits[writeIndex] = value
        writeIndex = (writeIndex + 1) % 80
        sync = (sync << 1) | UInt16(value)
        bitsSinceSync += 1
        bitsSinceValidFrame += 1
        guard sync == Self.syncWord, bitsSinceSync >= 80 else { return }
        bitsSinceSync = 0
        if let frame = decodeFrame(endingAt: position) {
            bitsSinceValidFrame = 0
            onFrame(frame)
        }
    }

    /// Bit `i` of the frame just completed (0 = first sent).
    private func frameBit(_ i: Int) -> Int {
        Int(bits[(writeIndex + i) % 80])
    }

    private func field(_ start: Int, _ count: Int) -> Int {
        var value = 0
        for offset in 0..<count { value |= frameBit(start + offset) << offset }
        return value
    }

    private func decodeFrame(endingAt position: Double) -> LTCFrame? {
        let frameUnits = field(0, 4), frameTens = field(8, 2)
        let secondUnits = field(16, 4), secondTens = field(24, 3)
        let minuteUnits = field(32, 4), minuteTens = field(40, 3)
        let hourUnits = field(48, 4), hourTens = field(56, 2)
        guard frameUnits <= 9, secondUnits <= 9, minuteUnits <= 9, hourUnits <= 9 else { return nil }
        let tc = TimecodeValue(
            hours: hourTens * 10 + hourUnits,
            minutes: minuteTens * 10 + minuteUnits,
            seconds: secondTens * 10 + secondUnits,
            frames: frameTens * 10 + frameUnits
        )
        guard tc.frames < 30, tc.seconds < 60, tc.minutes < 60, tc.hours < 24 else { return nil }
        var userBits: UInt32 = 0
        for (group, start) in [4, 12, 20, 28, 36, 44, 52, 60].enumerated() {
            userBits |= UInt32(field(start, 4)) << (group * 4)
        }
        return LTCFrame(
            timecode: tc,
            dropFrame: frameBit(10) == 1,
            colorFrame: frameBit(11) == 1,
            userBits: userBits,
            endSample: position,
            samplesPerBit: samplesPerBit
        )
    }
}

/// LTC audio in, anchors out: decodes frames, works out the rate, and tracks start, stop
/// and locates with `TimecodeRunTracker`.
nonisolated final class LTCReader {
    private let decoder: LTCDecoder
    private var run = TimecodeRunTracker(smoothingPoints: 8)
    private var nominalFramesPerSecond: Int?

    private(set) var lastFrame: LTCFrame?

    var sampleRate: Double { decoder.sampleRate }
    var anchor: TimecodeAnchor? { run.anchor }
    var rate: TimecodeRate? { run.rate }

    init(sampleRate: Double) {
        decoder = LTCDecoder(sampleRate: sampleRate)
    }

    /// Feeds one buffer; `firstSampleHostTimeNs` is when its first sample arrived at the
    /// input (latency already taken off). Returns true when followers should hear about it now.
    @discardableResult
    func ingest(_ samples: UnsafeBufferPointer<Float>, firstSampleHostTimeNs: UInt64) -> Bool {
        let bufferStart = Double(decoder.samplesProcessed)
        let sampleRate = decoder.sampleRate
        var urgent = false
        decoder.process(samples) { frame in
            lastFrame = frame
            let offsetNs = (frame.endSample - bufferStart) / sampleRate * 1e9
            let endNs = UInt64(bitPattern: Int64(bitPattern: firstSampleHostTimeNs) &+ Int64(offsetNs.rounded()))
            let named = namedRate(for: frame)
            // The frame's bits describe the frame they were sent in; when they end, the next
            // frame begins.
            let position = Double(TimecodeMath.frameNumber(of: frame.timecode, rate: named) + 1)
            urgent = run.observe([TimecodeRunTracker.Point(position: position, timeNs: endNs)], namedRate: named) || urgent
        }
        return urgent
    }

    /// The anchor after checking for a stop at `nowNs`.
    func anchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        let changed = run.tick(nowNs: nowNs)
        return (run.anchor, changed)
    }

    /// LTC doesn't state its frame rate: the bit rate (80 bits a frame) gives 24, 25 or 30,
    /// the drop-frame flag gives 29.97 DF, and the run tracker later tells 23.976 / 29.97
    /// from 24 / 30 by the measured speed.
    private func namedRate(for frame: LTCFrame) -> TimecodeRate {
        let estimate = decoder.sampleRate / (80 * frame.samplesPerBit)
        let candidates = [24, 25, 30]
        let nearest = candidates.min { abs(Double($0) - estimate) < abs(Double($1) - estimate) } ?? 30
        if let current = nominalFramesPerSecond {
            // Stay put unless another rate is clearly closer, or a frame number rules it out.
            let clearlyCloser = abs(Double(nearest) - estimate) + 0.5 < abs(Double(current) - estimate)
            if (clearlyCloser && nearest != current) || frame.timecode.frames >= current {
                nominalFramesPerSecond = frame.timecode.frames >= current ? max(nearest, 30) : nearest
            }
        } else {
            nominalFramesPerSecond = frame.timecode.frames >= nearest ? 30 : nearest
        }
        switch nominalFramesPerSecond ?? 30 {
        case 24: return .fps24
        case 25: return .fps25
        default: return frame.dropFrame ? .fps2997DF : .fps30
        }
    }
}
