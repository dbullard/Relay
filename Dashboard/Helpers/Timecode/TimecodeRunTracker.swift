//
//  TimecodeRunTracker.swift
//  Relay
//
//  Shared by every timecode input (MTC, LTC): turns timestamped positions into an anchor,
//  spots starts, locates and stops, and tells 23.976 from 24 and 29.97 from 30 by measuring
//  the real speed.
//

import Foundation

nonisolated struct TimecodeRunTracker {
    struct Point {
        var position: Double
        var timeNs: UInt64
    }

    /// Stopped once input has been missing for this many frames …
    static let stopAfterFrames: Double = 4
    /// … but never sooner than this (covers delivery jitter at high rates).
    static let minimumStopNs: UInt64 = 120_000_000
    /// A continuous run this long settles the pulled-down rates from the measured speed.
    static let rateMeasureNs: UInt64 = 3_000_000_000
    /// A position further than this from the prediction is a locate.
    static let locateThresholdFrames: Double = 1

    /// Points used to place the anchor.
    let smoothingPoints: Int

    private(set) var anchor: TimecodeAnchor?
    private(set) var rate: TimecodeRate?
    private var namedRate: TimecodeRate?
    private var points: [Point] = []
    private var runStart: Point?
    private var lastInputNs: UInt64?

    init(smoothingPoints: Int) {
        self.smoothingPoints = max(1, smoothingPoints)
    }

    /// New positions from a running input, with the rate the input names. Returns true when
    /// followers should hear about it now (start, locate, rate change).
    mutating func observe(_ newPoints: [Point], namedRate named: TimecodeRate) -> Bool {
        guard let first = newPoints.first, let last = newPoints.last else { return false }
        var urgent = false
        if named != namedRate {
            namedRate = named
            rate = named
            resetRun()
            urgent = true
        }
        guard let rate else { return urgent }

        if let current = anchor, current.state == .running, current.rate == rate {
            if abs(current.frames(atHostTimeNs: first.timeNs) - first.position) > Self.locateThresholdFrames {
                resetRun()
                urgent = true
            }
        } else {
            urgent = true
        }

        points.append(contentsOf: newPoints)
        if points.count > smoothingPoints {
            points.removeFirst(points.count - smoothingPoints)
        }
        if runStart == nil { runStart = points.first }
        noteActivity(atNs: last.timeNs)

        if resolveMeasuredRate() { urgent = true }
        anchor = fittedAnchor()
        return urgent
    }

    /// Input that proves the signal is still there without a new position yet (an MTC
    /// quarter frame mid-sequence).
    mutating func noteActivity(atNs t: UInt64) {
        if let last = lastInputNs, t < last { return }
        lastInputNs = t
    }

    /// Checks for a stop at `nowNs`. Returns true when the anchor changed to stopped.
    mutating func tick(nowNs: UInt64) -> Bool {
        guard let current = anchor, current.state == .running, let last = lastInputNs else { return false }
        let frameNs = 1e9 / current.rate.framesPerSecond
        let stopAfter = max(Self.minimumStopNs, UInt64(Self.stopAfterFrames * frameNs))
        guard nowNs > last, nowNs - last > stopAfter else { return false }
        let position = current.frames(atHostTimeNs: last).rounded(.down)
        anchor = TimecodeAnchor(state: .stopped, rate: current.rate, frameCount: position, hostTimeNs: last)
        resetRun()
        return true
    }

    /// A jump while stopped (MTC full frame).
    mutating func locate(frame: Double, namedRate named: TimecodeRate, atNs t: UInt64) {
        if named != namedRate {
            namedRate = named
            rate = named
        }
        resetRun()
        anchor = TimecodeAnchor(state: .stopped, rate: rate ?? named, frameCount: frame, hostTimeNs: t)
    }

    // MARK: - Private

    private mutating func resetRun() {
        points = []
        runStart = nil
    }

    /// Picks the pulled-down twin (23.976 / 29.97) when the measured speed says so.
    private mutating func resolveMeasuredRate() -> Bool {
        guard let namedRate, let twin = namedRate.pulledDownTwin,
              let start = runStart, let last = points.last, last.timeNs > start.timeNs,
              last.timeNs - start.timeNs >= Self.rateMeasureNs else { return false }
        let seconds = Double(last.timeNs - start.timeNs) / 1e9
        let measured = (last.position - start.position) / seconds
        let resolved = abs(measured - twin.framesPerSecond) < abs(measured - namedRate.framesPerSecond) ? twin : namedRate
        guard resolved != rate else { return false }
        rate = resolved
        return true
    }

    /// The anchor at the newest point, placed by averaging every recent point projected to
    /// that position at the current rate (smooths delivery jitter).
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
}
