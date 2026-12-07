//
//  MTCAnchorTracker.swift
//  Relay
//
//  Turns MIDI Timecode into anchors for followers: where the timecode is, at which host
//  time, at what rate, running or stopped. Uses CoreMIDI's packet timestamps rather than
//  arrival times; `TimecodeRunTracker` smooths quarter-frame jitter over the last 8 frames.
//

import Foundation

/// Not thread-safe: `TimecodeSourceRouter` calls it under its lock.
nonisolated final class MTCAnchorTracker {
    private var run = TimecodeRunTracker(smoothingPoints: 32)
    private var pieces = [Int](repeating: 0, count: 8)
    private var nextPiece: Int?
    private var sequenceTimes: [UInt64] = []

    var anchor: TimecodeAnchor? { run.anchor }
    var rate: TimecodeRate? { run.rate }

    /// Feeds one CoreMIDI packet. Returns true when followers should hear about it now
    /// (start, locate, rate change); routine refreshes return false.
    @discardableResult
    func ingest(bytes: [UInt8], hostTimeNs: UInt64) -> Bool {
        var urgent = false
        var index = 0
        while index < bytes.count {
            let status = bytes[index]
            if status == 0xF1, index + 1 < bytes.count {
                urgent = quarterFrame(bytes[index + 1], at: hostTimeNs) || urgent
                index += 2
            } else if status == 0xF0, let end = bytes[index...].firstIndex(of: 0xF7) {
                urgent = sysEx(Array(bytes[index...end]), at: hostTimeNs) || urgent
                index = end + 1
            } else {
                index += 1
            }
        }
        return urgent
    }

    /// Checks for a stop (MTC has no stop message: quarter frames just end). Returns true
    /// when the anchor changed to stopped.
    @discardableResult
    func tick(nowNs: UInt64) -> Bool {
        run.tick(nowNs: nowNs)
    }

    // MARK: - Quarter frames

    private func quarterFrame(_ data: UInt8, at t: UInt64) -> Bool {
        let piece = Int((data & 0x70) >> 4)
        let value = Int(data & 0x0F)

        if piece == 0 {
            sequenceTimes = [t]
            nextPiece = 1
        } else if piece == nextPiece {
            sequenceTimes.append(t)
            nextPiece = piece + 1
        } else {
            // Out of order (a dropped packet or reverse play): wait for the next piece 0.
            nextPiece = nil
            sequenceTimes = []
            return false
        }
        pieces[piece] = value
        run.noteActivity(atNs: t)
        guard piece == 7, sequenceTimes.count == 8 else { return false }
        nextPiece = nil
        let times = sequenceTimes
        sequenceTimes = []

        let tc = TimecodeValue(
            hours: pieces[6] | ((pieces[7] & 0x1) << 4),
            minutes: pieces[4] | ((pieces[5] & 0x3) << 4),
            seconds: pieces[2] | ((pieces[3] & 0x3) << 4),
            frames: pieces[0] | ((pieces[1] & 0x1) << 4)
        )
        let named = TimecodeRate.fromMTCRateBits((pieces[7] & 0x6) >> 1)
        // The value names the frame that began when piece 0 was sent; each later piece is a
        // quarter frame on.
        let base = Double(TimecodeMath.frameNumber(of: tc, rate: named))
        let points = times.enumerated().map { offset, time in
            TimecodeRunTracker.Point(position: base + Double(offset) * 0.25, timeNs: time)
        }
        return run.observe(points, namedRate: named)
    }

    // MARK: - Full frame (locate)

    /// `F0 7F <device> 01 01 hr mn sc fr F7`: a jump while stopped.
    private func sysEx(_ message: [UInt8], at t: UInt64) -> Bool {
        guard message.count == 10, message[1] == 0x7F, message[3] == 0x01, message[4] == 0x01 else { return false }
        let named = TimecodeRate.fromMTCRateBits(Int((message[5] >> 5) & 0x3))
        let tc = TimecodeValue(
            hours: Int(message[5] & 0x1F),
            minutes: Int(message[6] & 0x3F),
            seconds: Int(message[7] & 0x3F),
            frames: Int(message[8] & 0x1F)
        )
        nextPiece = nil
        sequenceTimes = []
        run.locate(frame: Double(TimecodeMath.frameNumber(of: tc, rate: named)), namedRate: named, atNs: t)
        return true
    }
}
