//
//  TimecodeChannelDriver.swift
//  Relay
//
//  Feeds a `TimecodeChannel` from an anchor-based clock (a Relay-link follower or a local
//  LTC input): redraws every frame while running and on screen, twice a second for status
//  changes while on screen, and not at all off screen.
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

    private var displayTimer: Timer?
    private var displayInterval: TimeInterval?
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

        let wanted: TimeInterval?
        if channel.visibleCount == 0 {
            wanted = nil
        } else if let reading, reading.status == .locked || reading.status == .freewheel {
            wanted = 1 / (reading.rate?.framesPerSecond ?? 30)
        } else {
            wanted = 0.5
        }
        guard wanted != displayInterval else { return }
        displayInterval = wanted
        displayTimer?.invalidate()
        displayTimer = nil
        if let wanted {
            let timer = Timer(timeInterval: wanted, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = wanted * 0.1
            RunLoop.main.add(timer, forMode: .common)
            displayTimer = timer
        }
    }

    private func tick() {
        let reading = readingProvider()
        apply(reading)
        // Status changes that come from time passing (freewheel, lost, stopped) change the
        // redraw rate.
        if reading?.status != lastStatus { refresh() }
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
            channel.applyLink(text: channel.timecodeString, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
            return
        }
        let text = reading.frame.flatMap { frame in
            reading.rate.map { TimecodeMath.format(frame: frame, rate: $0) }
        } ?? (reading.status == .waiting || reading.status == .noSignal ? placeholder : channel.timecodeString)
        let rateLabel = reading.rate?.label
        switch reading.status {
        case .locked:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: nil,
                              unlockedReason: nil, lastFrameAt: Date())
        case .freewheel:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: "Freewheel",
                              unlockedReason: nil, lastFrameAt: nil)
        case .stopped:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: "Stopped",
                              unlockedReason: nil, lastFrameAt: Date())
        case .waiting:
            let reason = kind == .link ? "Connecting to \(sourceName)" : kind == .ltc ? "Starting \(sourceName)" : "Waiting for \(sourceName)"
            channel.applyLink(text: text, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
        case .noSignal:
            let reason: String
            switch kind {
            case .link: reason = "No timecode at \(sourceName)"
            case .ltc: reason = "No LTC on \(sourceName)"
            case .midi: reason = "No timecode on \(sourceName)"
            }
            channel.applyLink(text: text, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: reason, lastFrameAt: nil)
        case .lost:
            channel.applyLink(text: text, isLocked: false, rateLabel: rateLabel, note: nil,
                              unlockedReason: "Link lost · \(sourceName)", lastFrameAt: nil)
        case .ended:
            channel.applyLink(text: text, isLocked: false, rateLabel: rateLabel, note: nil,
                              unlockedReason: "\(sourceName) stopped sharing", lastFrameAt: nil)
        }
    }
}
