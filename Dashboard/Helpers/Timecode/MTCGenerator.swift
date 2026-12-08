//
//  MTCGenerator.swift
//  Relay
//
//  MIDI Timecode out of any timecode reading: quarter frames while running (piece 0 at the
//  start of the frame it names, each later piece a quarter frame on, eight pieces over two
//  frames), and a full-frame message when the source stops or locates while stopped.
//

import Foundation

nonisolated struct MTCGenerator {
    struct Message: Equatable, Sendable {
        /// When the message should go out (`TimecodeHostClock` nanoseconds).
        var timeNs: UInt64
        var bytes: [UInt8]
    }

    /// A running source this far from where the next quarter frame expects it is a locate:
    /// the sequence restarts there.
    static let locateThresholdFrames: Double = 1

    private struct Run {
        var rate: TimecodeRate
        /// The frame the current eight-piece sequence names.
        var sequenceFrame: Int
        var nextPiece: Int
        var lastSentNs: UInt64
    }

    private var run: Run?
    private var stoppedAt: (frame: Int, rate: TimecodeRate)?

    var isRunning: Bool { run != nil }

    /// Messages due between now and `horizonNs`, and when the next one after those is due
    /// (nil when nothing is scheduled: stopped or no signal).
    mutating func step(reading: LinkTimecodeFollowerClock.Reading?, nowNs: UInt64, horizonNs: UInt64) -> (messages: [Message], nextDueNs: UInt64?) {
        guard let reading, let rate = reading.rate, let position = reading.position else {
            reset()
            return ([], nil)
        }
        switch reading.status {
        case .locked, .freewheel:
            return running(at: position, rate: rate, nowNs: nowNs, horizonNs: horizonNs)
        case .stopped:
            run = nil
            let frame = Int(position.rounded(.down))
            guard stoppedAt?.frame != frame || stoppedAt?.rate != rate else { return ([], nil) }
            stoppedAt = (frame, rate)
            return ([Message(timeNs: nowNs, bytes: Self.fullFrame(frame: frame, rate: rate))], nil)
        case .waiting, .noSignal, .lost, .ended:
            // Quarter frames just stop: that is how MTC says the source went away.
            reset()
            return ([], nil)
        }
    }

    mutating func reset() {
        run = nil
        stoppedAt = nil
    }

    private mutating func running(at position: Double, rate: TimecodeRate, nowNs: UInt64, horizonNs: UInt64) -> (messages: [Message], nextDueNs: UInt64?) {
        stoppedAt = nil
        let nsPerFrame = 1e9 / rate.framesPerSecond
        func time(at x: Double) -> UInt64 {
            let offset = (x - position) * nsPerFrame
            guard offset > 0 else { return nowNs }
            return nowNs &+ UInt64(offset.rounded())
        }

        if var current = run, current.rate == rate {
            let planned = Double(current.sequenceFrame) + Double(current.nextPiece) / 4
            if abs(planned - position) > Self.locateThresholdFrames {
                current = Run(rate: rate, sequenceFrame: Int(position.rounded(.up)), nextPiece: 0, lastSentNs: nowNs)
            }
            run = current
        } else {
            run = Run(rate: rate, sequenceFrame: Int(position.rounded(.up)), nextPiece: 0, lastSentNs: nowNs)
        }
        guard var current = run else { return ([], nil) }

        var messages: [Message] = []
        while true {
            let x = Double(current.sequenceFrame) + Double(current.nextPiece) / 4
            let due = max(time(at: x), current.lastSentNs)
            guard due <= horizonNs else {
                run = current
                return (messages, due)
            }
            messages.append(Message(timeNs: due, bytes: Self.quarterFrame(piece: current.nextPiece, frame: current.sequenceFrame, rate: rate)))
            current.lastSentNs = due
            current.nextPiece += 1
            if current.nextPiece == 8 {
                current.nextPiece = 0
                current.sequenceFrame += 2
            }
        }
    }

    // MARK: - Messages

    static func quarterFrame(piece: Int, frame: Int, rate: TimecodeRate) -> [UInt8] {
        let tc = TimecodeMath.timecode(forFrame: frame, rate: rate)
        let value: Int
        switch piece {
        case 0: value = tc.frames & 0xF
        case 1: value = (tc.frames >> 4) & 0x1
        case 2: value = tc.seconds & 0xF
        case 3: value = (tc.seconds >> 4) & 0x3
        case 4: value = tc.minutes & 0xF
        case 5: value = (tc.minutes >> 4) & 0x3
        case 6: value = tc.hours & 0xF
        default: value = ((tc.hours >> 4) & 0x1) | (rate.mtcRateBits << 1)
        }
        return [0xF1, UInt8((piece & 0x7) << 4 | value)]
    }

    /// `F0 7F 7F 01 01 hr mn sc fr F7` (device 7F: all devices).
    static func fullFrame(frame: Int, rate: TimecodeRate) -> [UInt8] {
        let tc = TimecodeMath.timecode(forFrame: frame, rate: rate)
        return [0xF0, 0x7F, 0x7F, 0x01, 0x01,
                UInt8(rate.mtcRateBits << 5 | (tc.hours & 0x1F)),
                UInt8(tc.minutes & 0x3F), UInt8(tc.seconds & 0x3F), UInt8(tc.frames & 0x1F),
                0xF7]
    }

    /// The Universal MIDI Packets (MIDI 1.0 protocol) for one of the messages above: a
    /// quarter frame is one system message, a full frame two SysEx7 packets.
    static func universalPackets(for bytes: [UInt8]) -> [[UInt32]] {
        if bytes.count == 2, bytes[0] == 0xF1 {
            return [[0x1000_0000 | UInt32(0xF1) << 16 | UInt32(bytes[1] & 0x7F) << 8]]
        }
        guard bytes.first == 0xF0, bytes.last == 0xF7 else { return [] }
        let payload = Array(bytes.dropFirst().dropLast())
        var chunks: [[UInt8]] = stride(from: 0, to: payload.count, by: 6).map {
            Array(payload[$0..<min(payload.count, $0 + 6)])
        }
        if chunks.isEmpty { chunks = [[]] }
        return chunks.enumerated().map { index, chunk in
            let status: UInt32
            if chunks.count == 1 { status = 0 } else if index == 0 { status = 1 } else if index == chunks.count - 1 { status = 3 } else { status = 2 }
            var data = chunk + [UInt8](repeating: 0, count: 6 - chunk.count)
            data = data.map { $0 & 0x7F }
            let word0 = 0x3000_0000 | status << 20 | UInt32(chunk.count) << 16 | UInt32(data[0]) << 8 | UInt32(data[1])
            let word1 = UInt32(data[2]) << 24 | UInt32(data[3]) << 16 | UInt32(data[4]) << 8 | UInt32(data[5])
            return [word0, word1]
        }
    }
}
