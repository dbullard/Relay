//
//  ConsoleBatteryNames.swift
//  Relay
//
//  Shows each Shure pack's battery level in the name of the console input it feeds:
//  DiGiCo input "Wes" shows as "Wes 80%". Off by default, set per console device.
//
//  Relay keeps the name the console had (the base name) and always sends base + suffix, so
//  suffixes never stack. Names Relay reads back from the console have its own suffix taken
//  off (`cleanReadNames`), and a base name changed on the console becomes the new base.
//  Renames sent from elsewhere in Relay (Planning Center assignments, Send All) pass through
//  `nameForOutsideRename`: the new name becomes the base and goes out with the suffix.
//  Turning the feature off, removing a mapping, leaving Live mode or quitting Relay puts the
//  base names back.
//

import Foundation
import Combine

// MARK: - Settings (saved with the console device)

/// One console input fed by one Shure receiver channel.
struct ConsoleBatteryNameMapping: Codable, Equatable, Hashable, Identifiable {
    var id = UUID()
    var consoleChannel: Int
    var shureDeviceID: UUID
    var shureChannel: Int
    /// The console's own name for the input, without Relay's suffix.
    var baseName: String
    /// The last name Relay sent to the input; nil while it shows the base name. Saved so a
    /// restart (or a crash) can still put the base name back.
    var lastSentName: String?
    /// True when Relay paired these by matching names, not the user by hand.
    var linkedByName = false

    init(id: UUID = UUID(), consoleChannel: Int, shureDeviceID: UUID, shureChannel: Int,
         baseName: String, lastSentName: String? = nil, linkedByName: Bool = false) {
        self.id = id
        self.consoleChannel = consoleChannel
        self.shureDeviceID = shureDeviceID
        self.shureChannel = shureChannel
        self.baseName = baseName
        self.lastSentName = lastSentName
        self.linkedByName = linkedByName
    }

    /// Identifies the input and Shure channel pair, for pairs the user removed.
    var pairKey: String { "\(consoleChannel)#\(shureDeviceID.uuidString)#\(shureChannel)" }

    private enum CodingKeys: String, CodingKey {
        case id, consoleChannel, shureDeviceID, shureChannel, baseName, lastSentName, linkedByName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        consoleChannel = try c.decode(Int.self, forKey: .consoleChannel)
        shureDeviceID = try c.decode(UUID.self, forKey: .shureDeviceID)
        shureChannel = try c.decode(Int.self, forKey: .shureChannel)
        baseName = try c.decodeIfPresent(String.self, forKey: .baseName) ?? ""
        lastSentName = try c.decodeIfPresent(String.self, forKey: .lastSentName)
        linkedByName = try c.decodeIfPresent(Bool.self, forKey: .linkedByName) ?? false
    }
}

/// The per-console "battery in channel names" setting.
struct ConsoleBatteryNameSettings: Codable, Equatable, Hashable {
    static let defaultStepPercent = 10
    static let defaultMinimumInterval: TimeInterval = 20
    static let stepChoices = [5, 10, 20, 25]
    static let intervalChoices: [TimeInterval] = [10, 20, 30, 60, 120]

    var isEnabled = false
    /// A new percentage is sent only once it differs from the shown one by this much.
    var stepPercent = ConsoleBatteryNameSettings.defaultStepPercent
    /// The shortest time between two renames of one input.
    var minimumInterval = ConsoleBatteryNameSettings.defaultMinimumInterval
    /// Overrides the console's default name length (`AudioConsoleModel.batteryNameLimit`).
    var nameLengthOverride: Int?
    var mappings: [ConsoleBatteryNameMapping] = []
    /// Pair Shure channels with inputs of the same name by themselves, as names come in.
    var autoLinkByName = true
    /// Pairs the user removed (`ConsoleBatteryNameMapping.pairKey`): never linked again by
    /// themselves.
    var removedPairs: [String] = []
    /// The user said "Not now" to turning the feature on for the pairs Relay found.
    var offerDismissed = false
    /// When the part shared with other Relay computers last changed (everything but
    /// `lastSentName`). Nil until this computer first sees the settings.
    var updatedAt: Date?
    /// Edit counter for the shared part: each edit is one more than any version seen, so
    /// paired computers agree which is newest whatever their clocks say.
    var revision = 0
    /// The Relay computer that made `revision` (breaks ties between equal counters).
    var revisionOrigin: String?
    /// The highest edit counter this setup includes from each Relay computer. A setup
    /// that includes this computer's current version replaces it; two setups that don't
    /// include each other's versions were edited separately and are combined.
    var seenRevisions: [String: Int] = [:]
    /// Pairs another Relay computer shared whose Shure receiver this computer doesn't have.
    /// Kept so sharing back doesn't drop them.
    var foreignMappings: [ConsoleBatteryNameShare.Mapping] = []

    init(isEnabled: Bool = false,
         stepPercent: Int = ConsoleBatteryNameSettings.defaultStepPercent,
         minimumInterval: TimeInterval = ConsoleBatteryNameSettings.defaultMinimumInterval,
         nameLengthOverride: Int? = nil,
         mappings: [ConsoleBatteryNameMapping] = [],
         autoLinkByName: Bool = true,
         removedPairs: [String] = [],
         offerDismissed: Bool = false) {
        self.isEnabled = isEnabled
        self.stepPercent = stepPercent
        self.minimumInterval = minimumInterval
        self.nameLengthOverride = nameLengthOverride
        self.mappings = mappings
        self.autoLinkByName = autoLinkByName
        self.removedPairs = removedPairs
        self.offerDismissed = offerDismissed
    }

    private enum CodingKeys: String, CodingKey {
        case isEnabled, stepPercent, minimumInterval, nameLengthOverride, mappings
        case autoLinkByName, removedPairs, offerDismissed, updatedAt, foreignMappings
        case revision, revisionOrigin, seenRevisions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        stepPercent = try c.decodeIfPresent(Int.self, forKey: .stepPercent) ?? Self.defaultStepPercent
        minimumInterval = try c.decodeIfPresent(TimeInterval.self, forKey: .minimumInterval) ?? Self.defaultMinimumInterval
        nameLengthOverride = try c.decodeIfPresent(Int.self, forKey: .nameLengthOverride)
        mappings = try c.decodeIfPresent([ConsoleBatteryNameMapping].self, forKey: .mappings) ?? []
        autoLinkByName = try c.decodeIfPresent(Bool.self, forKey: .autoLinkByName) ?? true
        removedPairs = try c.decodeIfPresent([String].self, forKey: .removedPairs) ?? []
        offerDismissed = try c.decodeIfPresent(Bool.self, forKey: .offerDismissed) ?? false
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
        foreignMappings = (try? c.decodeIfPresent([ConsoleBatteryNameShare.Mapping].self, forKey: .foreignMappings)) ?? []
        revision = try c.decodeIfPresent(Int.self, forKey: .revision) ?? 0
        revisionOrigin = try c.decodeIfPresent(String.self, forKey: .revisionOrigin)
        seenRevisions = try c.decodeIfPresent([String: Int].self, forKey: .seenRevisions) ?? [:]
    }

    /// Whether this setup holds anything a user or automatic linking chose.
    var hasContent: Bool {
        isEnabled || !mappings.isEmpty || !removedPairs.isEmpty || !foreignMappings.isEmpty
    }

    /// Everything shared with other Relay computers, as text: two settings with the same
    /// fingerprint share the same setup.
    var sharedFingerprint: String {
        var copy = self
        copy.updatedAt = nil
        copy.revision = 0
        copy.revisionOrigin = nil
        copy.seenRevisions = [:]
        copy.removedPairs.sort()
        for index in copy.mappings.indices { copy.mappings[index].lastSentName = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(copy)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Whether to offer turning the feature on: Relay linked inputs by name and the user
    /// hasn't answered yet.
    var shouldOfferToTurnOn: Bool {
        !isEnabled && !offerDismissed && mappings.contains(where: \.linkedByName)
    }

    /// Removes a mapping and remembers the pair, so automatic linking doesn't add it back.
    mutating func removeMapping(id: UUID) {
        guard let index = mappings.firstIndex(where: { $0.id == id }) else { return }
        let key = mappings[index].pairKey
        if !removedPairs.contains(key) { removedPairs.append(key) }
        mappings.remove(at: index)
    }

    /// Puts back a mapping removed a moment ago (Undo). `forgetRemoval` drops the pair from
    /// `removedPairs` again when the removal is what put it there.
    mutating func restoreMapping(_ mapping: ConsoleBatteryNameMapping, at index: Int, forgetRemoval: Bool) {
        guard !mappings.contains(where: { $0.id == mapping.id }) else { return }
        if forgetRemoval { removedPairs.removeAll { $0 == mapping.pairKey } }
        var restored = mapping
        // Removing it may already have put the plain name back; send the level again.
        restored.lastSentName = nil
        mappings.insert(restored, at: min(max(0, index), mappings.count))
    }

    /// Adds mappings the user asked for (Match by Name), forgetting any earlier removal.
    mutating func addMappings(_ added: [ConsoleBatteryNameMapping]) {
        let keys = Set(added.map(\.pairKey))
        removedPairs.removeAll { keys.contains($0) }
        mappings.append(contentsOf: added)
    }

    /// One mapping per console input: the first wins if the list has two for the same input.
    var effectiveMappings: [ConsoleBatteryNameMapping] {
        var seen = Set<Int>()
        return mappings.filter { seen.insert($0.consoleChannel).inserted }
    }
}

// MARK: - Console name limits

extension AudioConsoleModel {
    /// The longest channel name Relay sends to this console with a battery suffix, or nil
    /// when Relay can't rename its channels. Counted in UTF-8 bytes, so a non-ASCII name
    /// never overruns a byte-sized field.
    var batteryNameLimit: Int? {
        guard capabilities.channelNameChange == .supported else { return nil }
        switch self {
        case .digico: return 12
        case .behringerX32, .midasM32: return 12
        case .allenHeathDlive: return 16
        case .allenHeathAvantis: return 8
        case .yamahaDm7, .yamahaRivage: return 8
        case .behringerWing: return 16
        default: return nil
        }
    }

    /// Where `batteryNameLimit` comes from, shown under the name length setting.
    var batteryNameLimitSource: String {
        switch self {
        case .digico:
            return "DiGiCo publishes no name length. 12 is a guess; check a renamed input on the console and change it if the end is cut off."
        case .behringerX32, .midasM32:
            return "X32/M32 channel names hold 12 characters (X32 OSC protocol)."
        case .allenHeathDlive:
            return "The dLive MIDI protocol states no limit; Relay sends up to 16 characters."
        case .allenHeathAvantis:
            return "Avantis channel names hold 8 characters (Avantis MIDI TCP protocol)."
        case .yamahaDm7, .yamahaRivage:
            return "Yamaha input labels hold 8 characters (DM7 and RIVAGE PM OSC specifications)."
        case .behringerWing:
            return "WING channel names hold 16 characters (unofficial WING OSC documentation)."
        default:
            return "Relay can't rename this console's channels."
        }
    }
}

extension ExternalDeviceConfig {
    /// Whether this console can show battery levels in its channel names.
    var supportsBatteryNames: Bool {
        kind == .audioConsole && audioConsoleModel?.batteryNameLimit != nil
    }

    /// Names this device the same way on every Relay computer (each has its own ids): kind
    /// and address, else kind, name and model.
    var batteryShareKey: String {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !address.isEmpty { return "\(kind.rawValue)|\(address)|\(port)" }
        let model = (consoleModelIdentifier ?? shureModelIdentifier ?? "").lowercased()
        return "\(kind.rawValue)|name:\(name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())|model:\(model)"
    }

    /// A Shure in-ear transmitter (PSM 1000 P10T, PSM 900). Its channels are monitor mixes,
    /// often named like the mic of the same person, and it reports no pack battery.
    var isShureInEarTransmitter: Bool {
        guard kind == .shureWireless else { return false }
        let model = (shureModelIdentifier ?? "").uppercased()
        let upperName = name.uppercased()
        return model.contains("P10T") || model.contains("PSM")
            || upperName.contains("P10T") || upperName.contains("PSM")
    }

    /// A Shure receiver whose channels are mic packs with a battery to show.
    var isShureMicReceiver: Bool {
        kind == .shureWireless && !isShureInEarTransmitter
    }

    /// The name length used for battery names: the user's override, else the model's limit.
    var batteryNameLength: Int? {
        guard let limit = audioConsoleModel?.batteryNameLimit else { return nil }
        if let override = batteryNames?.nameLengthOverride, override >= 4 { return override }
        return limit
    }
}

// MARK: - Levels and names

/// What a console name shows for one pack.
enum ConsoleBatteryLevel: Equatable, Hashable {
    /// An exact percentage, 0-100 (Shure SB rechargeable packs).
    case percent(Int)
    /// Bars, 0-5: AA packs only report bars.
    case bars(Int)
    /// Nothing: the pack is off or out of range, the receiver isn't reachable, or there's
    /// no reading yet. The input shows its base name, never a stale percentage.
    case none
}

/// One Shure channel's battery state, as the planner needs it.
struct ConsoleBatteryReading: Equatable {
    var receiverConnected: Bool
    /// True on, false off, nil unknown.
    var transmitterOn: Bool?
    var percent: Int?
    /// True when `percent` was worked out from bars (AA packs).
    var isApproximate: Bool

    init(receiverConnected: Bool, transmitterOn: Bool?, percent: Int?, isApproximate: Bool = false) {
        self.receiverConnected = receiverConnected
        self.transmitterOn = transmitterOn
        self.percent = percent
        self.isApproximate = isApproximate
    }

    /// Whether the receiver has said enough to trust `level` (it's connected, and has
    /// reported the transmitter or a battery reading).
    var isSettled: Bool {
        receiverConnected && (transmitterOn != nil || percent != nil)
    }

    var level: ConsoleBatteryLevel {
        guard receiverConnected, transmitterOn != false, let percent else { return .none }
        if isApproximate {
            // Shure gives bars as 0-5 and Relay turns them into bars × 20%.
            let bars = Int((Double(percent) / 20.0).rounded())
            return .bars(min(5, max(0, bars)))
        }
        return .percent(min(100, max(0, percent)))
    }
}

enum ConsoleBatteryNameFormat {
    /// " 80%" for a percentage, " 3/5" for bars, nothing otherwise.
    static func suffix(for level: ConsoleBatteryLevel) -> String {
        switch level {
        case .percent(let value): return " \(value)%"
        case .bars(let bars): return " \(bars)/5"
        case .none: return ""
        }
    }

    /// Base name plus suffix in at most `maxLength` UTF-8 bytes. The base is cut, never the
    /// suffix. A suffix already on `base` is taken off first, so suffixes never stack.
    static func compose(base: String, level: ConsoleBatteryLevel, maxLength: Int) -> String {
        let cleanBase = strip(base)
        let suffix = suffix(for: level)
        guard !suffix.isEmpty else { return fit(cleanBase, maxBytes: maxLength) }
        let room = maxLength - suffix.utf8.count
        let cutBase = room > 0 ? fit(cleanBase, maxBytes: room) : ""
        let trimmedBase = cutBase.trimmingCharacters(in: .whitespaces)
        if trimmedBase.isEmpty {
            return fit(String(suffix.dropFirst()), maxBytes: maxLength)
        }
        return trimmedBase + suffix
    }

    /// The longest start of `text` that fits in `maxBytes` UTF-8 bytes, cut on a whole
    /// character.
    static func fit(_ text: String, maxBytes: Int) -> String {
        guard maxBytes > 0 else { return "" }
        guard text.utf8.count > maxBytes else { return text }
        var result = ""
        var used = 0
        for character in text {
            let size = String(character).utf8.count
            if used + size > maxBytes { break }
            result.append(character)
            used += size
        }
        return result
    }

    /// `name` without a trailing Relay suffix (" 80%", " 3/5"). A name that is only a
    /// suffix ("80%") becomes empty.
    static func strip(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard let (range, _) = suffixMatch(in: trimmed) else { return trimmed }
        return String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    /// The level a name's Relay suffix shows, or nil if it has none.
    static func level(inName name: String) -> ConsoleBatteryLevel? {
        suffixMatch(in: name.trimmingCharacters(in: .whitespaces))?.level
    }

    /// The trailing suffix: a space (or the start) then 0-100 and "%", or 0-5 then "/5".
    private static func suffixMatch(in name: String) -> (range: Range<String.Index>, level: ConsoleBatteryLevel)? {
        guard let last = name.last else { return nil }
        let token: Substring
        if let space = name.lastIndex(of: " ") {
            token = name[name.index(after: space)...]
        } else {
            token = name[...]
        }
        let tokenStart = token.startIndex
        // Include the space before the token, when there is one.
        let start = tokenStart > name.startIndex ? name.index(before: tokenStart) : tokenStart
        if last == "%" {
            let digits = token.dropLast()
            guard (1...3).contains(digits.count), digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(digits), (0...100).contains(value) else { return nil }
            return (start..<name.endIndex, .percent(value))
        }
        if token.count == 3, token.hasSuffix("/5"), let first = token.first,
           first.isASCII, let bars = first.wholeNumberValue, (0...5).contains(bars) {
            return (start..<name.endIndex, .bars(bars))
        }
        return nil
    }

    /// The name a console input has after Relay reads it back, for a mapped input: Relay's
    /// own name maps back to the base name; anything else is the user's new base name.
    /// `adoptedBase` is set when the base name changed on the console.
    static func cleanReadName(_ raw: String, mapping: ConsoleBatteryNameMapping) -> (name: String, adoptedBase: String?) {
        let read = raw.trimmingCharacters(in: .whitespaces)
        let base = mapping.baseName
        guard !read.isEmpty else { return (read, nil) }
        if let sent = mapping.lastSentName, !sent.isEmpty {
            // What Relay sent, or the start of it if the console kept fewer characters.
            if read == sent || (sent.hasPrefix(read) && read.count > strip(sent).count) {
                return (base, nil)
            }
        }
        let stripped = strip(read)
        if stripped == base || stripped.isEmpty { return (base, nil) }
        return (stripped, stripped)
    }
}

// MARK: - Planner (pure; the service below does the sending)

/// What Relay knows about one console input between ticks.
struct ConsoleBatteryChannelState: Equatable {
    /// The level the console name shows now.
    var shownLevel: ConsoleBatteryLevel
    var lastSentAt: Date?
    /// False until Relay has sent this input once since it started: the console may still
    /// show a name from before a restart.
    var hasSynced = false
}

struct ConsoleBatteryRename: Equatable {
    let mappingID: UUID
    let consoleChannel: Int
    let name: String
    let level: ConsoleBatteryLevel
}

enum ConsoleBatteryNamePlanner {
    /// Whether a new level is worth a rename. A level that moved less than `step` since the
    /// last rename, or any change within `minimumInterval` of it, waits.
    static func shouldSend(desired: ConsoleBatteryLevel, shown: ConsoleBatteryLevel,
                           lastSentAt: Date?, now: Date,
                           step: Int, minimumInterval: TimeInterval) -> Bool {
        guard desired != shown else { return false }
        if let lastSentAt, now.timeIntervalSince(lastSentAt) < minimumInterval { return false }
        if case .percent(let old) = shown, case .percent(let new) = desired {
            return abs(new - old) >= max(1, step)
        }
        // Bars changed, the pack went on or off, or exact and bars swapped.
        return true
    }

    /// The state for a mapping Relay hasn't seen since it started.
    static func initialState(for mapping: ConsoleBatteryNameMapping) -> ConsoleBatteryChannelState {
        let shown = mapping.lastSentName.flatMap { ConsoleBatteryNameFormat.level(inName: $0) } ?? .none
        return ConsoleBatteryChannelState(shownLevel: shown, lastSentAt: nil, hasSynced: false)
    }

    /// The renames due now. `states` is updated for every rename returned; the caller sends
    /// them and saves the names.
    static func plan(settings: ConsoleBatteryNameSettings,
                     maxLength: Int,
                     readings: [UUID: ConsoleBatteryReading],
                     states: inout [UUID: ConsoleBatteryChannelState],
                     now: Date,
                     waitForReadings: Bool = false) -> [ConsoleBatteryRename] {
        var renames: [ConsoleBatteryRename] = []
        // An input with no known name is left alone: renaming it would wipe the real name.
        for mapping in settings.effectiveMappings where !mapping.baseName.isEmpty {
            let desired = readings[mapping.id]?.level ?? .none
            var state = states[mapping.id] ?? initialState(for: mapping)
            let shownName = mapping.lastSentName ?? mapping.baseName
            let target = ConsoleBatteryNameFormat.compose(base: mapping.baseName, level: desired, maxLength: maxLength)

            // Just after start, wait for the receiver rather than wiping a name that is
            // about to be sent again.
            if !state.hasSynced, waitForReadings, readings[mapping.id]?.isSettled != true {
                states[mapping.id] = state
                continue
            }
            let send: Bool
            if !state.hasSynced {
                // Once after start: put the console in step, unless there's nothing to show
                // and Relay never changed the name.
                send = !(desired == .none && mapping.lastSentName == nil)
            } else if shownName != ConsoleBatteryNameFormat.compose(base: mapping.baseName, level: state.shownLevel, maxLength: maxLength) {
                // The base name or the length changed: send the new name now.
                send = true
            } else {
                send = shouldSend(desired: desired, shown: state.shownLevel, lastSentAt: state.lastSentAt,
                                  now: now, step: settings.stepPercent, minimumInterval: settings.minimumInterval)
            }
            state.hasSynced = true
            if send {
                renames.append(ConsoleBatteryRename(mappingID: mapping.id, consoleChannel: mapping.consoleChannel,
                                                    name: target, level: desired))
                state.shownLevel = desired
                state.lastSentAt = now
            }
            states[mapping.id] = state
        }
        return renames
    }

    /// Base-name renames for every input that shows something else.
    static func restorePlan(for mappings: [ConsoleBatteryNameMapping], maxLength: Int) -> [ConsoleBatteryRename] {
        mappings.compactMap { mapping in
            guard let sent = mapping.lastSentName, sent != mapping.baseName, !mapping.baseName.isEmpty else { return nil }
            return ConsoleBatteryRename(
                mappingID: mapping.id, consoleChannel: mapping.consoleChannel,
                name: ConsoleBatteryNameFormat.fit(mapping.baseName, maxBytes: maxLength), level: .none
            )
        }
    }

    /// Inputs to put back when the settings change from `old` to `new`: the feature turned
    /// off, a mapping removed, or a mapping moved to another input.
    static func restoresForChange(from old: ConsoleBatteryNameSettings?, to new: ConsoleBatteryNameSettings?,
                                  maxLength: Int) -> [ConsoleBatteryRename] {
        guard let old, old.isEnabled else { return [] }
        let oldMappings = old.effectiveMappings
        guard let new, new.isEnabled else {
            return restorePlan(for: oldMappings, maxLength: maxLength)
        }
        let newByID = Dictionary(new.effectiveMappings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let gone = oldMappings.filter { mapping in
            guard let current = newByID[mapping.id] else { return true }
            return current.consoleChannel != mapping.consoleChannel
        }
        return restorePlan(for: gone, maxLength: maxLength)
    }
}

// MARK: - Auto-mapping by name

enum ConsoleBatteryAutoMapper {
    struct ShureChannel: Equatable {
        let deviceID: UUID
        let channel: Int
        let name: String
        /// A pack is on and talking to this channel right now, as far as Relay can tell.
        var transmitterOn = false

        var key: String { "\(deviceID)-\(channel)" }
    }

    /// What Match by Name found: the new pairs, and the names it couldn't pair on its own.
    struct MatchReport: Equatable {
        var mappings: [ConsoleBatteryNameMapping] = []
        /// Mic names two or more packs share, where Relay picked one (the pack that was on,
        /// else the first) for the user to check.
        var guessedMicNames: [String] = []
        /// Mic names two or more packs share, left unpaired.
        var sharedMicNames: [String] = []
        /// Console names two or more inputs share, so the mic could go to either.
        var sharedInputNames: [String] = []
    }

    /// Lowercased letters and digits only, so "Wes HH" and "wes-hh" match.
    static func normalized(_ name: String) -> String {
        String(ConsoleBatteryNameFormat.strip(name).lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Names that say nothing about who uses the channel: a console's or a receiver's own
    /// default ("CH 1", "Input 03", "AD4Q-2"). Labels someone chose, like "WL 3" or "Mic 2",
    /// aren't generic: they pair when both sides use the same one.
    static func isGeneric(_ name: String) -> Bool {
        let n = normalized(name)
        if n.isEmpty { return true }
        // A receiver's own default ("AD4Q-3", "ULXD4D 2").
        let receiverModels = ["ad4", "anx4", "adt", "ulxd", "qlxd", "slxd", "p10t", "psm"]
        if receiverModels.contains(where: { n.hasPrefix($0) }), n.last?.isNumber == true { return true }
        let letters = n.prefix { $0.isLetter }
        let rest = n.dropFirst(letters.count)
        guard !rest.isEmpty, rest.allSatisfy(\.isNumber) else { return false }
        let consoleDefaults: Set<String> = ["", "ch", "chan", "channel", "in", "input", "inp"]
        return consoleDefaults.contains(String(letters))
    }

    /// The numbers in a name, in order: "WL 12" has [12], "Wes" none.
    private static func numbers(in name: String) -> [Int] {
        ConsoleBatteryNameFormat.strip(name)
            .split(whereSeparator: { !$0.isNumber })
            .compactMap { Int($0) }
    }

    /// One name is the start of the other, and the shorter has at least 4 letters or digits.
    private static func isCutOff(_ a: String, _ b: String) -> Bool {
        min(a.count, b.count) >= 4 && (a.hasPrefix(b) || b.hasPrefix(a))
    }

    /// Whether two names could be the same person or source, by the rules `match` links by.
    /// Beyond an exact match, both must carry the same numbers, so "WL 1" never matches
    /// "WL 10" and "ACO 1" never matches "ACO 2".
    static func namesMatch(_ a: String, _ b: String) -> Bool {
        let x = normalized(a), y = normalized(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        if x == y { return true }
        guard numbers(in: a) == numbers(in: b) else { return false }
        if isCutOff(x, y) { return true }
        let word = firstWord(a)
        return word.count >= 2 && word == firstWord(b)
    }

    private static func firstWord(_ name: String) -> String {
        let word = ConsoleBatteryNameFormat.strip(name).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).first ?? ""
        return word.lowercased()
    }

    /// New mappings for Shure channels whose name matches exactly one console input's name.
    static func suggest(consoleNames: [Int: String], shureChannels: [ShureChannel],
                        existing: [ConsoleBatteryNameMapping]) -> [ConsoleBatteryNameMapping] {
        match(consoleNames: consoleNames, shureChannels: shureChannels, existing: existing).mappings
    }

    /// Pairs Shure channels with console inputs by name. Exact matches (ignoring case, spaces
    /// and punctuation) come first, then a name cut off by the receiver ("Pastor M"), then a
    /// matching first word ("Wes HH" and "Wes Vox"); the last two need the same numbers.
    /// Inputs and Shure channels already mapped are left alone.
    ///
    /// When several packs share the matching name, the one whose pack is on wins. If none or
    /// several are on, `guessSharedMics` picks the one on the receiver that matched the most
    /// mics (for Match by Name, where the user sees and checks it); otherwise the input is left
    /// for the user. An input whose name
    /// two inputs share is never guessed.
    static func match(consoleNames: [Int: String], shureChannels: [ShureChannel],
                      existing: [ConsoleBatteryNameMapping], guessSharedMics: Bool = false) -> MatchReport {
        let takenInputs = Set(existing.map(\.consoleChannel))
        let takenShure = Set(existing.map { "\($0.shureDeviceID)-\($0.shureChannel)" })
        let inputs = consoleNames
            .filter { !takenInputs.contains($0.key) && !isGeneric($0.value) }
        let candidates = shureChannels.filter { !takenShure.contains($0.key) && !isGeneric($0.name) }
        var report = MatchReport()
        var sharedInputs: Set<String> = []

        func input(for shure: ShureChannel) -> Int? {
            let key = normalized(shure.name)
            let exact = inputs.filter { normalized($0.value) == key }.map(\.key)
            if exact.count == 1 { return exact[0] }
            if exact.count > 1 {
                sharedInputs.insert(ConsoleBatteryNameFormat.strip(consoleNames[exact.min()!] ?? shure.name))
                return nil
            }
            let sameNumbers = inputs.filter { numbers(in: $0.value) == numbers(in: shure.name) }
            // Receivers keep 8 characters and consoles 8 to 16: "Pastor M" is "Pastor Michael".
            let cut = sameNumbers.filter { isCutOff(normalized($0.value), key) }.map(\.key)
            if cut.count == 1 { return cut[0] }
            if cut.count > 1 { return nil }
            let word = firstWord(shure.name)
            guard word.count >= 2 else { return nil }
            let partial = sameNumbers.filter { firstWord($0.value) == word }.map(\.key)
            return partial.count == 1 ? partial[0] : nil
        }

        var claims: [Int: [ShureChannel]] = [:]
        for shure in candidates {
            if let target = input(for: shure) { claims[target, default: []].append(shure) }
        }
        // How many mics each receiver matched: with packs off, a shared name goes to the receiver
        // whose other channels line up with the console too (a quad of "WL 1"-"WL 4" over four
        // single receivers that happen to carry the same names).
        let matchedPerReceiver = Dictionary(claims.values.joined().map { ($0.deviceID, 1) }, uniquingKeysWith: +)
        for input in claims.keys.sorted() {
            guard let claimants = claims[input], !claimants.isEmpty else { continue }
            let chosen: ShureChannel
            if claimants.count == 1 {
                chosen = claimants[0]
            } else {
                let name = ConsoleBatteryNameFormat.strip(claimants[0].name)
                let on = claimants.filter(\.transmitterOn)
                if on.count == 1 {
                    chosen = on[0]
                } else if guessSharedMics {
                    let pool = on.isEmpty ? claimants : on
                    let best = pool.map { matchedPerReceiver[$0.deviceID] ?? 0 }.max() ?? 0
                    chosen = pool.first { (matchedPerReceiver[$0.deviceID] ?? 0) == best } ?? claimants[0]
                    report.guessedMicNames.append(name)
                } else {
                    report.sharedMicNames.append(name)
                    continue
                }
            }
            report.mappings.append(ConsoleBatteryNameMapping(
                consoleChannel: input, shureDeviceID: chosen.deviceID, shureChannel: chosen.channel,
                baseName: ConsoleBatteryNameFormat.strip(consoleNames[input] ?? ""),
                linkedByName: true
            ))
        }
        report.sharedInputNames = sharedInputs.sorted()
        return report
    }

    /// The best free input for a mic added by hand: one whose name matches, else the first
    /// input with no pair yet.
    static func bestInput(for shure: ShureChannel, consoleNames: [Int: String],
                          existing: [ConsoleBatteryNameMapping]) -> Int {
        let used = Set(existing.map(\.consoleChannel))
        if let named = match(consoleNames: consoleNames, shureChannels: [shure], existing: existing).mappings.first {
            return named.consoleChannel
        }
        let free = consoleNames.keys.sorted().filter { !used.contains($0) }
        return free.first(where: { !isGeneric(consoleNames[$0] ?? "") }) ?? free.first ?? ((used.max() ?? 0) + 1)
    }

    /// The console's names as Relay last read them (DiGiCo show data, or the X32 and Allen &
    /// Heath name sync).
    static func consoleNames(for device: ExternalDeviceConfig) -> [Int: String] {
        if device.audioConsoleModel == .digico || !device.digicoInputChannels.isEmpty {
            let names = Dictionary(device.digicoInputChannels.map { ($0.channel, $0.name) },
                                   uniquingKeysWith: { first, _ in first })
            if !names.isEmpty { return names }
        }
        return ConsoleDeviceDataAdapter.syncedChannelNamesByChannel(deviceId: device.id)
    }

    /// Whether a pack is on for a receiver channel, from a receiver Relay is already watching.
    /// Never connects to one.
    static func transmitterOn(deviceID: UUID, channel: Int) -> Bool {
        guard let service = ShureWirelessService.existing(for: deviceID), service.isConnected else { return false }
        return service.telemetrySnapshot.channelSnapshot(for: channel)?.transmitterPresent == true
    }

    /// Every Shure mic receiver channel, with the name the receiver last reported. In-ear
    /// transmitters are left out: they report no pack battery.
    static func shureChannels(devices: [ExternalDeviceConfig], store: ExternalDevicesStore) -> [ShureChannel] {
        devices.filter(\.isShureMicReceiver).flatMap { device in
            (1...max(1, device.effectiveShureChannelCount)).map { channel in
                let name = store.cachedShureChannelName(deviceID: device.id, channelIndex: channel)
                    ?? device.shureChannelNames[channel] ?? ""
                return ShureChannel(deviceID: device.id, channel: channel, name: name,
                                    transmitterOn: transmitterOn(deviceID: device.id, channel: channel))
            }
        }
    }

    /// Every Shure mic receiver channel, named only from what the receiver reported since
    /// Relay started ("" if nothing yet). Automatic linking uses these, never a name saved
    /// last week.
    static func freshShureChannels(devices: [ExternalDeviceConfig], store: ExternalDevicesStore) -> [ShureChannel] {
        devices.filter(\.isShureMicReceiver).flatMap { device in
            (1...max(1, device.effectiveShureChannelCount)).map { channel in
                let name = store.cachedShureChannelName(deviceID: device.id, channelIndex: channel)
                    ?? ShureWirelessService.cachedChannelName(deviceID: device.id, channelIndex: channel) ?? ""
                return ShureChannel(deviceID: device.id, channel: channel, name: name,
                                    transmitterOn: transmitterOn(deviceID: device.id, channel: channel))
            }
        }
    }
}

// MARK: - Sharing with other Relay computers

/// One console's battery-name setup as shared with paired Relay computers. Devices are named
/// by `batteryShareKey`, since each computer has its own ids for them. What each input shows
/// right now (`lastSentName`) stays on the computer that renamed it.
struct ConsoleBatteryNameShare: Codable, Equatable {
    struct Mapping: Codable, Equatable, Hashable {
        var consoleChannel: Int
        var shureKey: String
        var shureChannel: Int
        var baseName: String
        var linkedByName: Bool
    }

    var consoleKey: String
    var updatedAt: Date
    var revision: Int
    var origin: String
    var seenRevisions: [String: Int]
    var isEnabled: Bool
    var stepPercent: Int
    var minimumInterval: TimeInterval
    var nameLengthOverride: Int?
    var autoLinkByName: Bool
    var offerDismissed: Bool
    var mappings: [Mapping]
    /// "input#shureKey#channel"
    var removedPairs: [String]

    /// The share for one console, or nil before its settings were first dated.
    static func export(console: ExternalDeviceConfig, devices: [ExternalDeviceConfig]) -> ConsoleBatteryNameShare? {
        guard let settings = console.batteryNames, let updatedAt = settings.updatedAt else { return nil }
        let keysByID = Dictionary(devices.map { ($0.id, $0.batteryShareKey) }, uniquingKeysWith: { first, _ in first })
        let mappings = settings.mappings.compactMap { mapping -> Mapping? in
            guard let key = keysByID[mapping.shureDeviceID] else { return nil }
            return Mapping(consoleChannel: mapping.consoleChannel, shureKey: key, shureChannel: mapping.shureChannel,
                           baseName: mapping.baseName, linkedByName: mapping.linkedByName)
        } + settings.foreignMappings
        let removed = settings.removedPairs.compactMap { pair -> String? in
            let parts = pair.split(separator: "#", omittingEmptySubsequences: false)
            guard parts.count == 3, let id = UUID(uuidString: String(parts[1])), let key = keysByID[id] else { return nil }
            return "\(parts[0])#\(key)#\(parts[2])"
        }
        return ConsoleBatteryNameShare(
            consoleKey: console.batteryShareKey, updatedAt: updatedAt,
            revision: settings.revision, origin: settings.revisionOrigin ?? "",
            seenRevisions: settings.seenRevisions, isEnabled: settings.isEnabled,
            stepPercent: settings.stepPercent, minimumInterval: settings.minimumInterval,
            nameLengthOverride: settings.nameLengthOverride, autoLinkByName: settings.autoLinkByName,
            offerDismissed: settings.offerDismissed, mappings: mappings, removedPairs: removed
        )
    }

    /// This share as local settings. Local ids and what each input shows now are kept for
    /// pairs both sides have; pairs on a receiver this computer lacks go to
    /// `foreignMappings`.
    func settings(replacing local: ConsoleBatteryNameSettings?, devices: [ExternalDeviceConfig]) -> ConsoleBatteryNameSettings {
        let idsByKey = Dictionary(devices.filter { $0.kind == .shureWireless }.map { ($0.batteryShareKey, $0.id) },
                                  uniquingKeysWith: { first, _ in first })
        var result = local ?? ConsoleBatteryNameSettings()
        result.isEnabled = isEnabled
        result.stepPercent = stepPercent
        result.minimumInterval = minimumInterval
        result.nameLengthOverride = nameLengthOverride
        result.autoLinkByName = autoLinkByName
        result.offerDismissed = offerDismissed
        result.updatedAt = updatedAt
        result.revision = revision
        result.revisionOrigin = origin
        result.seenRevisions = Self.mergedSeen(local?.seenRevisions ?? [:], seenRevisions, origin: origin, revision: revision)

        let localMappings = local?.mappings ?? []
        var mappings: [ConsoleBatteryNameMapping] = []
        var foreign: [Mapping] = []
        for shared in self.mappings {
            guard let shureID = idsByKey[shared.shureKey] else {
                foreign.append(shared)
                continue
            }
            var mapping = ConsoleBatteryNameMapping(
                consoleChannel: shared.consoleChannel, shureDeviceID: shureID, shureChannel: shared.shureChannel,
                baseName: shared.baseName, linkedByName: shared.linkedByName
            )
            if let same = localMappings.first(where: {
                $0.consoleChannel == shared.consoleChannel && $0.shureDeviceID == shureID && $0.shureChannel == shared.shureChannel
            }) {
                mapping.id = same.id
                mapping.lastSentName = same.lastSentName
            }
            mappings.append(mapping)
        }
        result.mappings = mappings
        result.foreignMappings = foreign
        result.removedPairs = removedPairs.compactMap { pair in
            let parts = pair.split(separator: "#", omittingEmptySubsequences: false)
            guard parts.count >= 3, let channel = parts.last, let input = parts.first else { return nil }
            let key = parts.dropFirst().dropLast().joined(separator: "#")
            guard let id = idsByKey[key] else { return nil }
            return "\(input)#\(id.uuidString)#\(channel)"
        }
        return result
    }
}

extension ConsoleBatteryNameShare {
    /// Whether version (`revision`, `origin`) is newer than (`otherRevision`, `otherOrigin`):
    /// the higher counter wins, and for equal counters the same computer wins everywhere.
    static func isNewer(revision: Int, origin: String, than otherRevision: Int, _ otherOrigin: String) -> Bool {
        revision != otherRevision ? revision > otherRevision : origin > otherOrigin
    }

    static func mergedSeen(_ a: [String: Int], _ b: [String: Int], origin: String, revision: Int) -> [String: Int] {
        var seen = a.merging(b) { max($0, $1) }
        seen[origin] = max(seen[origin] ?? 0, revision)
        return seen
    }

    /// Two setups edited separately, combined so neither computer's pairs are lost. Pairs
    /// on different inputs are all kept; for the same input a pair made by hand beats an
    /// automatic one, else `incomingWins` decides. Removed pairs from both are kept. When
    /// the two computers never swapped this setup before (`firstContact`), the switch stays
    /// on if either had it on and automatic linking stays off if either turned it off;
    /// otherwise those come from the winner, like the other options.
    func combined(with local: ConsoleBatteryNameSettings, devices: [ExternalDeviceConfig],
                  incomingWins: Bool, firstContact: Bool) -> ConsoleBatteryNameSettings {
        let incoming = settings(replacing: local, devices: devices)
        var result = incomingWins ? incoming : local
        if firstContact {
            result.isEnabled = incoming.isEnabled || local.isEnabled
            result.offerDismissed = incoming.offerDismissed || local.offerDismissed
            result.autoLinkByName = incoming.autoLinkByName && local.autoLinkByName
        }
        result.seenRevisions = incoming.seenRevisions
        result.removedPairs = Array(Set(local.removedPairs + incoming.removedPairs)).sorted()
        let removed = Set(result.removedPairs)

        // Pairs: one per input, newer side first.
        let (first, second) = incomingWins ? (incoming.mappings, local.mappings) : (local.mappings, incoming.mappings)
        var byInput: [Int: ConsoleBatteryNameMapping] = [:]
        var order: [Int] = []
        for mapping in first + second {
            guard let existing = byInput[mapping.consoleChannel] else {
                byInput[mapping.consoleChannel] = mapping
                order.append(mapping.consoleChannel)
                continue
            }
            if existing.pairKey == mapping.pairKey {
                // The same pair: keep the newer side's names, this computer's id and what
                // the console shows.
                if let localSame = local.mappings.first(where: { $0.pairKey == mapping.pairKey }) {
                    var merged = existing
                    merged.id = localSame.id
                    merged.lastSentName = localSame.lastSentName
                    byInput[mapping.consoleChannel] = merged
                }
            } else if existing.linkedByName && !mapping.linkedByName {
                byInput[mapping.consoleChannel] = mapping
            }
        }
        var mappings = order.compactMap { byInput[$0] }
            .filter { !($0.linkedByName && removed.contains($0.pairKey)) }
        // Two automatic pairs on one Shure channel: keep the first (the newer side's).
        var autoShure = Set<String>()
        mappings = mappings.filter { mapping in
            guard mapping.linkedByName else { return true }
            return autoShure.insert("\(mapping.shureDeviceID)#\(mapping.shureChannel)").inserted
        }
        result.mappings = mappings

        let mappedInputs = Set(mappings.map(\.consoleChannel))
        var foreignInputs = Set<Int>()
        result.foreignMappings = (incomingWins ? incoming.foreignMappings + local.foreignMappings
                                               : local.foreignMappings + incoming.foreignMappings)
            .filter { !mappedInputs.contains($0.consoleChannel) && foreignInputs.insert($0.consoleChannel).inserted }
        return result
    }
}

// MARK: - Service

/// How the service reads and changes devices: the app's store, or a list in tests.
struct ConsoleBatteryDeviceAccess {
    var allDevices: () -> [ExternalDeviceConfig]
    var update: (UUID, (inout ExternalDeviceConfig) -> Void) -> Void

    static var live: ConsoleBatteryDeviceAccess {
        ConsoleBatteryDeviceAccess(
            allDevices: { ExternalDevicesStore.shared.devices },
            update: { id, mutate in ExternalDevicesStore.shared.updateDevice(id: id, mutate: mutate) }
        )
    }

    var devices: [ExternalDeviceConfig] { allDevices() }

    func device(withID id: UUID) -> ExternalDeviceConfig? {
        allDevices().first { $0.id == id }
    }

    func updateDevice(id: UUID, mutate: (inout ExternalDeviceConfig) -> Void) {
        update(id, mutate)
    }
}


/// Runs battery names for every console that has them turned on. It works only in Live mode
/// and only on the computer running automations, like an automation's outside sends.
@MainActor
final class ConsoleBatteryNameService: ObservableObject {
    static let shared = ConsoleBatteryNameService()

    static let tickInterval: TimeInterval = 2
    /// How long a console waits for its receivers after renaming starts, before it shows
    /// "nothing" for a pack it can't read.
    static let startupGrace: TimeInterval = 15
    static let liveModeHold = "Waiting for Live mode"

    /// Why each console isn't renaming right now, for its settings page; nil while it is.
    @Published private(set) var holdReasonByDevice: [UUID: String] = [:]

    private let devicesStore: ConsoleBatteryDeviceAccess
    private let send: (ConsoleCommand) async -> ConsoleExecutionResult
    private let readShure: (UUID, Int) -> ConsoleBatteryReading
    private let gate: () -> String?
    private let managesShureReceivers: Bool
    private let listShureChannels: ([ExternalDeviceConfig]) -> [ConsoleBatteryAutoMapper.ShureChannel]
    private let refreshShureNames: ([ExternalDeviceConfig]) -> Void
    private let announce: (_ title: String, _ message: String) -> Void

    static let autoLinkInterval: TimeInterval = 10
    /// How long an automatic pair's names must disagree before it's undone.
    static let unlinkDelay: TimeInterval = 60
    /// Asking the receivers for their names: soon after a console rename, else this often
    /// while an input waits for its mic.
    static let shureRefreshAfterRename: TimeInterval = 60
    static let shureRefreshInterval: TimeInterval = 300

    /// Console input names known since Relay started, per console: names other parts of Relay
    /// sent (Planning Center, Send All) and names read back from the console, newest kept.
    /// Automatic linking uses only these, never names saved from an earlier day.
    private var freshConsoleNames: [UUID: [Int: String]] = [:]
    /// Names Relay sent to Shure receiver channels since it started.
    private var sentShureNames: [UUID: [Int: String]] = [:]
    /// When each automatic pair's names were first seen to disagree.
    private var disagreeingSince: [UUID: Date] = [:]
    private var autoLinkDue = true
    private var lastAutoLinkAt: Date?
    private var shureRefreshDue = true
    private var lastShureRefreshAt: Date?
    /// Consoles already told about new links this run of Relay.
    private var announcedDevices: Set<UUID> = []
    /// Each console's shared setup as last dated, to see when it changes.
    private var sharedBaseline: [UUID: String] = [:]
    /// The highest edit counter seen from any computer, per console.
    private var highestSeenRevision: [UUID: Int] = [:]
    private let localComputerID: () -> String
    /// Paired computers that don't share battery-name setups, by Relay id: their name and why.
    @Published private(set) var peersNotSharing: [String: (name: String, reason: String)] = [:]

    private var states: [UUID: [UUID: ConsoleBatteryChannelState]] = [:]
    /// When each console started renaming (for `startupGrace`).
    private var activatedAt: [UUID: Date] = [:]
    /// Each console's settings as of the last tick, to see what was turned off or removed.
    private var lastSettings: [UUID: ConsoleBatteryNameSettings] = [:]
    private var wasOpen = false
    private var tickTask: Task<Void, Never>?
    private var isTicking = false
    /// A tick asked for by a change (a new pair, a pack's new reading), sooner than the timer.
    private var soonTickTask: Task<Void, Never>?
    private var tickAgainWhenDone = false
    private var settingsObserver: AnyCancellable?
    private var telemetryObservers: [UUID: AnyCancellable] = [:]
    /// How soon a change is acted on: long enough to gather a burst of edits into one tick.
    static let changeDelay: TimeInterval = 0.15
    private let consumerID = UUID()
    private var liveShureDeviceIDs: Set<UUID> = []

    init(devicesStore: ConsoleBatteryDeviceAccess? = nil,
         send: ((ConsoleCommand) async -> ConsoleExecutionResult)? = nil,
         readShure: ((UUID, Int) -> ConsoleBatteryReading)? = nil,
         gate: (() -> String?)? = nil,
         shureChannels: (([ExternalDeviceConfig]) -> [ConsoleBatteryAutoMapper.ShureChannel])? = nil,
         refreshShureNames: (([ExternalDeviceConfig]) -> Void)? = nil,
         announce: ((String, String) -> Void)? = nil,
         localComputerID: (() -> String)? = nil) {
        self.devicesStore = devicesStore ?? .live
        // Relay's per-install id, made by the LAN service.
        self.localComputerID = localComputerID ?? { UserDefaults.standard.string(forKey: "prodlink.deviceId") ?? "" }
        self.listShureChannels = shureChannels ?? { devices in
            ConsoleBatteryAutoMapper.freshShureChannels(devices: devices, store: .shared)
        }
        self.refreshShureNames = refreshShureNames ?? { devices in
            for device in devices where device.isShureMicReceiver {
                ShureWirelessService.refreshChannelNames(for: device)
            }
        }
        self.announce = announce ?? { title, message in
            NotificationCenter.default.post(
                name: ActionNodeNotifications.notify,
                object: nil,
                userInfo: [
                    ActionNodeUserInfoKeys.title: title,
                    ActionNodeUserInfoKeys.message: message,
                    ActionNodeUserInfoKeys.durationSeconds: 6.0
                ]
            )
        }
        self.managesShureReceivers = readShure == nil
        self.send = send ?? { command in
            await ConsoleConnectorRegistry.shared.execute([.console(command)], addBatteryLevels: false)
        }
        self.readShure = readShure ?? { deviceID, channel in
            Self.liveReading(ShureWirelessService.shared(for: deviceID), channel: channel)
        }
        self.gate = gate ?? Self.liveGate
    }

    /// One channel's battery state from a Shure receiver's live telemetry.
    static func liveReading(_ service: ShureWirelessService, channel: Int) -> ConsoleBatteryReading {
        let snapshot = service.telemetrySnapshot.channelSnapshot(for: channel)
        return ConsoleBatteryReading(
            receiverConnected: service.isConnected,
            transmitterOn: snapshot?.transmitterPresent,
            percent: snapshot?.batteryPercent,
            isApproximate: snapshot?.batteryIsApproximate ?? false
        )
    }

    /// Nil when renaming may run: Live mode is on and no other computer runs automations.
    static func liveGate() -> String? {
        if let hold = GraphAutomationRuntime.shared.currentRunnerHold { return hold }
        guard UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled") else {
            return liveModeHold
        }
        return nil
    }

    func start() {
        guard tickTask == nil else { return }
        tickTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.tick()
                try? await Task.sleep(for: .seconds(Self.tickInterval))
            }
        }
        // A pair added, removed or renamed, or the feature turned on, is acted on at once
        // rather than at the next timer tick. Names Relay itself saves don't count.
        if managesShureReceivers {
            settingsObserver = ExternalDevicesStore.shared.$devices
                .map(Self.settingsFingerprint)
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in self?.requestTick() }
        }
    }

    /// What about each console's battery names should be acted on straight away.
    static func settingsFingerprint(_ devices: [ExternalDeviceConfig]) -> String {
        devices.filter(\.supportsBatteryNames).map { device in
            let settings = device.batteryNames
            let pairs = (settings?.effectiveMappings ?? []).map {
                "\($0.id)/\($0.consoleChannel)/\($0.shureDeviceID)/\($0.shureChannel)/\($0.baseName)"
            }
            return "\(device.id)|\(device.isEnabled)|\(settings?.isEnabled ?? false)|\(settings?.nameLengthOverride ?? 0)|\(pairs.joined(separator: ","))"
        }.joined(separator: ";")
    }

    /// Battery state of every channel on a receiver, to see when a pack's reading changes.
    static func batteryFingerprint(_ snapshot: ShureTelemetryDeviceSnapshot) -> String {
        (1...8).map { channel in
            guard let c = snapshot.channelSnapshot(for: channel) else { return "-" }
            return "\(c.transmitterPresent.map(String.init) ?? "?"):\(c.batteryPercent.map(String.init) ?? "?"):\(c.batteryIsApproximate)"
        }.joined(separator: ",")
    }

    /// Runs a tick shortly, instead of waiting up to `tickInterval`. Renames still follow
    /// each input's step and minimum interval, so extra ticks never mean extra renames.
    func requestTick(after delay: TimeInterval = changeDelay) {
        soonTickTask?.cancel()
        soonTickTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            if self.isTicking {
                self.tickAgainWhenDone = true
            } else {
                await self.tick()
            }
        }
    }

    // MARK: Tick

    func tick(now: Date = Date()) async {
        guard !isTicking else { return }
        isTicking = true
        defer {
            isTicking = false
            if tickAgainWhenDone {
                tickAgainWhenDone = false
                requestTick()
            }
        }

        trackSharedChanges(now: now)
        autoLinkIfDue(now: now)

        let devices = devicesStore.devices.filter(\.supportsBatteryNames)
        let hold = gate()
        let isOpen = hold == nil

        // Settings changes: put back inputs that were turned off, removed or moved.
        for device in devices {
            let current = device.batteryNames
            if let length = device.batteryNameLength, isOpen || wasOpen {
                let restores = ConsoleBatteryNamePlanner.restoresForChange(
                    from: lastSettings[device.id], to: current, maxLength: length
                )
                if !restores.isEmpty { await apply(restores, deviceID: device.id) }
            }
            if current?.isEnabled != true || !device.isEnabled {
                states[device.id] = nil
                activatedAt[device.id] = nil
            }
            lastSettings[device.id] = devicesStore.device(withID: device.id)?.batteryNames
        }

        // Leaving Live mode puts every name back. Another computer taking over doesn't: it
        // carries on from the same base names.
        if wasOpen, !isOpen, hold == Self.liveModeHold {
            await restoreAll()
        }
        if !isOpen {
            states.removeAll()
            activatedAt.removeAll()
        }
        wasOpen = isOpen

        let active = devices.filter { $0.batteryNames?.isEnabled == true && $0.isEnabled }
        var holds: [UUID: String] = [:]
        for device in devices where device.batteryNames?.isEnabled == true {
            if !device.isEnabled { holds[device.id] = "The console is turned off in Relay" }
            else if let hold { holds[device.id] = hold }
        }
        if holdReasonByDevice != holds { holdReasonByDevice = holds }

        if managesShureReceivers { reconcileShureReceivers(isOpen ? active : []) }
        guard isOpen else { return }

        for device in active {
            guard let settings = devicesStore.device(withID: device.id)?.batteryNames,
                  let length = device.batteryNameLength else { continue }
            let startedAt = activatedAt[device.id] ?? now
            activatedAt[device.id] = startedAt
            var readings: [UUID: ConsoleBatteryReading] = [:]
            for mapping in settings.effectiveMappings {
                // A receiver deleted from Relay reads as unreachable: its inputs show nothing.
                readings[mapping.id] = devicesStore.device(withID: mapping.shureDeviceID)?.kind == .shureWireless
                    ? readShure(mapping.shureDeviceID, mapping.shureChannel)
                    : ConsoleBatteryReading(receiverConnected: false, transmitterOn: nil, percent: nil)
            }
            var deviceStates = states[device.id] ?? [:]
            let renames = ConsoleBatteryNamePlanner.plan(
                settings: settings, maxLength: length, readings: readings, states: &deviceStates, now: now,
                waitForReadings: now.timeIntervalSince(startedAt) < Self.startupGrace
            )
            states[device.id] = deviceStates
            if !renames.isEmpty {
                await apply(renames, deviceID: device.id)
                lastSettings[device.id] = devicesStore.device(withID: device.id)?.batteryNames
            }
        }
    }

    /// Sends renames and saves what each input now shows.
    private func apply(_ renames: [ConsoleBatteryRename], deviceID: UUID) async {
        var sent: [UUID: String?] = [:]
        for rename in renames {
            let result = await send(.setChannelName(externalDeviceId: deviceID, channel: rename.consoleChannel, name: rename.name))
            guard result.isSuccess else {
                // Tried again after the minimum interval: the state already counts this send.
                print("[ConsoleBatteryNames] rename failed ch=\(rename.consoleChannel): \(result.summary)")
                continue
            }
            sent[rename.mappingID] = rename.level == .none ? String?.none : String?.some(rename.name)
        }
        guard !sent.isEmpty else { return }
        devicesStore.updateDevice(id: deviceID) { device in
            guard var settings = device.batteryNames else { return }
            for index in settings.mappings.indices {
                if let name = sent[settings.mappings[index].id] {
                    settings.mappings[index].lastSentName = name
                }
            }
            device.batteryNames = settings
        }
    }

    /// Puts every renamed input back to its base name.
    func restoreAll() async {
        for device in devicesStore.devices where device.supportsBatteryNames {
            guard let settings = device.batteryNames, let length = device.batteryNameLength else { continue }
            let restores = ConsoleBatteryNamePlanner.restorePlan(for: settings.mappings, maxLength: length)
            if !restores.isEmpty {
                await apply(restores, deviceID: device.id)
            }
            lastSettings[device.id] = devicesStore.device(withID: device.id)?.batteryNames
        }
        states.removeAll()
        activatedAt.removeAll()
    }

    private final class Flag { var isSet = false }

    /// For quitting: restores the names, waiting at most `timeout` for the sends. Runs the main
    /// run loop meanwhile, so it can be called from `applicationWillTerminate`.
    func restoreAllBeforeQuit(timeout: TimeInterval = 1.5) {
        tickTask?.cancel()
        tickTask = nil
        let needsRestore = devicesStore.devices.contains { device in
            device.supportsBatteryNames && device.isEnabled
                && (device.batteryNames?.mappings.contains { $0.lastSentName != nil } ?? false)
        }
        guard needsRestore, gate() == nil else { return }
        let finished = Flag()
        Task { @MainActor in
            await self.restoreAll()
            // Give UDP sends a moment to leave the machine.
            try? await Task.sleep(for: .milliseconds(200))
            finished.isSet = true
        }
        let deadline = Date().addingTimeInterval(timeout)
        while !finished.isSet, Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
        }
    }

    // MARK: Read-back

    /// Console names as Relay read them, with its own suffix taken off the mapped inputs. A
    /// base name changed on the console becomes the mapping's new base name (and is sent
    /// with the suffix on the next tick).
    func cleanReadNames(deviceID: UUID, names: [Int: String]) -> [Int: String] {
        recordReadNames(deviceID: deviceID, names: names)
        guard let device = devicesStore.device(withID: deviceID),
              let settings = device.batteryNames, !settings.mappings.isEmpty else { return names }
        var cleaned = names
        var adopted: [UUID: (base: String, shown: String)] = [:]
        for mapping in settings.effectiveMappings {
            guard let raw = names[mapping.consoleChannel] else { continue }
            let result = ConsoleBatteryNameFormat.cleanReadName(raw, mapping: mapping)
            cleaned[mapping.consoleChannel] = result.name
            if let base = result.adoptedBase {
                adopted[mapping.id] = (base, raw.trimmingCharacters(in: .whitespaces))
            }
        }
        guard !adopted.isEmpty else { return cleaned }
        devicesStore.updateDevice(id: deviceID) { device in
            guard var settings = device.batteryNames else { return }
            for index in settings.mappings.indices {
                guard let change = adopted[settings.mappings[index].id] else { continue }
                settings.mappings[index].baseName = change.base
                // The console shows the user's name now, not Relay's.
                settings.mappings[index].lastSentName = change.shown == change.base ? nil : change.shown
            }
            device.batteryNames = settings
        }
        lastSettings[deviceID] = devicesStore.device(withID: deviceID)?.batteryNames
        return cleaned
    }

    // MARK: Renames from elsewhere in Relay

    /// The name to send when something else in Relay renames a console input (Planning Center
    /// assignments, Send All, a rename node). For a mapped input the new name becomes the base
    /// name, and while renaming runs it goes out with the current battery suffix: "John"
    /// becomes "John 80%", and the next battery change sends "John 70%", not the old name.
    /// Anything else is returned unchanged.
    func nameForOutsideRename(deviceID: UUID, channel: Int, name: String) -> String {
        let sentBase = ConsoleBatteryNameFormat.strip(name)
        if !sentBase.isEmpty, freshConsoleNames[deviceID]?[channel] != sentBase {
            freshConsoleNames[deviceID, default: [:]][channel] = sentBase
            autoLinkDue = true
            shureRefreshDue = true
        }
        guard let device = devicesStore.device(withID: deviceID),
              let settings = device.batteryNames,
              let mapping = settings.effectiveMappings.first(where: { $0.consoleChannel == channel }) else { return name }
        let base = ConsoleBatteryNameFormat.strip(name)
        // An empty rename clears the input; leave it and the mapping alone.
        guard !base.isEmpty else { return name }

        var level = ConsoleBatteryLevel.none
        var outgoing = name
        let renaming = settings.isEnabled && device.isEnabled && gate() == nil
        if renaming, let length = device.batteryNameLength {
            let state = states[deviceID]?[mapping.id]
            let reading = devicesStore.device(withID: mapping.shureDeviceID)?.kind == .shureWireless
                ? readShure(mapping.shureDeviceID, mapping.shureChannel)
                : ConsoleBatteryReading(receiverConnected: false, transmitterOn: nil, percent: nil)
            // Just after start, with no reading yet, send the plain name: the next tick adds
            // the level once the receiver answers.
            if state?.hasSynced == true || reading.isSettled { level = reading.level }
            outgoing = ConsoleBatteryNameFormat.compose(base: base, level: level, maxLength: length)
            var updated = state ?? ConsoleBatteryNamePlanner.initialState(for: mapping)
            updated.shownLevel = level
            updated.hasSynced = updated.hasSynced || reading.isSettled
            states[deviceID, default: [:]][mapping.id] = updated
        }

        devicesStore.updateDevice(id: deviceID) { device in
            guard var settings = device.batteryNames,
                  let index = settings.mappings.firstIndex(where: { $0.id == mapping.id }) else { return }
            settings.mappings[index].baseName = base
            settings.mappings[index].lastSentName = level == .none ? nil : outgoing
            device.batteryNames = settings
        }
        lastSettings[deviceID] = devicesStore.device(withID: deviceID)?.batteryNames
        return outgoing
    }

    // MARK: Sharing with other Relay computers

    /// Dates each console's shared setup when it changes, so paired computers adopt the
    /// newest. Settings never dated before are dated the first time they're seen.
    func trackSharedChanges(now: Date = Date()) {
        for device in devicesStore.devices where device.supportsBatteryNames {
            guard let settings = device.batteryNames else {
                sharedBaseline[device.id] = nil
                continue
            }
            let fingerprint = settings.sharedFingerprint
            let changed = sharedBaseline[device.id].map { $0 != fingerprint } ?? (settings.updatedAt == nil)
            sharedBaseline[device.id] = fingerprint
            guard changed else { continue }
            let revision = max(settings.revision, highestSeenRevision[device.id] ?? 0, settings.seenRevisions.values.max() ?? 0) + 1
            let origin = localComputerID()
            devicesStore.updateDevice(id: device.id) { device in
                device.batteryNames?.updatedAt = now
                device.batteryNames?.revision = revision
                device.batteryNames?.revisionOrigin = origin
                device.batteryNames?.seenRevisions[origin] = revision
            }
        }
    }

    /// What this computer shares: every console whose settings have been dated.
    func sharedSettings() -> [ConsoleBatteryNameShare] {
        trackSharedChanges()
        let devices = devicesStore.devices
        return devices.filter(\.supportsBatteryNames).compactMap {
            ConsoleBatteryNameShare.export(console: $0, devices: devices)
        }
    }

    /// Adopts a paired computer's setup for each console that has a newer one there.
    func receiveShared(_ shares: [ConsoleBatteryNameShare]) {
        // Date local edits first, so a newer local change isn't replaced.
        trackSharedChanges()
        let devices = devicesStore.devices
        for share in shares {
            guard let console = devices.first(where: { $0.supportsBatteryNames && $0.batteryShareKey == share.consoleKey }) else { continue }
            highestSeenRevision[console.id] = max(highestSeenRevision[console.id] ?? 0, share.revision)
            let local = console.batteryNames
            let result: ConsoleBatteryNameSettings
            let verb: String

            if let local, local.updatedAt != nil, local.hasContent {
                let localOrigin = local.revisionOrigin ?? ""
                // Already part of this setup: nothing new.
                if (local.seenRevisions[share.origin] ?? -1) >= share.revision { continue }
                if (share.seenRevisions[localOrigin] ?? -1) >= local.revision {
                    // Built on this computer's current version: it replaces it.
                    result = share.settings(replacing: local, devices: devices)
                    verb = "adopted"
                } else {
                    // Edited separately on both computers: combine them.
                    let firstContact = local.seenRevisions[share.origin] == nil
                        && share.seenRevisions[localOrigin] == nil
                    let incomingWins = firstContact
                        ? share.updatedAt >= (local.updatedAt ?? .distantPast)
                        : ConsoleBatteryNameShare.isNewer(revision: share.revision, origin: share.origin,
                                                          than: local.revision, localOrigin)
                    var combined = share.combined(with: local, devices: devices,
                                                  incomingWins: incomingWins, firstContact: firstContact)
                    let asIs = share.settings(replacing: local, devices: devices)
                    if combined.sharedFingerprint == asIs.sharedFingerprint {
                        combined = asIs
                    } else {
                        // Something from both: a new local edit, so the other computer takes it.
                        let revision = max(local.revision, share.revision, highestSeenRevision[console.id] ?? 0,
                                           combined.seenRevisions.values.max() ?? 0, local.seenRevisions.values.max() ?? 0) + 1
                        let origin = localComputerID()
                        combined.revision = revision
                        combined.revisionOrigin = origin
                        combined.updatedAt = Date()
                        combined.seenRevisions = ConsoleBatteryNameShare.mergedSeen(
                            combined.seenRevisions.merging(local.seenRevisions) { max($0, $1) },
                            [:], origin: origin, revision: revision
                        )
                        highestSeenRevision[console.id] = revision
                    }
                    result = combined
                    verb = "combined"
                }
            } else {
                // Nothing chosen here yet: take theirs if it's newer.
                let localRevision = local?.updatedAt == nil ? -1 : (local?.revision ?? -1)
                guard ConsoleBatteryNameShare.isNewer(revision: share.revision, origin: share.origin,
                                                      than: localRevision, local?.revisionOrigin ?? "") else { continue }
                result = share.settings(replacing: local, devices: devices)
                verb = "adopted"
            }

            devicesStore.updateDevice(id: console.id) { device in device.batteryNames = result }
            sharedBaseline[console.id] = result.sharedFingerprint
            print("[ConsoleBatteryNames] \(verb) shared setup for \(console.name) (\(result.mappings.count) inputs, on: \(result.isEnabled))")
        }
    }

    /// How a paired computer answered the battery-names request: true when it shares, false
    /// with why when it doesn't, nil when it couldn't be reached (left as it was).
    func notePeerSharing(peerID: String, name: String, sharing: Bool?, reason: String = "") {
        guard let sharing else { return }
        if sharing {
            if peersNotSharing[peerID] != nil { peersNotSharing[peerID] = nil }
        } else if peersNotSharing[peerID]?.reason != reason || peersNotSharing[peerID]?.name != name {
            peersNotSharing[peerID] = (name, reason)
        }
    }

    /// Forgets computers no longer paired or on the network.
    func keepPeers(_ peerIDs: Set<String>) {
        let gone = peersNotSharing.keys.filter { !peerIDs.contains($0) }
        for id in gone { peersNotSharing[id] = nil }
    }

    // MARK: Linking by name

    private func autoLinkIfDue(now: Date) {
        if !autoLinkDue, let last = lastAutoLinkAt, now.timeIntervalSince(last) < Self.autoLinkInterval { return }
        autoLinkDue = false
        lastAutoLinkAt = now
        autoLink(now: now)
    }

    /// Notes names read back from a console, for automatic linking.
    private func recordReadNames(deviceID: UUID, names: [Int: String]) {
        for (channel, raw) in names {
            let name = ConsoleBatteryNameFormat.strip(raw)
            guard !name.isEmpty, freshConsoleNames[deviceID]?[channel] != name else { continue }
            freshConsoleNames[deviceID, default: [:]][channel] = name
            autoLinkDue = true
        }
    }

    /// Notes a name Relay sent to a Shure receiver channel (Planning Center to the mics).
    func noteShureNameSent(deviceID: UUID, channel: Int, name: String) {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, sentShureNames[deviceID]?[channel] != cleaned else { return }
        sentShureNames[deviceID, default: [:]][channel] = cleaned
        autoLinkDue = true
    }

    /// Pairs Shure mic channels with console inputs of the same name, on every console that
    /// can show battery names, using only names known since Relay started. Pairs made by
    /// hand are never changed, and a pair the user removed is never added back. A pair
    /// Relay made whose names have disagreed for `unlinkDelay` is undone, so the input can
    /// find its real mic. Turning the feature on stays the user's choice: the first new
    /// pairs on a console that has it off are announced once.
    func autoLink(now: Date = Date()) {
        // With several Relay computers, only the one running automations links, so two
        // computers with different names never undo each other's pairs.
        if let hold = gate(), hold != Self.liveModeHold { return }
        let allDevices = devicesStore.devices
        let consoles = allDevices.filter(\.supportsBatteryNames)
        guard !consoles.isEmpty else { return }
        let micIDs = Set(allDevices.filter(\.isShureMicReceiver).map(\.id))
        // Names Relay just sent to a receiver are its newest.
        let shure = listShureChannels(allDevices)
            .filter { micIDs.contains($0.deviceID) }
            .map { channel in
                guard let sent = sentShureNames[channel.deviceID]?[channel.channel] else { return channel }
                return ConsoleBatteryAutoMapper.ShureChannel(deviceID: channel.deviceID, channel: channel.channel, name: sent,
                                                             transmitterOn: channel.transmitterOn)
            }
        let shureNames = Dictionary(shure.map { ("\($0.deviceID)#\($0.channel)", $0.name) }, uniquingKeysWith: { first, _ in first })
        var waitingInputs = false

        for console in consoles {
            let settings = console.batteryNames ?? ConsoleBatteryNameSettings()
            guard settings.autoLinkByName else { continue }
            let names = freshConsoleNames[console.id] ?? [:]

            // Undo automatic pairs that point at no mic receiver, or whose names disagree.
            var dropped = Set<UUID>()
            for mapping in settings.mappings where mapping.linkedByName {
                guard micIDs.contains(mapping.shureDeviceID) else {
                    dropped.insert(mapping.id)
                    continue
                }
                guard let consoleName = names[mapping.consoleChannel],
                      let shureName = shureNames["\(mapping.shureDeviceID)#\(mapping.shureChannel)"],
                      !ConsoleBatteryAutoMapper.isGeneric(consoleName),
                      !ConsoleBatteryAutoMapper.isGeneric(shureName),
                      !ConsoleBatteryAutoMapper.namesMatch(consoleName, shureName) else {
                    disagreeingSince[mapping.id] = nil
                    continue
                }
                let since = disagreeingSince[mapping.id] ?? now
                disagreeingSince[mapping.id] = since
                if now.timeIntervalSince(since) >= Self.unlinkDelay {
                    dropped.insert(mapping.id)
                    disagreeingSince[mapping.id] = nil
                }
            }

            let kept = settings.mappings.filter { !dropped.contains($0.id) }
            let removed = Set(settings.removedPairs)
            let added = names.isEmpty ? [] : ConsoleBatteryAutoMapper.suggest(consoleNames: names, shureChannels: shure, existing: kept)
                .filter { !removed.contains($0.pairKey) }
            let mappedInputs = Set(kept.map(\.consoleChannel)).union(added.map(\.consoleChannel))
            if names.contains(where: { !mappedInputs.contains($0.key) && !ConsoleBatteryAutoMapper.isGeneric($0.value) }) {
                waitingInputs = true
            }
            guard !dropped.isEmpty || !added.isEmpty else { continue }

            devicesStore.updateDevice(id: console.id) { device in
                var updated = device.batteryNames ?? ConsoleBatteryNameSettings()
                updated.mappings.removeAll { dropped.contains($0.id) }
                updated.mappings.append(contentsOf: added)
                device.batteryNames = updated
            }
            if !dropped.isEmpty {
                print("[ConsoleBatteryNames] unlinked on \(console.name): \(settings.mappings.filter { dropped.contains($0.id) }.map { "\($0.consoleChannel)=\($0.baseName)" })")
            }
            if !added.isEmpty {
                print("[ConsoleBatteryNames] linked by name on \(console.name): \(added.map { "\($0.consoleChannel)=\($0.baseName)" })")
            }

            if !added.isEmpty, !settings.isEnabled, !settings.offerDismissed, console.isEnabled,
               !announcedDevices.contains(console.id) {
                announcedDevices.insert(console.id)
                announce("Mics linked to \(console.name)",
                         "\(Self.list(added.map(\.baseName))) now pair with Shure channels. Turn on battery levels in Settings \u{2192} Devices \u{2192} \(console.name).")
            }
        }

        // An input still waits for its mic: ask the receivers for their current names, soon
        // after a console rename, else now and then.
        if waitingInputs, !micIDs.isEmpty {
            let wait = shureRefreshDue ? Self.shureRefreshAfterRename : Self.shureRefreshInterval
            if lastShureRefreshAt.map({ now.timeIntervalSince($0) >= wait }) ?? true {
                lastShureRefreshAt = now
                shureRefreshDue = false
                refreshShureNames(allDevices)
            }
        }
    }

    /// "Wes", "Wes and Amy", "Wes, Amy and 2 more".
    static func list(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2: return "\(names[0]) and \(names[1])"
        case 3: return "\(names[0]), \(names[1]) and \(names[2])"
        default: return "\(names[0]), \(names[1]) and \(names.count - 2) more"
        }
    }

    // MARK: Shure receivers

    /// Keeps the mapped receivers connected while renaming runs, and lets them go after.
    private func reconcileShureReceivers(_ devices: [ExternalDeviceConfig]) {
        let needed = Set(devices.flatMap { $0.batteryNames?.effectiveMappings.map(\.shureDeviceID) ?? [] })
            .filter { id in devicesStore.device(withID: id)?.kind == .shureWireless }
        guard needed != liveShureDeviceIDs else { return }
        for id in needed.subtracting(liveShureDeviceIDs) {
            let service = ShureWirelessService.shared(for: id)
            service.setLiveModeEnabled(true)
            service.setOverviewConsumerVisible(consumerID, visible: true)
            // A pack's first reading, or a new level, is renamed at once, not at the next tick.
            telemetryObservers[id] = service.$telemetrySnapshot
                .map(Self.batteryFingerprint)
                .removeDuplicates()
                .dropFirst()
                .sink { [weak self] _ in self?.requestTick() }
        }
        for id in liveShureDeviceIDs.subtracting(needed) {
            telemetryObservers[id] = nil
            let service = ShureWirelessService.shared(for: id)
            service.setOverviewConsumerVisible(consumerID, visible: false)
            if !service.hasConsumers { service.setLiveModeEnabled(false) }
        }
        liveShureDeviceIDs = needed
    }
}
