import Combine
import Foundation

// MARK: - Settings and log

/// Whether Relay may change a KLANG processor, and which mixes. Off until someone turns it on
/// for that processor on this Mac or iPad: it's kept here, not in the device list, so it
/// never syncs or travels in an export.
nonisolated struct KLANGControlSettings: Codable, Equatable, Sendable {
    var isEnabled = false
    /// Mixes Relay may change. Empty means none.
    var allowedMixes: Set<Int> = []

    func allows(mix: Int) -> Bool { isEnabled && allowedMixes.contains(mix) }
}

/// One change Relay sent to a processor.
nonisolated struct KLANGControlLogEntry: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable {
        case sent
        case confirmed
        case notApplied
        case unconfirmed
        case notSent
    }

    var id: UUID
    var date: Date
    var deviceID: UUID
    var mix: Int
    var mixName: String
    var input: Int
    var channelName: String
    var muted: Bool
    /// What asked for it: "Automation: Pastor Mic Off".
    var source: String
    var status: Status
    var detail: String?

    /// "Muted 3 Kick in WT 10"
    var summary: String {
        let channel = channelName.isEmpty ? "input \(input)" : "\(input) \(channelName)"
        let mixLabel = mixName.isEmpty ? "mix \(mix)" : mixName
        return "\(muted ? "Muted" : "Unmuted") \(channel) in \(mixLabel)"
    }
}

/// Per-device control settings and the log of changes Relay sent, saved in user defaults.
@MainActor
final class KLANGControlStore: ObservableObject {
    static let shared = KLANGControlStore()
    static let defaultsKey = "klang_control_v1"
    static let keptLogEntries = 200

    @Published private(set) var settingsByDevice: [UUID: KLANGControlSettings] = [:]
    /// Newest first.
    @Published private(set) var log: [KLANGControlLogEntry] = []

    private let defaults: UserDefaults

    private struct Stored: Codable {
        var settings: [UUID: KLANGControlSettings]
        var log: [KLANGControlLogEntry]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            settingsByDevice = stored.settings
            log = stored.log
        }
    }

    func settings(for deviceID: UUID) -> KLANGControlSettings {
        settingsByDevice[deviceID] ?? KLANGControlSettings()
    }

    func setEnabled(_ enabled: Bool, for deviceID: UUID) {
        settingsByDevice[deviceID, default: KLANGControlSettings()].isEnabled = enabled
        save()
    }

    func setMix(_ mix: Int, allowed: Bool, for deviceID: UUID) {
        if allowed {
            settingsByDevice[deviceID, default: KLANGControlSettings()].allowedMixes.insert(mix)
        } else {
            settingsByDevice[deviceID]?.allowedMixes.remove(mix)
        }
        save()
    }

    func entries(for deviceID: UUID) -> [KLANGControlLogEntry] {
        log.filter { $0.deviceID == deviceID }
    }

    func append(_ entry: KLANGControlLogEntry) {
        log.insert(entry, at: 0)
        if log.count > Self.keptLogEntries { log.removeLast(log.count - Self.keptLogEntries) }
        save()
    }

    func update(_ id: UUID, status: KLANGControlLogEntry.Status, detail: String?) {
        guard let index = log.firstIndex(where: { $0.id == id }),
              log[index].status != status || log[index].detail != detail else { return }
        log[index].status = status
        log[index].detail = detail
        save()
    }

    func clearLog(for deviceID: UUID) {
        log.removeAll { $0.deviceID == deviceID }
        save()
    }

    private func save() {
        let stored = Stored(settings: settingsByDevice, log: log)
        if let data = try? JSONEncoder().encode(stored) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

// MARK: - Checks

nonisolated enum KLANGMuteMode: String, Codable, CaseIterable, Sendable {
    case on
    case off
    case toggle

    var title: String {
        switch self {
        case .on: return "Mute"
        case .off: return "Unmute"
        case .toggle: return "Toggle"
        }
    }
}

/// Why Relay didn't send a change.
nonisolated enum KLANGControlRefusal: Error, Equatable, Sendable, LocalizedError {
    case noDevice
    case notKLANG(String)
    case turnedOff(String)
    case controlOff(String)
    case mixNotAllowed(device: String, mix: Int)
    case notConnected(String)
    case mixNotRead(Int)
    case unknownInput(mix: Int, input: Int)
    case rateLimited

    var errorDescription: String? {
        switch self {
        case .noDevice:
            return "Select a KLANG processor."
        case .notKLANG(let name):
            return "\(name) isn\u{2019}t a KLANG processor."
        case .turnedOff(let name):
            return "\(name) is turned off in Settings > Devices."
        case .controlOff(let name):
            return "Control is off for \(name). Turn it on in Settings > Devices."
        case .mixNotAllowed(let name, let mix):
            return "Relay isn\u{2019}t allowed to change mix \(mix) on \(name). Allow it in Settings > Devices."
        case .notConnected(let name):
            return "\(name) isn\u{2019}t connected."
        case .mixNotRead(let mix):
            return "Relay hasn\u{2019}t read mix \(mix) yet. Try again in a few seconds."
        case .unknownInput(let mix, let input):
            return "Mix \(mix) has no input \(input)."
        case .rateLimited:
            return "Too many KLANG changes at once. Relay skipped this one."
        }
    }
}

/// Lets a burst of changes through, then at most `refillPerSecond`, so a looping automation
/// can't flood a processor.
nonisolated struct KLANGWriteLimiter: Equatable, Sendable {
    static let capacity: Double = 16
    static let refillPerSecond: Double = 4

    private var tokens = Self.capacity
    private var updatedAt: Date?

    mutating func allow(now: Date) -> Bool {
        if let updatedAt {
            tokens = min(Self.capacity, tokens + max(0, now.timeIntervalSince(updatedAt)) * Self.refillPerSecond)
        }
        updatedAt = now
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }
}

extension KLANGProcessorHub {
    /// The write that sets `input` in `mix` to `mode`, or why Relay won't send it. Checks
    /// everything except the rate limit.
    static func muteWrite(
        mode: KLANGMuteMode,
        mix: Int,
        input: Int,
        device: ExternalDeviceConfig?,
        control: KLANGControlSettings,
        snapshot: KLANGProcessorClient.Snapshot?
    ) -> Result<KLANGWrite, KLANGControlRefusal> {
        guard let device else { return .failure(.noDevice) }
        guard device.kind == .klangProcessor else { return .failure(.notKLANG(device.name)) }
        guard device.isEnabled else { return .failure(.turnedOff(device.name)) }
        guard control.isEnabled else { return .failure(.controlOff(device.name)) }
        guard control.allows(mix: mix) else { return .failure(.mixNotAllowed(device: device.name, mix: mix)) }
        guard let snapshot, snapshot.phase == .online else { return .failure(.notConnected(device.name)) }
        guard let readMix = snapshot.state.mixes[mix], readMix.stateReadAt != nil else {
            return .failure(.mixNotRead(mix))
        }
        // Only inputs the processor reported, so Relay never makes up an address.
        guard let channel = readMix.channels[input] else { return .failure(.unknownInput(mix: mix, input: input)) }
        let on: Bool
        switch mode {
        case .on: on = true
        case .off: on = false
        case .toggle: on = !channel.isMuted
        }
        return .success(.channelMute(mix: mix, input: input, on: on))
    }
}
