//
//  WirelessAlerts.swift
//  Relay
//
//  Alerts for the Shure Overview: low or critical battery, critical RF, a receiver that drops
//  off the network, and a battery that won't last the service. Each problem alerts once when
//  it starts (again if it gets worse), as a system notification plus an in-app message, so
//  the operator hears about it even when Relay isn't in front.
//

import Foundation
import UserNotifications
#if os(macOS)
import AppKit
#else
import AudioToolbox
#endif

enum WirelessAlertKind: String, CaseIterable, Equatable {
    case batteryLow
    case batteryCritical
    case rfCritical
    case connectionLost
    case wontLast
    case interference
    case encryption

    /// Problems of one group share an episode: battery low then critical is one problem
    /// getting worse, not two problems.
    var group: String {
        switch self {
        case .batteryLow, .batteryCritical: return "battery"
        case .rfCritical: return "rf"
        case .connectionLost: return "connection"
        case .wontLast: return "wontLast"
        case .interference: return "interference"
        case .encryption: return "encryption"
        }
    }

    var level: Int { self == .batteryCritical ? 2 : 1 }
}

struct WirelessAlert: Equatable {
    let kind: WirelessAlertKind
    /// What the alert is about: a channel's ID, or a receiver's ID for connection alerts.
    let subjectID: String
    let title: String
    let body: String

    /// One episode per group and subject.
    var episodeKey: String { "\(kind.group)|\(subjectID)" }
}

/// Turns what the Overview shows into the alerts that are active right now.
enum WirelessAlertEvaluator {
    static func activeAlerts(
        channels: [ShureOverviewChannelSnapshot],
        readiness: ShureServiceReadinessReport?,
        config: ShureOverviewModuleConfig,
        formatTime: (Date) -> String = WirelessAlertEvaluator.shortTime
    ) -> [WirelessAlert] {
        guard config.alertsEnabled else { return [] }
        var alerts: [WirelessAlert] = []

        if config.alertOnConnectionLost {
            let lost = channels.filter(\.isConnectionLost)
            for (deviceID, deviceChannels) in Dictionary(grouping: lost, by: \.deviceID).sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                let deviceName = deviceChannels.first?.deviceName ?? "A receiver"
                let names = deviceChannels.sorted { $0.channelIndex < $1.channelIndex }.map(\.displayName)
                alerts.append(WirelessAlert(
                    kind: .connectionLost,
                    subjectID: deviceID.uuidString,
                    title: "\(deviceName) lost connection",
                    body: "Relay can't reach this receiver. Its channels: \(names.joined(separator: ", "))."
                ))
            }
        }

        for channel in channels where !channel.isConnectionLost {
            let location = "\(channel.deviceName), channel \(channel.channelIndex)."
            if config.alertOnBattery {
                let kind: WirelessAlertKind? = channel.warningReasons.contains("Battery critical")
                    ? .batteryCritical
                    : (channel.warningReasons.contains("Battery low") ? .batteryLow : nil)
                if let kind {
                    var amount = channel.batteryPercent.map { "\($0)%" } ?? "Battery"
                    if let minutes = channel.batteryMinutesRemaining {
                        amount += " (about \(durationText(minutes: minutes)) left)"
                    }
                    alerts.append(WirelessAlert(
                        kind: kind,
                        subjectID: channel.stableID,
                        title: "\(channel.displayName): battery \(kind == .batteryCritical ? "critical" : "low")",
                        body: "\(amount). \(location)"
                    ))
                }
            }
            if config.alertOnRF, channel.warningReasons.contains("Encryption mismatch") {
                alerts.append(WirelessAlert(
                    kind: .encryption,
                    subjectID: channel.stableID,
                    title: "\(channel.displayName): encryption mismatch",
                    body: "The receiver can't decode this transmitter, so there's no audio. Re-sync the transmitter. \(location)"
                ))
            }
            if config.alertOnRF, channel.warningReasons.contains("Interference") {
                alerts.append(WirelessAlert(
                    kind: .interference,
                    subjectID: channel.stableID,
                    title: "\(channel.displayName): interference",
                    body: "The receiver detects interference on \(channel.frequency ?? "this frequency"). \(location)"
                ))
            }
            if config.alertOnRF, channel.warningReasons.contains("RF critical") {
                let bars = channel.rfBars.map { $0 == 1 ? "1 bar" : "\($0) bars" } ?? "almost nothing"
                alerts.append(WirelessAlert(
                    kind: .rfCritical,
                    subjectID: channel.stableID,
                    title: "\(channel.displayName): RF signal critical",
                    body: "Signal is down to \(bars). \(location)"
                ))
            }
        }

        if config.alertOnServiceShortfall, let readiness {
            let serviceName: String = {
                switch readiness.target.source {
                case .planningCenter(let label): return "the \(label) service"
                case .fixedTime: return "the service"
                }
            }()
            for row in readiness.rows {
                guard case let .short(runsOutAt, _) = row.status else { continue }
                alerts.append(WirelessAlert(
                    kind: .wontLast,
                    // Once per service: a later service is a new question.
                    subjectID: "\(row.id)|\(Int(readiness.target.endsAt.timeIntervalSinceReferenceDate))",
                    title: "\(row.name): battery won't last",
                    body: "Runs out about \(formatTime(runsOutAt)), before \(serviceName) ends at \(formatTime(readiness.target.endsAt)). \(row.deviceName), channel \(row.channelIndex)."
                ))
            }
        }

        return alerts
    }

    nonisolated static func durationText(minutes: Int) -> String {
        minutes >= 60 ? String(format: "%d:%02d", minutes / 60, minutes % 60) : "\(minutes) min"
    }

    nonisolated static func shortTime(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}

/// Decides which active alerts are new. A problem alerts when it starts and again only if it
/// gets worse. It has to stay clear for `clearAfter` before it counts as over, so a reading
/// that flickers doesn't alert over and over, and a problem that comes back within
/// `cooldown` of its last alert stays quiet unless it's worse than before.
struct WirelessAlertTracker {
    var clearAfter: TimeInterval = 30
    var cooldown: TimeInterval = 10 * 60

    private struct Episode {
        var lastSeenActive: Date
        var alertedLevel: Int
    }

    private var episodes: [String: Episode] = [:]
    private var lastAlert: [String: (level: Int, at: Date)] = [:]

    nonisolated init(clearAfter: TimeInterval = 30, cooldown: TimeInterval = 10 * 60) {
        self.clearAfter = clearAfter
        self.cooldown = cooldown
    }

    /// Takes every alert active now and returns the ones to deliver.
    mutating func update(active: [WirelessAlert], now: Date) -> [WirelessAlert] {
        // One alert per episode: the worst level wins.
        var strongest: [String: WirelessAlert] = [:]
        var order: [String] = []
        for alert in active {
            if let existing = strongest[alert.episodeKey] {
                if alert.kind.level > existing.kind.level { strongest[alert.episodeKey] = alert }
            } else {
                strongest[alert.episodeKey] = alert
                order.append(alert.episodeKey)
            }
        }

        var toDeliver: [WirelessAlert] = []
        for key in order {
            guard let alert = strongest[key] else { continue }
            let level = alert.kind.level
            if var episode = episodes[key] {
                episode.lastSeenActive = now
                if level > episode.alertedLevel {
                    episode.alertedLevel = level
                    toDeliver.append(alert)
                    lastAlert[key] = (level, now)
                }
                episodes[key] = episode
            } else if let last = lastAlert[key], now.timeIntervalSince(last.at) < cooldown, level <= last.level {
                episodes[key] = Episode(lastSeenActive: now, alertedLevel: last.level)
            } else {
                episodes[key] = Episode(lastSeenActive: now, alertedLevel: level)
                toDeliver.append(alert)
                lastAlert[key] = (level, now)
            }
        }

        for (key, episode) in episodes where strongest[key] == nil && now.timeIntervalSince(episode.lastSeenActive) >= clearAfter {
            episodes.removeValue(forKey: key)
        }
        lastAlert = lastAlert.filter { now.timeIntervalSince($0.value.at) < cooldown || episodes[$0.key] != nil }
        return toDeliver
    }
}

/// Collects alerts from every Overview tile, so a channel shown on two tiles alerts once.
@MainActor
final class WirelessAlertCenter {
    static let shared = WirelessAlertCenter()

    typealias Deliver = @MainActor (_ alerts: [WirelessAlert], _ playSound: Bool) -> Void

    private var tracker: WirelessAlertTracker
    private var activeBySource: [UUID: [WirelessAlert]] = [:]
    private var soundBySource: [UUID: Bool] = [:]
    private let deliver: Deliver
    /// Replaceable so tests can read their own.
    var history: AutomationHistory? = AutomationHistory.shared

    init(tracker: WirelessAlertTracker = WirelessAlertTracker(), deliver: Deliver? = nil) {
        self.tracker = tracker
        self.deliver = deliver ?? { alerts, playSound in
            WirelessAlertNotifier.shared.deliver(alerts, playSound: playSound)
            WirelessHistory.shared.recordAlerts(alerts)
        }
    }

    /// Records what one tile currently sees and delivers anything new.
    func report(sourceID: UUID, alerts: [WirelessAlert], playSound: Bool, now: Date = Date()) {
        activeBySource[sourceID] = alerts
        soundBySource[sourceID] = playSound
        history?.overviewAlertsWatching(true)
        evaluate(now: now)
    }

    /// A tile went away or turned alerts off.
    func removeSource(_ sourceID: UUID, now: Date = Date()) {
        guard activeBySource.removeValue(forKey: sourceID) != nil else { return }
        soundBySource.removeValue(forKey: sourceID)
        history?.overviewAlertsWatching(!activeBySource.isEmpty)
        evaluate(now: now)
    }

    private func evaluate(now: Date) {
        let all = activeBySource.keys.sorted { $0.uuidString < $1.uuidString }.flatMap { activeBySource[$0] ?? [] }
        let fresh = tracker.update(active: all, now: now)
        guard !fresh.isEmpty else { return }
        deliver(fresh, soundBySource.values.contains(true))
        for alert in fresh { history?.overviewAlert(kind: alert.kind.rawValue, subjectID: alert.subjectID) }
    }
}

/// Shows alerts as system notifications and as Relay's in-app message.
@MainActor
final class WirelessAlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = WirelessAlertNotifier()

    private var isAuthorized = false
    private var didAttach = false

    /// Becomes the notification delegate (so alerts still show while Relay is in front) and
    /// asks for permission the first time.
    func prepare() {
        let center = UNUserNotificationCenter.current()
        if !didAttach {
            center.delegate = self
            didAttach = true
        }
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in WirelessAlertNotifier.shared.isAuthorized = granted }
        }
    }

    func deliver(_ alerts: [WirelessAlert], playSound: Bool) {
        guard !alerts.isEmpty else { return }
        prepare()

        let title = alerts.count == 1 ? alerts[0].title : "\(alerts.count) wireless alerts"
        let message = alerts.count == 1 ? alerts[0].body : alerts.map(\.title).joined(separator: "\n")
        NotificationCenter.default.post(
            name: ActionNodeNotifications.notify,
            object: nil,
            userInfo: [
                ActionNodeUserInfoKeys.title: title,
                ActionNodeUserInfoKeys.message: message,
                ActionNodeUserInfoKeys.durationSeconds: 8.0
            ]
        )

        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.threadIdentifier = "relay.wireless.alerts"
            if playSound { content.sound = .default }
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }

        // Without notification permission the sound still matters most.
        if playSound, !isAuthorized {
            #if os(macOS)
            NSSound.beep()
            #else
            AudioServicesPlaySystemSound(1005)
            #endif
        }
    }

    /// While Relay is in front the in-app message shows, so skip the banner but keep the
    /// sound and the Notification Center entry.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.content.threadIdentifier == "relay.wireless.alerts" {
            return [.list, .sound]
        }
        return [.banner, .list, .sound]
    }
}
