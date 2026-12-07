//
//  LinkTimecodeClock.swift
//  Relay
//
//  A follower's local clock, locked to a timecode source on another device. Pure value
//  types: the follower feeds in packets with local receive times, and asks for a reading
//  whenever it redraws.
//

import Foundation

/// NTP-style estimate of (source clock − local clock) from ping/pong round trips. Wi-Fi
/// jitter and power-save buffering almost always add delay, so the round trip with the
/// least delay carries the least error (at most half its delay).
nonisolated struct TimecodeOffsetEstimator: Sendable {
    struct Sample: Equatable, Sendable {
        var offsetNs: Int64
        var delayNs: Int64
    }

    static let windowSize = 16
    /// Round trips slower than this are thrown away.
    static let maxDelayNs: Int64 = 1_000_000_000

    private(set) var samples: [Sample] = []

    /// Source clock minus local clock, from the lowest-delay sample in the window.
    var offsetNs: Int64? { bestSample?.offsetNs }
    var bestDelayNs: Int64? { bestSample?.delayNs }

    private var bestSample: Sample? { samples.min { $0.delayNs < $1.delayNs } }

    /// t1 = ping sent (local), t2 = ping received (source), t3 = pong sent (source),
    /// t4 = pong received (local). Returns false for an impossible or too-slow sample.
    @discardableResult
    mutating func add(t1: UInt64, t2: UInt64, t3: UInt64, t4: UInt64) -> Bool {
        let roundTrip = Int64(bitPattern: t4 &- t1)
        let sourceHold = Int64(bitPattern: t3 &- t2)
        let delay = roundTrip - sourceHold
        guard roundTrip >= 0, sourceHold >= 0, delay >= 0, delay <= Self.maxDelayNs else { return false }
        let offset = (Int64(bitPattern: t2 &- t1) / 2) + (Int64(bitPattern: t3 &- t4) / 2)
        samples.append(Sample(offsetNs: offset, delayNs: delay))
        if samples.count > Self.windowSize { samples.removeFirst(samples.count - Self.windowSize) }
        return true
    }
}

nonisolated struct LinkTimecodeFollowerClock: Sendable {
    enum Status: Equatable, Sendable {
        /// Subscribed, waiting for the first anchor and round trip.
        case waiting
        case locked
        case stopped
        case noSignal
        /// Packets stopped while running: still counting, from the local clock.
        case freewheel
        /// Nothing heard for too long: frozen.
        case lost
        /// The source said it stopped sharing.
        case ended
    }

    struct Reading: Equatable, Sendable {
        var frame: Int?
        var rate: TimecodeRate?
        var status: Status
        /// The exact position (frames, with the fraction) behind `frame`, for outputs that
        /// need sub-frame timing (MTC out).
        var position: Double? = nil
    }

    /// No packet for this long while running → freewheel.
    static let freewheelAfterNs: UInt64 = 1_500_000_000
    /// … and after this long (a 5 s freewheel) → lost.
    static let lostAfterNs: UInt64 = 6_500_000_000
    /// Corrections up to `jumpFrames` are spread over this long instead of jumping.
    static let slewDurationNs: Double = 1_000_000_000
    static let jumpFrames: Double = 2

    private(set) var estimator = TimecodeOffsetEstimator()
    private(set) var anchor: TimecodeAnchor?
    private(set) var lastPacketLocalNs: UInt64?
    private var endedAtLocalNs: UInt64?
    private var correctionFrames: Double = 0
    private var correctionStartNs: UInt64 = 0

    mutating func receive(anchor newAnchor: TimecodeAnchor, atLocalNs now: UInt64) {
        lastPacketLocalNs = now
        endedAtLocalNs = nil
        rebase(at: now) { $0.anchor = newAnchor }
    }

    mutating func receivePong(t1: UInt64, t2: UInt64, t3: UInt64, atLocalNs t4: UInt64) {
        lastPacketLocalNs = t4
        rebase(at: t4) { $0.estimator.add(t1: t1, t2: t2, t3: t3, t4: t4) }
    }

    mutating func receiveBye(atLocalNs now: UInt64) {
        endedAtLocalNs = now
    }

    func reading(atLocalNs now: UInt64) -> Reading {
        guard let anchor, estimator.offsetNs != nil, let last = lastPacketLocalNs else {
            return Reading(frame: nil, rate: anchor?.rate, status: .waiting)
        }
        if let endedAt = endedAtLocalNs {
            return Reading(frame: frame(at: endedAt), rate: anchor.rate, status: .ended)
        }
        let age = now >= last ? now - last : 0
        if age >= Self.lostAfterNs {
            return Reading(frame: frame(at: last &+ Self.lostAfterNs), rate: anchor.rate, status: .lost)
        }
        switch anchor.state {
        case .running:
            let status: Status = age >= Self.freewheelAfterNs ? .freewheel : .locked
            let position = displayedFrames(atLocalNs: now)
            return Reading(frame: position.map { Int($0.rounded(.down)) }, rate: anchor.rate, status: status, position: position)
        case .stopped:
            let position = displayedFrames(atLocalNs: now)
            return Reading(frame: position.map { Int($0.rounded(.down)) }, rate: anchor.rate, status: .stopped, position: position)
        case .noSignal:
            return Reading(frame: nil, rate: anchor.rate, status: .noSignal)
        }
    }

    /// Source-clock position for a local time, before smoothing.
    func rawFrames(atLocalNs now: UInt64) -> Double? {
        guard let anchor, let offset = estimator.offsetNs else { return nil }
        let sourceNow = UInt64(bitPattern: Int64(bitPattern: now) &+ offset)
        return anchor.frames(atHostTimeNs: sourceNow)
    }

    /// What the tile shows: the raw position plus whatever correction is still being slewed out.
    func displayedFrames(atLocalNs now: UInt64) -> Double? {
        guard let raw = rawFrames(atLocalNs: now) else { return nil }
        guard correctionFrames != 0, anchor?.state == .running else { return raw }
        let elapsed = now >= correctionStartNs ? Double(now - correctionStartNs) : 0
        let remaining = max(0, 1 - elapsed / Self.slewDurationNs)
        return raw + correctionFrames * remaining
    }

    private func frame(at localNs: UInt64) -> Int? {
        displayedFrames(atLocalNs: localNs).map { Int($0.rounded(.down)) }
    }

    /// Applies a new anchor or offset. While running at the same rate, a small step is slewed
    /// so the digits never jump backwards; a bigger one (a locate) jumps.
    private mutating func rebase(at now: UInt64, _ change: (inout LinkTimecodeFollowerClock) -> Void) {
        let before = displayedFrames(atLocalNs: now)
        let wasRunning = anchor?.state == .running
        let oldRate = anchor?.rate
        change(&self)
        guard let before, wasRunning, anchor?.state == .running, anchor?.rate == oldRate,
              let after = rawFrames(atLocalNs: now) else {
            correctionFrames = 0
            return
        }
        let difference = before - after
        if abs(difference) > Self.jumpFrames {
            correctionFrames = 0
        } else {
            correctionFrames = difference
            correctionStartNs = now
        }
    }
}
