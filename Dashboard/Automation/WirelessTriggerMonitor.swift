//
//  WirelessTriggerMonitor.swift
//  Relay
//
//  Shure and Sennheiser triggers: keeps the receivers they watch connected in Live Mode,
//  through the same shared connection the tiles use, and decides when each one fires.
//

import Foundation

/// A trigger node that's linked to something, with its settings.
struct WirelessTriggerWatch: Sendable {
    let nodeID: UUID
    let isShure: Bool
    let config: DashboardGraph.WirelessTriggerConfig
}

struct WirelessTriggerFire: Equatable {
    let nodeID: UUID
    /// What happened, such as "Pastor mic, 15%".
    let text: String
    /// The battery percentage or signal level, when the fire is about one channel.
    let number: Double?
}

/// One channel as a trigger sees it.
struct WirelessTriggerReading: Equatable {
    var channelIndex: Int
    var name: String
    var batteryPercent: Double?
    /// 0–5 bars on Shure, 0–1 on Sennheiser.
    var rf: Double?
    /// 0–1, Sennheiser only.
    var audio: Double?
    /// Shure's own clip light.
    var isClipping = false
    /// Known to be on, not just "not known to be off".
    var isTransmitterOn = false
    var hasInterference = false
    var hasEncryptionProblem = false
}

struct WirelessTriggerReceiver: Equatable {
    var name: String
    /// Relay means to be connected. False outside Live Mode, so closing the connection then
    /// isn't a drop.
    var isWanted: Bool
    var isConnected: Bool
    var channels: [WirelessTriggerReading]
    /// How long it must be gone before that's a drop.
    var dropSeconds: TimeInterval = 5

    /// A socket can be open with nothing at the other end (always, with UDP), so a receiver
    /// only counts as connected while it answers.
    static func isAnswering(connected: Bool, lastHeardAt: Date?, within seconds: TimeInterval, now: Date) -> Bool {
        guard connected, let lastHeardAt else { return false }
        return now.timeIntervalSince(lastHeardAt) <= seconds
    }
}

/// Decides when triggers fire. Holds no clock and opens nothing, so tests can drive it.
struct WirelessTriggerEvaluator {
    private typealias Kind = DashboardGraph.WirelessTriggerConfig.TriggerKind

    /// A channel's problem must stay clear this long before it counts as over, so a reading
    /// that flickers around the threshold fires once.
    static let clearSeconds: TimeInterval = 30
    /// RF drops at once when a mic is switched off, but the receiver can take this long to
    /// say it's off.
    static let lowRFSeconds = ShureAxientPresenceResolver.positiveEvidenceHoldSeconds

    fileprivate struct Link {
        var wasConnected = false
        var goneFor: TimeInterval = 0
        var isDropped = false
        var isBack = false
    }

    /// One problem, from when it starts until it's over.
    private struct Episode {
        var lastActive: Date
        var hasFired = false
    }

    /// Settings are part of the key, so changing a trigger starts it fresh.
    private struct Key: Hashable {
        let nodeID: UUID
        let deviceID: UUID
        let kind: String
        /// Nil for the receiver itself.
        let channel: Int?
    }

    private var links: [UUID: Link] = [:]
    private var episodes: [Key: Episode] = [:]
    private var lastFired: [Key: Date] = [:]
    private var lowRF = ShureOverviewSustainedCondition()
    private var lastCheck: Date?

    /// What each watched trigger concluded in the last check, for the automation history. Only
    /// a report: nothing decides a fire by it.
    private(set) var checks: [GraphTriggerCheck] = []
    private var wasMet: Set<UUID> = []

    mutating func evaluate(
        _ watches: [WirelessTriggerWatch], now: Date,
        receiver: (_ deviceID: UUID, _ isShure: Bool) -> WirelessTriggerReceiver?
    ) -> [WirelessTriggerFire] {
        // A check runs every second. A longer gap means the Mac slept, which isn't time the
        // receiver was gone.
        let elapsed = lastCheck.map { min(max(now.timeIntervalSince($0), 0), 2) } ?? 0
        lastCheck = now

        var receivers: [UUID: WirelessTriggerReceiver] = [:]
        for watch in watches {
            guard let id = watch.config.deviceID, receivers[id] == nil else { continue }
            receivers[id] = receiver(id, watch.isShure)
        }
        links = links.filter { receivers[$0.key]?.isWanted == true }
        for (id, receiver) in receivers where receiver.isWanted {
            links[id, default: Link()].update(receiver, elapsed: elapsed)
        }

        let wanted = Set(watches.filter { $0.config.deviceID.flatMap { receivers[$0] }?.isWanted == true }.map(\.nodeID))
        episodes = episodes.filter { wanted.contains($0.key.nodeID) }
        lastFired = lastFired.filter { now.timeIntervalSince($0.value) < 24 * 3600 }

        checks.removeAll(keepingCapacity: true)
        defer { wasMet = Set(checks.lazy.filter { $0.state == .met }.map(\.nodeId)) }
        return watches.sorted { $0.nodeID.uuidString < $1.nodeID.uuidString }.compactMap { watch in
            guard let id = watch.config.deviceID, let receiver = receivers[id] else {
                report(watch, .notSetUp)
                return nil
            }
            guard receiver.isWanted else {
                report(watch, .noReading)
                return nil
            }
            return fire(watch, deviceID: id, receiver: receiver, now: now)
        }
    }

    private mutating func report(_ watch: WirelessTriggerWatch, _ state: AutomationCheckState, reading: Double? = nil) {
        let kind = watch.config.triggerKind
        // Shure has its own clip light, so there's no level to compare.
        let hasLimit = !kind.firesOnEdge && !(kind == .audioClip && watch.isShure)
        checks.append(GraphTriggerCheck(
            nodeId: watch.nodeID, groupKey: watch.isShure ? "moduleGroup.shure" : "moduleGroup.sennheiser", state: state,
            reading: reading, limit: hasLimit ? watch.config.effectiveThreshold(isShure: watch.isShure) : nil))
    }

    /// A trigger that fired counts as met for as long as the condition lasts, cooldown or not.
    private mutating func report(_ watch: WirelessTriggerWatch, isActive: Bool, fires: Bool, reading: Double? = nil) {
        report(watch, !isActive ? .notMet : (fires || wasMet.contains(watch.nodeID) ? .met : .coolingDown), reading: reading)
    }

    private mutating func fire(
        _ watch: WirelessTriggerWatch, deviceID: UUID, receiver: WirelessTriggerReceiver, now: Date
    ) -> WirelessTriggerFire? {
        let config = watch.config
        func key(_ channel: Int?) -> Key {
            Key(nodeID: watch.nodeID, deviceID: deviceID, kind: config.triggerKind.rawValue, channel: channel)
        }

        if config.triggerKind.watchesReceiver {
            let link = links[deviceID] ?? Link()
            let isDrop = config.triggerKind == .disconnected
            let active = isDrop ? link.isDropped : link.isBack
            let fires = starts(key(nil), active: active, clearAfter: 0, cooldown: config.cooldownSeconds, now: now)
            if link.wasConnected {
                report(watch, isActive: active, fires: fires)
            } else {
                report(watch, .noReading)
            }
            guard fires else { return nil }
            return WirelessTriggerFire(
                nodeID: watch.nodeID, text: "\(receiver.name) \(isDrop ? "disconnected" : "reconnected")", number: nil)
        }

        // Readings from before a drop are old news.
        guard receiver.isConnected else {
            report(watch, .noReading)
            return nil
        }

        if config.watchesAnyChannel {
            // Channels that go bad together make one fire, naming them all.
            var bad: [WirelessTriggerReading] = []
            var anyActive = false
            for channel in receiver.channels {
                var active = channel.isTransmitterOn && Self.holds(config, isShure: watch.isShure, channel)
                if config.triggerKind == .rfBelow {
                    active = lowRF.isSustained(
                        id: "\(watch.nodeID)|\(deviceID)|\(channel.channelIndex)", active: active, now: now, for: Self.lowRFSeconds)
                }
                if starts(key(channel.channelIndex), active: active, clearAfter: Self.clearSeconds,
                          cooldown: config.cooldownSeconds, now: now) {
                    bad.append(channel)
                }
                if active { anyActive = true }
            }
            let known = receiver.channels.filter {
                $0.isTransmitterOn && Self.hasReading(config.triggerKind, isShure: watch.isShure, $0)
            }
            if known.isEmpty {
                report(watch, .noReading)
            } else {
                let levels = known.compactMap { Self.level(config.triggerKind, isShure: watch.isShure, $0) }
                report(watch, isActive: anyActive, fires: !bad.isEmpty,
                       reading: config.triggerKind == .audioClip ? levels.max() : levels.min())
            }
            guard let first = bad.first else { return nil }
            return WirelessTriggerFire(
                nodeID: watch.nodeID,
                text: bad.map { Self.describe(config.triggerKind, isShure: watch.isShure, $0) }.joined(separator: "; "),
                number: Self.number(config.triggerKind, first))
        }

        guard let channel = receiver.channels.first(where: { $0.channelIndex == config.channelIndex }) else {
            report(watch, .noReading)
            return nil
        }
        let active = Self.holds(config, isShure: watch.isShure, channel)
        let fires: Bool
        if config.triggerKind.firesOnEdge {
            fires = starts(key(channel.channelIndex), active: active, clearAfter: 0, cooldown: config.cooldownSeconds, now: now)
        } else {
            // Battery, RF and clip on one channel fire again after each cooldown while they last.
            fires = active && cooledDown(key(channel.channelIndex), config.cooldownSeconds, now: now)
            if fires { lastFired[key(channel.channelIndex)] = now }
        }
        if Self.hasReading(config.triggerKind, isShure: watch.isShure, channel) {
            report(watch, isActive: active, fires: fires, reading: Self.level(config.triggerKind, isShure: watch.isShure, channel))
        } else {
            report(watch, .noReading)
        }
        guard fires else { return nil }
        return WirelessTriggerFire(
            nodeID: watch.nodeID,
            text: Self.describe(config.triggerKind, isShure: watch.isShure, channel),
            number: Self.number(config.triggerKind, channel))
    }

    private func cooledDown(_ key: Key, _ cooldown: Double, now: Date) -> Bool {
        guard cooldown > 0, let last = lastFired[key] else { return true }
        return now.timeIntervalSince(last) >= cooldown
    }

    /// Whether a problem fires now: once, when it starts. One that starts during the cooldown
    /// fires when the cooldown ends, if it's still there.
    private mutating func starts(
        _ key: Key, active: Bool, clearAfter: TimeInterval, cooldown: Double, now: Date
    ) -> Bool {
        guard active else {
            if let episode = episodes[key], now.timeIntervalSince(episode.lastActive) >= clearAfter { episodes[key] = nil }
            return false
        }
        var episode = episodes[key] ?? Episode(lastActive: now)
        episode.lastActive = now
        let fires = !episode.hasFired && cooledDown(key, cooldown, now: now)
        if fires {
            episode.hasFired = true
            lastFired[key] = now
        }
        episodes[key] = episode
        return fires
    }

    private static func holds(
        _ config: DashboardGraph.WirelessTriggerConfig, isShure: Bool, _ channel: WirelessTriggerReading
    ) -> Bool {
        let threshold = config.effectiveThreshold(isShure: isShure)
        switch config.triggerKind {
        case .batteryBelow: return channel.batteryPercent.map { $0 < threshold } ?? false
        case .rfBelow: return channel.rf.map { $0 < threshold } ?? false
        case .audioClip: return isShure ? channel.isClipping : (channel.audio.map { $0 >= threshold } ?? false)
        case .interference: return isShure && channel.hasInterference
        case .encryptionWarning: return isShure && channel.hasEncryptionProblem
        case .disconnected, .reconnected: return false
        }
    }

    /// Whether there's anything to judge the channel by. Without this, no battery reading would
    /// look the same as a healthy battery.
    private static func hasReading(_ kind: Kind, isShure: Bool, _ channel: WirelessTriggerReading) -> Bool {
        switch kind {
        case .batteryBelow: return channel.batteryPercent != nil
        case .rfBelow: return channel.rf != nil
        case .audioClip: return isShure || channel.audio != nil
        case .interference, .encryptionWarning: return isShure
        case .disconnected, .reconnected: return true
        }
    }

    /// The number the trigger compares with its limit, if it has one.
    private static func level(_ kind: Kind, isShure: Bool, _ channel: WirelessTriggerReading) -> Double? {
        kind == .audioClip && !isShure ? channel.audio : number(kind, channel)
    }

    private static func describe(_ kind: Kind, isShure: Bool, _ channel: WirelessTriggerReading) -> String {
        let what: String
        switch kind {
        case .batteryBelow: what = "\(Int(channel.batteryPercent ?? 0))%"
        case .rfBelow: what = isShure ? "RF \(Int(channel.rf ?? 0)) of 5" : "RF \(Int(((channel.rf ?? 0) * 100).rounded()))%"
        case .audioClip: what = "clipping"
        case .interference: what = "interference"
        case .encryptionWarning: what = "encryption mismatch"
        case .disconnected, .reconnected: what = ""
        }
        return "\(channel.name), \(what)"
    }

    private static func number(_ kind: Kind, _ channel: WirelessTriggerReading) -> Double? {
        switch kind {
        case .batteryBelow: return channel.batteryPercent
        case .rfBelow: return channel.rf
        default: return nil
        }
    }
}

private extension WirelessTriggerEvaluator.Link {
    mutating func update(_ receiver: WirelessTriggerReceiver, elapsed: TimeInterval) {
        if receiver.isConnected {
            if isDropped { isBack = true }
            isDropped = false
            wasConnected = true
            goneFor = 0
        } else if wasConnected {
            goneFor += elapsed
            if goneFor >= receiver.dropSeconds {
                isDropped = true
                isBack = false
            }
        }
    }
}

/// Keeps the receivers triggers watch connected in Live Mode. It asks the shared services, so
/// a receiver never gets a second connection, and registers as a user of each one so the last
/// tile going away doesn't close it.
@MainActor
final class WirelessTriggerConnections {
    private let consumerID = UUID()
    private let shureService: (UUID) -> ShureWirelessService?
    private let setSennheiserLive: (Bool) -> Void
    private var held: [UUID: ShureWirelessService] = [:]
    private var holdsSennheiser = false

    init(shureService: @escaping (UUID) -> ShureWirelessService?, setSennheiserLive: @escaping (Bool) -> Void) {
        self.shureService = shureService
        self.setSennheiserLive = setSennheiserLive
    }

    func reconcile(shure wanted: Set<UUID>, sennheiser: Bool, isLive: Bool) {
        let wanted = isLive ? wanted : []
        var services: [UUID: ShureWirelessService] = [:]
        for id in wanted { services[id] = shureService(id) }
        // Every check, not once: whatever else used the receiver may have closed it.
        for service in services.values {
            service.setLiveModeEnabled(true)
            service.setOverviewConsumerVisible(consumerID, visible: true)
        }
        for (id, service) in held where !services.values.contains(where: { $0 === service }) {
            held[id] = nil
            service.setOverviewConsumerVisible(consumerID, visible: false)
            if !service.hasConsumers { service.setLiveModeEnabled(false) }
        }
        held = services

        // One switch for every Sennheiser receiver, shared with the tiles, so it's only handed
        // back when Live Mode ends.
        if isLive, sennheiser {
            holdsSennheiser = true
            setSennheiserLive(true)
        } else if !isLive, holdsSennheiser {
            holdsSennheiser = false
            setSennheiserLive(false)
        }
    }
}

/// Runs the once-a-second wireless check on the main thread, where the receivers' readings live.
@MainActor
final class WirelessTriggerMonitor {
    private var evaluator = WirelessTriggerEvaluator()
    private let connections = WirelessTriggerConnections(
        shureService: { id in
            guard ExternalDevicesStore.shared.device(withID: id)?.kind == .shureWireless else { return nil }
            return ShureWirelessService.shared(for: id)
        },
        setSennheiserLive: { SennheiserWirelessService.shared.setLiveModeEnabled($0) }
    )

    nonisolated init() {}

    /// What each trigger concluded in the last check.
    var checks: [GraphTriggerCheck] { evaluator.checks }

    func check(_ watches: [WirelessTriggerWatch], now: Date) -> [WirelessTriggerFire] {
        connections.reconcile(
            shure: Set(watches.filter(\.isShure).compactMap(\.config.deviceID)),
            sennheiser: watches.contains { !$0.isShure && $0.config.deviceID != nil },
            isLive: UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled")
        )
        return evaluator.evaluate(watches, now: now) { id, isShure in
            guard let device = ExternalDevicesStore.shared.device(withID: id) else { return nil }
            if isShure { return device.kind == .shureWireless ? Self.shure(device, now: now) : nil }
            return device.kind == .sennheiserWireless ? Self.sennheiser(device, now: now) : nil
        }
    }

    /// Relay reconnects to a receiver that's been silent for 15 seconds, checking every 3.
    private static let shureAnswerSeconds: TimeInterval = 20
    /// Longer than the slowest Sennheiser model goes between Relay's requests (19 seconds).
    private static let sennheiserAnswerSeconds: TimeInterval = 30

    private static func shure(_ device: ExternalDeviceConfig, now: Date) -> WirelessTriggerReceiver {
        let service = ShureWirelessService.shared(for: device.id)
        let snapshot = service.telemetrySnapshot
        let channels = (1...max(device.effectiveShureChannelCount, 1)).map { index -> WirelessTriggerReading in
            let status = service.channelStatus.status(for: index)
            let name = ShureOverviewHub.userAssignedChannelName(for: device, channelIndex: index)
                ?? service.standardReportChannelName(for: index).flatMap { $0.isEmpty ? nil : $0 }
                ?? "CH \(index)"
            return WirelessTriggerReading(
                channelIndex: index,
                name: name,
                batteryPercent: service.standardReportBatteryPercentage(for: index).map(Double.init),
                rf: service.standardReportRfBarCount(for: index).map(Double.init),
                isClipping: service.clippedRecently(channel: index, now: now),
                isTransmitterOn: snapshot.channelSnapshot(for: index)?.transmitterState == .on,
                hasInterference: status?.interferenceDetected == true,
                hasEncryptionProblem: status?.encryptionProblem == true
            )
        }
        return WirelessTriggerReceiver(
            name: device.name,
            isWanted: service.liveModeEnabled,
            isConnected: WirelessTriggerReceiver.isAnswering(
                connected: service.isConnected, lastHeardAt: service.lastHeardAt, within: shureAnswerSeconds, now: now),
            channels: channels
        )
    }

    private static func sennheiser(_ device: ExternalDeviceConfig, now: Date) -> WirelessTriggerReceiver {
        let service = SennheiserWirelessService.shared
        let isOpen = service.connectionStateByDevice[device.id] == .connected
        // Spectera's "connected" already means it answered. After an error Relay tries it
        // again once a minute, so one missed try isn't a drop.
        let isSpectera = device.sennheiserNetworkModel?.protocolKind == .sscv2Spectera
        let channels = (service.channelsByDevice[device.id] ?? []).map { channel in
            WirelessTriggerReading(
                channelIndex: channel.channelIndex,
                name: channel.channelName.flatMap { $0.isEmpty ? nil : $0 }
                    ?? service.channelDisplayName(deviceID: device.id, channelIndex: channel.channelIndex)
                    ?? "CH \(channel.channelIndex)",
                batteryPercent: channel.batteryPercent.map(Double.init),
                rf: channel.rfLevel01,
                audio: channel.audioLevel01,
                // Sennheiser doesn't say whether a mic is on, so no signal at all counts as off.
                isTransmitterOn: channel.batteryPercent != nil && (channel.rfLevel01 ?? 1) >= 0.05
            )
        }
        return WirelessTriggerReceiver(
            name: device.name,
            isWanted: service.liveModeEnabled,
            isConnected: isSpectera ? isOpen : WirelessTriggerReceiver.isAnswering(
                connected: isOpen, lastHeardAt: service.lastHeardAt(deviceID: device.id), within: sennheiserAnswerSeconds, now: now),
            channels: channels,
            dropSeconds: isSpectera ? 70 : 5
        )
    }
}
