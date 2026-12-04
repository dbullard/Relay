//
//  WirelessHistory.swift
//  Relay
//
//  What happened on the wireless during the last few hours: a battery and RF reading for
//  each channel every half minute, and an event log (transmitters on and off, receivers
//  dropping off the network and coming back, alerts). Kept in memory while Live mode runs,
//  and exportable as CSV.
//

import Combine
import Foundation

/// One channel as the history sees it. Shure and Sennheiser channels both map to this.
struct WirelessHistoryChannelState: Equatable {
    let id: String
    let receiverID: String
    let receiverName: String
    let channelIndex: Int
    let name: String
    let receiverConnected: Bool
    /// Nil while the receiver hasn't said.
    let transmitterOn: Bool?
    let batteryPercent: Int?
    let batteryMinutes: Int?
    /// RF strength on the Shure 0–5 bar scale.
    let rfBars: Int?
}

struct WirelessHistorySample: Equatable {
    let at: Date
    let batteryPercent: Int?
    let batteryMinutes: Int?
    let rfBars: Int?
}

struct WirelessHistoryEvent: Identifiable, Equatable {
    enum Kind: String, Equatable {
        case transmitterOn
        case transmitterOff
        case receiverLost
        case receiverBack
        case alert
        case criticalAlert

        var label: String {
            switch self {
            case .transmitterOn: return "Transmitter on"
            case .transmitterOff: return "Transmitter off"
            case .receiverLost: return "Receiver lost"
            case .receiverBack: return "Receiver back"
            case .alert: return "Alert"
            case .criticalAlert: return "Critical alert"
            }
        }
    }

    let id: UUID
    let at: Date
    let kind: Kind
    let title: String
    let detail: String
    /// The channel the event is about, when it's about one.
    let channelID: String?
    /// The receiver the event is about.
    let receiverID: String?

    init(at: Date, kind: Kind, title: String, detail: String, channelID: String? = nil, receiverID: String? = nil) {
        self.id = UUID()
        self.at = at
        self.kind = kind
        self.title = title
        self.detail = detail
        self.channelID = channelID
        self.receiverID = receiverID
    }
}

/// Names for a channel, kept from the last time it was seen so the history still reads well
/// after a receiver drops off.
struct WirelessHistoryChannelInfo: Equatable {
    let id: String
    let receiverID: String
    let receiverName: String
    let channelIndex: Int
    let name: String
}

/// The history itself: plain data, so it can be tested without timers.
struct WirelessHistoryLog: Equatable {
    var sampleInterval: TimeInterval = 30
    var retention: TimeInterval = 12 * 60 * 60
    var maxEvents = 2_000

    private(set) var channels: [String: WirelessHistoryChannelInfo] = [:]
    private(set) var samples: [String: [WirelessHistorySample]] = [:]
    private(set) var events: [WirelessHistoryEvent] = []

    private var transmitterOn: [String: Bool] = [:]
    private var receiverConnected: [String: Bool] = [:]
    private var lastPrune: Date?

    nonisolated init(sampleInterval: TimeInterval = 30, retention: TimeInterval = 12 * 60 * 60, maxEvents: Int = 2_000) {
        self.sampleInterval = sampleInterval
        self.retention = retention
        self.maxEvents = maxEvents
    }

    /// Takes every channel's current state. Returns whether anything was recorded.
    @discardableResult
    mutating func ingest(_ states: [WirelessHistoryChannelState], now: Date) -> Bool {
        var changed = false

        // Receivers: one event when a connected receiver drops, one when it comes back.
        var receiverNames: [String: String] = [:]
        var connectedNow: [String: Bool] = [:]
        for state in states {
            receiverNames[state.receiverID] = state.receiverName
            connectedNow[state.receiverID] = (connectedNow[state.receiverID] ?? false) || state.receiverConnected
        }
        for (receiverID, connected) in connectedNow.sorted(by: { $0.key < $1.key }) {
            let name = receiverNames[receiverID] ?? "Receiver"
            if let previous = receiverConnected[receiverID], previous != connected {
                appendEvent(WirelessHistoryEvent(
                    at: now,
                    kind: connected ? .receiverBack : .receiverLost,
                    title: connected ? "\(name) back online" : "\(name) lost connection",
                    detail: connected ? "Relay can reach this receiver again." : "Relay can't reach this receiver.",
                    receiverID: receiverID
                ))
                changed = true
            }
            // Only a receiver that has connected can be "lost".
            if connected || receiverConnected[receiverID] != nil {
                receiverConnected[receiverID] = connected
            }
        }

        for state in states {
            let info = WirelessHistoryChannelInfo(
                id: state.id,
                receiverID: state.receiverID,
                receiverName: state.receiverName,
                channelIndex: state.channelIndex,
                name: state.name
            )
            if channels[state.id] != info {
                channels[state.id] = info
                changed = true
            }

            // A receiver that's offline says nothing about its transmitters.
            guard state.receiverConnected, let isOn = state.transmitterOn else { continue }

            if let wasOn = transmitterOn[state.id], wasOn != isOn {
                appendEvent(WirelessHistoryEvent(
                    at: now,
                    kind: isOn ? .transmitterOn : .transmitterOff,
                    title: "\(state.name): transmitter \(isOn ? "on" : "off")",
                    detail: isOn ? batteryText(state) : "\(state.receiverName), channel \(state.channelIndex).",
                    channelID: state.id,
                    receiverID: state.receiverID
                ))
                changed = true
            }
            transmitterOn[state.id] = isOn

            guard isOn, state.batteryPercent != nil || state.batteryMinutes != nil || state.rfBars != nil else { continue }
            if let last = samples[state.id]?.last, now.timeIntervalSince(last.at) < sampleInterval { continue }
            samples[state.id, default: []].append(WirelessHistorySample(
                at: now,
                batteryPercent: state.batteryPercent,
                batteryMinutes: state.batteryMinutes,
                rfBars: state.rfBars
            ))
            changed = true
        }

        if lastPrune.map({ now.timeIntervalSince($0) >= 60 }) ?? true {
            lastPrune = now
            if prune(now: now) { changed = true }
        }
        return changed
    }

    /// Adds delivered alerts to the event log.
    mutating func recordAlerts(_ alerts: [WirelessAlert], now: Date) {
        for alert in alerts {
            let isChannel = alert.kind != .connectionLost
            appendEvent(WirelessHistoryEvent(
                at: now,
                kind: alert.kind.level >= 2 ? .criticalAlert : .alert,
                title: alert.title,
                detail: alert.body,
                channelID: isChannel ? alert.subjectID.components(separatedBy: "|").first : nil,
                receiverID: isChannel ? nil : alert.subjectID
            ))
        }
    }

    mutating func removeAll() {
        channels = [:]
        samples = [:]
        events = []
        transmitterOn = [:]
        receiverConnected = [:]
        lastPrune = nil
    }

    /// The span the history covers, from its oldest entry to its newest.
    var timeSpan: ClosedRange<Date>? {
        let starts = samples.values.compactMap(\.first?.at) + [events.first?.at].compactMap { $0 }
        let ends = samples.values.compactMap(\.last?.at) + [events.last?.at].compactMap { $0 }
        guard let start = starts.min(), let end = ends.max() else { return nil }
        return start...max(start, end)
    }

    var isEmpty: Bool { events.isEmpty && samples.values.allSatisfy(\.isEmpty) }

    /// Every sample and event, oldest first, in one table.
    func csv(channelIDs: Set<String>? = nil, formatDate: (Date) -> String = WirelessHistoryLog.isoTime) -> String {
        struct Row { let at: Date; let order: Int; let fields: [String] }
        var rows: [Row] = []

        func names(_ channelID: String?) -> (receiver: String, channel: String, name: String) {
            guard let channelID, let info = channels[channelID] else { return ("", "", "") }
            return (info.receiverName, String(info.channelIndex), info.name)
        }

        for event in events {
            if let channelIDs, let channelID = event.channelID, !channelIDs.contains(channelID) { continue }
            if let channelIDs, event.channelID == nil, let receiverID = event.receiverID,
               !channels.values.contains(where: { $0.receiverID == receiverID && channelIDs.contains($0.id) }) { continue }
            var (receiver, channel, name) = names(event.channelID)
            if receiver.isEmpty, let receiverID = event.receiverID {
                receiver = channels.values.first(where: { $0.receiverID == receiverID })?.receiverName ?? ""
            }
            rows.append(Row(at: event.at, order: 0, fields: [
                formatDate(event.at), event.kind.label, receiver, channel, name, "", "", "", "\(event.title). \(event.detail)"
            ]))
        }
        for (channelID, channelSamples) in samples {
            if let channelIDs, !channelIDs.contains(channelID) { continue }
            let (receiver, channel, name) = names(channelID)
            for sample in channelSamples {
                rows.append(Row(at: sample.at, order: 1, fields: [
                    formatDate(sample.at), "Reading", receiver, channel, name,
                    sample.batteryPercent.map(String.init) ?? "",
                    sample.batteryMinutes.map(String.init) ?? "",
                    sample.rfBars.map(String.init) ?? "",
                    ""
                ]))
            }
        }
        rows.sort { ($0.at, $0.order, $0.fields[2], $0.fields[3]) < ($1.at, $1.order, $1.fields[2], $1.fields[3]) }

        let header = ["Time", "Type", "Receiver", "Channel", "Name", "Battery %", "Battery minutes", "RF bars", "Details"]
        return ([header] + rows.map(\.fields))
            .map { $0.map(Self.csvField).joined(separator: ",") }
            .joined(separator: "\n") + "\n"
    }

    nonisolated static func isoTime(_ date: Date) -> String {
        date.ISO8601Format(.iso8601(timeZone: .current))
    }

    nonisolated static func csvField(_ value: String) -> String {
        guard value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private func batteryText(_ state: WirelessHistoryChannelState) -> String {
        var parts: [String] = []
        if let percent = state.batteryPercent { parts.append("Battery \(percent)%") }
        if let minutes = state.batteryMinutes { parts.append("about \(WirelessAlertEvaluator.durationText(minutes: minutes)) left") }
        let battery = parts.isEmpty ? "" : parts.joined(separator: ", ") + ". "
        return "\(battery)\(state.receiverName), channel \(state.channelIndex)."
    }

    private mutating func appendEvent(_ event: WirelessHistoryEvent) {
        events.append(event)
        if events.count > maxEvents {
            events.removeFirst(events.count - maxEvents)
        }
    }

    private mutating func prune(now: Date) -> Bool {
        let cutoff = now.addingTimeInterval(-retention)
        var changed = false
        if let first = events.first, first.at < cutoff {
            events.removeAll { $0.at < cutoff }
            changed = true
        }
        for (id, channelSamples) in samples {
            guard let first = channelSamples.first, first.at < cutoff else { continue }
            let kept = channelSamples.filter { $0.at >= cutoff }
            samples[id] = kept.isEmpty ? nil : kept
            changed = true
        }
        return changed
    }
}

/// The app's one history, fed by the Shure Overview hub and the Sennheiser tiles while they're
/// live, and by the alert center.
@MainActor
final class WirelessHistory: ObservableObject {
    static let shared = WirelessHistory()

    /// Changes publish at most this often, so an open history window doesn't redraw on every
    /// telemetry tick.
    private static let publishInterval: TimeInterval = 2

    private(set) var log = WirelessHistoryLog()
    private var pendingPublish = false
    private var lastPublish: Date = .distantPast

    init() {}

    /// Records the channels one source currently sees.
    func ingest(_ states: [WirelessHistoryChannelState], now: Date = Date()) {
        if log.ingest(states, now: now) { publishSoon(now: now) }
    }

    func recordAlerts(_ alerts: [WirelessAlert], now: Date = Date()) {
        guard !alerts.isEmpty else { return }
        log.recordAlerts(alerts, now: now)
        publishSoon(now: now)
    }

    func removeAll() {
        log.removeAll()
        objectWillChange.send()
        lastPublish = Date()
    }

    private func publishSoon(now: Date) {
        if now.timeIntervalSince(lastPublish) >= Self.publishInterval {
            lastPublish = now
            objectWillChange.send()
            return
        }
        guard !pendingPublish else { return }
        pendingPublish = true
        let delay = Self.publishInterval - now.timeIntervalSince(lastPublish)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(delay, 0.1)) { [weak self] in
            guard let self else { return }
            self.pendingPublish = false
            self.lastPublish = Date()
            self.objectWillChange.send()
        }
    }
}
