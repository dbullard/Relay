//
//  ShureServiceReadiness.swift
//  Relay
//
//  The Shure Overview's pre-service battery check: will every mic that's on last until the
//  service ends? The end comes from the tab's Planning Center plan, or a fixed time.
//

import Foundation

/// When the service ends, and where that time came from.
struct ShureServiceTarget: Equatable {
    enum Source: Equatable {
        /// A Planning Center service time, with its rundown label (e.g. "9:00 AM").
        case planningCenter(label: String)
        case fixedTime
    }

    let endsAt: Date
    let source: Source
}

enum ShureServiceTargetResolver {
    /// Services that start further away than this aren't "the next service" yet.
    static let planningCenterLookahead: TimeInterval = 12 * 60 * 60

    /// The service to check against: the one under way, or else the next one to start within
    /// the lookahead. Nil when the plan has no such service.
    static func planningCenterTarget(
        windows: [PCOServiceWindow],
        now: Date,
        lookahead: TimeInterval = planningCenterLookahead
    ) -> ShureServiceTarget? {
        windows
            .filter { $0.endsAt > now && $0.startsAt <= now.addingTimeInterval(lookahead) }
            .min { $0.endsAt < $1.endsAt }
            .map { ShureServiceTarget(endsAt: $0.endsAt, source: .planningCenter(label: $0.label)) }
    }

    /// Today at the given time, or nil once that time has passed.
    static func fixedTimeTarget(minutesAfterMidnight: Int, now: Date, calendar: Calendar = .current) -> ShureServiceTarget? {
        let clamped = min(max(minutesAfterMidnight, 0), 24 * 60 - 1)
        guard let endsAt = calendar.date(
            bySettingHour: clamped / 60, minute: clamped % 60, second: 0, of: now
        ), endsAt > now else { return nil }
        return ShureServiceTarget(endsAt: endsAt, source: .fixedTime)
    }

    static func target(
        for config: ShureOverviewModuleConfig,
        windows: [PCOServiceWindow],
        now: Date,
        calendar: Calendar = .current
    ) -> ShureServiceTarget? {
        switch config.serviceCheckSource {
        case .off:
            return nil
        case .planningCenter:
            return planningCenterTarget(windows: windows, now: now)
        case .fixedTime:
            return fixedTimeTarget(minutesAfterMidnight: config.serviceEndMinutesAfterMidnight, now: now, calendar: calendar)
        }
    }
}

enum ShureServiceReadinessStatus: Equatable {
    /// Runs out after the end plus the reserve.
    case lasts(runsOutAt: Date)
    /// Runs out before the end plus the reserve; `shortByMinutes` is how much more it needs.
    case short(runsOutAt: Date, shortByMinutes: Int)
    /// The receiver only reports a percentage, so there's no time to compare.
    case noEstimate(batteryPercent: Int?, isLow: Bool)
    /// The channel has a person assigned but its transmitter is off.
    case assignedButOff
    /// The receiver dropped off the network during this Live session.
    case receiverOffline
    /// No battery reading yet.
    case waiting

    var isProblem: Bool {
        switch self {
        case .short, .assignedButOff, .receiverOffline: return true
        case .noEstimate(_, let isLow): return isLow
        case .lasts, .waiting: return false
        }
    }

    /// Problems first (the biggest shortfall leading), then channels still waiting, then
    /// the ones that are fine.
    fileprivate var sortRank: (Int, Int) {
        switch self {
        case .short(_, let shortBy): return (0, -shortBy)
        case .receiverOffline: return (1, 0)
        case .assignedButOff: return (2, 0)
        case .noEstimate(_, true): return (3, 0)
        case .waiting: return (4, 0)
        case .noEstimate(_, false): return (5, 0)
        case .lasts: return (6, 0)
        }
    }
}

struct ShureServiceReadinessRow: Identifiable, Equatable {
    let id: String
    let name: String
    let deviceName: String
    let channelIndex: Int
    let status: ShureServiceReadinessStatus
}

struct ShureServiceReadinessReport: Equatable {
    let target: ShureServiceTarget
    let reserveMinutes: Int
    let rows: [ShureServiceReadinessRow]

    var problemCount: Int { rows.filter(\.status.isProblem).count }
    var waitingCount: Int { rows.filter { $0.status == .waiting }.count }
}

enum ShureServiceReadiness {
    /// Checks every mic channel (IEM bodypacks don't report battery to the network) against
    /// the service end plus `reserveMinutes`. Channels that are off with nobody assigned, and
    /// receivers that never connected this session, are left out: they're spares.
    static func evaluate(
        channels: [ShureOverviewChannelSnapshot],
        target: ShureServiceTarget,
        now: Date,
        reserveMinutes: Int,
        lowBatteryPercent: Int
    ) -> ShureServiceReadinessReport {
        let required = target.endsAt.addingTimeInterval(TimeInterval(max(reserveMinutes, 0) * 60))
        var rows: [ShureServiceReadinessRow] = []

        for channel in channels where channel.kind == .mic {
            let status: ShureServiceReadinessStatus
            if channel.isConnectionLost {
                status = .receiverOffline
            } else if channel.isOffline {
                continue
            } else if channel.transmitterState == .off {
                guard channel.assignedPersonName != nil else { continue }
                status = .assignedButOff
            } else if channel.isSyncing {
                status = .waiting
            } else if let minutes = channel.batteryMinutesRemaining {
                let runsOutAt = wholeMinute(now.addingTimeInterval(TimeInterval(minutes * 60)))
                if runsOutAt >= required {
                    status = .lasts(runsOutAt: runsOutAt)
                } else {
                    let shortBy = Int((required.timeIntervalSince(runsOutAt) / 60).rounded(.up))
                    status = .short(runsOutAt: runsOutAt, shortByMinutes: max(shortBy, 1))
                }
            } else if let percent = channel.batteryPercent {
                status = .noEstimate(batteryPercent: percent, isLow: percent <= lowBatteryPercent)
            } else if channel.transmitterState == .on {
                status = .noEstimate(batteryPercent: nil, isLow: false)
            } else {
                status = .waiting
            }

            rows.append(ShureServiceReadinessRow(
                id: channel.stableID,
                name: channel.displayName,
                deviceName: channel.deviceName,
                channelIndex: channel.channelIndex,
                status: status
            ))
        }

        rows.sort { lhs, rhs in
            let l = lhs.status.sortRank, r = rhs.status.sortRank
            if l != r { return l < r }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return ShureServiceReadinessReport(target: target, reserveMinutes: max(reserveMinutes, 0), rows: rows)
    }

    /// Rounds down to the minute, so the report only changes when the minute does.
    private static func wholeMinute(_ date: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate / 60).rounded(.down) * 60)
    }
}
