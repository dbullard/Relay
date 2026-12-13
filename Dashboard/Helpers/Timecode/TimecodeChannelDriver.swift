//
//  TimecodeChannelDriver.swift
//  Relay
//
//  Feeds a `TimecodeChannel` from an anchor-based clock (a Relay-link follower, a local LTC
//  input or MIDI timecode): redraws every frame while running and on screen, twice a second
//  for status changes while on screen, and not at all off screen.
//
//  While running, each redraw is timed a quarter frame after the next frame edge rather
//  than by a free-running timer. A timer at the frame period keeps sampling the same spot in
//  every frame; when that spot sits on an edge, any main-thread delay shows a frame twice
//  and then skips one, a stutter that lasts until the clocks drift apart.
//

import Foundation

final class TimecodeChannelDriver {
    enum Kind {
        /// Following another Relay device.
        case link
        /// An LTC audio input on this device.
        case ltc
        /// MIDI timecode from one MIDI input, or any (Automatic).
        case midi
    }

    let kind: Kind
    let channel = TimecodeChannel()
    var sourceName: String
    /// The current reading, or nil when there is nothing to read yet (no subscription, input
    /// not started).
    var readingProvider: () -> LinkTimecodeFollowerClock.Reading?
    /// Why there is no reading, when the provider knows (an input that won't open).
    var unavailableReason: (() -> String?)?
    /// Called when the first tile appears (true) or the last one goes (false).
    var onVisibilityChange: ((Bool) -> Void)?

    /// How long after a frame edge a running redraw lands, in frames.
    static let edgeLeadFrames: Double = 0.25

    private enum Schedule: Equatable {
        /// Off screen.
        case none
        /// Status only.
        case every(TimeInterval)
        /// Running: once per frame, just after each edge.
        case frameEdges
    }

    private var displayTimer: Timer?
    private var schedule: Schedule = .none
    private var lastStatus: LinkTimecodeFollowerClock.Status?
    private var wasVisible = false

    init(kind: Kind, sourceName: String, readingProvider: @escaping () -> LinkTimecodeFollowerClock.Reading?) {
        self.kind = kind
        self.sourceName = sourceName
        self.readingProvider = readingProvider
        channel.onVisibilityChange = { [weak self] in
            guard let self else { return }
            let visible = self.channel.visibleCount > 0
            if visible != self.wasVisible {
                self.wasVisible = visible
                self.onVisibilityChange?(visible)
            }
            self.refresh()
        }
    }

    var isVisible: Bool { channel.visibleCount > 0 }

    /// Pushes the current reading into the channel and sets the redraw rate.
    func refresh() {
        let reading = readingProvider()
        apply(reading)

        let wanted: Schedule
        if channel.visibleCount == 0 {
            wanted = .none
        } else if let reading, reading.status == .locked || reading.status == .freewheel {
            wanted = .frameEdges
        } else {
            wanted = .every(0.5)
        }
        // A running stream already has its next edge booked.
        guard wanted != schedule || (wanted == .frameEdges && displayTimer == nil) else { return }
        schedule = wanted
        displayTimer?.invalidate()
        displayTimer = nil
        switch wanted {
        case .none:
            break
        case .every(let interval):
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = interval * 0.1
            RunLoop.main.add(timer, forMode: .common)
            displayTimer = timer
        case .frameEdges:
            scheduleNextEdge(after: reading)
        }
    }

    /// The delay from a reading to `edgeLeadFrames` past the next frame edge, in seconds.
    static func delayToNextEdge(position: Double?, framesPerSecond fps: Double) -> TimeInterval {
        guard let position, fps > 0 else { return 1 / max(fps, 1) }
        let intoFrame = position - position.rounded(.down)
        return (1 - intoFrame + edgeLeadFrames) / fps
    }

    private func scheduleNextEdge(after reading: LinkTimecodeFollowerClock.Reading?) {
        let delay = Self.delayToNextEdge(position: reading?.position,
                                         framesPerSecond: reading?.rate?.framesPerSecond ?? 30)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Lands within a few percent of a frame of where it's aimed.
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func tick() {
        let previousStatus = lastStatus
        let reading = readingProvider()
        apply(reading)
        if schedule == .frameEdges {
            displayTimer = nil
            // Status changes that come from time passing (freewheel, lost, stopped) change
            // the redraw rate; otherwise book the next edge.
            if reading?.status == .locked || reading?.status == .freewheel {
                scheduleNextEdge(after: reading)
            } else {
                refresh()
            }
        } else if reading?.status != previousStatus {
            refresh()
        }
    }

    private func apply(_ reading: LinkTimecodeFollowerClock.Reading?) {
        lastStatus = reading?.status
        let placeholder = "--:--:--:--"
        guard let reading else {
            let reason = unavailableReason?() ?? {
                switch kind {
                case .link: return "Waiting for \(sourceName)"
                case .ltc: return "\(sourceName) unavailable"
                case .midi: return "No timecode on \(sourceName)"
                }
            }()
            channel.applyLink(text: channel.timecodeString, isLocked: false, rate: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
            return
        }
        let text = reading.frame.flatMap { frame in
            reading.rate.map { TimecodeMath.format(frame: frame, rate: $0) }
        } ?? (reading.status == .waiting || reading.status == .noSignal ? placeholder : channel.timecodeString)
        let rate = reading.rate
        switch reading.status {
        case .locked:
            channel.applyLink(text: text, isLocked: true, rate: rate, note: nil,
                              unlockedReason: nil, lastFrameAt: Date())
        case .freewheel:
            channel.applyLink(text: text, isLocked: true, rate: rate, note: "Freewheel",
                              unlockedReason: nil, lastFrameAt: nil)
        case .stopped:
            channel.applyLink(text: text, isLocked: true, rate: rate, note: "Stopped",
                              unlockedReason: nil, lastFrameAt: Date())
        case .waiting:
            let reason = kind == .link ? "Connecting to \(sourceName)" : kind == .ltc ? "Starting \(sourceName)" : "Waiting for \(sourceName)"
            channel.applyLink(text: text, isLocked: false, rate: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
        case .noSignal:
            let reason: String
            switch kind {
            case .link: reason = "No timecode at \(sourceName)"
            case .ltc: reason = "No LTC on \(sourceName)"
            case .midi: reason = "No timecode on \(sourceName)"
            }
            channel.applyLink(text: text, isLocked: false, rate: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
        case .lost:
            channel.applyLink(text: text, isLocked: false, rate: rate, note: nil,
                              unlockedReason: "Link lost · \(sourceName)", lastFrameAt: nil)
        case .ended:
            channel.applyLink(text: text, isLocked: false, rate: rate, note: nil,
                              unlockedReason: "\(sourceName) stopped sharing", lastFrameAt: nil)
        }
    }
}
