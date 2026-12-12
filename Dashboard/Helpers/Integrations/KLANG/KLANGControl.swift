import Combine
import Foundation

// MARK: - Settings and log

/// Whether Relay may change a KLANG processor, which kinds of change, and which mixes. Off
/// until someone turns it on for that processor on this Mac or iPad: it's kept here, not in
/// the device list, so it never syncs or travels in an export.
nonisolated struct KLANGControlSettings: Codable, Equatable, Sendable {
    var isEnabled = false
    /// Mixes whose mutes and levels Relay may change. Empty means none.
    var allowedMixes: Set<Int> = []
    var allowsMutes = true
    var allowsLevels = false
    /// Engineer Cue only changes what the cue output plays, so it doesn't need an allowed mix.
    var allowsCue = true
    /// A recall changes every mix at once.
    var allowsSnapshots = false

    init(
        isEnabled: Bool = false,
        allowedMixes: Set<Int> = [],
        allowsMutes: Bool = true,
        allowsLevels: Bool = false,
        allowsCue: Bool = true,
        allowsSnapshots: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.allowedMixes = allowedMixes
        self.allowsMutes = allowsMutes
        self.allowsLevels = allowsLevels
        self.allowsCue = allowsCue
        self.allowsSnapshots = allowsSnapshots
    }

    enum CodingKeys: String, CodingKey {
        case isEnabled, allowedMixes, allowsMutes, allowsLevels, allowsCue, allowsSnapshots
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        allowedMixes = try c.decodeIfPresent(Set<Int>.self, forKey: .allowedMixes) ?? []
        allowsMutes = try c.decodeIfPresent(Bool.self, forKey: .allowsMutes) ?? true
        allowsLevels = try c.decodeIfPresent(Bool.self, forKey: .allowsLevels) ?? false
        allowsCue = try c.decodeIfPresent(Bool.self, forKey: .allowsCue) ?? true
        allowsSnapshots = try c.decodeIfPresent(Bool.self, forKey: .allowsSnapshots) ?? false
    }

    func allows(mix: Int) -> Bool { isEnabled && allowedMixes.contains(mix) }

    func allows(_ permission: KLANGPermission) -> Bool {
        guard isEnabled else { return false }
        switch permission {
        case .mutes: return allowsMutes
        case .levels: return allowsLevels
        case .cue: return allowsCue
        case .snapshots: return allowsSnapshots
        }
    }
}

/// The kinds of change control can allow one by one.
nonisolated enum KLANGPermission: String, CaseIterable, Sendable {
    case mutes
    case levels
    case cue
    case snapshots

    var title: String {
        switch self {
        case .mutes: return "Mutes"
        case .levels: return "Levels"
        case .cue: return "Engineer Cue"
        case .snapshots: return "Snapshot Recall"
        }
    }
}

/// One change Relay sent to a processor.
nonisolated struct KLANGControlLogEntry: Codable, Equatable, Sendable, Identifiable {
    enum Status: String, Codable, Sendable {
        case sent
        case confirmed
        case notApplied
        case unconfirmed
        /// Sent; the processor reports nothing that could confirm it.
        case delivered
        case notSent
    }

    var id: UUID
    var date: Date
    var deviceID: UUID
    /// "Muted 3 KICK in WT 10"
    var summary: String
    /// What asked for it: "Automation", "Button", "Cue tile".
    var source: String
    var status: Status
    var detail: String?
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
        var log: [KLANGControlLogEntry]?
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            settingsByDevice = stored.settings
            log = stored.log ?? []
        }
    }

    func settings(for deviceID: UUID) -> KLANGControlSettings {
        settingsByDevice[deviceID] ?? KLANGControlSettings()
    }

    func update(_ deviceID: UUID, _ change: (inout KLANGControlSettings) -> Void) {
        change(&settingsByDevice[deviceID, default: KLANGControlSettings()])
        save()
    }

    func setEnabled(_ enabled: Bool, for deviceID: UUID) {
        update(deviceID) { $0.isEnabled = enabled }
    }

    func setMix(_ mix: Int, allowed: Bool, for deviceID: UUID) {
        update(deviceID) {
            if allowed { $0.allowedMixes.insert(mix) } else { $0.allowedMixes.remove(mix) }
        }
    }

    func set(_ permission: KLANGPermission, allowed: Bool, for deviceID: UUID) {
        update(deviceID) {
            switch permission {
            case .mutes: $0.allowsMutes = allowed
            case .levels: $0.allowsLevels = allowed
            case .cue: $0.allowsCue = allowed
            case .snapshots: $0.allowsSnapshots = allowed
            }
        }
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

// MARK: - Commands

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

/// Something an automation, button or tile asks a processor to do. The hub turns it into a
/// `KLANGWrite` after its checks.
nonisolated enum KLANGCommand: Equatable, Sendable {
    case mute(mix: Int, input: Int, mode: KLANGMuteMode)
    case setLevel(mix: Int, input: Int, dB: Double)
    case nudgeLevel(mix: Int, input: Int, byDB: Double)
    /// The mix's output level (its master fader).
    case setMixLevel(mix: Int, dB: Double)
    case nudgeMix(mix: Int, byDB: Double)
    /// Mix 0 turns Engineer Cue off.
    case cue(mix: Int)
    case recallSnapshot(KLANGSnapshotTarget)

    var permission: KLANGPermission {
        switch self {
        case .mute: return .mutes
        case .setLevel, .nudgeLevel, .setMixLevel, .nudgeMix: return .levels
        case .cue: return .cue
        case .recallSnapshot: return .snapshots
        }
    }

    /// The mix it changes, when it changes one (cue only listens to one).
    var changedMix: Int? {
        switch self {
        case .mute(let mix, _, _), .setLevel(let mix, _, _), .nudgeLevel(let mix, _, _), .setMixLevel(let mix, _), .nudgeMix(let mix, _): return mix
        case .cue, .recallSnapshot: return nil
        }
    }
}

/// One KLANG command as set up in an automation node or a button: what to do, to which
/// processor, mix and input. The names are kept for when the processor can't be read.
struct KLANGActionConfig: Identifiable, Codable, Equatable {
    enum Kind: String, Codable, CaseIterable {
        case mute
        case setLevel
        case nudgeLevel
        case setMixLevel
        case nudgeMix
        case cue
        case cueOff
        case recallSnapshot
        case nextSnapshot
        case previousSnapshot

        var title: String {
            switch self {
            case .mute: return "Mute Input"
            case .setLevel: return "Set Input Level"
            case .nudgeLevel: return "Nudge Input Level"
            case .setMixLevel: return "Set Mix Level"
            case .nudgeMix: return "Nudge Mix Level"
            case .cue: return "Cue Mix"
            case .cueOff: return "Cue Off"
            case .recallSnapshot: return "Recall Snapshot"
            case .nextSnapshot: return "Next Snapshot"
            case .previousSnapshot: return "Previous Snapshot"
            }
        }

        var needsMix: Bool { [.mute, .setLevel, .nudgeLevel, .setMixLevel, .nudgeMix, .cue].contains(self) }
        var needsInput: Bool { [.mute, .setLevel, .nudgeLevel].contains(self) }
    }

    var id: UUID = UUID()
    var deviceId: UUID?
    var kind: Kind = .mute
    var mix: Int = 1
    var input: Int = 1
    var muteMode: KLANGMuteMode = .on
    var levelDB: Double = 0
    /// Negative lowers.
    var nudgeDB: Double = 1
    /// Numbered from 1.
    var snapshotNumber: Int = 1
    var mixName: String = ""
    var channelName: String = ""

    init(
        id: UUID = UUID(),
        deviceId: UUID? = nil,
        kind: Kind = .mute,
        mix: Int = 1,
        input: Int = 1,
        muteMode: KLANGMuteMode = .on,
        levelDB: Double = 0,
        nudgeDB: Double = 1,
        snapshotNumber: Int = 1,
        mixName: String = "",
        channelName: String = ""
    ) {
        self.id = id
        self.deviceId = deviceId
        self.kind = kind
        self.mix = mix
        self.input = input
        self.muteMode = muteMode
        self.levelDB = levelDB
        self.nudgeDB = nudgeDB
        self.snapshotNumber = snapshotNumber
        self.mixName = mixName
        self.channelName = channelName
    }

    var command: KLANGCommand {
        switch kind {
        case .mute: return .mute(mix: mix, input: input, mode: muteMode)
        case .setLevel: return .setLevel(mix: mix, input: input, dB: levelDB)
        case .nudgeLevel: return .nudgeLevel(mix: mix, input: input, byDB: nudgeDB)
        case .setMixLevel: return .setMixLevel(mix: mix, dB: levelDB)
        case .nudgeMix: return .nudgeMix(mix: mix, byDB: nudgeDB)
        case .cue: return .cue(mix: mix)
        case .cueOff: return .cue(mix: 0)
        case .recallSnapshot: return .recallSnapshot(.index(snapshotNumber))
        case .nextSnapshot: return .recallSnapshot(.next)
        case .previousSnapshot: return .recallSnapshot(.previous)
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, deviceId, kind, mix, input, muteMode, levelDB, nudgeDB, snapshotNumber, mixName, channelName
    }

    /// Every field is optional so a config saved by another version still loads.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        deviceId = try c.decodeIfPresent(UUID.self, forKey: .deviceId)
        kind = (try? c.decodeIfPresent(String.self, forKey: .kind)).flatMap { $0.flatMap(Kind.init(rawValue:)) } ?? .mute
        mix = try c.decodeIfPresent(Int.self, forKey: .mix) ?? 1
        input = try c.decodeIfPresent(Int.self, forKey: .input) ?? 1
        muteMode = (try? c.decodeIfPresent(String.self, forKey: .muteMode)).flatMap { $0.flatMap(KLANGMuteMode.init(rawValue:)) } ?? .on
        levelDB = try c.decodeIfPresent(Double.self, forKey: .levelDB) ?? 0
        nudgeDB = try c.decodeIfPresent(Double.self, forKey: .nudgeDB) ?? 1
        snapshotNumber = try c.decodeIfPresent(Int.self, forKey: .snapshotNumber) ?? 1
        mixName = try c.decodeIfPresent(String.self, forKey: .mixName) ?? ""
        channelName = try c.decodeIfPresent(String.self, forKey: .channelName) ?? ""
    }
}

// MARK: - Checks

/// Why Relay didn't send a change.
nonisolated enum KLANGControlRefusal: Error, Equatable, Sendable, LocalizedError {
    case noDevice
    case notKLANG(String)
    case turnedOff(String)
    case controlOff(String)
    case notAllowed(device: String, KLANGPermission)
    case mixNotAllowed(device: String, mix: Int)
    case notConnected(String)
    case unknownMix(Int)
    case mixNotRead(Int)
    case unknownInput(mix: Int, input: Int)
    case unknownSnapshot(Int)
    case rateLimited

    var errorDescription: String? {
        switch self {
        case .noDevice:
            return "Select a KLANG processor."
        case .notKLANG(let name):
            return "\(name) isn\u{2019}t a KLANG processor."
        case .turnedOff(let name):
            return "\(name) is turned off in Settings › External Devices."
        case .controlOff(let name):
            return "Control is off for \(name). Turn it on in Settings › External Devices."
        case .notAllowed(let name, let permission):
            return "\(permission.title) isn\u{2019}t allowed on \(name). Allow it in Settings › External Devices."
        case .mixNotAllowed(let name, let mix):
            return "Relay isn\u{2019}t allowed to change mix \(mix) on \(name). Allow it in Settings › External Devices."
        case .notConnected(let name):
            return "\(name) isn\u{2019}t connected."
        case .unknownMix(let mix):
            return "The processor has no mix \(mix)."
        case .mixNotRead(let mix):
            return "Relay hasn\u{2019}t read mix \(mix) yet. Try again in a few seconds."
        case .unknownInput(let mix, let input):
            return "Mix \(mix) has no input \(input)."
        case .unknownSnapshot(let number):
            return "Snapshot \(number) isn\u{2019}t a snapshot number. Snapshots start at 1."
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
    /// What in the settings would stop `command`, without looking at the processor. For
    /// warnings while setting a node or button up.
    static func settingsProblem(
        _ command: KLANGCommand,
        device: ExternalDeviceConfig?,
        control: KLANGControlSettings
    ) -> KLANGControlRefusal? {
        guard let device else { return .noDevice }
        guard device.kind == .klangProcessor else { return .notKLANG(device.name) }
        guard device.isEnabled else { return .turnedOff(device.name) }
        guard control.isEnabled else { return .controlOff(device.name) }
        guard control.allows(command.permission) else { return .notAllowed(device: device.name, command.permission) }
        if let mix = command.changedMix, !control.allows(mix: mix) {
            return .mixNotAllowed(device: device.name, mix: mix)
        }
        return nil
    }

    /// The write that carries out `command`, or why Relay won't send it. Checks everything
    /// except the rate limit.
    static func write(
        for command: KLANGCommand,
        device: ExternalDeviceConfig?,
        control: KLANGControlSettings,
        snapshot: KLANGProcessorClient.Snapshot?
    ) -> Result<KLANGWrite, KLANGControlRefusal> {
        if let problem = settingsProblem(command, device: device, control: control) { return .failure(problem) }
        guard let snapshot, snapshot.phase == .online else {
            return .failure(.notConnected(device?.name ?? "The processor"))
        }
        let state = snapshot.state

        /// The mix as read, for commands that change one.
        func readMix(_ number: Int) -> Result<KLANGMix, KLANGControlRefusal> {
            guard let mix = state.mixes[number], mix.stateReadAt != nil else {
                return .failure(number >= 1 && number <= state.mixCount ? .mixNotRead(number) : .unknownMix(number))
            }
            return .success(mix)
        }

        /// The input as read. Only inputs the processor reported, so Relay never makes up an address.
        func readChannel(_ number: Int, _ input: Int) -> Result<KLANGChannel, KLANGControlRefusal> {
            readMix(number).flatMap { mix in
                mix.channels[input].map { .success($0) } ?? .failure(.unknownInput(mix: number, input: input))
            }
        }

        func clampLevel(_ dB: Double) -> Double { min(KLANGWrite.maxGainDB, max(KLANGWrite.minGainDB, dB)) }
        func clampOutput(_ dB: Double) -> Double { min(KLANGWrite.maxOutputDB, max(KLANGWrite.minOutputDB, dB)) }

        switch command {
        case .mute(let mix, let input, let mode):
            return readChannel(mix, input).map { channel in
                let on: Bool
                switch mode {
                case .on: on = true
                case .off: on = false
                case .toggle: on = !channel.isMuted
                }
                return .channelMute(mix: mix, input: input, on: on)
            }
        case .setLevel(let mix, let input, let dB):
            return readChannel(mix, input).map { _ in .channelGain(mix: mix, input: input, dB: clampLevel(dB)) }
        case .nudgeLevel(let mix, let input, let delta):
            return readChannel(mix, input).map { channel in
                .channelGain(mix: mix, input: input, dB: clampLevel(max(channel.gainDB, KLANGWrite.minGainDB) + delta))
            }
        case .setMixLevel(let mix, let dB):
            return readMix(mix).map { _ in .mixOutput(mix: mix, dB: clampOutput(dB)) }
        case .nudgeMix(let mix, let delta):
            let limited = min(KLANGWrite.maxNudgeDB, max(-KLANGWrite.maxNudgeDB, delta))
            return readMix(mix).flatMap { read in
                guard let current = read.outputLevelDB else { return .failure(.mixNotRead(mix)) }
                return .success(.mixOutput(mix: mix, dB: clampOutput(max(current, KLANGWrite.minOutputDB) + limited)))
            }
        case .cue(let mix):
            guard mix == 0 || (mix >= 1 && mix <= state.mixCount) else { return .failure(.unknownMix(mix)) }
            return .success(.engineerCue(mix: mix))
        case .recallSnapshot(let target):
            if case .index(let number) = target, number < 1 { return .failure(.unknownSnapshot(number)) }
            return .success(.recallSnapshot(target))
        }
    }

    /// "Muted 3 KICK in WT 10", from what Relay knew when it sent it.
    static func summary(of write: KLANGWrite, state: KLANGProcessorState) -> String {
        func mixName(_ number: Int) -> String {
            let name = state.mixes[number]?.name ?? ""
            return name.isEmpty ? "mix \(number)" : name
        }
        func inputName(_ number: Int, _ input: Int) -> String {
            let name = state.mixes[number]?.channels[input]?.name ?? ""
            return name.isEmpty ? "input \(input)" : "\(input) \(name)"
        }
        func dB(_ value: Double) -> String {
            String(format: "%.1f dB", value).replacingOccurrences(of: "-", with: "\u{2212}")
        }
        switch write {
        case .channelMute(let mix, let input, let on):
            return "\(on ? "Muted" : "Unmuted") \(inputName(mix, input)) in \(mixName(mix))"
        case .channelGain(let mix, let input, let level):
            return "Set \(inputName(mix, input)) in \(mixName(mix)) to \(dB(level))"
        case .mixOutput(let mix, let level):
            return "Set \(mixName(mix)) output to \(dB(level))"
        case .engineerCue(let mix):
            return mix == 0 ? "Turned Engineer Cue off" : "Cued \(mixName(mix))"
        case .recallSnapshot(.index(let number)):
            return "Recalled snapshot \(number)"
        case .recallSnapshot(.next):
            return "Recalled the next snapshot"
        case .recallSnapshot(.previous):
            return "Recalled the previous snapshot"
        }
    }
}
