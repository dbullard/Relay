import SwiftUI
import Combine

struct ShureOverviewModuleConfig: Codable, Equatable {
    enum DefaultTab: String, Codable, CaseIterable, Identifiable {
        case auto
        case mics
        case iems
        var id: String { rawValue }
    }

    enum SortOrder: String, Codable, CaseIterable, Identifiable {
        case severity
        case deviceChannel
        case name
        case battery
        case rf
        var id: String { rawValue }
    }

    enum DeviceScope: String, Codable, CaseIterable, Identifiable {
        case allShureDevices
        case selectedDevices
        var id: String { rawValue }
    }

    enum CardSize: String, Codable, CaseIterable, Identifiable {
        case small; case medium; case large
        var id: String { rawValue }
    }

    enum DisplayStyle: String, Codable, CaseIterable, Identifiable {
        case list; case cards
        var id: String { rawValue }
    }

    /// Where the pre-service battery check gets the service's end time.
    enum ServiceCheckSource: String, Codable, CaseIterable, Identifiable {
        case planningCenter
        case fixedTime
        case off
        var id: String { rawValue }
    }

    var deviceScope: DeviceScope = .allShureDevices
    var selectedDeviceIDs: Set<UUID> = []
    var defaultTab: DefaultTab = .auto
    var lowBatteryWarningPercent: Int = 30
    var criticalBatteryPercent: Int = 15
    var lowRFWarningThreshold: Int = 2
    var criticalRFThreshold: Int = 1
    var staleTelemetryTimeoutSeconds: Double = 8
    var hideOfflineChannels: Bool = false
    var showFrequency: Bool = true
    var showDeviceName: Bool = true
    var audioActivityMode: ShureOverviewAudioActivityMode = .signalLight
    var showSummaryStatusChips: Bool = true
    var showChannelStatusPill: Bool = true
    var showLastUpdatedTimestamp: Bool = false
    var sortOrder: SortOrder = .severity
    var cardSize: CardSize = .medium
    var displayStyle: DisplayStyle = .list
    var channelPersonAssignments: [String: String] = [:]
    var customChannelNames: [String: String] = [:]

    // Alerts: a notification (and an in-app message) when a channel needs attention.
    var alertsEnabled: Bool = false
    var alertSoundEnabled: Bool = true
    var alertOnBattery: Bool = true
    var alertOnRF: Bool = true
    var alertOnConnectionLost: Bool = true
    var alertOnServiceShortfall: Bool = true

    // Pre-service battery check.
    var serviceCheckSource: ServiceCheckSource = .planningCenter
    /// The fixed end time, in minutes after midnight (default 12:00 PM).
    var serviceEndMinutesAfterMidnight: Int = 12 * 60
    /// Extra time a battery should have beyond the end of the service.
    var batteryReserveMinutes: Int = 15

    /// Shows Sennheiser receivers' channels alongside the Shure ones.
    var includeSennheiser: Bool = false

    /// Networked battery chargers to show in the summary bar.
    var chargers: [ShureChargerConfig] = []

    // Frequency compatibility check.
    var frequencyCheckEnabled: Bool = true
    var minimumChannelSpacingKHz: Int = WirelessFrequencyCheck.defaultMinimumSpacingKHz
    var intermodMarginKHz: Int = WirelessFrequencyCheck.defaultIntermodMarginKHz

    init() {}

    /// Whether an Overview tile with this setting shows receivers of this kind.
    nonisolated static func shows(kind: ExternalDeviceKind, includeSennheiser: Bool) -> Bool {
        kind == .shureWireless || (includeSennheiser && kind == .sennheiserWireless)
    }

    private enum CodingKeys: String, CodingKey {
        case deviceScope, selectedDeviceIDs, defaultTab, lowBatteryWarningPercent, criticalBatteryPercent
        case lowRFWarningThreshold, criticalRFThreshold, staleTelemetryTimeoutSeconds, hideOfflineChannels
        case showFrequency, showDeviceName, audioActivityMode, showSummaryStatusChips
        case showChannelStatusPill, sortOrder, cardSize, displayStyle, channelPersonAssignments, customChannelNames
        case showLastUpdatedTimestamp
        case alertsEnabled, alertSoundEnabled, alertOnBattery, alertOnRF, alertOnConnectionLost, alertOnServiceShortfall
        case serviceCheckSource, serviceEndMinutesAfterMidnight, batteryReserveMinutes
        case includeSennheiser, chargers
        case frequencyCheckEnabled, minimumChannelSpacingKHz, intermodMarginKHz
    }

    /// Kept separate from `CodingKeys` so the automatically synthesized `encode(to:)`
    /// (which requires every `CodingKeys` case to map to a stored property) still works —
    /// `showAudioMeter` no longer has a corresponding property, it only exists for decoding
    /// legacy saved dashboards.
    private enum LegacyCodingKeys: String, CodingKey {
        case showAudioMeter
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        deviceScope = try container.decodeIfPresent(DeviceScope.self, forKey: .deviceScope) ?? .allShureDevices
        selectedDeviceIDs = try container.decodeIfPresent(Set<UUID>.self, forKey: .selectedDeviceIDs) ?? []
        defaultTab = try container.decodeIfPresent(DefaultTab.self, forKey: .defaultTab) ?? .auto
        lowBatteryWarningPercent = try container.decodeIfPresent(Int.self, forKey: .lowBatteryWarningPercent) ?? 30
        criticalBatteryPercent = try container.decodeIfPresent(Int.self, forKey: .criticalBatteryPercent) ?? 15
        lowRFWarningThreshold = try container.decodeIfPresent(Int.self, forKey: .lowRFWarningThreshold) ?? 2
        criticalRFThreshold = try container.decodeIfPresent(Int.self, forKey: .criticalRFThreshold) ?? 1
        staleTelemetryTimeoutSeconds = try container.decodeIfPresent(Double.self, forKey: .staleTelemetryTimeoutSeconds) ?? 8
        hideOfflineChannels = try container.decodeIfPresent(Bool.self, forKey: .hideOfflineChannels) ?? false
        showFrequency = try container.decodeIfPresent(Bool.self, forKey: .showFrequency) ?? true
        showDeviceName = try container.decodeIfPresent(Bool.self, forKey: .showDeviceName) ?? true
        if let mode = try container.decodeIfPresent(ShureOverviewAudioActivityMode.self, forKey: .audioActivityMode) {
            audioActivityMode = mode
        } else {
            let legacyContainer = try decoder.container(keyedBy: LegacyCodingKeys.self)
            if let legacyShowAudioMeter = try legacyContainer.decodeIfPresent(Bool.self, forKey: .showAudioMeter) {
                audioActivityMode = legacyShowAudioMeter ? .signalLight : .off
            } else {
                audioActivityMode = .signalLight
            }
        }
        showSummaryStatusChips = try container.decodeIfPresent(Bool.self, forKey: .showSummaryStatusChips) ?? true
        showChannelStatusPill = try container.decodeIfPresent(Bool.self, forKey: .showChannelStatusPill) ?? true
        showLastUpdatedTimestamp = try container.decodeIfPresent(Bool.self, forKey: .showLastUpdatedTimestamp) ?? false
        sortOrder = try container.decodeIfPresent(SortOrder.self, forKey: .sortOrder) ?? .severity
        cardSize = try container.decodeIfPresent(CardSize.self, forKey: .cardSize) ?? .medium
        displayStyle = try container.decodeIfPresent(DisplayStyle.self, forKey: .displayStyle) ?? .list
        channelPersonAssignments = try container.decodeIfPresent([String: String].self, forKey: .channelPersonAssignments) ?? [:]
        customChannelNames = try container.decodeIfPresent([String: String].self, forKey: .customChannelNames) ?? [:]
        alertsEnabled = try container.decodeIfPresent(Bool.self, forKey: .alertsEnabled) ?? false
        alertSoundEnabled = try container.decodeIfPresent(Bool.self, forKey: .alertSoundEnabled) ?? true
        alertOnBattery = try container.decodeIfPresent(Bool.self, forKey: .alertOnBattery) ?? true
        alertOnRF = try container.decodeIfPresent(Bool.self, forKey: .alertOnRF) ?? true
        alertOnConnectionLost = try container.decodeIfPresent(Bool.self, forKey: .alertOnConnectionLost) ?? true
        alertOnServiceShortfall = try container.decodeIfPresent(Bool.self, forKey: .alertOnServiceShortfall) ?? true
        serviceCheckSource = (try? container.decodeIfPresent(ServiceCheckSource.self, forKey: .serviceCheckSource)) ?? .planningCenter
        serviceEndMinutesAfterMidnight = try container.decodeIfPresent(Int.self, forKey: .serviceEndMinutesAfterMidnight) ?? 12 * 60
        batteryReserveMinutes = try container.decodeIfPresent(Int.self, forKey: .batteryReserveMinutes) ?? 15
        includeSennheiser = try container.decodeIfPresent(Bool.self, forKey: .includeSennheiser) ?? false
        chargers = (try? container.decodeIfPresent([ShureChargerConfig].self, forKey: .chargers)) ?? []
        frequencyCheckEnabled = try container.decodeIfPresent(Bool.self, forKey: .frequencyCheckEnabled) ?? true
        minimumChannelSpacingKHz = try container.decodeIfPresent(Int.self, forKey: .minimumChannelSpacingKHz)
            ?? WirelessFrequencyCheck.defaultMinimumSpacingKHz
        intermodMarginKHz = try container.decodeIfPresent(Int.self, forKey: .intermodMarginKHz)
            ?? WirelessFrequencyCheck.defaultIntermodMarginKHz
    }

    static func `default`() -> ShureOverviewModuleConfig {
        ShureOverviewModuleConfig()
    }
}

/// Tracks how long a per-channel condition has held, so alerts can wait until it's certain.
struct ShureOverviewSustainedCondition {
    private var since: [String: Date] = [:]

    /// Records whether the condition holds now and returns whether it has held continuously
    /// for at least `duration`.
    mutating func isSustained(id: String, active: Bool, now: Date, for duration: TimeInterval) -> Bool {
        guard active else {
            since.removeValue(forKey: id)
            return false
        }
        let start = since[id] ?? now
        since[id] = start
        return now.timeIntervalSince(start) >= duration
    }

    /// Drops entries for channels that are no longer listed.
    mutating func prune(keeping ids: Set<String>) {
        since = since.filter { ids.contains($0.key) }
    }
}

enum ShureOverviewSeverity: Int {
    case healthy = 0
    case warning = 1
    case critical = 2
}

struct ShureOverviewChannelSnapshot: Identifiable, Equatable {
    let stableID: String
    let deviceID: UUID
    let deviceSortIndex: Int
    let deviceName: String
    let channelIndex: Int
    let userAssignedName: String?
    let discoveredName: String?
    let fallbackName: String
    let displayName: String
    let normalizedSortName: String
    let kind: ShureOverviewChannelKind
    let frequency: String?
    let batteryPercent: Int?
    /// Battery time left in minutes, when the receiver reports a runtime.
    var batteryMinutesRemaining: Int? = nil
    let rfBars: Int?
    let audioBucket: Int
    let audioOverload: Bool
    let transmitterState: ShureTelemetryTransmitterState
    let transmitterPresent: Bool?
    let isConnected: Bool
    let isReconnecting: Bool
    let lastTelemetry: Date?
    let isSyncing: Bool
    let isStale: Bool
    let isOffline: Bool
    /// Offline after having connected this Live session: a real problem, unlike a receiver
    /// that never connected (likely powered down or unused).
    var isConnectionLost: Bool = false
    let warningReasons: [String]
    let severity: ShureOverviewSeverity
    let assignedPersonName: String?
    /// Antenna strength, interference, encryption, transmitter model, locks and gain.
    var channelStatus: ShureChannelStatus? = nil

    var id: String { stableID }

    static let criticalReasons: Set<String> = ["Battery critical", "RF critical", "Encryption mismatch"]
    static let warningOnlyReasons: Set<String> = ["Battery low", "RF low", "Interference"]

    /// A reason the card shows as Critical (red).
    var hasCriticalReason: Bool { warningReasons.contains(where: Self.criticalReasons.contains) }
    /// A reason the card shows as Warning (yellow).
    var hasWarningReason: Bool { warningReasons.contains(where: Self.warningOnlyReasons.contains) }
}

private func shureOverviewAssignmentKey(deviceName: String, channelIndex: Int) -> String {
    let normalizedDevice = deviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return "device:\(normalizedDevice):channel:\(channelIndex)"
}

/// Per-`ShureOverviewModuleView` instance derivation layer. Subscribes to
/// `ShureOverviewHub.shared.rawChannels` and applies this tile's
/// `ShureOverviewModuleConfig` (device scope/selection, thresholds, sort
/// order, hide-offline) to produce the final `[ShureOverviewChannelSnapshot]`
/// the view renders. This work is O(channels) (~20-30 elements) and runs at
/// most once per hub recompute.
@MainActor
final class ShureOverviewViewModel: ObservableObject {
    @Published private(set) var channels: [ShureOverviewChannelSnapshot] = []
    @Published private(set) var mics: [ShureOverviewChannelSnapshot] = []
    @Published private(set) var iems: [ShureOverviewChannelSnapshot] = []
    @Published private(set) var onlineCount: Int = 0
    @Published private(set) var warningCount: Int = 0
    @Published private(set) var criticalCount: Int = 0
    @Published private(set) var staleCount: Int = 0
    @Published private(set) var lastUpdated: Date?
    /// The pre-service battery check, when there's a service to check against.
    @Published private(set) var readiness: ShureServiceReadinessReport?
    /// Every channel this tile covers, hidden ones included (for the history sheet).
    private(set) var allChannelIDs: Set<String> = []
    /// Frequency conflicts among this tile's channels.
    @Published private(set) var frequencyConflicts: [WirelessFrequencyConflict] = []
    private var frequencyCheckKey: [String] = []

    private let hub: ShureOverviewHub
    private var token: AnyCancellable?
    private let alertCenter: WirelessAlertCenter
    /// This tile's identity in the alert center.
    private let alertSourceID = UUID()
    private var serviceWindows: [PCOServiceWindow] = []
    private var isLive = false
    /// RF alerts wait out the transmitter-presence hold: when a mic is switched off its RF
    /// drops at once while presence still reads "on" for up to this long, which used to flag
    /// "RF critical" on every power-off.
    static let rfAlertSustainSeconds: TimeInterval = ShureAxientPresenceResolver.positiveEvidenceHoldSeconds
    private var rfCriticalCondition = ShureOverviewSustainedCondition()
    private var rfLowCondition = ShureOverviewSustainedCondition()
    private var config: ShureOverviewModuleConfig = .default()

    init(hub: ShureOverviewHub? = nil, alertCenter: WirelessAlertCenter? = nil) {
        self.hub = hub ?? .shared
        self.alertCenter = alertCenter ?? .shared
        token = self.hub.$rawChannels.sink { [weak self] rawChannels in
            self?.recompute(rawChannels: rawChannels)
        }
    }

    func updateConfig(_ newConfig: ShureOverviewModuleConfig) {
        guard config != newConfig else { return }
        config = newConfig
        recompute(rawChannels: hub.rawChannels)
    }

    /// The tab's Planning Center service times, for the battery check.
    func updateServiceWindows(_ windows: [PCOServiceWindow]) {
        guard serviceWindows != windows else { return }
        serviceWindows = windows
        recompute(rawChannels: hub.rawChannels)
    }

    /// Alerts only run while the tile is live: otherwise there's no telemetry to trust.
    func setLive(_ live: Bool) {
        guard isLive != live else { return }
        isLive = live
        recompute(rawChannels: hub.rawChannels)
    }

    /// The tile went away: withdraw its alerts.
    func stopAlerts() {
        alertCenter.removeSource(alertSourceID)
    }

    private func recompute(rawChannels: [ShureOverviewRawChannel]) {
        let now = Date()
        let store = ExternalDevicesStore.shared
        let devices = store.devices.filter { ShureOverviewModuleConfig.shows(kind: $0.kind, includeSennheiser: config.includeSennheiser) }
        let selectedDevices: [ExternalDeviceConfig]
        if config.deviceScope == .selectedDevices {
            selectedDevices = devices.filter { config.selectedDeviceIDs.contains($0.id) }
        } else {
            selectedDevices = devices
        }
        let deviceSortIndices = Dictionary(
            uniqueKeysWithValues: selectedDevices.enumerated().map { ($0.element.id, $0.offset) }
        )
        let selectedDeviceIDs = Set(selectedDevices.map(\.id))

        var built: [ShureOverviewChannelSnapshot] = []
        // Every channel, including offline ones the tile hides: alerts and the battery check
        // still need to know about a receiver that dropped.
        var everyChannel: [ShureOverviewChannelSnapshot] = []
        for raw in rawChannels where selectedDeviceIDs.contains(raw.deviceID) {
            let transmitterOff = raw.isTransmitterOff
            let lastTelemetry = raw.lastTelemetry
            let baseWarmupActive = raw.isWarmupActive
            let offline = !raw.isConnected
            let connectionLost = offline && raw.wasConnectedThisSession
            let stale = transmitterOff || (offline && !connectionLost)
                ? false
                : (baseWarmupActive
                    ? false
                    : (lastTelemetry.map { now.timeIntervalSince($0) > config.staleTelemetryTimeoutSeconds } ?? true))
            let battery = raw.batteryPercent
            let rf = raw.rfBars
            let hasLiveTelemetryEvidence =
                battery != nil
                || rf != nil
                || raw.audioBucket > 0
                || raw.transmitterState != .unknown
                || lastTelemetry != nil

            var reasons: [String] = []
            var severity: ShureOverviewSeverity = .healthy
            let warmupActive = baseWarmupActive || (!offline && !transmitterOff && !hasLiveTelemetryEvidence)
            // Presence resolution takes time (up to the full 12s Axient
            // positive-evidence hold) to positively conclude a transmitter
            // is .off, but its RF signal collapses almost immediately when
            // it's powered down. In that gap, transmitterState sits at
            // .unknown -- not yet .off -- so gating these checks on "not
            // confirmed off" let a normal power-off read as a genuine RF
            // critical warning for a few seconds before presence caught
            // up. Requiring a positive .on confirmation instead means a
            // mic that's ambiguous (possibly powering off, possibly just
            // hasn't reported yet) doesn't get flagged as critical until
            // we're actually confident it's on.
            let transmitterConfirmedOn = raw.transmitterState == .on

            if offline { reasons.append("Offline") }
            if stale, !transmitterOff { reasons.append("Stale") }
            if !warmupActive, transmitterConfirmedOn, !offline, let battery, battery <= config.criticalBatteryPercent {
                reasons.append("Battery critical")
            } else if !warmupActive, transmitterConfirmedOn, !offline, let battery, battery <= config.lowBatteryWarningPercent {
                reasons.append("Battery low")
            }
            let rfCheckApplies = !warmupActive && transmitterConfirmedOn && !offline
            let rfIsCritical = rfCheckApplies && rf.map { $0 <= config.criticalRFThreshold } == true
            let rfIsLow = rfCheckApplies && rf.map { $0 <= config.lowRFWarningThreshold } == true
            let rfCriticalSustained = rfCriticalCondition.isSustained(
                id: raw.id, active: rfIsCritical, now: now, for: Self.rfAlertSustainSeconds
            )
            let rfLowSustained = rfLowCondition.isSustained(
                id: raw.id, active: rfIsLow, now: now, for: Self.rfAlertSustainSeconds
            )
            if rfCriticalSustained {
                reasons.append("RF critical")
            } else if rfLowSustained {
                reasons.append("RF low")
            }
            if transmitterConfirmedOn, !offline, let status = raw.status {
                if status.encryptionProblem == true { reasons.append("Encryption mismatch") }
                if status.interferenceDetected == true { reasons.append("Interference") }
            }

            if connectionLost {
                severity = .critical
            } else if offline {
                // Never connected this session: shown as Offline, not an alert.
                severity = .healthy
            } else if transmitterOff {
                severity = .healthy
            } else if reasons.contains(where: ShureOverviewChannelSnapshot.criticalReasons.contains) {
                severity = .critical
            } else if !reasons.isEmpty {
                severity = .warning
            }

            let assignmentKey = shureOverviewAssignmentKey(deviceName: raw.deviceName, channelIndex: raw.channelIndex)
            let assignment = config.channelPersonAssignments[assignmentKey]
                ?? config.channelPersonAssignments[raw.id]
            let assignedPersonName = assignment == "__custom__"
                ? (config.customChannelNames[assignmentKey] ?? config.customChannelNames[raw.id])
                : assignment
            let resolvedDisplayName: String
            if let person = assignedPersonName {
                resolvedDisplayName = person
            } else {
                resolvedDisplayName = raw.displayName
            }
            let resolvedNormalizedSortName = resolvedDisplayName
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

            let snapshot = ShureOverviewChannelSnapshot(
                stableID: raw.id,
                deviceID: raw.deviceID,
                deviceSortIndex: deviceSortIndices[raw.deviceID] ?? Int.max,
                deviceName: raw.deviceName,
                channelIndex: raw.channelIndex,
                userAssignedName: raw.userAssignedName,
                discoveredName: raw.discoveredName,
                fallbackName: raw.fallbackName,
                displayName: resolvedDisplayName,
                normalizedSortName: resolvedNormalizedSortName,
                kind: raw.kind,
                frequency: raw.frequency,
                batteryPercent: battery,
                batteryMinutesRemaining: transmitterOff ? nil : raw.batteryMinutesRemaining,
                rfBars: rf,
                audioBucket: raw.audioBucket,
                audioOverload: raw.audioOverload,
                transmitterState: raw.transmitterState,
                transmitterPresent: raw.transmitterPresent,
                isConnected: raw.isConnected,
                isReconnecting: raw.isReconnecting,
                lastTelemetry: lastTelemetry,
                isSyncing: warmupActive && !offline && !transmitterOff,
                isStale: stale,
                isOffline: offline,
                isConnectionLost: connectionLost,
                warningReasons: reasons,
                severity: severity,
                assignedPersonName: assignedPersonName,
                channelStatus: raw.status
            )
            everyChannel.append(snapshot)
            if !(config.hideOfflineChannels && offline) {
                built.append(snapshot)
            }
        }

        let listedIDs = Set(rawChannels.map(\.id))
        rfCriticalCondition.prune(keeping: listedIDs)
        rfLowCondition.prune(keeping: listedIDs)

        let sorted = sort(channels: built, order: config.sortOrder)
        channels = sorted
        // Derive the per-tab partitions and summary counts once here, off the
        // render path. Computing these in the view's `body` meant six O(n)
        // filters re-ran on every body pass (including the 1Hz blink clock).
        mics = sorted.filter { $0.kind == .mic }
        iems = sorted.filter { $0.kind == .iem }
        onlineCount = sorted.filter { !$0.isOffline }.count
        warningCount = sorted.filter { $0.severity == .warning }.count
        criticalCount = sorted.filter { $0.severity == .critical }.count
        staleCount = sorted.filter { ($0.isConnectionLost || $0.isStale) && $0.transmitterState != .off }.count
        lastUpdated = hub.lastUpdated
        allChannelIDs = Set(everyChannel.map(\.stableID))
        updateFrequencyConflicts(everyChannel)
        updateReadinessAndAlerts(channels: everyChannel, now: now)
    }

    /// Re-checks frequencies only when a frequency, a name, or a setting changed.
    private func updateFrequencyConflicts(_ channels: [ShureOverviewChannelSnapshot]) {
        let inputs: [WirelessFrequencyChannel] = config.frequencyCheckEnabled
            ? channels.compactMap { channel in
                WirelessFrequencyCheck.kHz(fromLabel: channel.frequency).map {
                    WirelessFrequencyChannel(
                        id: channel.stableID,
                        name: channel.displayName,
                        location: "\(channel.deviceName) CH \(channel.channelIndex)",
                        kHz: $0
                    )
                }
            }
            : []
        let key = inputs.map { "\($0.id)=\($0.kHz)=\($0.name)" }.sorted()
            + ["\(config.minimumChannelSpacingKHz)", "\(config.intermodMarginKHz)"]
        guard key != frequencyCheckKey else { return }
        frequencyCheckKey = key
        let found = WirelessFrequencyCheck.conflicts(
            inputs,
            minimumSpacingKHz: config.minimumChannelSpacingKHz,
            intermodMarginKHz: config.intermodMarginKHz
        )
        if found != frequencyConflicts { frequencyConflicts = found }
    }

    private func updateReadinessAndAlerts(channels: [ShureOverviewChannelSnapshot], now: Date) {
        let target = ShureServiceTargetResolver.target(for: config, windows: serviceWindows, now: now)
        let report = target.map {
            ShureServiceReadiness.evaluate(
                channels: channels,
                target: $0,
                now: now,
                reserveMinutes: config.batteryReserveMinutes,
                lowBatteryPercent: config.lowBatteryWarningPercent
            )
        }
        if readiness != report { readiness = report }

        guard isLive, config.alertsEnabled else {
            alertCenter.removeSource(alertSourceID, now: now)
            return
        }
        alertCenter.report(
            sourceID: alertSourceID,
            alerts: WirelessAlertEvaluator.activeAlerts(channels: channels, readiness: report, config: config),
            playSound: config.alertSoundEnabled,
            now: now
        )
    }

    private func naturalNameAscending(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    private func stableTieBreakKey(for channel: ShureOverviewChannelSnapshot) -> (Int, Int, String) {
        (channel.deviceSortIndex, channel.channelIndex, channel.deviceID.uuidString)
    }

    private func severitySortRank(for channel: ShureOverviewChannelSnapshot) -> Int {
        if channel.transmitterState == .off || (channel.isOffline && !channel.isConnectionLost) {
            return 4
        }
        if channel.severity == .critical {
            return 0
        }
        if channel.severity == .warning, !channel.isStale, !channel.isOffline {
            return 1
        }
        if channel.isOffline || channel.isStale {
            return 2
        }
        return 3
    }

    private func sort(channels: [ShureOverviewChannelSnapshot], order: ShureOverviewModuleConfig.SortOrder) -> [ShureOverviewChannelSnapshot] {
        switch order {
        case .severity:
            return channels.sorted {
                let lhsRank = severitySortRank(for: $0)
                let rhsRank = severitySortRank(for: $1)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                if $0.normalizedSortName != $1.normalizedSortName {
                    return naturalNameAscending($0.normalizedSortName, $1.normalizedSortName)
                }
                return stableTieBreakKey(for: $0) < stableTieBreakKey(for: $1)
            }
        case .deviceChannel:
            return channels.sorted {
                if $0.deviceSortIndex != $1.deviceSortIndex {
                    return $0.deviceSortIndex < $1.deviceSortIndex
                }
                if $0.channelIndex != $1.channelIndex {
                    return $0.channelIndex < $1.channelIndex
                }
                return $0.deviceID.uuidString < $1.deviceID.uuidString
            }
        case .name:
            return channels.sorted {
                if $0.normalizedSortName != $1.normalizedSortName {
                    return naturalNameAscending($0.normalizedSortName, $1.normalizedSortName)
                }
                return stableTieBreakKey(for: $0) < stableTieBreakKey(for: $1)
            }
        case .battery:
            return channels.sorted {
                let lhsRank = severitySortRank(for: $0)
                let rhsRank = severitySortRank(for: $1)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                let lhsValue = $0.batteryPercent ?? Int.max
                let rhsValue = $1.batteryPercent ?? Int.max
                if lhsValue != rhsValue {
                    return lhsValue < rhsValue
                }
                return stableTieBreakKey(for: $0) < stableTieBreakKey(for: $1)
            }
        case .rf:
            return channels.sorted {
                let lhsRank = severitySortRank(for: $0)
                let rhsRank = severitySortRank(for: $1)
                if lhsRank != rhsRank {
                    return lhsRank < rhsRank
                }
                let lhsValue = $0.rfBars ?? Int.max
                let rhsValue = $1.rfBars ?? Int.max
                if lhsValue != rhsValue {
                    return lhsValue < rhsValue
                }
                return stableTieBreakKey(for: $0) < stableTieBreakKey(for: $1)
            }
        }
    }
}

struct ShureOverviewModuleView: View {
    private let cardSpacing: CGFloat = 8

    private var compactCardHeight: CGFloat {
        switch config.cardSize {
        case .small:  return 144
        case .medium: return 160
        case .large:  return 200
        }
    }

    private var compactCardWidthRange: ClosedRange<CGFloat> {
        switch config.cardSize {
        case .small:  return 140...180
        case .medium: return 180...240
        case .large:  return 240...320
        }
    }

    @Binding var config: ShureOverviewModuleConfig
    var isLiveMode: Bool = false
    /// The tab's Planning Center service times, for the pre-service battery check.
    var serviceWindows: [PCOServiceWindow] = []
    @StateObject private var viewModel = ShureOverviewViewModel()
    @State private var showServiceCheck = false
    @State private var showHistory = false
    @State private var showFrequencyConflicts = false
    /// The channel whose details popover is open.
    @State private var detailChannelID: String?
    // Deliberately NOT an @ObservedObject: observing the hub here re-rendered
    // the entire module body (six filters + every card) on every hub change,
    // including the 1Hz blink toggle. The view model drives data updates; the
    // blink border observes the hub in its own tiny subview instead.
    private let hub = ShureOverviewHub.shared
    @State private var instanceID = UUID()
    @State private var selectedTab: ShureOverviewChannelKind = .mic
    @AppStorage("dashboard_live_mode_enabled") private var liveModeEnabled: Bool = false
    @Environment(\.tileTextFormatting) private var tileTextFormatting

    private var effectiveLiveMode: Bool {
        isLiveMode || liveModeEnabled
    }

    private var channels: [ShureOverviewChannelSnapshot] { viewModel.channels }
    private var mics: [ShureOverviewChannelSnapshot] { viewModel.mics }
    private var iems: [ShureOverviewChannelSnapshot] { viewModel.iems }
    private var onlineCount: Int { viewModel.onlineCount }
    private var warningCount: Int { viewModel.warningCount }
    private var criticalCount: Int { viewModel.criticalCount }
    private var staleCount: Int { viewModel.staleCount }

    var body: some View {
        Group {
            if config.displayStyle == .cards {
                VStack(alignment: .leading, spacing: 8) {
                    ShureOverviewStrainBanner(hub: hub, mode: config.audioActivityMode) {
                        config.audioActivityMode = .signalLight
                    }
                    controlsColumn
                    if selectedRows.isEmpty {
                        emptyState
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        GeometryReader { proxy in
                            ScrollView {
                                LazyVGrid(
                                    columns: horizontalGridColumns(for: proxy.size.width),
                                    alignment: .leading,
                                    spacing: cardSpacing
                                ) {
                                    ForEach(selectedRows) { row in
                                        channelRow(row: row, compact: true)
                                            .frame(maxWidth: .infinity, alignment: .topLeading)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ShureOverviewStrainBanner(hub: hub, mode: config.audioActivityMode) {
                        config.audioActivityMode = .signalLight
                    }
                    controlsColumn

                    if selectedRows.isEmpty {
                        emptyState
                    } else {
                        ScrollView {
                            LazyVStack(spacing: cardSpacing) {
                                ForEach(selectedRows) { row in
                                    channelRow(row: row, compact: false)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(8)
        .allowsHitTesting(effectiveLiveMode)
        .onAppear {
            selectedTab = resolveDefaultTab()
            hub.registerInstance(instanceID, deviceScope: hubDeviceScope(for: config))
            hub.setInstanceIncludesSennheiser(instanceID, config.includeSennheiser)
            viewModel.updateConfig(config)
            viewModel.updateServiceWindows(serviceWindows)
            viewModel.setLive(effectiveLiveMode)
            hub.setInstanceLiveMode(instanceID, enabled: effectiveLiveMode)
            hub.setInstanceAudioMode(instanceID, mode: config.audioActivityMode)
            if config.alertsEnabled { WirelessAlertNotifier.shared.prepare() }
            updateChargers(config: config, live: effectiveLiveMode)
        }
        .onDisappear {
            hub.unregisterInstance(instanceID)
            viewModel.stopAlerts()
            ShureChargerHub.shared.setChargers([], for: instanceID)
        }
        .onChange(of: serviceWindows) { _, newValue in
            viewModel.updateServiceWindows(newValue)
        }
        .onChange(of: config, initial: false) { _, newValue in
            viewModel.updateConfig(newValue)
            hub.setInstanceAudioMode(instanceID, mode: newValue.audioActivityMode)
            hub.setInstanceDeviceScope(instanceID, deviceScope: hubDeviceScope(for: newValue))
            hub.setInstanceIncludesSennheiser(instanceID, newValue.includeSennheiser)
            updateChargers(config: newValue, live: effectiveLiveMode)
        }
        .onChange(of: isLiveMode, initial: true) { _, newValue in
            hub.setInstanceLiveMode(instanceID, enabled: newValue || liveModeEnabled)
            viewModel.setLive(newValue || liveModeEnabled)
            updateChargers(config: config, live: newValue || liveModeEnabled)
        }
        .onChange(of: liveModeEnabled, initial: false) { _, newValue in
            hub.setInstanceLiveMode(instanceID, enabled: newValue || isLiveMode)
            viewModel.setLive(newValue || isLiveMode)
            updateChargers(config: config, live: newValue || isLiveMode)
        }
    }

    /// Chargers connect only while the tile is live.
    private func updateChargers(config: ShureOverviewModuleConfig, live: Bool) {
        ShureChargerHub.shared.setChargers(live ? config.chargers : [], for: instanceID)
    }

    /// Receivers this tile shows, for the hub's connections; nil means every Shure receiver.
    private func hubDeviceScope(for config: ShureOverviewModuleConfig) -> Set<UUID>? {
        config.deviceScope == .selectedDevices ? config.selectedDeviceIDs : nil
    }

    private var selectedRows: [ShureOverviewChannelSnapshot] {
        selectedTab == .mic ? mics : iems
    }

    private var controlsColumn: some View {
        VStack(alignment: .leading, spacing: 8) {
            summaryBar
            HStack(spacing: 8) {
                tabButton(kind: .mic, label: "Mics", systemImage: "mic.fill", count: mics.count)
                tabButton(kind: .iem, label: "IEMs", systemImage: "wave.3.right", count: iems.count)
            }
            .padding(4)
            .background(primaryTextColor.opacity(0.06), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(primaryTextColor.opacity(0.12), lineWidth: 1)
            )
        }
    }

    private func resolveDefaultTab() -> ShureOverviewChannelKind {
        switch config.defaultTab {
        case .mics: return .mic
        case .iems: return .iem
        case .auto:
            if !mics.isEmpty { return .mic }
            if !iems.isEmpty { return .iem }
            return .mic
        }
    }

    private var summaryBar: some View {
        return Group {
            if !effectiveLiveMode {
                HStack(spacing: 6) {
                    Image(systemName: "pause.circle")
                    Text("Live data paused")
                    Spacer(minLength: 0)
                }
                .font(detailFont)
                .foregroundStyle(secondaryTextColor)
            } else if config.displayStyle == .cards {
                HStack(spacing: 8) {
                    if config.showSummaryStatusChips {
                        statusChip(label: "Online", count: onlineCount, tint: .green)
                        statusChip(label: "Warn", count: warningCount, tint: .yellow)
                        statusChip(label: "Critical", count: criticalCount, tint: .red)
                        if staleCount > 0 {
                            statusChip(label: "Stale", count: staleCount, tint: .orange)
                        }
                    }
                    serviceCheckChip
                    if !config.chargers.isEmpty {
                        ShureChargersChip(configs: config.chargers, font: detailFont)
                    }
                    frequencyChip
                    alertsIndicator
                    historyButton
                    Spacer(minLength: 0)
                    if config.showLastUpdatedTimestamp, let last = viewModel.lastUpdated {
                        HStack(spacing: 4) {
                            Image(systemName: staleCount > 0 ? "clock.badge.exclamationmark" : "clock")
                            Text(last, style: .relative)
                        }
                        .font(detailFont)
                        .foregroundStyle(secondaryTextColor)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    if config.showSummaryStatusChips {
                        statusChip(label: "Online", count: onlineCount, tint: .green)
                        statusChip(label: "Warn", count: warningCount, tint: .yellow)
                        statusChip(label: "Critical", count: criticalCount, tint: .red)
                        if staleCount > 0 {
                            statusChip(label: "Stale", count: staleCount, tint: .orange)
                        }
                    }
                    serviceCheckChip
                    if !config.chargers.isEmpty {
                        ShureChargersChip(configs: config.chargers, font: detailFont)
                    }
                    frequencyChip
                    alertsIndicator
                    historyButton
                    Spacer()
                    if config.showLastUpdatedTimestamp, let last = viewModel.lastUpdated {
                        HStack(spacing: 4) {
                            Image(systemName: staleCount > 0 ? "clock.badge.exclamationmark" : "clock")
                            Text(last, style: .relative)
                        }
                            .font(detailFont)
                            .foregroundStyle(secondaryTextColor)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if channels.isEmpty {
            Text("No Shure devices configured")
                .font(summaryFont)
                .foregroundStyle(secondaryTextColor)
        } else if selectedTab == .iem {
            Text("No Shure IEM transmitters found in External Devices.")
                .font(summaryFont)
                .foregroundStyle(secondaryTextColor)
        } else {
            Text("Waiting for telemetry")
                .font(summaryFont)
                .foregroundStyle(secondaryTextColor)
        }
    }

    private func channelRow(row: ShureOverviewChannelSnapshot, compact: Bool) -> some View {
        Group {
            if compact {
                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.displayName)
                            .font(titleFont.weight(.semibold))
                            .foregroundStyle(primaryTextColor)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34, alignment: .topLeading)
                        if row.assignedPersonName != nil {
                            let channelLabel = row.discoveredName ?? row.userAssignedName
                            let parts = [channelLabel, config.showDeviceName ? row.deviceName : nil]
                                .compactMap { $0 }
                            if !parts.isEmpty {
                                Text(parts.joined(separator: " · "))
                                    .font(detailFont)
                                    .foregroundStyle(secondaryTextColor)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else if config.showDeviceName {
                            Text(row.deviceName)
                                .font(detailFont)
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .frame(minHeight: 34, alignment: .topLeading)

                    if config.showFrequency {
                        metricLabel(value: displayedFrequency(for: row) ?? "—")
                            .font(detailFont.monospacedDigit())
                            .foregroundStyle(primaryTextColor)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 16, alignment: .leading)
                    }

                    HStack(spacing: 8) {
                        metricChip(
                            title: "Battery",
                            value: displayedBattery(for: row) ?? "—",
                            tint: batteryTint(for: row)
                        )
                        metricChip(
                            icon: "antenna.radiowaves.left.and.right",
                            value: displayedRF(for: row) ?? "—",
                            tint: rfTint(for: row)
                        )
                        Spacer(minLength: 0)
                    }
                    .frame(height: 18, alignment: .leading)

                    if config.audioActivityMode != .off {
                        audioMeter(for: row, compact: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 8, alignment: .leading)
                    }

                    if config.showChannelStatusPill {
                        HStack {
                            statusPill(row)
                            Spacer(minLength: 0)
                        }
                        .frame(height: 18, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                            .frame(height: 18, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: compactCardHeight, maxHeight: compactCardHeight, alignment: .topLeading)
            } else {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(row.displayName)
                            .font(titleFont.weight(.semibold))
                            .foregroundStyle(primaryTextColor)
                            .lineLimit(1)
                        if row.assignedPersonName != nil {
                            let parts = [row.discoveredName ?? row.userAssignedName, config.showDeviceName ? row.deviceName : nil]
                                .compactMap { $0 }
                            if !parts.isEmpty {
                                Text(parts.joined(separator: " · "))
                                    .font(detailFont)
                                    .foregroundStyle(secondaryTextColor)
                                    .lineLimit(1)
                            }
                        } else if config.showDeviceName {
                            Text(row.deviceName)
                                .font(detailFont)
                                .foregroundStyle(secondaryTextColor)
                                .lineLimit(1)
                        }
                    }
                    Spacer()
                    if config.showFrequency, let freq = row.frequency {
                        Text(displayedFrequency(for: row, preferPlaceholderWhenNil: false) ?? freq)
                            .font(detailFont.monospacedDigit())
                            .foregroundStyle(primaryTextColor)
                    }
                    Text(displayedBattery(for: row, preferPlaceholderWhenNil: false) ?? "—")
                        .font(detailFont.monospacedDigit())
                        .foregroundStyle(batteryTint(for: row))
                    HStack(spacing: 4) {
                        Image(systemName: "antenna.radiowaves.left.and.right")
                        Text(displayedRF(for: row, preferPlaceholderWhenNil: false) ?? "—")
                    }
                    .font(detailFont)
                    .foregroundStyle(rfTint(for: row))
                    if config.audioActivityMode != .off {
                        audioMeter(for: row, compact: false)
                    }
                    if config.showChannelStatusPill {
                        statusPill(row)
                    }
                }
            }
        }
        .padding(8)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alertOverlay(for: row))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture { detailChannelID = row.stableID }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { detailChannelID = row.stableID }
        .popover(isPresented: Binding(
            get: { detailChannelID == row.stableID },
            set: { if !$0, detailChannelID == row.stableID { detailChannelID = nil } }
        )) {
            ShureChannelDetailView(channelID: row.stableID, viewModel: viewModel)
        }
    }

    private func statusPill(_ row: ShureOverviewChannelSnapshot) -> some View {
        if !effectiveLiveMode {
            return Text("Paused")
                .font(detailFont.weight(.semibold))
                .foregroundStyle(primaryTextColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(secondaryTextColor.opacity(0.2), in: Capsule())
        }

        let label: String
        let color: Color
        let useSolidFill: Bool
        if row.isOffline, row.isReconnecting, row.isConnectionLost { label = "Reconnecting"; color = .orange }
        else if row.isOffline { label = "Offline"; color = row.isConnectionLost ? .red : secondaryTextColor }
        else if row.transmitterState == .off { label = "Off"; color = secondaryTextColor }
        else if row.isSyncing { label = "Syncing"; color = .blue }
        else if row.isStale { label = "Stale"; color = .orange }
        else if row.hasCriticalReason { label = "Critical"; color = .red }
        else if row.hasWarningReason { label = "Warning"; color = .yellow }
        else if row.transmitterState == .on { label = "On"; color = .green }
        else { label = "Live"; color = .green }

        useSolidFill = row.hasCriticalReason || row.transmitterState == .on

        return Text(label)
            .font(detailFont.weight(.semibold))
            .foregroundStyle(useSolidFill ? Color.white : primaryTextColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background((useSolidFill ? color : color.opacity(0.2)), in: Capsule())
    }

    private func tabButton(kind: ShureOverviewChannelKind, label: String, systemImage: String, count: Int) -> some View {
        let isSelected = selectedTab == kind
        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                selectedTab = kind
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(label)
                    .font(detailFont.weight(.semibold))
                    .lineLimit(1)
                Text("\(count)")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(primaryTextColor.opacity(isSelected ? 0.16 : 0.08), in: Capsule())
            }
            .foregroundStyle(isSelected ? primaryTextColor : secondaryTextColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(
                Capsule()
                    .fill(isSelected ? primaryTextColor.opacity(0.12) : primaryTextColor.opacity(0.0001))
            )
            .overlay(
                Capsule()
                    .strokeBorder(primaryTextColor.opacity(isSelected ? 0.22 : 0.08), lineWidth: 1)
            )
            .contentShape(Capsule())
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .buttonStyle(.plain)
    }

    // MARK: Pre-service battery check and alerts

    @ViewBuilder
    private var serviceCheckChip: some View {
        if let report = viewModel.readiness {
            let summary = ShureServiceCheckSummary(report: report)
            Button {
                showServiceCheck = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: summary.systemImage)
                    Text(summary.chipText)
                        .monospacedDigit()
                }
                .font(detailFont.weight(.semibold))
                .foregroundStyle(summary.tint)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(summary.tint.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(summary.tint.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Battery check: will every mic last until the service ends?")
            .accessibilityLabel("Battery check, \(summary.chipText)")
            .popover(isPresented: $showServiceCheck, arrowEdge: .bottom) {
                ShureServiceCheckView(viewModel: viewModel)
            }
        }
    }

    @ViewBuilder
    private var frequencyChip: some View {
        let conflicts = viewModel.frequencyConflicts
        if !conflicts.isEmpty {
            Button {
                showFrequencyConflicts = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.badge.exclamationmark")
                    Text(conflicts.count == 1 ? "1 frequency conflict" : "\(conflicts.count) frequency conflicts")
                        .monospacedDigit()
                }
                .font(detailFont.weight(.semibold))
                .foregroundStyle(.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.orange.opacity(0.12), in: Capsule())
                .overlay(Capsule().strokeBorder(Color.orange.opacity(0.3), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Frequency compatibility")
            .popover(isPresented: $showFrequencyConflicts, arrowEdge: .bottom) {
                WirelessFrequencyConflictsView(
                    conflicts: conflicts,
                    minimumSpacingKHz: config.minimumChannelSpacingKHz,
                    intermodMarginKHz: config.intermodMarginKHz
                )
            }
        }
    }

    private var historyButton: some View {
        Button {
            showHistory = true
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(detailFont)
                .foregroundStyle(secondaryTextColor)
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Wireless history")
        .accessibilityLabel("Wireless history")
        .sheet(isPresented: $showHistory) {
            WirelessHistoryView(
                history: WirelessHistory.shared,
                channelIDs: viewModel.allChannelIDs,
                title: "Wireless history"
            )
        }
    }

    @ViewBuilder
    private var alertsIndicator: some View {
        if config.alertsEnabled {
            Image(systemName: config.alertSoundEnabled ? "bell.fill" : "bell.slash.fill")
                .font(detailFont)
                .foregroundStyle(secondaryTextColor)
                .help(config.alertSoundEnabled ? "Alerts are on" : "Alerts are on, without sound")
                .accessibilityLabel(config.alertSoundEnabled ? "Alerts on" : "Alerts on, sound off")
        }
    }

    private func statusChip(label: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 5) {
            Text(label)
            Text("\(count)")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(tint.opacity(0.18), in: Capsule())
        }
        .font(detailFont.weight(.semibold))
        .foregroundStyle(count > 0 ? tint : secondaryTextColor)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(primaryTextColor.opacity(0.05), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(primaryTextColor.opacity(0.1), lineWidth: 1)
        )
    }

    private func metricChip(title: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(secondaryTextColor)
            Text(value)
                .foregroundStyle(tint)
        }
        .font(detailFont.weight(.semibold))
    }

    private func metricChip(icon: String, value: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .foregroundStyle(secondaryTextColor)
            Text(value)
                .foregroundStyle(tint)
        }
        .font(detailFont.weight(.semibold))
    }

    private func metricLabel(value: String) -> some View {
        Text(value)
            .lineLimit(1)
    }


    /// The row's audio indicator. It observes the channel's live meter in its own view, so
    /// audio moves at display rate without rebuilding the row list.
    @ViewBuilder
    private func audioMeter(for row: ShureOverviewChannelSnapshot, compact: Bool) -> some View {
        if config.audioActivityMode != .off,
           let meter = hub.meter(deviceID: row.deviceID, channelIndex: row.channelIndex) {
            ShureOverviewLiveAudioIndicator(
                meter: meter,
                mode: config.audioActivityMode,
                kind: row.kind,
                isTransmitterOff: row.transmitterState == .off,
                effectiveLiveMode: effectiveLiveMode,
                compact: compact,
                primaryTextColor: primaryTextColor
            )
        }
    }

    private func displayedFrequency(for row: ShureOverviewChannelSnapshot, preferPlaceholderWhenNil: Bool = true) -> String? {
        if effectiveLiveMode, let frequency = row.frequency, !frequency.isEmpty {
            return frequency
        }
        guard preferPlaceholderWhenNil || !effectiveLiveMode else { return nil }
        return effectiveLiveMode ? "—" : "Waiting"
    }

    private func displayedBattery(for row: ShureOverviewChannelSnapshot, preferPlaceholderWhenNil: Bool = true) -> String? {
        guard effectiveLiveMode else {
            guard preferPlaceholderWhenNil else { return nil }
            return "--%"
        }
        if row.transmitterState == .off {
            guard preferPlaceholderWhenNil else { return nil }
            return "—"
        }
        if let battery = row.batteryPercent {
            return "\(battery)%"
        }
        guard preferPlaceholderWhenNil else { return nil }
        return "—"
    }

    private func displayedRF(for row: ShureOverviewChannelSnapshot, preferPlaceholderWhenNil: Bool = true) -> String? {
        if row.transmitterState == .off {
            guard preferPlaceholderWhenNil else { return nil }
            return effectiveLiveMode ? "—" : "--"
        }
        if effectiveLiveMode, let rfBars = row.rfBars {
            return "\(rfBars)"
        }
        guard preferPlaceholderWhenNil || !effectiveLiveMode else { return nil }
        return effectiveLiveMode ? "—" : "--"
    }

    private func horizontalGridColumns(for availableWidth: CGFloat) -> [GridItem] {
        let usableWidth = max(availableWidth, compactCardWidthRange.lowerBound)
        let targetCardWidth: CGFloat = 250
        let computedCount = Int((usableWidth + cardSpacing) / (targetCardWidth + cardSpacing))
        let columnCount = max(2, min(6, computedCount))
        return Array(
            repeating: GridItem(.flexible(minimum: compactCardWidthRange.lowerBound, maximum: compactCardWidthRange.upperBound), spacing: cardSpacing, alignment: .top),
            count: columnCount
        )
    }

    private func batteryTint(for row: ShureOverviewChannelSnapshot) -> Color {
        guard effectiveLiveMode else { return secondaryTextColor }
        if row.transmitterState == .off {
            return secondaryTextColor
        }
        guard let battery = row.batteryPercent else { return secondaryTextColor }
        if battery <= config.criticalBatteryPercent { return .red }
        if battery <= config.lowBatteryWarningPercent { return .yellow }
        return secondaryTextColor
    }

    private func rfTint(for row: ShureOverviewChannelSnapshot) -> Color {
        guard effectiveLiveMode else { return secondaryTextColor }
        if row.transmitterState == .off {
            return secondaryTextColor
        }
        guard let rf = row.rfBars else { return secondaryTextColor }
        if rf <= config.criticalRFThreshold { return .red }
        if rf <= config.lowRFWarningThreshold { return .yellow }
        return secondaryTextColor
    }

    private func alertTint(for row: ShureOverviewChannelSnapshot) -> Color? {
        if row.isSyncing || row.transmitterState == .off || row.isOffline {
            return row.isConnectionLost ? .red : nil
        } else if row.hasCriticalReason {
            return .red
        } else if row.isStale {
            return .orange
        }
        return nil
    }

    // Mirrors the precedence chain in `statusPill` so this only lights up
    // for the same cards the pill labels "On" in solid green -- not the
    // looser "Live" fallback, and never at the same time as a red/orange
    // alertTint or a yellow warning.
    private func isPoweredOnWithoutAlert(_ row: ShureOverviewChannelSnapshot) -> Bool {
        guard row.transmitterState == .on, alertTint(for: row) == nil else { return false }
        if row.hasCriticalReason || row.hasWarningReason { return false }
        return true
    }

    // Same "Warning" condition the pill labels in yellow -- steady, not
    // blinking, since only Critical/Offline/Stale warrant the attention-
    // grabbing blink.
    private func isWarningWithoutAlert(_ row: ShureOverviewChannelSnapshot) -> Bool {
        guard alertTint(for: row) == nil else { return false }
        return row.hasWarningReason
    }

    @ViewBuilder
    private func alertOverlay(for row: ShureOverviewChannelSnapshot) -> some View {
        if let tint = alertTint(for: row), effectiveLiveMode {
            // The blink clock lives in its own subview so the 1Hz toggle only
            // re-renders this border, not the whole string-heavy card/module.
            ShureOverviewAlertBorder(hub: hub, tint: tint)
        } else if effectiveLiveMode, isWarningWithoutAlert(row) {
            ShureOverviewStatusBorder(tint: .yellow)
        } else if effectiveLiveMode, isPoweredOnWithoutAlert(row) {
            ShureOverviewStatusBorder(tint: .green)
        }
    }

    private var summaryFont: Font {
        .system(size: CGFloat((tileTextFormatting?.fontSize ?? 20) * 0.48), weight: .regular)
    }

    private var titleFont: Font {
        .system(size: CGFloat((tileTextFormatting?.fontSize ?? 20) * 0.62), weight: (tileTextFormatting?.fontWeight ?? .semibold).swiftUIFontWeight)
    }

    private var detailFont: Font {
        .system(size: CGFloat((tileTextFormatting?.fontSize ?? 20) * 0.46), weight: .regular)
    }

    private var primaryTextColor: Color {
        tileTextFormatting?.textColor?.swiftUIColor ?? .white
    }

    private var secondaryTextColor: Color {
        primaryTextColor.opacity(0.72)
    }
}

enum ShureOverviewAudioIndicator: Equatable {
    case hidden
    case signalLight(isLive: Bool)
    case meter(filledSegments: Int)

    static func indicator(
        mode: ShureOverviewAudioActivityMode,
        audioBucket: Int,
        effectiveLiveMode: Bool
    ) -> ShureOverviewAudioIndicator {
        switch mode {
        case .off:
            return .hidden
        case .signalLight:
            return .signalLight(isLive: effectiveLiveMode && audioBucket > 0)
        case .meter:
            return .meter(filledSegments: effectiveLiveMode ? audioBucket : 0)
        }
    }
}

private struct ShureOverviewLiveAudioIndicator: View {
    let meter: ShureChannelMeter
    let mode: ShureOverviewAudioActivityMode
    let kind: ShureOverviewChannelKind
    let isTransmitterOff: Bool
    let effectiveLiveMode: Bool
    let compact: Bool
    let primaryTextColor: Color

    private static let segmentCount = ShureOverviewAudioBucket.segmentCount

    var body: some View {
        let bucket = isTransmitterOff
            ? 0
            : ShureOverviewAudioBucket.bucket(level: meter.level, isMuted: meter.isMuted, kind: kind)
        switch ShureOverviewAudioIndicator.indicator(mode: mode, audioBucket: bucket, effectiveLiveMode: effectiveLiveMode) {
        case .hidden:
            EmptyView()
        case .signalLight(let isLive):
            Circle()
                .fill(isLive ? Color.green.opacity(0.85) : primaryTextColor.opacity(0.15))
                .frame(width: compact ? 8 : 7, height: compact ? 8 : 7)
        case .meter where effectiveLiveMode && !isTransmitterOff && meter.isMuted:
            // An empty meter reads as "quiet talker"; a muted pack must say so.
            ShureMeterStateLabel(
                text: "MUTED",
                systemImage: "mic.slash.fill",
                tint: .orange,
                font: compact ? .caption2 : .caption
            )
            .foregroundStyle(primaryTextColor)
            .accessibilityLabel("Audio muted")
        case .meter(let filledSegments):
            // The last segment is the receiver's own clip alert (AUDIO_LED_BITMAP bit 7), not
            // "fully pegged" by our level math. Muted mirrors the bucket's muted handling.
            let isOverloaded = !isTransmitterOff && !meter.isMuted && meter.isOverloaded
            HStack(spacing: 2) {
                ForEach(0..<Self.segmentCount, id: \.self) { index in
                    let isOverageSegment = index == Self.segmentCount - 1
                    let isLit = isOverageSegment ? isOverloaded : (index < filledSegments)
                    Capsule()
                        .fill(isLit ? (isOverageSegment ? Color.red.opacity(0.85) : Color.green.opacity(0.55)) : primaryTextColor.opacity(0.08))
                        .frame(height: compact ? 7 : 6)
                }
            }
        }
    }
}

/// Renders a single card's blinking alert border. Isolated into its own view
/// so the hub's 1Hz `blinkPhase` toggle invalidates only this lightweight
/// border — not the parent module body and its string-heavy channel cards.
private struct ShureOverviewAlertBorder: View {
    @ObservedObject var hub: ShureOverviewHub
    let tint: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Reduce Motion: no blinking; a steady, heavier, high-contrast border instead.
        let blinkOn = reduceMotion || hub.blinkPhase
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(
                tint.opacity(reduceMotion ? 1.0 : (blinkOn ? 0.9 : 0.35)),
                lineWidth: reduceMotion ? 2.4 : (blinkOn ? 1.8 : 1.0)
            )
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(blinkOn ? 0.08 : 0.03))
            )
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: blinkOn)
    }
}

/// Renders a steady (non-blinking) highlight border for a card that's
/// powered on with no active alert. Deliberately not an `ObservedObject` on
/// the hub, unlike `ShureOverviewAlertBorder` — this doesn't blink, so it
/// has no reason to redraw on the hub's 1Hz clock.
private struct ShureOverviewStatusBorder: View {
    let tint: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(tint.opacity(0.55), lineWidth: 1.2)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tint.opacity(0.05))
            )
    }
}

/// Isolated into its own view, observing the hub directly, so the strain
/// flag's changes don't re-render the parent module body — the same
/// reasoning as `ShureOverviewAlertBorder` above and the same reason
/// `ShureOverviewModuleView.hub` is deliberately not an `@ObservedObject`.
private struct ShureOverviewStrainBanner: View {
    @ObservedObject var hub: ShureOverviewHub
    let mode: ShureOverviewAudioActivityMode
    let onSwitchToSignalLight: () -> Void
    @State private var isDismissed = false

    var body: some View {
        Group {
            if mode == .meter && hub.isPerformanceStrained && !isDismissed {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    Text("Meter mode may be affecting performance on this rig.")
                        .font(.caption)
                    Spacer(minLength: 8)
                    Button("Switch to Signal light", action: onSwitchToSignalLight)
                        .font(.caption.weight(.semibold))
                    Button {
                        isDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss")
                    .help("Dismiss — accepting lower performance in Meter mode")
                }
                .padding(8)
                .background(Color.yellow.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        // hub.isPerformanceStrained now latches for the whole Live Mode
        // session (see updatePerformanceStrain) rather than clearing itself
        // the moment one check comes back clean, so this only actually
        // fires on a fresh Live Mode activation -- which is exactly the
        // right moment to let a dismiss from the previous session lapse, so
        // a new strain episode surfaces the banner again instead of staying
        // silently hidden forever.
        .onChange(of: hub.isPerformanceStrained) { _, isStrained in
            if !isStrained { isDismissed = false }
        }
        .onChange(of: mode) { _, newMode in
            if newMode != .meter { isDismissed = false }
        }
    }
}

struct ShureOverviewModuleSettingsInspector: View {
    @Binding var config: ShureOverviewModuleConfig
    var allPersonNames: [String]
    var onPersist: () -> Void
    @ObservedObject private var externalStore = ExternalDevicesStore.shared
    @ObservedObject private var hub = ShureOverviewHub.shared
    @State private var showChannelNames: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            devicesSection
            layoutSection
            displaySection
            warningLevelsSection
            if !hub.rawChannels.isEmpty {
                channelNamesSection
            }
            alertsSection
            serviceCheckSection
            frequencyCheckSection
            ShureChargersSettingsSection(chargers: $config.chargers, onPersist: onPersist)
        }
        .onChange(of: config, initial: false) { _, _ in onPersist() }
        .onChange(of: config.alertsEnabled) { _, enabled in
            if enabled { WirelessAlertNotifier.shared.prepare() }
        }
    }

    // MARK: - Sections

    private var devicesSection: some View {
        ModuleSettingsSection(
            "Devices",
            footnote: config.includeSennheiser
                ? "Preview: not yet tested with real Sennheiser receivers. Battery, RF and on/off may read wrong."
                : nil
        ) {
            Toggle(isOn: $config.includeSennheiser) {
                HStack(spacing: 6) {
                    Text("Include Sennheiser")
                    PreviewBadgeView(fontSize: 9)
                }
            }

            ModuleSettingsRow("Show") {
                Picker("Show", selection: $config.deviceScope) {
                    Text(config.includeSennheiser ? "All devices" : "All Shure devices").tag(ShureOverviewModuleConfig.DeviceScope.allShureDevices)
                    Text("Selected devices").tag(ShureOverviewModuleConfig.DeviceScope.selectedDevices)
                }
                .labelsHidden()
                .fixedSize()
            }

            if config.deviceScope == .selectedDevices {
                let devices = externalStore.devices.filter { ShureOverviewModuleConfig.shows(kind: $0.kind, includeSennheiser: config.includeSennheiser) }
                if devices.isEmpty {
                    ModuleSourceSettingsLink(page: .externalDevices)
                }
                ForEach(devices) { device in
                    Toggle(device.name, isOn: Binding(
                        get: { config.selectedDeviceIDs.contains(device.id) },
                        set: { enabled in
                            if enabled { config.selectedDeviceIDs.insert(device.id) } else { config.selectedDeviceIDs.remove(device.id) }
                            onPersist()
                        }
                    ))
                }
            }
        }
    }

    private var layoutSection: some View {
        ModuleSettingsSection("Layout") {
            ModuleSettingsRow("Style") {
                Picker("Style", selection: $config.displayStyle) {
                    Text("List").tag(ShureOverviewModuleConfig.DisplayStyle.list)
                    Text("Cards").tag(ShureOverviewModuleConfig.DisplayStyle.cards)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if config.displayStyle == .cards {
                ModuleSettingsRow("Card size") {
                    Picker("Card size", selection: $config.cardSize) {
                        Text("Small").tag(ShureOverviewModuleConfig.CardSize.small)
                        Text("Medium").tag(ShureOverviewModuleConfig.CardSize.medium)
                        Text("Large").tag(ShureOverviewModuleConfig.CardSize.large)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }

            ModuleSettingsRow("Opens on") {
                Picker("Opens on", selection: $config.defaultTab) {
                    Text("Auto").tag(ShureOverviewModuleConfig.DefaultTab.auto)
                    Text("Mics").tag(ShureOverviewModuleConfig.DefaultTab.mics)
                    Text("IEMs").tag(ShureOverviewModuleConfig.DefaultTab.iems)
                }
                .labelsHidden()
                .fixedSize()
            }

            ModuleSettingsRow("Sort by") {
                Picker("Sort by", selection: $config.sortOrder) {
                    Text("Severity").tag(ShureOverviewModuleConfig.SortOrder.severity)
                    Text("Device and channel").tag(ShureOverviewModuleConfig.SortOrder.deviceChannel)
                    Text("Name").tag(ShureOverviewModuleConfig.SortOrder.name)
                    Text("Battery").tag(ShureOverviewModuleConfig.SortOrder.battery)
                    Text("RF").tag(ShureOverviewModuleConfig.SortOrder.rf)
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var displaySection: some View {
        ModuleSettingsSection(
            "Display",
            footnote: config.audioActivityMode == .meter
                ? "Meter mode refreshes faster and can affect performance on larger rigs."
                : nil
        ) {
            Toggle("Hide offline channels", isOn: $config.hideOfflineChannels)
            Toggle("Show frequency", isOn: $config.showFrequency)
            Toggle("Show device name", isOn: $config.showDeviceName)
            Toggle("Show summary status chips", isOn: $config.showSummaryStatusChips)
            Toggle("Show channel status pill", isOn: $config.showChannelStatusPill)
            Toggle("Show last updated time", isOn: $config.showLastUpdatedTimestamp)
            ModuleSettingsRow("Audio activity") {
                Picker("Audio activity", selection: $config.audioActivityMode) {
                    ForEach(ShureOverviewAudioActivityMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private var warningLevelsSection: some View {
        ModuleSettingsSection(
            "Warning levels",
            footnote: "A channel with no update for the stale timeout shows as stale."
        ) {
            stepperRow("Low battery", value: $config.lowBatteryWarningPercent, in: 1...99, text: "\(config.lowBatteryWarningPercent)%")
            stepperRow("Critical battery", value: $config.criticalBatteryPercent, in: 1...99, text: "\(config.criticalBatteryPercent)%")
            stepperRow("Low RF", value: $config.lowRFWarningThreshold, in: 0...5, text: "\(config.lowRFWarningThreshold)")
            stepperRow("Critical RF", value: $config.criticalRFThreshold, in: 0...5, text: "\(config.criticalRFThreshold)")
            ModuleSettingsRow("Stale timeout") {
                HStack(spacing: 8) {
                    Text("\(Int(config.staleTelemetryTimeoutSeconds)) s")
                        .font(.body.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Stepper("Stale timeout", value: $config.staleTelemetryTimeoutSeconds, in: 2...90, step: 1)
                        .labelsHidden()
                }
            }
        }
    }

    private var channelNamesSection: some View {
        ModuleSettingsSection(
            "Channel names",
            footnote: "Show a person from the roster, or your own name, instead of the receiver's channel name."
        ) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showChannelNames.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: showChannelNames ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(showChannelNames ? "Hide channels" : "Show channels")
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showChannelNames {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(hub.rawChannels.filter { raw in
                        if config.deviceScope == .selectedDevices {
                            return config.selectedDeviceIDs.contains(raw.deviceID)
                        }
                        return true
                    }) { raw in
                        channelNameRow(raw)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func channelNameRow(_ raw: ShureOverviewRawChannel) -> some View {
        let assignmentKey = shureOverviewAssignmentKey(deviceName: raw.deviceName, channelIndex: raw.channelIndex)
        let currentAssignment = config.channelPersonAssignments[assignmentKey] ?? config.channelPersonAssignments[raw.id]
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(raw.displayName)
                    .font(.callout)
                Text(raw.deviceName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .layoutPriority(1)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 4) {
                Picker("Name for \(raw.displayName)", selection: Binding(
                    get: {
                        let current = config.channelPersonAssignments[assignmentKey] ?? config.channelPersonAssignments[raw.id] ?? ""
                        return current.isEmpty || current == "__custom__" || !allPersonNames.contains(current)
                            ? (current.isEmpty ? "" : "__custom__")
                            : current
                    },
                    set: { selection in
                        config.channelPersonAssignments[assignmentKey] = selection
                        config.channelPersonAssignments.removeValue(forKey: raw.id)
                        if selection != "__custom__" { config.customChannelNames.removeValue(forKey: assignmentKey) }
                        onPersist()
                    }
                )) {
                    Text("Channel name").tag("")
                    ForEach(allPersonNames, id: \.self) { name in Text(name).tag(name) }
                    Text("Custom").tag("__custom__")
                }
                .labelsHidden()
                .frame(maxWidth: 160)
                if currentAssignment == "__custom__"
                    || (currentAssignment.map { !$0.isEmpty && !allPersonNames.contains($0) } ?? false) {
                    TextField("Custom name", text: Binding(
                        get: { config.customChannelNames[assignmentKey] ?? currentAssignment.flatMap { allPersonNames.contains($0) || $0 == "__custom__" ? nil : $0 } ?? "" },
                        set: { value in
                            config.channelPersonAssignments[assignmentKey] = "__custom__"
                            config.customChannelNames[assignmentKey] = value
                            onPersist()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
                }
            }
        }
    }

    private var alertsSection: some View {
        ModuleSettingsSection(
            "Alerts",
            footnote: "Alerts use the warning levels above and run while this tile is live. Each problem alerts once, and again if it gets worse."
        ) {
            Toggle("Alert me when a channel needs attention", isOn: $config.alertsEnabled)
            if config.alertsEnabled {
                Toggle("Play a sound", isOn: $config.alertSoundEnabled)
                Toggle("Battery low or critical", isOn: $config.alertOnBattery)
                Toggle("RF critical, interference or encryption mismatch", isOn: $config.alertOnRF)
                Toggle("Receiver loses connection", isOn: $config.alertOnConnectionLost)
                Toggle("Battery won't last the service", isOn: $config.alertOnServiceShortfall)
                    .disabled(config.serviceCheckSource == .off)
            }
        }
    }

    private var serviceCheckSection: some View {
        ModuleSettingsSection(
            "Battery check",
            footnote: config.serviceCheckSource == .off
                ? nil
                : (config.serviceCheckSource == .planningCenter
                    ? "Uses the service times of this tab's Planning Center plan. Receivers that only report a battery percentage can't be checked."
                    : "Receivers that only report a battery percentage can't be checked.")
        ) {
            ModuleSettingsRow("Service ends") {
                Picker("Service ends", selection: $config.serviceCheckSource) {
                    Text("From Planning Center").tag(ShureOverviewModuleConfig.ServiceCheckSource.planningCenter)
                    Text("At a set time").tag(ShureOverviewModuleConfig.ServiceCheckSource.fixedTime)
                    Text("Off").tag(ShureOverviewModuleConfig.ServiceCheckSource.off)
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }
            if config.serviceCheckSource == .fixedTime {
                ModuleSettingsRow("End time") {
                    DatePicker("End time", selection: serviceEndTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
            }
            if config.serviceCheckSource != .off {
                stepperRow("Spare time", value: $config.batteryReserveMinutes, in: 0...120, step: 5, text: "\(config.batteryReserveMinutes) min")
            }
        }
    }

    private var frequencyCheckSection: some View {
        ModuleSettingsSection(
            "Frequency check",
            footnote: "Flags channels set too close together, and two transmitters whose third-order intermod (2 × f1 − f2) lands on another channel. Lower the spacing for receivers in high-density mode. This checks the current plan; it doesn't scan the room."
        ) {
            Toggle("Check frequencies for conflicts", isOn: $config.frequencyCheckEnabled)
            if config.frequencyCheckEnabled {
                stepperRow("Minimum spacing", value: $config.minimumChannelSpacingKHz, in: 100...1000, step: 25, text: "\(config.minimumChannelSpacingKHz) kHz")
                stepperRow("Intermod margin", value: $config.intermodMarginKHz, in: 25...500, step: 25, text: "\(config.intermodMarginKHz) kHz")
            }
        }
    }

    /// A stepper row with its value as monospaced text beside the stepper.
    private func stepperRow(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, text: String) -> some View {
        ModuleSettingsRow(title) {
            HStack(spacing: 8) {
                Text(text)
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                Stepper(title, value: value, in: range, step: step)
                    .labelsHidden()
            }
        }
    }

    /// The fixed end time as a date today, for the time picker.
    private var serviceEndTime: Binding<Date> {
        Binding(
            get: {
                let minutes = config.serviceEndMinutesAfterMidnight
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                config.serviceEndMinutesAfterMidnight = (parts.hour ?? 12) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
