//
//  ConnectionHealthCenter.swift
//  Relay
//
//  One list of how each live connection is doing (Shure and Sennheiser receivers, KLANG
//  processors, Resolume, Companion and the devices it controls), and the last automation sends
//  that failed, so a drop shows even when the tile or the Automation view that would show it
//  isn't on screen. Read from the services Relay already runs: this never connects to anything
//  itself.
//

import Combine
import Foundation
import SwiftUI

nonisolated enum ConnectionHealthState: String, Equatable, Sendable {
    case online
    case connecting
    /// Connected, but nothing heard for a while.
    case stale
    case offline

    /// Whether this counts toward the dashboard's "n offline" pill.
    var isProblem: Bool { self == .stale || self == .offline }

    var label: String {
        switch self {
        case .online: return "Online"
        case .connecting: return "Connecting"
        case .stale: return "Not heard from"
        case .offline: return "Offline"
        }
    }
}

/// One device or connection.
nonisolated struct ConnectionHealthEntry: Identifiable, Equatable, Sendable {
    /// Stable across refreshes, e.g. "shure.<device id>".
    let id: String
    let name: String
    /// The kind in words, e.g. "Shure Wireless".
    let kind: String
    let systemImage: String
    var state: ConnectionHealthState
    /// Why, when it isn't online (the service's own error text when it has one).
    var detail: String?
    /// When it entered `state`.
    var since: Date?
    /// When it started connecting, while it still is (or was until it counted as offline).
    var connectingSince: Date?
}

/// An automation send that failed.
nonisolated struct AutomationFailureRecord: Identifiable, Equatable, Sendable {
    let id: UUID
    let at: Date
    /// What failed, e.g. "Console action".
    let source: String
    let message: String
    let nodeId: UUID?

    init(id: UUID = UUID(), at: Date, source: String, message: String, nodeId: UUID?) {
        self.id = id
        self.at = at
        self.source = source
        self.message = message
        self.nodeId = nodeId
    }
}

@MainActor
final class ConnectionHealthCenter: ObservableObject {
    static let shared = ConnectionHealthCenter()

    @Published private(set) var entries: [ConnectionHealthEntry] = []
    /// Newest first, at most `failureLimit`. Kept until cleared, so a failure overnight is
    /// still there in the morning.
    @Published private(set) var recentFailures: [AutomationFailureRecord] = []

    nonisolated static let failureLimit = 50
    /// A connection still connecting after this long counts as offline.
    nonisolated static let connectingGrace: TimeInterval = 30
    /// A KLANG processor not heard from for this long counts as stale.
    nonisolated static let klangStaleAfter: TimeInterval = 10

    private var cancellables: Set<AnyCancellable> = []
    private var timer: Timer?

    /// The entries that aren't online, worst first.
    var problems: [ConnectionHealthEntry] {
        entries.filter(\.state.isProblem).sorted { lhs, rhs in
            if lhs.state != rhs.state { return lhs.state == .offline }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// Starts listening for failures and refreshing every 2 seconds. Called with the
    /// variables when Relay opens: the
    /// pill can't do it from `onAppear`, which never runs while the pill is hidden. Safe to call
    /// again.
    func start() {
        guard timer == nil else { return }
        listenForFailures()
        refresh()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func clearFailures() {
        recentFailures.removeAll()
    }

    func record(_ failure: AutomationFailureRecord) {
        recentFailures = Self.appending(failure, to: recentFailures)
    }

    // MARK: Reading the services

    func refresh(now: Date = Date()) {
        let devices = ExternalDevicesStore.shared.devices
        var raw: [ConnectionHealthEntry] = []

        for device in devices where device.isEnabled && device.kind == .shureWireless {
            // Only receivers a tile or trigger is reading; never make a service here.
            // Outside Live Mode Relay hangs up, which isn't the receiver being offline.
            guard let service = ShureWirelessService.existing(for: device.id), service.isBeingRead else { continue }
            raw.append(Self.shureEntry(
                id: device.id, name: device.name, isConnected: service.isConnected, lastError: service.lastError,
                answers: Answers(lastHeardAt: service.lastHeardAt, now: now)
            ))
        }

        if devices.contains(where: { $0.kind == .sennheiserWireless }) {
            let senn = SennheiserWirelessService.shared
            for device in devices where device.isEnabled && device.kind == .sennheiserWireless {
                guard let state = senn.connectionStateByDevice[device.id],
                      let entry = Self.sennheiserEntry(id: device.id, name: device.name, state: state, lastError: senn.lastErrorByDevice[device.id],
                          // A Spectera only counts as connected once it has answered.
                          answers: device.sennheiserNetworkModel?.protocolKind == .sscv2Spectera
                              ? nil : Answers(lastHeardAt: senn.lastHeardAt(deviceID: device.id), now: now))
                else { continue }
                raw.append(entry)
            }
        }

        let klang = KLANGProcessorHub.shared
        for device in devices where device.isEnabled && device.kind == .klangProcessor {
            guard let snapshot = klang.snapshot(for: device.id) else { continue }
            raw.append(Self.klangEntry(id: device.id, name: device.name, phase: snapshot.phase, lastHeardAt: snapshot.lastHeardAt, now: now))
        }

        raw += Self.resolumeEntries(monitors: ResolumePlaybackMonitor.running, profiles: ResolumeProfilesStore.shared.profiles)

        for profile in CompanionProfilesStore.shared.profiles {
            raw += Self.companionEntries(profile: profile, reading: CompanionMonitor.shared.readings[profile.id])
        }

        let next = Self.settle(raw, previous: entries, now: now)
        if next != entries { entries = next }
    }

    // MARK: Mapping (pure, tested)

    /// When a wireless receiver last answered. A socket can be open with nothing at the other
    /// end (always, with UDP), so being connected isn't enough to call it online.
    nonisolated struct Answers {
        var lastHeardAt: Date?
        var now: Date

        /// Longer than the slowest model goes between Relay's requests (19 seconds).
        static let staleAfter: TimeInterval = 30

        var state: ConnectionHealthState {
            guard let lastHeardAt else { return .connecting }
            return now.timeIntervalSince(lastHeardAt) > Self.staleAfter ? .stale : .online
        }
    }

    nonisolated static func shureEntry(id: UUID, name: String, isConnected: Bool, lastError: String?, answers: Answers? = nil) -> ConnectionHealthEntry {
        let error = lastError?.trimmingCharacters(in: .whitespacesAndNewlines)
        let state: ConnectionHealthState = isConnected ? (answers?.state ?? .online) : ((error?.isEmpty ?? true) ? .connecting : .offline)
        return ConnectionHealthEntry(
            id: "shure.\(id.uuidString)", name: name, kind: "Shure Wireless", systemImage: "mic",
            state: state, detail: isConnected ? nil : error
        )
    }

    /// Nil while Relay isn't reading it (Live Mode off sets every receiver to disconnected).
    nonisolated static func sennheiserEntry(id: UUID, name: String, state: SennheiserConnectionState, lastError: String?, answers: Answers? = nil) -> ConnectionHealthEntry? {
        let mapped: ConnectionHealthState
        switch state {
        case .disconnected: return nil
        case .connecting: mapped = .connecting
        case .connected: mapped = answers?.state ?? .online
        case .error: mapped = .offline
        }
        return ConnectionHealthEntry(
            id: "sennheiser.\(id.uuidString)", name: name, kind: "Sennheiser Wireless", systemImage: "mic",
            state: mapped, detail: mapped == .online ? nil : lastError
        )
    }

    nonisolated static func klangEntry(id: UUID, name: String, phase: KLANGProcessorClient.Phase, lastHeardAt: Date?, now: Date) -> ConnectionHealthEntry {
        let state: ConnectionHealthState
        var detail: String?
        switch phase {
        case .connecting:
            state = .connecting
        case .online:
            if let lastHeardAt, now.timeIntervalSince(lastHeardAt) > klangStaleAfter {
                state = .stale
                detail = "Last heard \(Int(now.timeIntervalSince(lastHeardAt))) s ago"
            } else {
                state = .online
            }
        case .notAnswering:
            state = .offline
            detail = "Not answering"
        case .versionMismatch:
            state = .offline
            detail = "Runs a KLANG version Relay doesn't support"
        case .failed(let message):
            state = .offline
            detail = message
        }
        return ConnectionHealthEntry(
            id: "klang.\(id.uuidString)", name: name, kind: "KLANG", systemImage: "headphones",
            state: state, detail: detail
        )
    }

    /// One entry for each Resolume that a tile on screen is following.
    static func resolumeEntries(monitors: [ResolumePlaybackMonitor], profiles: [ResolumeProfilesStore.Profile]) -> [ConnectionHealthEntry] {
        // Two tiles can follow the same one: go by whichever heard from it last.
        let byEndpoint = Dictionary(grouping: monitors.filter { $0.endpoint != nil }) { $0.endpoint }
        return byEndpoint.compactMap { endpoint, monitors -> ConnectionHealthEntry? in
            guard let endpoint,
                  let monitor = monitors.max(by: { ($0.lastSuccessAt ?? .distantPast) < ($1.lastSuccessAt ?? .distantPast) })
            else { return nil }
            let state: ConnectionHealthState
            var detail: String?
            switch monitor.staleness {
            case .live:
                state = monitor.lastSuccessAt == nil ? .connecting : .online
            case .stale(let seconds):
                state = .stale
                detail = "Last heard \(seconds) s ago"
            case .failed(let message):
                state = .offline
                detail = message
            }
            let profile = profiles.first { $0.endpoint == endpoint && $0.isEnabled } ?? profiles.first { $0.endpoint == endpoint }
            return ConnectionHealthEntry(
                id: "resolume.\(profile?.id.uuidString ?? endpoint.display)", name: profile?.name ?? "Resolume",
                kind: "Resolume", systemImage: "film.stack", state: state, detail: detail
            )
        }
    }

    /// Companion itself, then each device it controls. While Companion isn't answering nothing is
    /// known about its devices, so that is one problem rather than one for each.
    nonisolated static func companionEntries(profile: CompanionProfile, reading: CompanionReading?) -> [ConnectionHealthEntry] {
        guard profile.isEnabled, let reading else { return [] }
        let id = "companion.\(profile.id.uuidString)"
        var companion = ConnectionHealthEntry(
            id: id, name: profile.displayName, kind: "Companion", systemImage: "square.grid.3x2", state: .online
        )
        if case .failed(let error) = reading.link {
            companion.state = .offline
            companion.detail = error.readingDescription
            return [companion]
        }
        return [companion] + (reading.devices ?? []).compactMap { device in
            guard !profile.ignoredDeviceIDs.contains(device.id), let health = companionDeviceHealth(device) else { return nil }
            return ConnectionHealthEntry(
                id: "\(id).\(device.id)", name: device.label, kind: "Companion device", systemImage: "square.grid.3x2",
                state: health.state, detail: health.detail
            )
        }
    }

    /// Nil when the device is switched off in Companion or has no status. Goes by the status
    /// itself, because Companion's categories don't say whether a device works: "Connecting" is
    /// an error there, and "Authentication Failure" only a warning.
    nonisolated static func companionDeviceHealth(_ device: CompanionDevice) -> (state: ConnectionHealthState, detail: String?)? {
        guard device.enabled, let category = device.status?.category else { return nil }
        let level = device.status?.level ?? ""
        let message = device.status?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if category == "good" { return (.online, nil) }
        // Some modules say "Disconnected" here, with "Connecting" as the message.
        if message.lowercased() == "connecting" { return (.connecting, nil) }
        switch level.lowercased() {
        case "connecting", "initializing":
            return (.connecting, message.isEmpty ? nil : message)
        case "warning":
            return (.online, message.isEmpty ? "Warning" : message)
        default:
            let reason = message.isEmpty ? level : message
            return (.offline, reason.isEmpty ? nil : reason)
        }
    }

    /// Carries each entry's `since` over from the last refresh while its state holds, and
    /// counts a connection still connecting after `connectingGrace` as offline.
    nonisolated static func settle(_ raw: [ConnectionHealthEntry], previous: [ConnectionHealthEntry], now: Date) -> [ConnectionHealthEntry] {
        let before = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return raw.map { entry in
            var entry = entry
            let old = before[entry.id]
            if entry.state == .connecting {
                let started = old?.connectingSince ?? now
                entry.connectingSince = started
                if now.timeIntervalSince(started) >= connectingGrace {
                    entry.state = .offline
                    entry.detail = entry.detail ?? stillConnectingDetail
                }
            }
            entry.since = (old?.state == entry.state) ? (old?.since ?? now) : now
            return entry
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static let stillConnectingDetail = "Still connecting"

    nonisolated static func appending(_ failure: AutomationFailureRecord, to list: [AutomationFailureRecord]) -> [AutomationFailureRecord] {
        Array(([failure] + list).prefix(failureLimit))
    }

    /// The pill's text, or nil when there's nothing to show.
    nonisolated static func pillText(problemCount: Int, failureCount: Int) -> String? {
        var parts: [String] = []
        if problemCount > 0 { parts.append("\(problemCount) offline") }
        if failureCount > 0 { parts.append("\(failureCount) failed") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Failures

    /// The failure a notification reports, or nil when it isn't one.
    static func failure(from note: Notification, at date: Date) -> AutomationFailureRecord? {
        let info = note.userInfo ?? [:]
        let nodeId = info[ActionNodeUserInfoKeys.nodeId] as? UUID
        func text(_ keys: String...) -> String? {
            for key in keys {
                if let value = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty { return value }
            }
            return nil
        }
        switch note.name {
        case ActionNodeNotifications.runStatusChanged:
            guard let status = info[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus,
                  case .failed(let message) = status else { return nil }
            return AutomationFailureRecord(at: date, source: "Action", message: message, nodeId: nodeId)
        case ActionNodeNotifications.consoleActionFailed:
            return AutomationFailureRecord(at: date, source: "Console action", message: text(ActionNodeUserInfoKeys.errorMessage) ?? "Failed", nodeId: nodeId)
        case ActionNodeNotifications.consoleSendFailed:
            return AutomationFailureRecord(at: date, source: "Console send", message: text(ActionNodeUserInfoKeys.errorMessage) ?? "Failed", nodeId: nodeId)
        case ActionNodeNotifications.proPresenterTriggerFailed:
            return AutomationFailureRecord(at: date, source: "ProPresenter", message: text(ActionNodeUserInfoKeys.errorMessage) ?? "Failed", nodeId: nodeId)
        case ActionNodeNotifications.appControlFailed:
            return AutomationFailureRecord(at: date, source: "App control", message: text(ActionNodeUserInfoKeys.errorMessage) ?? "Failed", nodeId: nodeId)
        case ActionNodeNotifications.smartLightFailed:
            return AutomationFailureRecord(at: date, source: "Smart light", message: text(SmartLightActionUserInfoKeys.message, ActionNodeUserInfoKeys.errorMessage) ?? "Failed", nodeId: nodeId)
        default:
            return nil
        }
    }

    static let failureNotifications: [Notification.Name] = [
        ActionNodeNotifications.runStatusChanged,
        ActionNodeNotifications.consoleActionFailed,
        ActionNodeNotifications.consoleSendFailed,
        ActionNodeNotifications.proPresenterTriggerFailed,
        ActionNodeNotifications.appControlFailed,
        ActionNodeNotifications.smartLightFailed
    ]

    private func listenForFailures() {
        guard cancellables.isEmpty else { return }
        for name in Self.failureNotifications {
            NotificationCenter.default.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] note in
                    MainActor.assumeIsolated {
                        guard let self, let failure = Self.failure(from: note, at: Date()) else { return }
                        self.record(failure)
                    }
                }
                .store(in: &cancellables)
        }
    }
}

// MARK: - UI

/// "2 offline" in the dashboard toolbar, hidden while everything is online and nothing has
/// failed. Opens the list.
struct ConnectionHealthPill: View {
    var height: CGFloat = 28
    var font: Font = .subheadline
    /// Off where there's no room: a dot and how many need attention.
    var showsText = true
    /// Told when the list opens and closes, so the Live Mode menu can stay up meanwhile.
    var onListPresentedChange: (Bool) -> Void = { _ in }

    @ObservedObject private var center = ConnectionHealthCenter.shared
    @State private var showingList = false

    var body: some View {
        let problems = center.problems
        Group {
            if let text = ConnectionHealthCenter.pillText(problemCount: problems.count, failureCount: center.recentFailures.count) {
                Button {
                    showingList = true
                } label: {
                    HStack(spacing: 4) {
                        Circle()
                            .fill(problems.isEmpty ? Color.orange : Color.red)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                        Text(showsText ? text : "\(problems.count + center.recentFailures.count)")
                            .font(font.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: height)
                    .contentShape(Capsule(style: .continuous))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .help("Connections and automation sends that need attention")
                .accessibilityLabel("Connections: \(text)")
                .popover(isPresented: $showingList, arrowEdge: .belowTopBar) {
                    ScrollView {
                        ConnectionHealthList(center: center)
                            .padding(14)
                    }
                    .frame(width: 320)
                    .frame(maxHeight: 420)
                }
                .onChange(of: showingList) { _, isPresented in onListPresentedChange(isPresented) }
                // Everything came back while the list was open: the pill goes, so let go of
                // the Live Mode menu too.
                .onDisappear {
                    guard showingList else { return }
                    showingList = false
                    onListPresentedChange(false)
                }
            }
        }
    }
}

/// Every connection that isn't online, then recent failed sends, for the pill's popover.
struct ConnectionHealthList: View {
    @ObservedObject var center: ConnectionHealthCenter

    var body: some View {
        let problems = center.problems
        VStack(alignment: .leading, spacing: 10) {
            if problems.isEmpty {
                Label("All connections online", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            } else {
                Text("Connections").font(.headline)
                ForEach(problems) { entry in
                    ConnectionHealthEntryRow(entry: entry)
                }
            }
            if !center.recentFailures.isEmpty {
                Divider()
                HStack {
                    Text("Failed sends").font(.headline)
                    Spacer()
                    Button("Clear") { center.clearFailures() }
                        .buttonStyle(.borderless)
                }
                ForEach(center.recentFailures.prefix(20)) { failure in
                    AutomationFailureRow(failure: failure)
                }
                if center.recentFailures.count > 20 {
                    Text("and \(center.recentFailures.count - 20) more")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ConnectionHealthEntryRow: View {
    let entry: ConnectionHealthEntry

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: entry.systemImage)
                .foregroundStyle(entry.state == .offline ? Color.red : Color.orange)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.callout.weight(.medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        var parts = [entry.kind, entry.state.label]
        if let detail = entry.detail, !detail.isEmpty { parts.append(detail) }
        if let since = entry.since {
            parts.append("since " + since.formatted(date: .omitted, time: .shortened))
        }
        return parts.joined(separator: " · ")
    }
}

struct AutomationFailureRow: View {
    let failure: AutomationFailureRecord

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(failure.source + " · " + failure.at.formatted(date: .omitted, time: .standard))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(failure.message).font(.callout).lineLimit(3)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// The Overview sidebar's "Live" section: connections that aren't online and recent failed
/// sends. Shows nothing while all is well.
struct ConnectionHealthSidebarSection: View {
    @ObservedObject private var center = ConnectionHealthCenter.shared

    var body: some View {
        let problems = center.problems
        let failures = center.recentFailures
        Group {
            if !problems.isEmpty || !failures.isEmpty {
                Section {
                    ForEach(problems) { entry in
                        ConnectionHealthEntryRow(entry: entry)
                    }
                    ForEach(failures.prefix(5)) { failure in
                        AutomationFailureRow(failure: failure)
                    }
                    if !failures.isEmpty {
                        Button(failures.count > 5 ? "Clear \(failures.count) failed sends" : "Clear failed sends") {
                            center.clearFailures()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                } header: {
                    OverviewSidebarSectionHeader(
                        title: "Live",
                        count: problems.count + failures.count,
                        systemImage: "antenna.radiowaves.left.and.right",
                        tint: .red
                    )
                }
            }
        }
    }
}
