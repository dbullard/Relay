//
//  MTCAnchorTracker.swift
//  Relay
//
//  Turns MIDI Timecode into anchors for followers: where the timecode is, at which host
//  time, at what rate, running or stopped. Uses CoreMIDI's packet timestamps rather than
//  arrival times, and smooths quarter-frame jitter by fitting the last few frames.
//

import Foundation

/// Not thread-safe: `TimecodeSourceRouter` calls it under its lock.
nonisolated final class MTCAnchorTracker {
    /// Stopped once quarter frames have been missing for this many frames …
    static let stopAfterFrames: Double = 4
    /// … but never sooner than this (covers MIDI jitter at high rates).
    static let minimumStopNs: UInt64 = 120_000_000
    /// A continuous run this long settles 23.976 vs 24 and 29.97 vs 30 from the measured speed.
    static let rateMeasureNs: UInt64 = 3_000_000_000
    /// Quarter frames used to place the anchor (8 frames).
    static let smoothingPoints = 32
    /// A completed value further than this from the prediction is a locate.
    static let locateThresholdFrames: Double = 1

    private struct Point {
        var position: Double
        var timeNs: UInt64
    }

    private var pieces = [Int](repeating: 0, count: 8)
    private var nextPiece: Int?
    private var sequenceTimes: [UInt64] = []
    private var points: [Point] = []
    private var runStart: Point?
    private var labelRate: TimecodeRate?
    private var lastQuarterFrameNs: UInt64?

    private(set) var anchor: TimecodeAnchor?
    private(set) var rate: TimecodeRate?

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
        guard let current = anchor, current.state == .running, let last = lastQuarterFrameNs else { return false }
        let frameNs = 1e9 / current.rate.framesPerSecond
        let stopAfter = max(Self.minimumStopNs, UInt64(Self.stopAfterFrames * frameNs))
        guard nowNs > last, nowNs - last > stopAfter else { return false }
        let position = current.frames(atHostTimeNs: last).rounded(.down)
        anchor = TimecodeAnchor(state: .stopped, rate: current.rate, frameCount: position, hostTimeNs: last)
        resetRun()
        return true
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
        lastQuarterFrameNs = t
        guard piece == 7, sequenceTimes.count == 8 else { return false }
        nextPiece = nil
        return completeSequence()
    }

    private func completeSequence() -> Bool {
        let tc = TimecodeValue(
            hours: pieces[6] | ((pieces[7] & 0x1) << 4),
            minutes: pieces[4] | ((pieces[5] & 0x3) << 4),
            seconds: pieces[2] | ((pieces[3] & 0x3) << 4),
            frames: pieces[0] | ((pieces[1] & 0x1) << 4)
        )
        let named = TimecodeRate.fromMTCRateBits((pieces[7] & 0x6) >> 1)
        let times = sequenceTimes
        sequenceTimes = []

        var urgent = false
        if named != labelRate {
            labelRate = named
            rate = named
            resetRun()
            urgent = true
        }
        guard let rate else { return urgent }

        // The value names the frame that began when piece 0 was sent.
        let base = Double(TimecodeMath.frameNumber(of: tc, rate: rate))
        if let current = anchor, current.state == .running, current.rate == rate {
            let predicted = current.frames(atHostTimeNs: times[0])
            if abs(predicted - base) > Self.locateThresholdFrames {
                resetRun()
                urgent = true
            }
        } else {
            urgent = true
        }

        for (offset, time) in times.enumerated() {
            points.append(Point(position: base + Double(offset) * 0.25, timeNs: time))
        }
        if points.count > Self.smoothingPoints {
            points.removeFirst(points.count - Self.smoothingPoints)
        }
        if runStart == nil { runStart = points.first }

        if resolveMeasuredRate() { urgent = true }
        anchor = fittedAnchor()
        return urgent
    }

    /// Picks the pulled-down twin (23.976 / 29.97) when the measured speed says so.
    private func resolveMeasuredRate() -> Bool {
        guard let labelRate, let twin = labelRate.pulledDownTwin,
              let start = runStart, let last = points.last, last.timeNs > start.timeNs,
              last.timeNs - start.timeNs >= Self.rateMeasureNs else { return false }
        let seconds = Double(last.timeNs - start.timeNs) / 1e9
        let measured = (last.position - start.position) / seconds
        let resolved = abs(measured - twin.framesPerSecond) < abs(measured - labelRate.framesPerSecond) ? twin : labelRate
        guard resolved != rate else { return false }
        rate = resolved
        return true
    }

    /// The anchor at the newest point, placed by averaging every recent point projected
    /// to that position at the current rate (smooths MIDI and network-MIDI jitter).
    private func fittedAnchor() -> TimecodeAnchor? {
        guard let rate, let reference = points.last else { return nil }
        let nsPerFrame = 1e9 / rate.framesPerSecond
        var sum = 0.0
        for point in points {
            let relative = Double(Int64(bitPattern: point.timeNs &- reference.timeNs))
            sum += relative + (reference.position - point.position) * nsPerFrame
        }
        let mean = sum / Double(points.count)
        let hostTime = UInt64(bitPattern: Int64(bitPattern: reference.timeNs) &+ Int64(mean.rounded()))
        return TimecodeAnchor(state: .running, rate: rate, frameCount: reference.position, hostTimeNs: hostTime)
    }

    private func resetRun() {
        points = []
        runStart = nil
    }

    // MARK: - Full frame (locate)

    /// `F0 7F <device> 01 01 hr mn sc fr F7`: a jump while stopped.
    private func sysEx(_ message: [UInt8], at t: UInt64) -> Bool {
        guard message.count == 10, message[1] == 0x7F, message[3] == 0x01, message[4] == 0x01 else { return false }
        let named = TimecodeRate.fromMTCRateBits(Int((message[5] >> 5) & 0x3))
        if named != labelRate {
            labelRate = named
            rate = named
        }
        let effective = rate ?? named
        let tc = TimecodeValue(
            hours: Int(message[5] & 0x1F),
            minutes: Int(message[6] & 0x3F),
            seconds: Int(message[7] & 0x3F),
            frames: Int(message[8] & 0x1F)
        )
        resetRun()
        nextPiece = nil
        sequenceTimes = []
        anchor = TimecodeAnchor(
            state: .stopped,
            rate: effective,
            frameCount: Double(TimecodeMath.frameNumber(of: tc, rate: effective)),
            hostTimeNs: t
        )
        return true
    }
}
