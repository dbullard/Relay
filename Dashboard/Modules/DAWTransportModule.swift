//
//  DAWTransportModule.swift
//  Relay
//
//  Created by Codex on 5/9/26.
//

import SwiftUI
import Foundation
import CoreMIDI
import Combine

enum DAWTransportCommand: String, CaseIterable, Codable, Identifiable {
    case rewind
    case stop
    case play
    case record
    case fastForward

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rewind:
            return "Rewind"
        case .stop:
            return "Stop"
        case .play:
            return "Play"
        case .record:
            return "Record"
        case .fastForward:
            return "Fast Forward"
        }
    }

    var systemImage: String {
        switch self {
        case .rewind:
            return "backward.fill"
        case .stop:
            return "stop.fill"
        case .play:
            return "play.fill"
        case .record:
            return "record.circle.fill"
        case .fastForward:
            return "forward.fill"
        }
    }
}

enum DAWTransportType: String, CaseIterable, Codable, Identifiable {
    case proToolsHUI
    case logicProHUI
    case reaperHUI
    case reaperMCU
    case cubaseNuendoHUI
    case digitalPerformerHUI
    case genericHUI
    case genericMTCMMC

    var id: String { rawValue }

    static var selectableCases: [DAWTransportType] {
        if RelayBuildConfig.isPreviewEnabled {
            return allCases
        }
        return [.proToolsHUI, .genericHUI]
    }

    var normalizedForCurrentBuild: DAWTransportType {
        Self.runtimeType(stored: self, previewEnabled: RelayBuildConfig.isPreviewEnabled)
    }

    /// Runtime fallback never changes the user's saved protocol.
    static func runtimeType(stored: DAWTransportType, previewEnabled: Bool) -> DAWTransportType {
        if previewEnabled || [.proToolsHUI, .genericHUI].contains(stored) {
            return stored
        }
        return stored.supportsHUI ? .genericHUI : .proToolsHUI
    }

    var title: String {
        profileInfo.title
    }

    var preferredCommandMode: DAWTransportCommandMode {
        switch self {
        case .proToolsHUI, .logicProHUI, .reaperHUI, .cubaseNuendoHUI, .digitalPerformerHUI, .genericHUI:
            return .hui
        case .reaperMCU:
            return .mcu
        case .genericMTCMMC:
            return .mmc
        }
    }

    var defaultDisplayMode: DAWTransportDisplayMode {
        switch self {
        case .genericMTCMMC:
            return .timecode
        case .proToolsHUI, .logicProHUI, .reaperHUI, .reaperMCU, .cubaseNuendoHUI, .digitalPerformerHUI, .genericHUI:
            return .automatic
        }
    }

    var supportsHUI: Bool {
        switch self {
        case .proToolsHUI, .logicProHUI, .reaperHUI, .cubaseNuendoHUI, .digitalPerformerHUI, .genericHUI:
            return true
        case .reaperMCU, .genericMTCMMC:
            return false
        }
    }

    var supportsMCU: Bool {
        self == .reaperMCU
    }

    var prefersHUIInAuto: Bool {
        supportsHUI
    }

    var prefersMCUInAuto: Bool {
        supportsMCU
    }

    var requiresHUIPingReply: Bool {
        profileInfo.requiresHUIPingReply
    }

    var supportsDisplayFeedback: Bool {
        switch self {
        case .proToolsHUI, .logicProHUI, .reaperHUI, .reaperMCU, .cubaseNuendoHUI, .digitalPerformerHUI, .genericHUI:
            return true
        case .genericMTCMMC:
            return false
        }
    }

    var setupHelpText: String {
        profileInfo.setupSummary
    }

    var profileInfo: DAWTransportProfileInfo {
        switch self {
        case .proToolsHUI:
            return DAWTransportProfileInfo(
                title: "Pro Tools HUI",
                protocolLabel: "HUI",
                setupSummary: "Pro Tools on this Mac: click Use Relay HUI ports, then in Pro Tools enable Relay HUI Out under Setup > MIDI > MIDI Input Devices, and under Setup > Peripherals > MIDI Controllers set Type = HUI, Receive From = Relay HUI Out, Send To = Relay HUI In. Pro Tools on another computer, or Relay on iPad: see Network MIDI.",
                expectedCounterSource: "Pro Tools main counter over HUI SysEx",
                supportedCounterFormats: "SMPTE, Bars|Beats, Feet+Frames, Minutes:Seconds, Samples, or other Pro Tools main counter modes",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: true,
                troubleshootingNotes: "The HUI display follows the Pro Tools main counter only. It does not expose the Pro Tools sub counter."
            )
        case .logicProHUI:
            return DAWTransportProfileInfo(
                title: "Logic Pro HUI",
                protocolLabel: "HUI",
                setupSummary: "Logic Pro > Control Surfaces > Setup > New > Install: select HUI, then assign MIDI In and MIDI Out.",
                expectedCounterSource: "Logic HUI display",
                supportedCounterFormats: "SMPTE or Bars/Beats/Divisions/Ticks",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Dotted or pipe-separated musical counters are treated as bars/beats."
            )
        case .reaperHUI:
            return DAWTransportProfileInfo(
                title: "REAPER HUI",
                protocolLabel: "HUI",
                setupSummary: "Options > Preferences > Control/OSC/web: add HUI and assign MIDI In and MIDI Out.",
                expectedCounterSource: "REAPER HUI display",
                supportedCounterFormats: "Varies by control surface setup; obvious timecode and musical counters are detected",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Relay preserves raw REAPER display text unless the format is obvious."
            )
        case .reaperMCU:
            return DAWTransportProfileInfo(
                title: "REAPER MCU",
                protocolLabel: "Mackie Control Universal",
                setupSummary: "Options > Preferences > Control/OSC/web: add Mackie Control Universal and assign MIDI In and MIDI Out.",
                expectedCounterSource: "REAPER MCU display",
                supportedCounterFormats: "REAPER Mackie Control counter display; obvious timecode and musical counters are detected",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Use this when REAPER is set to Mackie Universal. HUI Partial may accept buttons but usually does not send the counter Relay needs."
            )
        case .cubaseNuendoHUI:
            return DAWTransportProfileInfo(
                title: "Cubase/Nuendo HUI",
                protocolLabel: "HUI compatibility",
                setupSummary: "Studio Setup: add Mackie HUI and assign MIDI ports.",
                expectedCounterSource: "Cubase/Nuendo HUI-compatible display",
                supportedCounterFormats: "DAW main counter formats; conservative parsing",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Relay prefers raw fallback over forced formatting for this profile."
            )
        case .digitalPerformerHUI:
            return DAWTransportProfileInfo(
                title: "Digital Performer HUI",
                protocolLabel: "HUI compatibility",
                setupSummary: "Control Surface Setup: add or select HUI and assign MIDI ports.",
                expectedCounterSource: "Digital Performer HUI-compatible display",
                supportedCounterFormats: "DAW main counter formats; conservative parsing",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Relay preserves raw display unless the format is confidently detected."
            )
        case .genericHUI:
            return DAWTransportProfileInfo(
                title: "Generic HUI",
                protocolLabel: "HUI",
                setupSummary: "Configure the DAW or device as a HUI control surface and assign Relay MIDI In and Out ports.",
                expectedCounterSource: "HUI display",
                supportedCounterFormats: "Explicit timecode, bars/beats, feet+frames, samples, or raw fallback",
                recommendedDisplayMode: .automatic,
                requiresBidirectionalMIDI: true,
                requiresHUIPingReply: false,
                troubleshootingNotes: "This is the most conservative HUI profile."
            )
        case .genericMTCMMC:
            return DAWTransportProfileInfo(
                title: "Generic MTC/MMC",
                protocolLabel: "MTC/MMC",
                setupSummary: "Configure the DAW or device to send MIDI Timecode and receive MIDI Machine Control on the selected ports.",
                expectedCounterSource: "MIDI Timecode",
                supportedCounterFormats: "MTC timecode only",
                recommendedDisplayMode: .timecode,
                requiresBidirectionalMIDI: false,
                requiresHUIPingReply: false,
                troubleshootingNotes: "Use this when the DAW does not provide a HUI display counter."
            )
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        switch rawValue {
        case "proTools":
            self = .proToolsHUI
        case "logicPro":
            self = .logicProHUI
        case "mackieControlUniversal":
            self = .reaperMCU
        case "genericMMC":
            self = .genericMTCMMC
        default:
            self = DAWTransportType(rawValue: rawValue) ?? .proToolsHUI
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct DAWTransportProfileInfo: Equatable {
    var title: String
    var protocolLabel: String
    var setupSummary: String
    var expectedCounterSource: String
    var supportedCounterFormats: String
    var recommendedDisplayMode: DAWTransportDisplayMode
    var requiresBidirectionalMIDI: Bool
    var requiresHUIPingReply: Bool
    var troubleshootingNotes: String
}

enum DAWTransportCommandMode: String, CaseIterable, Codable, Identifiable {
    case automatic
    case mmc
    case mcu
    case hui

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            return "Auto"
        case .mmc:
            return "MMC"
        case .mcu:
            return "MCU"
        case .hui:
            return "HUI"
        }
    }
}

enum DAWTransportDisplayMode: String, CaseIterable, Codable, Identifiable {
    case automatic
    case clock
    case timecode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic:
            return "DAW main counter"
        case .clock:
            return "DAW main as HH:MM:SS"
        case .timecode:
            return "MTC only"
        }
    }
}

private enum DAWTransportDisplayModeResolver {
    static func selectableModes(for dawType: DAWTransportType) -> [DAWTransportDisplayMode] {
        dawType.supportsDisplayFeedback ? [.automatic, .timecode] : [.timecode]
    }

    static func normalized(_ mode: DAWTransportDisplayMode, for dawType: DAWTransportType) -> DAWTransportDisplayMode {
        selectableModes(for: dawType).contains(mode) ? mode : dawType.defaultDisplayMode
    }
}

private enum DAWTransportProtocol: String {
    case mmc = "MMC"
    case mcu = "MCU"
    case hui = "HUI"
}

struct DAWTransportModuleConfiguration: Codable, Equatable {
    var dawType: DAWTransportType = .proToolsHUI
    var connectionName: String = ""
    var midiInputSourceID: Int32? = nil
    var midiOutputDestinationID: Int32? = nil
    var commandMode: DAWTransportCommandMode = .automatic
    var displayMode: DAWTransportDisplayMode = .automatic
    var appendMTCToDAWDisplay: Bool = false
    var showHeader: Bool = true
    var showTimer: Bool = true
    var showTransportButtons: Bool = true
    var showDebugUI: Bool = false

    static func `default`() -> DAWTransportModuleConfiguration {
        var configuration = DAWTransportModuleConfiguration()
        configuration.commandMode = configuration.dawType.preferredCommandMode
        configuration.displayMode = configuration.dawType.defaultDisplayMode
        return configuration
    }

    init() {}

    var trimmedConnectionName: String {
        connectionName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasCustomConnectionName: Bool {
        !trimmedConnectionName.isEmpty
    }

    var resolvedConnectionName: String {
        hasCustomConnectionName ? trimmedConnectionName : dawType.title
    }

    private enum CodingKeys: String, CodingKey {
        case dawType
        case connectionName
        case midiInputSourceID
        case midiOutputDestinationID
        case commandMode
        case displayMode
        case appendMTCToDAWDisplay
        case showHeader
        case showTimer
        case showTransportButtons
        case showDebugUI
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        dawType = try container.decodeIfPresent(DAWTransportType.self, forKey: .dawType) ?? .proToolsHUI
        connectionName = try container.decodeIfPresent(String.self, forKey: .connectionName) ?? ""
        midiInputSourceID = try container.decodeIfPresent(Int32.self, forKey: .midiInputSourceID)
        midiOutputDestinationID = try container.decodeIfPresent(Int32.self, forKey: .midiOutputDestinationID)
        commandMode = try container.decodeIfPresent(DAWTransportCommandMode.self, forKey: .commandMode) ?? dawType.preferredCommandMode
        displayMode = try container.decodeIfPresent(DAWTransportDisplayMode.self, forKey: .displayMode) ?? dawType.defaultDisplayMode
        appendMTCToDAWDisplay = try container.decodeIfPresent(Bool.self, forKey: .appendMTCToDAWDisplay) ?? false
        showHeader = try container.decodeIfPresent(Bool.self, forKey: .showHeader) ?? true
        showTimer = try container.decodeIfPresent(Bool.self, forKey: .showTimer) ?? true
        showTransportButtons = try container.decodeIfPresent(Bool.self, forKey: .showTransportButtons) ?? true
        showDebugUI = try container.decodeIfPresent(Bool.self, forKey: .showDebugUI) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(dawType, forKey: .dawType)
        try container.encode(connectionName, forKey: .connectionName)
        try container.encodeIfPresent(midiInputSourceID, forKey: .midiInputSourceID)
        try container.encodeIfPresent(midiOutputDestinationID, forKey: .midiOutputDestinationID)
        try container.encode(commandMode, forKey: .commandMode)
        try container.encode(displayMode, forKey: .displayMode)
        try container.encode(appendMTCToDAWDisplay, forKey: .appendMTCToDAWDisplay)
        try container.encode(showHeader, forKey: .showHeader)
        try container.encode(showTimer, forKey: .showTimer)
        try container.encode(showTransportButtons, forKey: .showTransportButtons)
        try container.encode(showDebugUI, forKey: .showDebugUI)
    }
}

struct DAWTransportConnectionLabel: Equatable {
    var title: String
    var subtitle: String?
}

enum DAWTransportConnectionLabelResolver {
    static func resolve(
        configuration: DAWTransportModuleConfiguration,
        midiOutputName: String? = nil,
        midiInputName: String? = nil
    ) -> DAWTransportConnectionLabel {
        let profileTitle = configuration.dawType.title

        if let connectionName = sanitized(configuration.connectionName) {
            return label(title: connectionName, profileTitle: profileTitle)
        }

        if let outputName = sanitized(midiOutputName) {
            return label(title: outputName, profileTitle: profileTitle)
        }

        if let inputName = sanitized(midiInputName) {
            return label(title: inputName, profileTitle: profileTitle)
        }

        return DAWTransportConnectionLabel(title: profileTitle, subtitle: nil)
    }

    private static func label(title: String, profileTitle: String) -> DAWTransportConnectionLabel {
        let subtitle = title == profileTitle ? nil : profileTitle
        return DAWTransportConnectionLabel(title: title, subtitle: subtitle)
    }

    private static func sanitized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

enum DAWTransportConnectionState: String {
    case connected
    case paused
    case stale
    case disconnected

    var title: String {
        switch self {
        case .connected:
            return "Connected"
        case .paused:
            return "Paused"
        case .stale:
            return "Stale"
        case .disconnected:
            return "Disconnected"
        }
    }

    var systemImage: String {
        switch self {
        case .connected:
            return "dot.radiowaves.left.and.right"
        case .paused:
            return "pause.circle.fill"
        case .stale:
            return "clock.badge.exclamationmark"
        case .disconnected:
            return "slash.circle"
        }
    }

    var tint: Color {
        switch self {
        case .connected:
            return .green
        case .paused:
            return .secondary
        case .stale:
            return .orange
        case .disconnected:
            return .secondary
        }
    }

    /// `heartbeat` is the HUI ping: Pro Tools pings a HUI surface about once a second while it
    /// considers it online. While pings arrive the link is up, so a quiet counter means the
    /// transport is stopped (Paused) or simply not moving (Connected), never Stale. Once pings
    /// stop the link is down: Stale, even if the last transport state said stopped. A DAW
    /// that never pings stays `.unknown` and resolves from its counter as before.
    ///
    /// `hasKnownTransportPlayState` is false until the DAW has sent at least one
    /// HUI/MCU transport control update. Some DAW protocols (pure MTC followers)
    /// never send one, so a stale signal with an unknown play state falls back to
    /// `.stale` rather than guessing `.paused`. MIDI timecode that ran and then stopped
    /// (`isMTCStopped`) is the DAW's transport stopping, so it is `.paused` too.
    static func resolved(
        hasFreshSignal: Bool,
        hasStaleSignal: Bool,
        hasKnownTransportPlayState: Bool,
        isPlaying: Bool,
        isMTCStopped: Bool = false,
        heartbeat: DAWHUILinkHeartbeat = .unknown
    ) -> DAWTransportConnectionState {
        switch heartbeat {
        case .alive:
            if !hasFreshSignal, (hasKnownTransportPlayState && !isPlaying) || isMTCStopped {
                return .paused
            }
            return .connected
        case .lost:
            if hasFreshSignal { return .connected }
            return hasStaleSignal ? .stale : .disconnected
        case .unknown:
            break
        }
        if hasFreshSignal {
            return .connected
        }
        if hasStaleSignal {
            if (hasKnownTransportPlayState && !isPlaying) || isMTCStopped {
                return .paused
            }
            return .stale
        }
        return .disconnected
    }
}

/// Whether the DAW is still pinging Relay over HUI (see `DAWTransportConnectionState.resolved`).
enum DAWHUILinkHeartbeat: Equatable {
    /// No ping seen yet (or the profile doesn't use HUI): judge the link by its counter.
    case unknown
    case alive
    /// Pings came, then stopped.
    case lost

    /// Pro Tools pings about once a second; three seconds allows for a late packet or two
    /// on a network session.
    static let aliveWindow: TimeInterval = 3.0

    static func resolve(lastPingAt: Date?, now: Date) -> DAWHUILinkHeartbeat {
        guard let lastPingAt else { return .unknown }
        return now.timeIntervalSince(lastPingAt) <= aliveWindow ? .alive : .lost
    }
}

struct DAWHUIDisplayUpdate: Equatable {
    var text: String
    var receivedAt: Date
}

struct DAWMCUDisplayUpdate: Equatable {
    var text: String
    var receivedAt: Date
}

enum DAWCounterKind: String, Codable, Equatable {
    case timecode
    case barsBeats
    case feetFrames
    case samples
    case clock
    case unknown
}

enum DAWCounterSource: String, Codable {
    case huiDisplay
    case mcuDisplay
    case mtc
}

enum DAWCounterConfidence: String, Codable {
    case explicit
    case inferred
    case rawFallback
}

struct DAWCounterDisplay: Equatable {
    var rawText: String
    var displayText: String
    var kind: DAWCounterKind
    var source: DAWCounterSource
    var confidence: DAWCounterConfidence
    var receivedAt: Date
}

enum DAWDisplayFeedbackMode: Equatable {
    case timecode
    case barsBeats
    case feetFrames
}

enum DAWCounterClassifier {
    static func classify(
        rawText: String,
        explicitFeedbackMode: DAWDisplayFeedbackMode?,
        dawType: DAWTransportType,
        source: DAWCounterSource = .huiDisplay,
        receivedAt: Date = Date()
    ) -> DAWCounterDisplay {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: rawText,
                kind: .unknown,
                source: source,
                confidence: .rawFallback,
                receivedAt: receivedAt
            )
        }

        if source == .mtc {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: trimmed,
                kind: .timecode,
                source: source,
                confidence: .explicit,
                receivedAt: receivedAt
            )
        }

        if explicitFeedbackMode == .barsBeats || isBarsBeats(trimmed) {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: normalizeBarsBeats(trimmed),
                kind: .barsBeats,
                source: source,
                confidence: explicitFeedbackMode == .barsBeats ? .explicit : .inferred,
                receivedAt: receivedAt
            )
        }

        if explicitFeedbackMode == .feetFrames || isFeetFrames(trimmed) {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: trimmed,
                kind: .feetFrames,
                source: source,
                confidence: explicitFeedbackMode == .feetFrames ? .explicit : .inferred,
                receivedAt: receivedAt
            )
        }

        if isSamples(trimmed) {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: trimmed,
                kind: .samples,
                source: source,
                confidence: .inferred,
                receivedAt: receivedAt
            )
        }

        if let timecode = classifiedTimecode(trimmed, explicitFeedbackMode: explicitFeedbackMode, dawType: dawType) {
            return DAWCounterDisplay(
                rawText: rawText,
                displayText: timecode.text,
                kind: timecode.kind,
                source: source,
                confidence: timecode.confidence,
                receivedAt: receivedAt
            )
        }

        return DAWCounterDisplay(
            rawText: rawText,
            displayText: trimmed,
            kind: .unknown,
            source: source,
            confidence: .rawFallback,
            receivedAt: receivedAt
        )
    }

    private static func isBarsBeats(_ text: String) -> Bool {
        let separator: Character?
        if text.contains("|") {
            separator = "|"
        } else if text.contains(".") {
            separator = "."
        } else {
            separator = nil
        }

        guard let separator else { return false }
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3 else { return false }
        return parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isWholeNumber) }
    }

    private static func normalizeBarsBeats(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: ".")
    }

    private static func isFeetFrames(_ text: String) -> Bool {
        let lowercased = text.lowercased()
        return text.contains("+")
            || lowercased.contains("ft")
            || text.contains("'")
            || text.contains("′")
    }

    private static func isSamples(_ text: String) -> Bool {
        let lowercased = text.lowercased()
        if lowercased.contains("sample") || lowercased.hasSuffix("smp") {
            return true
        }
        return false
    }

    private static func classifiedTimecode(
        _ text: String,
        explicitFeedbackMode: DAWDisplayFeedbackMode?,
        dawType: DAWTransportType
    ) -> (text: String, kind: DAWCounterKind, confidence: DAWCounterConfidence)? {
        _ = dawType
        if let separated = separatedTimecode(text) {
            return (separated, separated.split(separator: ":").count == 3 ? .clock : .timecode, .inferred)
        }

        guard text.count == 8, text.allSatisfy(\.isWholeNumber) else { return nil }
        guard explicitFeedbackMode == .timecode else {
            return nil
        }

        let hour = Int(text.prefix(2)) ?? 0
        let minute = Int(text.dropFirst(2).prefix(2)) ?? 0
        let second = Int(text.dropFirst(4).prefix(2)) ?? 0
        let frame = Int(text.dropFirst(6).prefix(2)) ?? 0
        guard minute <= 59, second <= 59, frame <= 99 else { return nil }

        let formatted = String(format: "%02d:%02d:%02d:%02d", hour, minute, second, frame)
        return (formatted, .timecode, .explicit)
    }

    private static func separatedTimecode(_ text: String) -> String? {
        let isNegative = text.hasPrefix("-")
        let unsigned = isNegative ? String(text.dropFirst()) : text
        let separator: Character?
        if unsigned.contains(":") {
            separator = ":"
        } else if unsigned.contains(";") {
            separator = ";"
        } else {
            separator = nil
        }

        guard let separator else { return nil }
        let parts = unsigned.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3 || parts.count == 4 else { return nil }
        guard parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isWholeNumber) }) else { return nil }

        let values = parts.compactMap { Int($0) }
        guard values.count == parts.count else { return nil }
        if values.indices.contains(1), values[1] > 59 { return nil }
        if values.indices.contains(2), values[2] > 59 { return nil }
        if values.indices.contains(3), values[3] > 99 { return nil }

        return text
    }
}

private struct DAWHUIControlUpdate: Equatable {
    var transportStates: [DAWTransportCommand: Bool]
    var displayFeedbackMode: DAWDisplayFeedbackMode?
    var receivedAt: Date
}

private struct DAWMCUControlUpdate: Equatable {
    var transportStates: [DAWTransportCommand: Bool]
    var receivedAt: Date
}

enum DAWTransportCommandEncoder {
    private static let huiTransportNoteByCommand: [DAWTransportCommand: UInt8] = [
        .rewind: 91,
        .fastForward: 92,
        .stop: 93,
        .play: 94,
        .record: 95
    ]
    private static let proToolsHUITransportPortByCommand: [DAWTransportCommand: UInt8] = [
        .rewind: 0x01,
        .fastForward: 0x02,
        .stop: 0x03,
        .play: 0x04,
        .record: 0x05
    ]
    private static let proToolsHUITransportZone: UInt8 = 0x0E
    private static let mcuTransportNoteByCommand: [DAWTransportCommand: UInt8] = [
        .rewind: 0x5B,
        .fastForward: 0x5C,
        .stop: 0x5D,
        .play: 0x5E,
        .record: 0x5F
    ]

    static let huiPingRequest: [UInt8] = [0x90, 0x00, 0x00]
    static let huiPingReply: [UInt8] = [0x90, 0x00, 0x7F]

    static func encode(
        command: DAWTransportCommand,
        configuration: DAWTransportModuleConfiguration,
        isInputConnected: Bool,
        isOutputConnected: Bool
    ) -> [UInt8] {
        switch resolvedProtocol(
            configuration: configuration,
            isInputConnected: isInputConnected,
            isOutputConnected: isOutputConnected
        ) {
        case .mmc:
            return encodeMMC(command: command)
        case .mcu:
            return encodeMCU(command: command)
        case .hui:
            return encodeHUI(command: command)
        }
    }

    fileprivate static func releaseBytes(
        command: DAWTransportCommand,
        transportProtocol: DAWTransportProtocol,
        dawType: DAWTransportType
    ) -> [UInt8]? {
        guard shouldSendRelease(for: command, transportProtocol: transportProtocol, dawType: dawType) else {
            return nil
        }

        switch transportProtocol {
        case .mmc:
            return nil
        case .mcu:
            let note = mcuTransportNoteByCommand[command] ?? 0x5D
            return [0x80, note, 0x00]
        case .hui:
            let port = proToolsHUITransportPortByCommand[command] ?? 0x04
            return [0xB0, 0x0F, proToolsHUITransportZone, 0xB0, 0x2F, port]
        }
    }

    private static func shouldSendRelease(
        for command: DAWTransportCommand,
        transportProtocol: DAWTransportProtocol,
        dawType: DAWTransportType
    ) -> Bool {
        switch transportProtocol {
        case .mmc:
            return false
        case .mcu, .hui:
            return true
        }
    }

    fileprivate static func resolvedProtocol(
        configuration: DAWTransportModuleConfiguration,
        isInputConnected: Bool,
        isOutputConnected: Bool
    ) -> DAWTransportProtocol {
        guard isOutputConnected else { return .mmc }

        let commandMode = configuration.commandMode == .automatic
            ? configuration.dawType.preferredCommandMode
            : configuration.commandMode

        switch commandMode {
        case .mmc:
            return .mmc
        case .mcu:
            return configuration.dawType.supportsMCU ? .mcu : .mmc
        case .hui:
            return canUseHUI(configuration: configuration, isInputConnected: isInputConnected) ? .hui : .mmc
        case .automatic:
            return .mmc
        }
    }

    static func shouldReplyToHUIPing(configuration: DAWTransportModuleConfiguration) -> Bool {
        configuration.dawType.supportsHUI
    }

    static func containsHUIPingRequest(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 3 else { return false }
        for index in 0...(bytes.count - 3) {
            if bytes[index] == huiPingRequest[0],
               bytes[index + 1] == huiPingRequest[1],
               bytes[index + 2] == huiPingRequest[2] {
                return true
            }
        }
        return false
    }

    private static func canUseHUI(
        configuration: DAWTransportModuleConfiguration,
        isInputConnected: Bool
    ) -> Bool {
        guard configuration.dawType.supportsHUI else { return false }
        if configuration.dawType.requiresHUIPingReply {
            return isInputConnected
        }
        return true
    }

    private static func encodeMMC(command: DAWTransportCommand) -> [UInt8] {
        let commandByte: UInt8
        switch command {
        case .stop:
            commandByte = 0x01
        case .play:
            commandByte = 0x02
        case .fastForward:
            commandByte = 0x04
        case .rewind:
            commandByte = 0x05
        case .record:
            commandByte = 0x06
        }

        return [0xF0, 0x7F, 0x7F, 0x06, commandByte, 0xF7]
    }

    private static func encodeHUI(command: DAWTransportCommand) -> [UInt8] {
        let port = proToolsHUITransportPortByCommand[command] ?? 0x04
        return [0xB0, 0x0F, proToolsHUITransportZone, 0xB0, 0x2F, 0x40 | port]
    }

    private static func encodeMCU(command: DAWTransportCommand) -> [UInt8] {
        let note = mcuTransportNoteByCommand[command] ?? 0x5D
        return [0x90, note, 0x7F]
    }
}

/// A complete MIDI timecode message in a packet: the last quarter frame of a set (piece 7,
/// every two frames) or a full-frame locate. The DAW reads the timecode itself from the
/// shared stream (`TimecodeService`), the same one Timecode tiles read; this only tells it
/// MTC is arriving on its input, without waking the main thread for every quarter frame.
enum DAWMTCActivity {
    static func completesTimecode(_ bytes: [UInt8]) -> Bool {
        var index = 0
        while index < bytes.count {
            switch bytes[index] {
            case 0xF1 where index + 1 < bytes.count:
                if bytes[index + 1] & 0x70 == 0x70 { return true }
                index += 2
            case 0xF0:
                // F0 7F <device> 01 01 hr mn sc fr F7
                if index + 4 < bytes.count, bytes[index + 1] == 0x7F, bytes[index + 3] == 0x01, bytes[index + 4] == 0x01 {
                    return true
                }
                index += 1
            default:
                index += 1
            }
        }
        return false
    }
}

final class DAWHUIDisplayParser {
    private static let sysexHeader: [UInt8] = [0xF0, 0x00, 0x00, 0x66, 0x05, 0x00]
    private static let timeDisplayCommand: UInt8 = 0x11
    private var digits: [UInt8?] = Array(repeating: nil, count: 8)
    private var lastStableText: String?

    nonisolated deinit {}

    func consume(bytes: [UInt8], receivedAt: Date = Date()) -> DAWHUIDisplayUpdate? {
        guard bytes.count >= Self.sysexHeader.count + 3 else { return nil }

        var index = 0
        var lastUpdate: DAWHUIDisplayUpdate?
        while index < bytes.count {
            guard bytes[index] == 0xF0 else {
                index += 1
                continue
            }

            guard
                index + Self.sysexHeader.count < bytes.count,
                Array(bytes[index..<(index + Self.sysexHeader.count)]) == Self.sysexHeader
            else {
                index += 1
                continue
            }

            let command = bytes[index + Self.sysexHeader.count]
            let payloadStart = index + Self.sysexHeader.count + 1
            var payloadEnd = payloadStart
            while payloadEnd < bytes.count, bytes[payloadEnd] != 0xF7 {
                payloadEnd += 1
            }
            guard payloadEnd < bytes.count else { break }

            if command == Self.timeDisplayCommand {
                let payload = Array(bytes[payloadStart..<payloadEnd])
                if let text = decodeDisplayText(payload), !text.isEmpty {
                    lastUpdate = DAWHUIDisplayUpdate(text: text, receivedAt: receivedAt)
                }
            }

            index = payloadEnd + 1
        }

        return lastUpdate
    }

    private func decodeDisplayText(_ payload: [UInt8]) -> String? {
        guard !payload.isEmpty else { return nil }
        for (index, value) in payload.prefix(8).enumerated() {
            digits[index] = value
        }
        return currentStableDisplayText()
    }

    private func currentStableDisplayText() -> String? {
        let rendered = digits.reversed().compactMap { value -> String? in
            guard let value else { return nil }
            return decodeDigit(value)
        }.joined()
        let trailingTrimmed = rendered.trimmingTrailingWhitespaceAndNewlines()
        let displayText = rendered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !displayText.isEmpty else { return nil }

        if isLikelyLeftTruncatedRefresh(rendered: trailingTrimmed, displayText: displayText) {
            return lastStableText
        }

        lastStableText = displayText
        return displayText
    }

    private func isLikelyLeftTruncatedRefresh(rendered: String, displayText: String) -> Bool {
        guard
            rendered.first == " ",
            let lastStableText,
            lastStableText.count > displayText.count,
            lastStableText.hasSuffix(displayText)
        else {
            return false
        }

        return true
    }

    private func decodeDigit(_ value: UInt8) -> String? {
        if value == 0x20 {
            return " "
        }

        let characterNibble = Int(value & 0x0F)
        let hasDecimalPoint = (value & 0x10) != 0

        let character: String
        switch characterNibble {
        case 0...9:
            character = String(characterNibble)
        case 0x0A:
            character = "A"
        case 0x0B:
            character = "b"
        case 0x0C:
            character = "C"
        case 0x0D:
            character = "-"
        case 0x0E:
            character = "E"
        case 0x0F:
            character = "F"
        default:
            return nil
        }

        return hasDecimalPoint ? "\(character)." : character
    }
}

private extension String {
    func trimmingTrailingWhitespaceAndNewlines() -> String {
        var result = self
        while result.last?.isWhitespace == true {
            result.removeLast()
        }
        return result
    }
}

final class DAWMCUDisplayParser {
    private let digitControllerRange = 0x40...0x49
    private var digits: [Int: String] = [:]
    private var seenControllers = Set<Int>()
    private var hasCompleteSnapshot = false

    func consume(bytes: [UInt8], receivedAt: Date = Date()) -> DAWMCUDisplayUpdate? {
        guard !bytes.isEmpty else { return nil }

        var index = 0
        var lastUpdate: DAWMCUDisplayUpdate?
        while index + 2 < bytes.count {
            let status = bytes[index]
            let controller = Int(bytes[index + 1])
            let value = bytes[index + 2]

            guard status == 0xB0 else {
                index += 1
                continue
            }

            if controller == 0x78 || controller == 0x7B {
                index += 3
                continue
            }

            if digitControllerRange.contains(controller),
               let decodedDigit = decodeDigit(value) {
                digits[controller] = decodedDigit
                seenControllers.insert(controller)
                hasCompleteSnapshot = hasCompleteSnapshot || digitControllerRange.allSatisfy { seenControllers.contains($0) }

                if hasCompleteSnapshot,
                   let text = currentDisplayText() {
                    lastUpdate = DAWMCUDisplayUpdate(text: text, receivedAt: receivedAt)
                }
                index += 3
            } else {
                index += 1
            }
        }

        return lastUpdate
    }

    private func decodeDigit(_ value: UInt8) -> String? {
        if value == 0x00 {
            return " "
        }

        if value >= 0x20 && value <= 0x7E {
            return String(UnicodeScalar(Int(value))!)
        }

        let hasDot = (value & 0x40) != 0
        let digitValue = Int(value & 0x0F)

        let character: String
        switch digitValue {
        case 0...9:
            character = String(digitValue)
        case 0x0A:
            character = "A"
        case 0x0B:
            character = "b"
        case 0x0C:
            character = "C"
        case 0x0D:
            character = "d"
        case 0x0E:
            character = "E"
        case 0x0F:
            character = "F"
        default:
            return nil
        }

        return hasDot ? "\(character)." : character
    }

    private func currentDisplayText() -> String? {
        if let reaperBarsBeats = formattedReaperBarsBeatsDisplay() {
            return reaperBarsBeats
        }

        let orderedControllers = Array(digitControllerRange).sorted()
        let fragments = orderedControllers.compactMap { controller -> String? in
            guard let fragment = digits[controller], fragment != " " else { return nil }
            return fragment
        }
        guard !fragments.isEmpty else { return nil }
        return fragments.joined()
    }

    private func formattedReaperBarsBeatsDisplay() -> String? {
        let barHundreds = value(for: 0x49)
        let barTens = value(for: 0x48)
        let barOnes = value(for: 0x47)
        let beatTens = value(for: 0x46)
        let beatOnes = value(for: 0x45)
        let tickHundreds = value(for: 0x42)
        let tickTens = value(for: 0x41)
        let tickOnes = value(for: 0x40)

        guard [barHundreds, barTens, barOnes, beatTens, beatOnes, tickHundreds, tickTens, tickOnes].contains(where: { $0 != nil }) else {
            return nil
        }

        let barText = [barHundreds, barTens, barOnes].compactMap { $0 }.joined()
        let beatText = [beatTens, beatOnes].compactMap { $0 }.joined()
        let tickText = [tickHundreds, tickTens, tickOnes].compactMap { $0 }.joined()

        var components: [String] = []
        if !barText.isEmpty { components.append(barText) }
        if !beatText.isEmpty { components.append(beatText) }
        if !tickText.isEmpty { components.append(tickText) }

        guard !components.isEmpty else { return nil }
        return components.joined(separator: ".")
    }

    private func value(for controller: Int) -> String? {
        guard let value = digits[controller], value != " " else { return nil }
        return value
    }
}

private final class DAWMCUControlParser {
    private static let transportCommandByNote: [UInt8: DAWTransportCommand] = [
        0x5B: .rewind,
        0x5C: .fastForward,
        0x5D: .stop,
        0x5E: .play,
        0x5F: .record
    ]

    private var transportStates: [DAWTransportCommand: Bool] = [:]

    func consume(bytes: [UInt8], receivedAt: Date = Date()) -> DAWMCUControlUpdate? {
        guard !bytes.isEmpty else { return nil }

        var index = 0
        var changed = false
        while index + 2 < bytes.count {
            let status = bytes[index]
            let note = bytes[index + 1]
            let velocity = bytes[index + 2]

            guard let command = Self.transportCommandByNote[note] else {
                index += 1
                continue
            }

            let statusKind = status & 0xF0
            guard statusKind == 0x90 || statusKind == 0x80 else {
                index += 1
                continue
            }

            let isOn = statusKind == 0x90 && velocity > 0
            let previous = transportStates[command]
            transportStates[command] = isOn
            changed = changed || previous != isOn
            index += 3
        }

        guard changed else { return nil }
        return DAWMCUControlUpdate(transportStates: transportStates, receivedAt: receivedAt)
    }
}

private final class DAWHUIControlParser {
    private static let zoneSelectController: UInt8 = 0x0C
    private static let portValueController: UInt8 = 0x2C
    private static let transportZone: UInt8 = 0x0E
    private static let displayModeZone: UInt8 = 0x16

    private static let transportCommandByPort: [UInt8: DAWTransportCommand] = [
        0x01: .rewind,
        0x02: .fastForward,
        0x03: .stop,
        0x04: .play,
        0x05: .record
    ]

    private static let displayModeByPort: [UInt8: DAWDisplayFeedbackMode] = [
        0x00: .timecode,
        0x01: .feetFrames,
        0x02: .barsBeats
    ]

    private var selectedZone: UInt8?
    private var transportStates: [DAWTransportCommand: Bool] = [:]
    private var activeDisplayFeedbackMode: DAWDisplayFeedbackMode?

    func consume(bytes: [UInt8], receivedAt: Date = Date()) -> DAWHUIControlUpdate? {
        guard !bytes.isEmpty else { return nil }

        var index = 0
        var changed = false
        while index + 2 < bytes.count {
            let status = bytes[index]
            let controller = bytes[index + 1]
            let value = bytes[index + 2]

            guard (status & 0xF0) == 0xB0 else {
                index += 1
                continue
            }

            switch controller {
            case Self.zoneSelectController:
                selectedZone = value
                index += 3

            case Self.portValueController:
                if handlePortValue(value) {
                    changed = true
                }
                index += 3

            default:
                index += 3
            }
        }

        guard changed else { return nil }
        return DAWHUIControlUpdate(
            transportStates: transportStates,
            displayFeedbackMode: activeDisplayFeedbackMode,
            receivedAt: receivedAt
        )
    }

    private func handlePortValue(_ value: UInt8) -> Bool {
        guard let selectedZone else { return false }

        let port = value & 0x07
        let isOn = (value & 0x40) != 0

        if selectedZone == Self.transportZone,
           let command = Self.transportCommandByPort[port] {
            let previous = transportStates[command]
            transportStates[command] = isOn
            return previous != isOn
        }

        if selectedZone == Self.displayModeZone,
           let mode = Self.displayModeByPort[port] {
            let previous = activeDisplayFeedbackMode
            if isOn {
                activeDisplayFeedbackMode = mode
            } else if previous == mode {
                activeDisplayFeedbackMode = nil
            }
            return previous != activeDisplayFeedbackMode
        }

        return false
    }
}

private struct MIDISourceOption: Identifiable, Hashable {
    let id: Int32
    let name: String
}

private enum MIDISourceDiscovery {
    static func currentSources() -> [MIDISourceOption] {
        let count = MIDIGetNumberOfSources()
        var result: [MIDISourceOption] = []
        result.reserveCapacity(Int(count))

        for index in 0..<count {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

            var uniqueID: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &uniqueID)

            var nameRef: Unmanaged<CFString>?
            MIDIObjectGetStringProperty(endpoint, kMIDIPropertyName, &nameRef)
            let name = (nameRef?.takeRetainedValue() as String?) ?? "MIDI Source \(index)"
            result.append(MIDISourceOption(id: uniqueID, name: name))
        }

        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func endpoint(for uniqueID: Int32) -> MIDIEndpointRef? {
        let count = MIDIGetNumberOfSources()
        for index in 0..<count {
            let endpoint = MIDIGetSource(index)
            guard endpoint != 0, !RelayOwnMIDIEndpoint.isOwn(endpoint) else { continue }

            var candidateID: Int32 = 0
            MIDIObjectGetIntegerProperty(endpoint, kMIDIPropertyUniqueID, &candidateID)
            if candidateID == uniqueID {
                return endpoint
            }
        }
        return nil
    }
}

private enum DAWTransportConstants {
    static let mtcStaleAfter: TimeInterval = 1.0
    static let timecodePlaceholder = "--:--:--:--"
    static let dawDisplayStaleAfter: TimeInterval = 5.0
    static let mcuDisplayStaleAfter: TimeInterval = 15.0
    static let statusTimerInterval: TimeInterval = 0.2
    static let buttonReleaseDelay: TimeInterval = 0.05
    static let receiveDebugLogLimit: Int = 40
}

final class DAWTransportViewModel: ObservableObject {
    // Not `@Published`: the status snapshot rebuilds every value at 5 Hz and on every MIDI
    // message, and a `@Published` write notifies even when the value is unchanged, which
    // redrew the tile on every pass. These notify only on a real change.
    private(set) var displayedTimecode: String = DAWTransportConstants.timecodePlaceholder {
        willSet { if newValue != displayedTimecode { objectWillChange.send() } }
    }
    private(set) var displayPlaceholder: String = DAWTransportConstants.timecodePlaceholder {
        willSet { if newValue != displayPlaceholder { objectWillChange.send() } }
    }
    private(set) var connectionLabel: DAWTransportConnectionLabel = DAWTransportConnectionLabelResolver.resolve(
        configuration: .default()
    ) {
        willSet { if newValue != connectionLabel { objectWillChange.send() } }
    }
    private(set) var connectionState: DAWTransportConnectionState = .disconnected {
        willSet { if newValue != connectionState { objectWillChange.send() } }
    }
    private(set) var connectionStatusText: String = DAWTransportConnectionState.disconnected.title {
        willSet { if newValue != connectionStatusText { objectWillChange.send() } }
    }
    private(set) var inputStatusText: String = "Input: Automatic" {
        willSet { if newValue != inputStatusText { objectWillChange.send() } }
    }
    private(set) var outputStatusText: String = "Output: Automatic" {
        willSet { if newValue != outputStatusText { objectWillChange.send() } }
    }
    private(set) var mtcStatusText: String = "Waiting for MTC" {
        willSet { if newValue != mtcStatusText { objectWillChange.send() } }
    }
    private(set) var lastReceivedAgeText: String = "Last: -" {
        willSet { if newValue != lastReceivedAgeText { objectWillChange.send() } }
    }
    private(set) var frameRateText: String = "Rate: detecting" {
        willSet { if newValue != frameRateText { objectWillChange.send() } }
    }
    /// The MIDI timecode's rate, as the shared reader detected it; kept after MTC stops.
    private(set) var frameRate: TimecodeRate? {
        willSet { if newValue != frameRate { objectWillChange.send() } }
    }
    /// The line under the counter while it shows MIDI timecode: its rate.
    private(set) var counterCaption: String? {
        willSet { if newValue != counterCaption { objectWillChange.send() } }
    }
    private(set) var transportProtocolText: String = "Transport: MMC" {
        willSet { if newValue != transportProtocolText { objectWillChange.send() } }
    }
    private(set) var warningText: String? = nil {
        willSet { if newValue != warningText { objectWillChange.send() } }
    }
    private(set) var isReceivingMTC: Bool = false {
        willSet { if newValue != isReceivingMTC { objectWillChange.send() } }
    }
    private(set) var isMTCStale: Bool = false {
        willSet { if newValue != isMTCStale { objectWillChange.send() } }
    }
    private(set) var isInputConnected: Bool = false {
        willSet { if newValue != isInputConnected { objectWillChange.send() } }
    }
    private(set) var isOutputConnected: Bool = false {
        willSet { if newValue != isOutputConnected { objectWillChange.send() } }
    }
    /// The DAW's Record light is on: armed or recording.
    private(set) var isRecordEnabled: Bool = false {
        willSet { if newValue != isRecordEnabled { objectWillChange.send() } }
    }
    private(set) var recordState: DAWRecordState = .off {
        willSet { if newValue != recordState { objectWillChange.send() } }
    }
    private(set) var isRecordFlashVisible: Bool = false {
        willSet { if newValue != isRecordFlashVisible { objectWillChange.send() } }
    }
    private(set) var isPlaying: Bool = false {
        willSet { if newValue != isPlaying { objectWillChange.send() } }
    }

    private var configuration: DAWTransportModuleConfiguration
    /// The tile's module ID, set by `DAWTransportViewModelStore`: transport changes are
    /// reported under it for DAW Transport triggers and shared values. Nil in previews.
    var reportingModuleId: UUID?
    /// The last phase reported, so only changes are posted.
    private var lastReportedPhase: DAWTransportPhase?
    private var lastRecordLightAt: Date?
    /// The shared MIDI timecode reader (the Timecode tile's): detects 23.976 and 29.97
    /// from the real speed and counts drop-frame properly.
    private let mtcStream: TimecodeSourceRouter
    private let huiDisplayParser = DAWHUIDisplayParser()
    private let mcuDisplayParser = DAWMCUDisplayParser()
    private let huiControlParser = DAWHUIControlParser()
    private let mcuControlParser = DAWMCUControlParser()
    private var client = MIDIClientRef()
    private var inputPort = MIDIPortRef()
    private var connectedSources: [MIDIEndpointRef] = []
    private var statusTimer: Timer?
    /// While the counter shows running MIDI timecode: the next redraw, a quarter frame after
    /// the next frame edge (see `TimecodeChannelDriver`).
    private var counterTimer: Timer?
    /// Port lists as of the last refresh. Enumerating CoreMIDI on every 5 Hz status pass
    /// cost more than the rest of the pass; lists refresh on CoreMIDI setup changes instead.
    private var cachedSources: [MIDISourceOption] = []
    private var cachedDestinations: [MIDIDestinationOption] = []
    /// Tiles currently on screen for this model. The status timer only runs while one is:
    /// the store keeps models alive for every DAW tile ever shown.
    private var visibleTileCount = 0
    /// The last MIDI timecode position shown, kept while MTC is stale.
    private var lastMTCText: String? = nil
    private var lastMTCReceivedAt: Date? = nil
    private var lastDAWCounterDisplay: DAWCounterDisplay? = nil
    private var lastHUIDisplayAt: Date? = nil
    /// The last HUI ping from the DAW: the link's heartbeat.
    private var lastHUIPingAt: Date? = nil
    private var transportStates: [DAWTransportCommand: Bool] = [:]
    private var hasKnownTransportPlayState: Bool = false
    private var displayFeedbackMode: DAWDisplayFeedbackMode? = nil
    private var hasLoggedMTCReceivingState: Bool = false
    private var hasLoggedMTCStaleState: Bool = false
    private var hasLoggedHUIReceivingState: Bool = false
    private var hasLoggedHUIStaleState: Bool = false
    private var hasLoggedDisplayRawFallback: Bool = false
    private var receiveDebugLogCount: Int = 0
    /// False in tests: no CoreMIDI client, no virtual ports.
    private let startsMIDI: Bool

    init(configuration: DAWTransportModuleConfiguration, mtcStream: TimecodeSourceRouter? = nil, startsMIDI: Bool = true) {
        self.mtcStream = mtcStream ?? TimecodeService.shared.router
        self.configuration = {
            var normalizedConfiguration = configuration
            normalizedConfiguration.dawType = configuration.dawType.normalizedForCurrentBuild
            normalizedConfiguration.commandMode = normalizedConfiguration.dawType.preferredCommandMode
            normalizedConfiguration.displayMode = DAWTransportDisplayModeResolver.normalized(
                configuration.displayMode,
                for: normalizedConfiguration.dawType
            )
            if normalizedConfiguration.dawType == .proToolsHUI {
                normalizedConfiguration.appendMTCToDAWDisplay = false
            }
            if !normalizedConfiguration.dawType.supportsDisplayFeedback || normalizedConfiguration.displayMode == .timecode {
                normalizedConfiguration.appendMTCToDAWDisplay = false
            }
            return normalizedConfiguration
        }()
        self.startsMIDI = startsMIDI
        if startsMIDI {
            DAWHUIVirtualPorts.shared.startIfNeeded(timecodeRouter: self.mtcStream)
            setupMIDI()
            refreshMIDIPorts()
        }
        updateStatusSnapshot()
    }

    func tileDidAppear() {
        visibleTileCount += 1
        guard visibleTileCount == 1 else { return }
        updateStatusSnapshot()
        startStatusTimer()
    }

    var isStatusTimerRunning: Bool { statusTimer != nil }

    func tileDidDisappear() {
        visibleTileCount = max(0, visibleTileCount - 1)
        guard visibleTileCount == 0 else { return }
        statusTimer?.invalidate()
        statusTimer = nil
        counterTimer?.invalidate()
        counterTimer = nil
    }

    deinit {
        disconnectSources()
        statusTimer?.invalidate()
        counterTimer?.invalidate()
    }

    func updateConfiguration(_ configuration: DAWTransportModuleConfiguration) {
        let normalizedConfiguration = normalized(configuration)
        let inputChanged = self.configuration.midiInputSourceID != normalizedConfiguration.midiInputSourceID
        let outputChanged = self.configuration.midiOutputDestinationID != normalizedConfiguration.midiOutputDestinationID
        let modeChanged = self.configuration.commandMode != normalizedConfiguration.commandMode
        let dawChanged = self.configuration.dawType != normalizedConfiguration.dawType
        let debugUIChanged = self.configuration.showDebugUI != normalizedConfiguration.showDebugUI

        self.configuration = normalizedConfiguration

        if dawChanged {
            hasKnownTransportPlayState = false
            transportStates = [:]
            lastRecordLightAt = nil
            lastDAWCounterDisplay = nil
            lastMTCText = nil
            frameRate = nil
            lastHUIDisplayAt = nil
            lastMTCReceivedAt = nil
        }
        if dawChanged || inputChanged {
            lastHUIPingAt = nil
        }

        if inputChanged || outputChanged {
            refreshMIDIPorts()
        } else if modeChanged || dawChanged || debugUIChanged {
            updateStatusSnapshot()
        }
    }

    func refreshMIDIPorts() {
        MIDISendManager.shared.refreshDestinations()
        cachedSources = MIDISourceDiscovery.currentSources()
        cachedDestinations = MIDIDestinationDiscovery.currentDestinations()
        reconnectSelectedSources()
        logSelectedPorts()
        updateStatusSnapshot()
    }

    /// Pro Tools over HUI: Record arms the transport and Play starts recording, as on a real
    /// HUI. (Over MMC, Record is a record strobe that starts recording at once.)
    var recordButtonOnlyArms: Bool {
        configuration.dawType == .proToolsHUI
            && DAWTransportCommandEncoder.resolvedProtocol(
                configuration: configuration,
                isInputConnected: isInputConnected,
                isOutputConnected: isOutputConnected
            ) == .hui
    }

    func send(_ command: DAWTransportCommand, isLiveMode: Bool) {
        let resolvedProtocol = DAWTransportCommandEncoder.resolvedProtocol(
            configuration: configuration,
            isInputConnected: isInputConnected,
            isOutputConnected: isOutputConnected
        )

        guard isLiveMode else {
            RelayDiagnosticsStore.shared.recordError("Blocked DAW transport command outside Live Mode", tag: "DAW Transport")
            print("[DAWTransport] blocked_outside_live_mode daw=\(configuration.dawType.rawValue) command=\(command.rawValue)")
            updateStatusSnapshot()
            return
        }

        guard isOutputConnected else {
            RelayDiagnosticsStore.shared.recordError("DAW Transport send blocked: missing MIDI output", tag: "DAW Transport")
            updateStatusSnapshot()
            return
        }

        let bytes = DAWTransportCommandEncoder.encode(
            command: command,
            configuration: configuration,
            isInputConnected: isInputConnected,
            isOutputConnected: isOutputConnected
        )

        print("[DAWTransport] send daw=\(configuration.dawType.rawValue) protocol=\(resolvedProtocol.rawValue) command=\(command.rawValue)")
        let didSend = sendToDAW(bytes)
        if !didSend {
            RelayDiagnosticsStore.shared.recordError("DAW Transport send failed for \(command.rawValue)", tag: "DAW Transport")
        }
        if didSend,
           let destinationID = configuration.midiOutputDestinationID,
           let releaseBytes = DAWTransportCommandEncoder.releaseBytes(
                command: command,
                transportProtocol: resolvedProtocol,
                dawType: configuration.dawType
           ) {
            DispatchQueue.main.asyncAfter(deadline: .now() + DAWTransportConstants.buttonReleaseDelay) { [weak self] in
                let releaseDidSend = self?.sendToDAW(releaseBytes, destinationID: destinationID) ?? false
                if !releaseDidSend {
                    RelayDiagnosticsStore.shared.recordError("DAW Transport release send failed for \(command.rawValue)", tag: "DAW Transport")
                }
            }
        }
        updateStatusSnapshot()
    }

    /// Sends to the tile's MIDI output: Relay's own "Relay HUI Out" port or a CoreMIDI
    /// destination. `destinationID` defaults to the current output.
    private func sendToDAW(_ bytes: [UInt8]) -> Bool {
        sendToDAW(bytes, destinationID: configuration.midiOutputDestinationID)
    }

    private func sendToDAW(_ bytes: [UInt8], destinationID target: Int32?) -> Bool {
        if DAWHUIVirtualPorts.isVirtualOutput(target) {
            return DAWHUIVirtualPorts.shared.send(bytes: bytes)
        }
        return MIDISendManager.shared.send(bytes: bytes, to: target)
    }

    /// Called on CoreMIDI's thread, from this model's input port or from "Relay HUI In".
    func handlePacketList(_ pktList: UnsafePointer<MIDIPacketList>, sourceID: Int32?) {
        MIDIPacketListParser.forEachPacket(in: pktList) { packet in
            let bytes = MIDIPacketListParser.extractBytes(packet: packet.pointee)
            logReceivedBytesIfNeeded(bytes, sourceID: sourceID)
            respondToHUIPingIfNeeded(bytes: bytes)
            let receivedAt = Date()
            if DAWMTCActivity.completesTimecode(bytes) {
                handleMTCActivity(receivedAt: receivedAt, sourceID: sourceID)
            }
            if configuration.dawType.supportsHUI,
               let update = huiDisplayParser.consume(bytes: bytes, receivedAt: receivedAt) {
                handle(huiDisplayUpdate: update, sourceID: sourceID)
            }
            if configuration.dawType.supportsMCU,
               let update = mcuDisplayParser.consume(bytes: bytes, receivedAt: receivedAt) {
                handle(mcuDisplayUpdate: update, sourceID: sourceID)
            }
            if configuration.dawType.supportsMCU,
               let update = mcuControlParser.consume(bytes: bytes, receivedAt: receivedAt) {
                handle(mcuControlUpdate: update)
            }
            if configuration.dawType.supportsHUI,
               let update = huiControlParser.consume(bytes: bytes, receivedAt: receivedAt) {
                handle(huiControlUpdate: update)
            }
        }
    }

    private func logReceivedBytesIfNeeded(_ bytes: [UInt8], sourceID: Int32?) {
        guard receiveDebugLogCount < DAWTransportConstants.receiveDebugLogLimit else { return }
        guard configuration.dawType.supportsDisplayFeedback else { return }
        guard bytes.contains(where: { $0 >= 0x80 }) else { return }

        receiveDebugLogCount += 1
        let sourceLabel = sourceID.map(String.init) ?? "automatic"
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        print("[DAWTransport] recv source=\(sourceLabel) bytes=\(hex)")
    }

    private func respondToHUIPingIfNeeded(bytes: [UInt8]) {
        guard DAWTransportCommandEncoder.shouldReplyToHUIPing(configuration: configuration) else { return }
        guard DAWTransportCommandEncoder.containsHUIPingRequest(bytes) else { return }
        let pingedAt = Date()
        DispatchQueue.main.async { [weak self] in
            self?.lastHUIPingAt = pingedAt
        }
        guard isOutputConnected else { return }

        let didSend = sendToDAW(DAWTransportCommandEncoder.huiPingReply)
        if didSend {
            print("[DAWTransport] HUI ping reply daw=\(configuration.dawType.rawValue)")
        } else {
            RelayDiagnosticsStore.shared.recordError("DAW Transport failed to send HUI ping reply", tag: "DAW Transport")
        }
    }

    private func handleMTCActivity(receivedAt: Date, sourceID: Int32?) {
        DispatchQueue.main.async {
            self.lastMTCReceivedAt = receivedAt

            if !self.hasLoggedMTCReceivingState {
                let sourceLabel = sourceID.map(String.init) ?? "automatic"
                print("[DAWTransport] MTC receiving daw=\(self.configuration.dawType.rawValue) source=\(sourceLabel)")
                self.hasLoggedMTCReceivingState = true
                self.hasLoggedMTCStaleState = false
            }

            self.updateStatusSnapshot()
        }
    }

    private func handle(huiDisplayUpdate: DAWHUIDisplayUpdate, sourceID: Int32?) {
        DispatchQueue.main.async {
            self.lastDAWCounterDisplay = DAWCounterClassifier.classify(
                rawText: huiDisplayUpdate.text,
                explicitFeedbackMode: self.displayFeedbackMode,
                dawType: self.configuration.dawType,
                source: .huiDisplay,
                receivedAt: huiDisplayUpdate.receivedAt
            )
            if self.lastDAWCounterDisplay?.confidence == .rawFallback, !self.hasLoggedDisplayRawFallback {
                print("[DAWTransport] display_raw_fallback daw=\(self.configuration.dawType.rawValue) source=huiDisplay")
                self.hasLoggedDisplayRawFallback = true
            }
            self.lastHUIDisplayAt = huiDisplayUpdate.receivedAt

            if !self.hasLoggedHUIReceivingState {
                let sourceLabel = sourceID.map(String.init) ?? "automatic"
                print("[DAWTransport] HUI display receiving daw=\(self.configuration.dawType.rawValue) source=\(sourceLabel) counter=\(self.lastDAWCounterDisplay?.kind.rawValue ?? "unknown") confidence=\(self.lastDAWCounterDisplay?.confidence.rawValue ?? "unknown")")
                self.hasLoggedHUIReceivingState = true
                self.hasLoggedHUIStaleState = false
            }

            self.updateStatusSnapshot()
        }
    }

    private func handle(mcuDisplayUpdate: DAWMCUDisplayUpdate, sourceID: Int32?) {
        DispatchQueue.main.async {
            self.lastDAWCounterDisplay = DAWCounterClassifier.classify(
                rawText: mcuDisplayUpdate.text,
                explicitFeedbackMode: self.displayFeedbackMode,
                dawType: self.configuration.dawType,
                source: .mcuDisplay,
                receivedAt: mcuDisplayUpdate.receivedAt
            )
            if self.lastDAWCounterDisplay?.confidence == .rawFallback, !self.hasLoggedDisplayRawFallback {
                print("[DAWTransport] display_raw_fallback daw=\(self.configuration.dawType.rawValue) source=mcuDisplay")
                self.hasLoggedDisplayRawFallback = true
            }
            self.lastHUIDisplayAt = mcuDisplayUpdate.receivedAt

            if !self.hasLoggedHUIReceivingState {
                let sourceLabel = sourceID.map(String.init) ?? "automatic"
                print("[DAWTransport] MCU display receiving daw=\(self.configuration.dawType.rawValue) source=\(sourceLabel) counter=\(self.lastDAWCounterDisplay?.kind.rawValue ?? "unknown") confidence=\(self.lastDAWCounterDisplay?.confidence.rawValue ?? "unknown")")
                self.hasLoggedHUIReceivingState = true
                self.hasLoggedHUIStaleState = false
            }

            self.updateStatusSnapshot()
        }
    }

    private func handle(huiControlUpdate: DAWHUIControlUpdate) {
        DispatchQueue.main.async {
            self.transportStates = huiControlUpdate.transportStates
            if huiControlUpdate.transportStates[.record] == true {
                self.lastRecordLightAt = huiControlUpdate.receivedAt
            }
            self.hasKnownTransportPlayState = true
            self.displayFeedbackMode = huiControlUpdate.displayFeedbackMode ?? self.displayFeedbackMode
            self.updateStatusSnapshot()
        }
    }

    private func handle(mcuControlUpdate: DAWMCUControlUpdate) {
        DispatchQueue.main.async {
            self.transportStates = mcuControlUpdate.transportStates
            self.hasKnownTransportPlayState = true
            self.lastHUIDisplayAt = mcuControlUpdate.receivedAt
            self.updateStatusSnapshot()
        }
    }

    /// MIDIClientCreate/MIDIInputPortCreate can block for tens of seconds if a third-party
    /// CoreMIDI driver/agent is misbehaving, so this runs off the main thread to avoid
    /// hanging the UI (this view model is constructed synchronously during thumbnail
    /// rendering immediately after a document opens).
    private func setupMIDI() {
        let refCon = Unmanaged.passUnretained(self).toOpaque()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var newClient = MIDIClientRef()
            var newPort = MIDIPortRef()
            RelayMIDIClientSetup.prepare()
            // The notify block runs on a CoreMIDI thread; port lists refresh on main.
            MIDIClientCreateWithBlock("RelayDAWTransport" as CFString, &newClient) { notification in
                guard notification.pointee.messageID == .msgSetupChanged else { return }
                DispatchQueue.main.async { [weak self] in
                    self?.refreshMIDIPorts()
                }
            }
            MIDIInputPortCreate(
                newClient,
                "RelayDAWTransportIn" as CFString,
                dawTransportReadProc,
                refCon,
                &newPort
            )
            DispatchQueue.main.async {
                guard let self else {
                    MIDIPortDispose(newPort)
                    MIDIClientDispose(newClient)
                    return
                }
                self.client = newClient
                self.inputPort = newPort
                self.refreshMIDIPorts()
            }
        }
    }

    private func reconnectSelectedSources() {
        disconnectSources()
        // "Relay HUI In" is Relay's own port: it delivers straight to subscribed tiles, with no
        // CoreMIDI connection. Automatic listens to it as well as to every other source.
        let selectedSourceID = configuration.midiInputSourceID
        if startsMIDI, DAWHUIVirtualPorts.shared.isRunning,
           selectedSourceID == nil || DAWHUIVirtualPorts.isVirtualInput(selectedSourceID) {
            DAWHUIVirtualPorts.shared.subscribe(self)
        } else {
            DAWHUIVirtualPorts.shared.unsubscribe(self)
        }
        guard inputPort != 0, !DAWHUIVirtualPorts.isVirtualInput(selectedSourceID) else { return }

        if let selectedSourceID {
            guard let endpoint = MIDISourceDiscovery.endpoint(for: selectedSourceID) else { return }
            let refCon = UnsafeMutableRawPointer(bitPattern: Int(selectedSourceID))
            MIDIPortConnectSource(inputPort, endpoint, refCon)
            connectedSources = [endpoint]
        } else {
            for source in MIDISourceDiscovery.currentSources() {
                guard let endpoint = MIDISourceDiscovery.endpoint(for: source.id) else { continue }
                let refCon = UnsafeMutableRawPointer(bitPattern: Int(source.id))
                MIDIPortConnectSource(inputPort, endpoint, refCon)
                connectedSources.append(endpoint)
            }
        }
    }

    private func disconnectSources() {
        guard inputPort != 0 else { return }
        for source in connectedSources {
            MIDIPortDisconnectSource(inputPort, source)
        }
        connectedSources.removeAll()
    }

    private func startStatusTimer() {
        statusTimer?.invalidate()
        statusTimer = Timer.scheduledTimer(withTimeInterval: DAWTransportConstants.statusTimerInterval, repeats: true) { [weak self] _ in
            self?.updateStatusSnapshot()
        }
    }

    private func updateStatusSnapshot() {
        defer { publishTransportStatus() }
        let availableSources = cachedSources
        let availableDestinations = cachedDestinations
        let selectedSourceID = configuration.midiInputSourceID
        let selectedDestinationID = configuration.midiOutputDestinationID

        let virtualPortsRunning = startsMIDI && DAWHUIVirtualPorts.shared.isRunning
        let usesVirtualInput = DAWHUIVirtualPorts.isVirtualInput(selectedSourceID)
        let usesVirtualOutput = DAWHUIVirtualPorts.isVirtualOutput(selectedDestinationID)

        let selectedInputName = usesVirtualInput ? DAWHUIVirtualPorts.inputName : selectedSourceID.flatMap { id in
            availableSources.first(where: { $0.id == id })?.name
        }
        let selectedOutputName = usesVirtualOutput ? DAWHUIVirtualPorts.outputName : selectedDestinationID.flatMap { id in
            availableDestinations.first(where: { $0.id == id })?.name
        }
        let automaticOutputName = selectedDestinationID == nil ? availableDestinations.first?.name : nil
        let inputName = selectedInputName ?? "Automatic"
        let outputName = selectedOutputName ?? "Automatic"

        if usesVirtualInput {
            isInputConnected = virtualPortsRunning
        } else if selectedSourceID == nil {
            isInputConnected = !availableSources.isEmpty || virtualPortsRunning
        } else {
            isInputConnected = availableSources.contains(where: { $0.id == selectedSourceID })
        }
        if usesVirtualOutput {
            isOutputConnected = virtualPortsRunning
        } else {
            isOutputConnected = MIDISendManager.shared.destination(for: selectedDestinationID) != nil
        }
        connectionLabel = DAWTransportConnectionLabelResolver.resolve(
            configuration: configuration,
            midiOutputName: selectedOutputName ?? automaticOutputName,
            midiInputName: selectedInputName
        )

        inputStatusText = "Input: \(inputName) \(isInputConnected ? "connected" : "missing")"
        outputStatusText = "Output: \(outputName) \(isOutputConnected ? "connected" : "missing")"

        let resolvedProtocol = DAWTransportCommandEncoder.resolvedProtocol(
            configuration: configuration,
            isInputConnected: isInputConnected,
            isOutputConnected: isOutputConnected
        )
        transportProtocolText = "Transport: \(resolvedProtocol.rawValue)"

        let now = Date()
        let mtcAge = lastMTCReceivedAt.map { now.timeIntervalSince($0) }
        let huiAge = lastHUIDisplayAt.map { now.timeIntervalSince($0) }
        let displayStaleAfter = configuration.dawType.supportsMCU
            ? DAWTransportConstants.mcuDisplayStaleAfter
            : DAWTransportConstants.dawDisplayStaleAfter
        let heartbeat: DAWHUILinkHeartbeat = configuration.dawType.supportsHUI
            ? DAWHUILinkHeartbeat.resolve(lastPingAt: lastHUIPingAt, now: now)
            : .unknown
        // A counter update counts as fresh for a few seconds, unless the pings have stopped:
        // then the link is down whatever the counter's age.
        let isHUIFresh = heartbeat != .lost && (huiAge.map { $0 <= displayStaleAfter } ?? false)
        // While pings arrive, the last counter is still the DAW's counter: Pro Tools only
        // sends it when it changes, so a stopped transport goes quiet without going stale.
        let isHUICounterCurrent = isHUIFresh || (heartbeat == .alive && lastDAWCounterDisplay != nil)
        let mtcReading = mtcStream.reading(forSourceID: configuration.midiInputSourceID, nowNs: TimecodeHostClock.nowNs())
        // Running timecode on the shared reader counts as fresh too: it stops within a few
        // frames of silence, well inside `mtcStaleAfter`.
        let isMTCFresh = mtcReading.status == .locked
            || (mtcAge.map { $0 <= DAWTransportConstants.mtcStaleAfter } ?? false)
        if let rate = mtcReading.rate {
            frameRate = rate
            if let frame = mtcReading.frame {
                lastMTCText = TimecodeMath.format(frame: frame, rate: rate)
            }
        }
        let rateName = frameRate?.displayName
        // The shared reader saw quarter frames end: the DAW stopped, as the Timecode tile says.
        let isMTCStopped = mtcReading.status == .stopped && lastMTCText != nil

        isPlaying = transportStates[.play] == true
        recordState = DAWRecordState.resolve(
            recordLightOn: transportStates[.record] == true,
            lastRecordLightAt: lastRecordLightAt,
            isPlaying: isPlaying,
            recordButtonOnlyArms: recordButtonOnlyArms,
            now: now
        )
        isRecordEnabled = recordState != .off
        isRecordFlashVisible = isRecordEnabled && Int(now.timeIntervalSinceReferenceDate / 0.35).isMultiple(of: 2)
        displayPlaceholder = currentDisplayPlaceholder()

        let dawCounterDisplay = lastDAWCounterDisplay

        let mtcDisplayText = lastMTCText
        let prefersMTCDisplay = configuration.displayMode == .timecode
        let appendedDisplayText: String? = {
            guard
                configuration.appendMTCToDAWDisplay,
                configuration.displayMode != .timecode,
                let dawCounterDisplay,
                let mtcDisplayText,
                isMTCFresh
            else {
                return nil
            }
            return "\(dawCounterDisplay.displayText)\n\(mtcDisplayText)"
        }()

        let hasAnySignalHistory = lastDAWCounterDisplay != nil || lastMTCText != nil
        let hasFreshSignal = (!prefersMTCDisplay && (isHUIFresh || isMTCFresh)) || (prefersMTCDisplay && isMTCFresh)
        let hasStaleSignal = hasAnySignalHistory && !hasFreshSignal

        connectionState = DAWTransportConnectionState.resolved(
            hasFreshSignal: hasFreshSignal,
            hasStaleSignal: hasStaleSignal,
            hasKnownTransportPlayState: hasKnownTransportPlayState,
            isPlaying: isPlaying,
            isMTCStopped: isMTCStopped,
            heartbeat: heartbeat
        )

        if prefersMTCDisplay, isMTCFresh, let mtcDisplayText {
            isReceivingMTC = true
            isMTCStale = false
            displayedTimecode = mtcDisplayText
            mtcStatusText = "Receiving MTC"
            lastReceivedAgeText = ageText(mtcAge ?? 0)
            frameRateText = "Rate: \(rateName ?? "detecting")"
            counterCaption = rateName
            hasLoggedMTCStaleState = false
        } else if !prefersMTCDisplay, let appendedDisplayText, isHUICounterCurrent, let dawCounterDisplay, let huiAge {
            isReceivingMTC = true
            isMTCStale = false
            displayedTimecode = appendedDisplayText
            mtcStatusText = "\(receivingStatusText(for: dawCounterDisplay)) + MTC"
            lastReceivedAgeText = ageText(huiAge)
            frameRateText = "Rate: DAW display + \(rateName ?? "MTC")"
            counterCaption = rateName
            hasLoggedHUIStaleState = false
            hasLoggedMTCStaleState = false
        } else if !prefersMTCDisplay, isHUICounterCurrent, let dawCounterDisplay, let huiAge {
            isReceivingMTC = true
            isMTCStale = false
            displayedTimecode = dawCounterDisplay.displayText
            mtcStatusText = connectionState == .paused ? "Paused" : receivingStatusText(for: dawCounterDisplay)
            lastReceivedAgeText = ageText(huiAge)
            frameRateText = "Rate: DAW display"
            counterCaption = nil
            hasLoggedHUIStaleState = false

            if hasLoggedMTCReceivingState, !isMTCFresh {
                hasLoggedMTCReceivingState = false
            }
        } else if !prefersMTCDisplay, isMTCFresh, let mtcDisplayText {
            isReceivingMTC = true
            isMTCStale = false
            displayedTimecode = mtcDisplayText
            mtcStatusText = configuration.displayMode == .clock ? "Receiving MTC fallback" : "Receiving MTC"
            lastReceivedAgeText = ageText(mtcAge ?? 0)
            frameRateText = "Rate: \(rateName ?? "detecting")"
            counterCaption = rateName
            hasLoggedMTCStaleState = false
        } else if !prefersMTCDisplay, let dawCounterDisplay, let huiAge {
            isReceivingMTC = false
            isMTCStale = true
            displayedTimecode = dawCounterDisplay.displayText
            mtcStatusText = connectionState == .paused
                ? "Paused"
                : "\(receivingStatusText(for: dawCounterDisplay).replacingOccurrences(of: "Receiving ", with: "")) stale"
            lastReceivedAgeText = ageText(huiAge)
            frameRateText = "Rate: DAW display"
            counterCaption = nil

            if !hasLoggedHUIStaleState {
                print("[DAWTransport] HUI display stale daw=\(configuration.dawType.rawValue) after \(String(format: "%.2f", huiAge))s")
                hasLoggedHUIStaleState = true
                hasLoggedHUIReceivingState = false
            }
        } else if let mtcDisplayText {
            isReceivingMTC = false
            isMTCStale = true
            displayedTimecode = mtcDisplayText
            mtcStatusText = connectionState == .paused
                ? "Paused"
                : (configuration.displayMode == .clock ? "MTC fallback stale" : "MTC stale")
            lastReceivedAgeText = ageText(mtcAge ?? 0)
            frameRateText = "Rate: \(rateName ?? "detecting")"
            counterCaption = TimecodeReadoutCaption.text(rate: frameRate, note: isMTCStopped ? "Stopped" : nil)

            if !hasLoggedMTCStaleState {
                print("[DAWTransport] MTC stale daw=\(configuration.dawType.rawValue) after \(String(format: "%.2f", mtcAge ?? 0))s")
                hasLoggedMTCStaleState = true
                hasLoggedMTCReceivingState = false
            }
        } else {
            isReceivingMTC = false
            isMTCStale = false
            displayedTimecode = displayPlaceholder
            mtcStatusText = waitingStatusText()
            lastReceivedAgeText = "Last: -"
            frameRateText = "Rate: \(rateName ?? "detecting")"
            counterCaption = nil
        }

        connectionStatusText = connectionState.title

        warningText = warningSummary(
            inputConnected: isInputConnected,
            outputConnected: isOutputConnected,
            resolvedProtocol: resolvedProtocol,
            isMTCStale: isMTCStale && connectionState == .stale,
            heartbeat: heartbeat
        )

        let counterShowsRunningMTC = mtcReading.status == .locked
            && (prefersMTCDisplay || (appendedDisplayText != nil && isHUICounterCurrent))
        bookCounterRedraw(after: mtcReading, running: counterShowsRunningMTC)
    }

    /// Keeps the MIDI timecode counter moving frame by frame, each redraw just after a frame
    /// edge so a busy main thread can't show a frame twice and skip the next.
    private func bookCounterRedraw(after reading: LinkTimecodeFollowerClock.Reading, running: Bool) {
        guard running, visibleTileCount > 0 else {
            counterTimer?.invalidate()
            counterTimer = nil
            return
        }
        guard counterTimer == nil else { return }
        let delay = TimecodeChannelDriver.delayToNextEdge(position: reading.position,
                                                          framesPerSecond: reading.rate?.framesPerSecond ?? 30)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            self?.counterTimer = nil
            self?.updateStatusSnapshot()
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        counterTimer = timer
    }

    private func warningSummary(
        inputConnected: Bool,
        outputConnected: Bool,
        resolvedProtocol: DAWTransportProtocol,
        isMTCStale: Bool,
        heartbeat: DAWHUILinkHeartbeat = .unknown
    ) -> String? {
        if !outputConnected {
            return "Select a MIDI output port to enable DAW transport commands."
        }
        if !inputConnected {
            if resolvedProtocol == .hui && configuration.dawType.requiresHUIPingReply {
                return "Pro Tools HUI needs the MIDI input online so Relay can answer HUI ping messages."
            }
            if configuration.dawType.supportsDisplayFeedback {
                return "Select a valid MIDI input port to receive MTC or MCU/HUI display data."
            }
            return "Select a valid MIDI input port to receive MIDI Timecode."
        }
        if heartbeat == .lost {
            return "\(configuration.dawType.title) stopped checking in over HUI. Check the MIDI connection (network session or Relay HUI ports) and the DAW's control surface setup."
        }
        if isMTCStale {
            if configuration.dawType.supportsDisplayFeedback {
                return "DAW timing display is stale. Check that \(configuration.dawType.title) is still transmitting MTC or MCU/HUI display data."
            }
            return "MIDI Timecode is stale. Check that \(configuration.dawType.title) is still transmitting MTC."
        }
        return nil
    }

    /// "Last: …" grows every pass once any signal has arrived, so it's only kept current
    /// while the debug rows that show it are on.
    private func ageText(_ age: TimeInterval) -> String {
        configuration.showDebugUI ? "Last: \(formattedAge(age))" : "Last: -"
    }

    private func formattedAge(_ age: TimeInterval) -> String {
        if age < 1 {
            return "<1s ago"
        }
        return String(format: "%.1fs ago", age)
    }

    private func logSelectedPorts() {
        let availableSources = MIDISourceDiscovery.currentSources()
        let availableDestinations = MIDIDestinationDiscovery.currentDestinations()
        let inputLabel = configuration.midiInputSourceID.flatMap { selectedID in
            availableSources.first(where: { $0.id == selectedID })?.name
        } ?? "Automatic"
        let outputLabel = configuration.midiOutputDestinationID.flatMap { selectedID in
            availableDestinations.first(where: { $0.id == selectedID })?.name
        } ?? "Automatic"
        print("[DAWTransport] daw=\(configuration.dawType.rawValue) protocol=\(configuration.dawType.profileInfo.protocolLabel) input=\"\(inputLabel)\" output=\"\(outputLabel)\" counterSource=\(configuration.displayMode.rawValue) appendMTC=\(configuration.appendMTCToDAWDisplay)")
    }

    private func normalized(_ configuration: DAWTransportModuleConfiguration) -> DAWTransportModuleConfiguration {
        var normalizedConfiguration = configuration
        normalizedConfiguration.dawType = configuration.dawType.normalizedForCurrentBuild
        normalizedConfiguration.commandMode = normalizedConfiguration.dawType.preferredCommandMode
        normalizedConfiguration.displayMode = DAWTransportDisplayModeResolver.normalized(
            configuration.displayMode,
            for: normalizedConfiguration.dawType
        )
        if normalizedConfiguration.dawType == .proToolsHUI {
            normalizedConfiguration.appendMTCToDAWDisplay = false
        }
        if !normalizedConfiguration.dawType.supportsDisplayFeedback || normalizedConfiguration.displayMode == .timecode {
            normalizedConfiguration.appendMTCToDAWDisplay = false
        }
        return normalizedConfiguration
    }

    private func waitingStatusText() -> String {
        switch configuration.displayMode {
        case .automatic:
            return configuration.dawType.supportsDisplayFeedback ? "Waiting for MTC or MCU/HUI display" : "Waiting for MTC"
        case .clock:
            return configuration.dawType.supportsDisplayFeedback ? "Waiting for DAW clock or MTC fallback" : "Waiting for MTC"
        case .timecode:
            return "Waiting for MTC"
        }
    }

    private func currentDisplayPlaceholder() -> String {
        let sourcePlaceholder: String
        switch configuration.displayMode {
        case .automatic:
            sourcePlaceholder = "--------"
        case .clock:
            sourcePlaceholder = "88:88:88"
        case .timecode:
            sourcePlaceholder = "88:88:88:88"
        }

        guard configuration.appendMTCToDAWDisplay, configuration.displayMode != .timecode else {
            return sourcePlaceholder
        }
        return "\(sourcePlaceholder)\n88:88:88:88"
    }

    private func receivingStatusText(for counterDisplay: DAWCounterDisplay) -> String {
        switch counterDisplay.source {
        case .mtc:
            return "Receiving MTC"
        case .huiDisplay, .mcuDisplay:
            switch counterDisplay.kind {
            case .timecode, .clock:
                return "Receiving Timecode"
            case .barsBeats:
                return "Receiving Bars/Beats"
            case .feetFrames:
                return "Receiving Feet+Frames"
            case .samples:
                return "Receiving Samples"
            case .unknown:
                return "Receiving DAW Main Counter"
            }
        }
    }

}

/// What the DAW's Record light means right now.
nonisolated enum DAWRecordState: Equatable {
    case off
    /// Pro Tools only: Record is engaged but the transport isn't rolling. Nothing is being
    /// recorded until Play is pressed.
    case armed
    case recording

    /// How long the Record light counts as on after it last lit. Pro Tools blinks it while
    /// armed, so a dark moment between blinks mustn't read as disarmed.
    static let lightHold: TimeInterval = 1.0

    /// `recordButtonOnlyArms`: the DAW's Record button arms the transport and Play starts
    /// recording (Pro Tools). Otherwise its Record light means it is recording.
    static func resolve(
        recordLightOn: Bool,
        lastRecordLightAt: Date?,
        isPlaying: Bool,
        recordButtonOnlyArms: Bool,
        now: Date
    ) -> DAWRecordState {
        guard recordButtonOnlyArms else { return recordLightOn ? .recording : .off }
        let lit = recordLightOn || lastRecordLightAt.map { now.timeIntervalSince($0) < lightHold } ?? false
        guard lit else { return .off }
        return isPlaying ? .recording : .armed
    }
}

/// Makes starting a recording deliberate: the first tap arms Record for a few seconds
/// and a second tap inside that window sends it. Stopping (tapping while already
/// recording) sends straight away. Not used for Pro Tools, whose Record button only arms.
struct DAWRecordArmGate: Equatable {
    static let window: TimeInterval = 3

    private(set) var armedUntil: Date?

    func isArmed(at now: Date) -> Bool {
        guard let armedUntil else { return false }
        return now < armedUntil
    }

    /// Returns true when this tap should send Record to the DAW.
    mutating func registerTap(at now: Date, isRecording: Bool) -> Bool {
        if isRecording || isArmed(at: now) {
            armedUntil = nil
            return true
        }
        armedUntil = now.addingTimeInterval(Self.window)
        return false
    }

    mutating func reset() {
        armedUntil = nil
    }
}

private let dawTransportReadProc: MIDIReadProc = { pktList, readProcRefCon, srcConnRefCon in
    guard let readProcRefCon else { return }
    let viewModel = Unmanaged<DAWTransportViewModel>.fromOpaque(readProcRefCon).takeUnretainedValue()
    let sourceID: Int32? = {
        guard let srcConnRefCon else { return nil }
        return Int32(Int(bitPattern: srcConnRefCon))
    }()
    viewModel.handlePacketList(pktList, sourceID: sourceID)
}

struct DAWTransportTileView: View {
    @Binding var config: DAWTransportModuleConfiguration
    let isLiveMode: Bool

    @Environment(\.tileTextFormatting) private var tileTextFormatting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var viewModel: DAWTransportViewModel
    @State private var recordArmGate = DAWRecordArmGate()

    init(moduleId: UUID, config: Binding<DAWTransportModuleConfiguration>, isLiveMode: Bool) {
        self._config = config
        self.isLiveMode = isLiveMode
        self._viewModel = StateObject(wrappedValue: DAWTransportViewModelStore.shared.model(
            for: moduleId,
            configuration: config.wrappedValue
        ))
    }

    private var primaryColor: Color {
        tileTextFormatting?.textColor?.swiftUIColor ?? .white
    }

    private var secondaryColor: Color {
        primaryColor.opacity(0.72)
    }

    private var baseFontSize: CGFloat {
        CGFloat(tileTextFormatting?.fontSize ?? 24)
    }

    private var buttonIconSize: CGFloat {
        min(max(baseFontSize * 0.7, 14), 18)
    }

    private var buttonLabelSize: CGFloat {
        min(max(baseFontSize * 0.45, 9), 11)
    }

    private var buttonMinHeight: CGFloat {
        42
    }

    private var titleWeight: Font.Weight {
        (tileTextFormatting?.fontWeight ?? .semibold).swiftUIFontWeight
    }

    private var alignment: Alignment {
        switch tileTextFormatting?.justification ?? .leading {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }

    private var textAlignment: TextAlignment {
        switch tileTextFormatting?.justification ?? .leading {
        case .leading:
            return .leading
        case .center:
            return .center
        case .trailing:
            return .trailing
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if config.showHeader {
                Text("DAW Transport")
                    .font(.system(size: baseFontSize * 0.82, weight: titleWeight))
                    .foregroundStyle(secondaryColor)
                    .minimumScaleFactor(0.6)
            }

            // Side by side where there's room; in a narrow column the status goes under the
            // connection name instead of pushing the whole module wider than the column.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    connectionLabel
                    Spacer(minLength: 0)
                    statusBadges
                }
                VStack(alignment: .leading, spacing: 6) {
                    connectionLabel
                    statusBadges
                }
            }

            if config.showTimer {
                ZStack(alignment: alignment) {
                    // One line that shrinks: a timecode never wraps mid-number.
                    Text(viewModel.displayPlaceholder)
                        .font(.system(size: baseFontSize * 1.35, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .multilineTextAlignment(textAlignment)
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                        .opacity(0)
                    Text(viewModel.displayedTimecode)
                        .font(.system(size: baseFontSize * 1.35, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .multilineTextAlignment(textAlignment)
                        .lineLimit(1)
                        .minimumScaleFactor(0.3)
                        .foregroundStyle(
                            viewModel.recordState == .recording
                            ? Color.red
                            : (viewModel.isMTCStale && viewModel.connectionState != .paused ? Color.orange : primaryColor)
                        )
                }

                // The MIDI timecode's rate, as the Timecode tile shows it.
                if let caption = viewModel.counterCaption {
                    Text(caption)
                        .font(.system(size: baseFontSize * 0.5, weight: .regular))
                        .foregroundStyle(secondaryColor)
                        .lineLimit(1)
                }
            }

            if config.showTransportButtons {
                // Five labelled buttons need ~150 pt. Narrower, the labels go (the icons and
                // their help still say what each does), then the buttons wrap onto more rows.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        ForEach(DAWTransportCommand.allCases) { command in
                            transportButton(command, showsTitle: true)
                        }
                    }
                    HStack(spacing: 6) {
                        ForEach(DAWTransportCommand.allCases) { command in
                            transportButton(command, showsTitle: false)
                        }
                    }
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: Self.compactButtonWidth), spacing: 6)],
                        alignment: .leading,
                        spacing: 6
                    ) {
                        ForEach(DAWTransportCommand.allCases) { command in
                            transportButton(command, showsTitle: false)
                        }
                    }
                }
                .task(id: recordArmGate.armedUntil) {
                    guard let armedUntil = recordArmGate.armedUntil else { return }
                    try? await Task.sleep(for: .seconds(max(0, armedUntil.timeIntervalSinceNow)))
                    guard !Task.isCancelled else { return }
                    recordArmGate.reset()
                }
                .onChange(of: isLiveMode) { _, _ in
                    recordArmGate.reset()
                }

                // The button's own label is too narrow for the instruction on small tiles.
                if isRecordArmed {
                    Label("Tap Record again to start recording", systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: baseFontSize * 0.48, weight: .semibold))
                        .foregroundStyle(Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if config.showTransportButtons && !isLiveMode {
                Text("Transport control is available in Live Mode.")
                    .font(.system(size: baseFontSize * 0.48, weight: .medium))
                    .foregroundStyle(secondaryColor)
            }

            if config.showDebugUI {
                VStack(alignment: .leading, spacing: 4) {
                    Text(viewModel.transportProtocolText)
                    Text(viewModel.frameRateText)
                    Text(viewModel.lastReceivedAgeText)
                    Text(viewModel.inputStatusText)
                    Text(viewModel.outputStatusText)
                }
                .font(.system(size: baseFontSize * 0.5, weight: .regular))
                .foregroundStyle(secondaryColor)
            }

            if let warningText = viewModel.warningText {
                Text(warningText)
                    .font(.system(size: baseFontSize * 0.48, weight: .medium))
                    .foregroundStyle(viewModel.isOutputConnected && viewModel.isInputConnected ? Color.orange : Color.red)
            }
        }
        .frame(maxWidth: .infinity, alignment: alignment)
        // Its full height for the width it's given. Squeezed shorter, each line of text is
        // given less than a line's height and drawn centred on it, so the header spilled
        // over the module's top; the tile clips the bottom instead (`TopAnchoredOverflow`).
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            viewModel.updateConfiguration(config)
            viewModel.tileDidAppear()
        }
        .onDisappear {
            viewModel.tileDidDisappear()
        }
        .onChange(of: config) { _, newValue in
            viewModel.updateConfiguration(newValue)
        }
    }

    private var isRecordArmed: Bool {
        recordArmGate.isArmed(at: Date())
    }

    /// The narrowest an icon-only transport button gets before the row wraps.
    static let compactButtonWidth: CGFloat = 30

    private var connectionLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(viewModel.connectionLabel.title)
                .font(.system(size: baseFontSize * 0.58, weight: .medium))
                .foregroundStyle(secondaryColor)

            if let subtitle = viewModel.connectionLabel.subtitle {
                Text(subtitle)
                    .font(.system(size: baseFontSize * 0.42, weight: .regular))
                    .foregroundStyle(secondaryColor.opacity(0.82))
            }
        }
    }

    private var statusBadges: some View {
        HStack(spacing: 6) {
            if viewModel.recordState == .recording {
                recordingBadge
            }
            statusIndicator
        }
    }

    private func transportButton(_ command: DAWTransportCommand, showsTitle: Bool) -> some View {
        Button {
            handleTransportTap(command)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: buttonSystemImage(for: command))
                    .font(.system(size: buttonIconSize, weight: .semibold))
                if showsTitle {
                    Text(buttonTitle(for: command))
                        .font(.system(size: buttonLabelSize, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(maxWidth: .infinity, minHeight: buttonMinHeight)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        buttonBackgroundColor(for: command)
                    )
            )
        }
        .buttonStyle(.bordered)
        .disabled(!isLiveMode || !viewModel.isOutputConnected)
        .tint(buttonTintColor(for: command))
        .help(isLiveMode ? buttonHelp(for: command) : "Switch to Live Mode to control transport.")
        .accessibilityLabel(command.title)
        .accessibilityValue(buttonAccessibilityValue(for: command))
        .accessibilityAddTraits(isCommandActive(command) ? .isSelected : [])
    }

    private func handleTransportTap(_ command: DAWTransportCommand) {
        guard command == .record, !viewModel.recordButtonOnlyArms else {
            recordArmGate.reset()
            viewModel.send(command, isLiveMode: isLiveMode)
            return
        }
        if recordArmGate.registerTap(at: Date(), isRecording: viewModel.isRecordEnabled) {
            viewModel.send(.record, isLiveMode: isLiveMode)
        }
    }

    private func isCommandActive(_ command: DAWTransportCommand) -> Bool {
        switch command {
        case .play: return viewModel.isPlaying
        case .record: return viewModel.isRecordEnabled
        case .rewind, .stop, .fastForward: return false
        }
    }

    private func buttonTitle(for command: DAWTransportCommand) -> String {
        switch command {
        case .play:
            return viewModel.isPlaying ? "Playing" : command.title
        case .record:
            switch viewModel.recordState {
            case .recording: return "Recording"
            case .armed: return "Armed"
            case .off: return isRecordArmed ? "Again" : command.title
            }
        case .rewind, .stop, .fastForward:
            return command.title
        }
    }

    private func buttonSystemImage(for command: DAWTransportCommand) -> String {
        switch command {
        case .play:
            return viewModel.isPlaying ? "play.circle.fill" : command.systemImage
        case .record:
            if viewModel.isRecordEnabled { return command.systemImage }
            return isRecordArmed ? "exclamationmark.circle.fill" : "record.circle"
        case .rewind, .stop, .fastForward:
            return command.systemImage
        }
    }

    private func buttonHelp(for command: DAWTransportCommand) -> String {
        if viewModel.recordButtonOnlyArms {
            switch (command, viewModel.recordState) {
            case (.record, .off): return "Arm recording. Play then starts recording."
            case (.record, .armed): return "Armed. Play starts recording; Record disarms."
            case (.play, .armed): return "Start recording."
            default: return command.title
            }
        }
        guard command == .record, !viewModel.isRecordEnabled else { return command.title }
        return isRecordArmed ? "Tap again to start recording." : "Tap twice to start recording."
    }

    private func buttonAccessibilityValue(for command: DAWTransportCommand) -> String {
        switch command {
        case .play:
            return viewModel.isPlaying ? "Playing" : ""
        case .record:
            switch viewModel.recordState {
            case .recording: return "Recording"
            case .armed: return "Armed, press Play to record"
            case .off: return isRecordArmed ? "Armed, activate again to record" : ""
            }
        case .rewind, .stop, .fastForward:
            return ""
        }
    }

    private func buttonTintColor(for command: DAWTransportCommand) -> Color? {
        switch command {
        case .play:
            return viewModel.isPlaying ? .green : nil
        case .record:
            if viewModel.isRecordEnabled { return .red }
            return isRecordArmed ? .orange : nil
        case .rewind, .stop, .fastForward:
            return nil
        }
    }

    private func buttonBackgroundColor(for command: DAWTransportCommand) -> Color {
        switch command {
        case .play:
            return viewModel.isPlaying ? Color.green.opacity(0.20) : .clear
        case .record:
            guard viewModel.isRecordEnabled else {
                return isRecordArmed ? Color.orange.opacity(0.22) : .clear
            }
            // Reduce Motion: a steady fill instead of the flash. Pro Tools: armed blinks,
            // as its own Record button does, and recording is steady.
            if reduceMotion { return Color.red.opacity(0.24) }
            if viewModel.recordButtonOnlyArms, viewModel.recordState == .recording {
                return Color.red.opacity(0.28)
            }
            return viewModel.isRecordFlashVisible ? Color.red.opacity(0.28) : Color.red.opacity(0.12)
        case .rewind, .stop, .fastForward:
            return .clear
        }
    }

    private var recordingBadge: some View {
        Label("REC", systemImage: "record.circle.fill")
            .font(.system(size: max(11, baseFontSize * 0.46), weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.red, in: Capsule(style: .continuous))
            .accessibilityLabel("Recording")
    }

    private var statusForeground: Color {
        switch viewModel.connectionState {
        case .connected: return .green
        case .stale: return .orange
        case .paused, .disconnected: return secondaryColor
        }
    }

    private var statusIndicator: some View {
        Label {
            Text(viewModel.connectionStatusText)
                .lineLimit(1)
        } icon: {
            Image(systemName: viewModel.connectionState.systemImage)
        }
        .font(.system(size: max(11, baseFontSize * 0.46), weight: .semibold))
        .foregroundStyle(statusForeground)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(viewModel.connectionState.tint.opacity(0.14))
        )
        .help(viewModel.connectionStatusText)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Connection")
        .accessibilityValue(viewModel.connectionStatusText)
    }
}

struct DAWTransportModuleSettingsHost: View {
    @Binding var config: DAWTransportModuleConfiguration
    let onPersist: () -> Void

    @State private var sources: [MIDISourceOption] = MIDISourceDiscovery.currentSources()
    @State private var destinations: [MIDIDestinationOption] = MIDIDestinationDiscovery.currentDestinations()

    private var selectedInputMissing: Bool {
        guard let selected = config.midiInputSourceID else { return false }
        if DAWHUIVirtualPorts.isVirtualInput(selected) { return !DAWHUIVirtualPorts.isSupported }
        return !sources.contains(where: { $0.id == selected })
    }

    private var selectedOutputMissing: Bool {
        guard let selected = config.midiOutputDestinationID else { return false }
        if DAWHUIVirtualPorts.isVirtualOutput(selected) { return !DAWHUIVirtualPorts.isSupported }
        return !destinations.contains(where: { $0.id == selected })
    }

    /// Both directions already use Relay's own ports.
    private var usesRelayHUIPorts: Bool {
        DAWHUIVirtualPorts.isVirtualInput(config.midiInputSourceID)
            && DAWHUIVirtualPorts.isVirtualOutput(config.midiOutputDestinationID)
    }

    private var selectableDisplayModes: [DAWTransportDisplayMode] {
        DAWTransportDisplayModeResolver.selectableModes(for: config.dawType)
    }

    private var effectiveDisplayMode: DAWTransportDisplayMode {
        DAWTransportDisplayModeResolver.normalized(config.displayMode, for: config.dawType)
    }

    private enum CounterSourceSelection: String, CaseIterable, Identifiable {
        case dawMain
        case mtc
        case dawMainPlusMTC

        var id: String { rawValue }

        var title: String {
            switch self {
            case .dawMain:
                return "DAW main counter"
            case .mtc:
                return "MIDI timecode"
            case .dawMainPlusMTC:
                return "DAW main counter + MTC"
            }
        }
    }

    private var selectableCounterSources: [CounterSourceSelection] {
        if config.dawType == .proToolsHUI {
            return [.dawMain, .mtc]
        }
        if config.dawType.supportsDisplayFeedback {
            return [.dawMain, .mtc, .dawMainPlusMTC]
        }
        return [.mtc]
    }

    private var counterSourceSelection: CounterSourceSelection {
        if effectiveDisplayMode == .timecode {
            return .mtc
        }
        return config.appendMTCToDAWDisplay ? .dawMainPlusMTC : .dawMain
    }

    private var isMTCActive: Bool {
        counterSourceSelection != .dawMain
    }

    private var huiNoteText: String? {
        if config.dawType.supportsMCU {
            return "MCU transport sends Mackie Control Universal note messages and listens for the DAW main counter on the selected MIDI input."
        }
        guard config.dawType.supportsHUI else { return nil }
        if config.dawType.requiresHUIPingReply {
            // The profile notes above the ports already say which counter HUI sends.
            return "Pro Tools HUI requires Relay to answer the incoming HUI ping on the selected MIDI input."
        }
        return "HUI transport sends note-on/note-off button messages on MIDI channel 1 using the selected output port. Incoming HUI display updates expose the DAW main counter only."
    }

    private var displayHelpText: String {
        switch counterSourceSelection {
        case .dawMain:
            return "Shows whatever the DAW main counter is sending over HUI or MCU, including bars|beats or time."
        case .mtc:
            return "Shows MIDI timecode from the selected MIDI input instead of the DAW HUI/MCU counter."
        case .dawMainPlusMTC:
            return "Shows the DAW main counter and adds separate MIDI timecode underneath when MTC is available."
        }
    }

    private func applyCounterSourceSelection(_ selection: CounterSourceSelection) {
        switch selection {
        case .dawMain:
            config.displayMode = .automatic
            config.appendMTCToDAWDisplay = false
        case .mtc:
            config.displayMode = .timecode
            config.appendMTCToDAWDisplay = false
        case .dawMainPlusMTC:
            config.displayMode = .automatic
            config.appendMTCToDAWDisplay = true
        }
        onPersist()
    }

    func normalizeDisplaySettingsIfNeeded() {
        // Normalize saved display options against the saved protocol, never a runtime fallback.
        let normalizedDAWType = config.dawType
        let normalizedDisplayMode = DAWTransportDisplayModeResolver.normalized(config.displayMode, for: normalizedDAWType)
        var changed = false

        if config.displayMode != normalizedDisplayMode {
            config.displayMode = normalizedDisplayMode
            changed = true
        }

        if config.dawType == .proToolsHUI && config.appendMTCToDAWDisplay {
            config.appendMTCToDAWDisplay = false
            changed = true
        }

        if (!config.dawType.supportsDisplayFeedback || normalizedDisplayMode == .timecode) && config.appendMTCToDAWDisplay {
            config.appendMTCToDAWDisplay = false
            changed = true
        }

        if changed {
            onPersist()
        }
    }

    /// The Connection section's one footnote: the DAW's setup help, then the HUI/MCU note.
    var connectionFootnote: String {
        [config.dawType.setupHelpText, huiNoteText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("Display") {
                Toggle("Show title", isOn: Binding(
                    get: { config.showHeader },
                    set: { newValue in
                        config.showHeader = newValue
                        onPersist()
                    }
                ))

                Toggle("Show counter", isOn: Binding(
                    get: { config.showTimer },
                    set: { newValue in
                        config.showTimer = newValue
                        onPersist()
                    }
                ))

                Toggle("Show transport buttons", isOn: Binding(
                    get: { config.showTransportButtons },
                    set: { newValue in
                        config.showTransportButtons = newValue
                        onPersist()
                    }
                ))
            }

            ModuleSettingsSection("Connection", footnote: connectionFootnote) {
                ModuleSettingsRow("DAW") {
                    Picker("DAW", selection: Binding(
                        get: { config.dawType },
                        set: { newValue in
                            config.dawType = newValue
                            config.commandMode = newValue.preferredCommandMode
                            config.displayMode = newValue.defaultDisplayMode
                            if !newValue.supportsDisplayFeedback {
                                config.appendMTCToDAWDisplay = false
                            }
                            onPersist()
                        }
                    )) {
                        ForEach(DAWTransportType.selectableCases) { dawType in
                            Text(dawType.title).tag(dawType)
                        }
                    }
                    .labelsHidden()
                }

                profileInfo

                ModuleSettingsTextFieldRow("Connection name", text: Binding(
                    get: { config.connectionName },
                    set: { newValue in
                        config.connectionName = newValue
                        onPersist()
                    }
                ), prompt: "Optional")

                ModuleSettingsRow("MIDI input") {
                    Picker("MIDI input", selection: Binding(
                        get: { config.midiInputSourceID },
                        set: { newValue in
                            config.midiInputSourceID = newValue
                            onPersist()
                        }
                    )) {
                        Text("Automatic").tag(Int32?.none)
                        if DAWHUIVirtualPorts.isSupported {
                            Text("\(DAWHUIVirtualPorts.inputName) (this Mac)").tag(Int32?.some(DAWHUIVirtualPorts.inputID))
                        }
                        ForEach(sources) { source in
                            Text(source.name).tag(Int32?.some(source.id))
                        }
                    }
                    .labelsHidden()
                }

                if selectedInputMissing {
                    Text(DAWHUIVirtualPorts.isVirtualInput(config.midiInputSourceID)
                         ? "\(DAWHUIVirtualPorts.inputName) exists only in Relay on a Mac. On iPad, connect the DAW through Network MIDI below."
                         : "The selected MIDI input port is not currently available.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                ModuleSettingsRow("MIDI output") {
                    Picker("MIDI output", selection: Binding(
                        get: { config.midiOutputDestinationID },
                        set: { newValue in
                            config.midiOutputDestinationID = newValue
                            onPersist()
                        }
                    )) {
                        Text("Automatic").tag(Int32?.none)
                        if DAWHUIVirtualPorts.isSupported {
                            Text("\(DAWHUIVirtualPorts.outputName) (this Mac)").tag(Int32?.some(DAWHUIVirtualPorts.outputID))
                        }
                        ForEach(destinations) { destination in
                            Text(destination.name).tag(Int32?.some(destination.id))
                        }
                    }
                    .labelsHidden()
                }

                if selectedOutputMissing {
                    Text(DAWHUIVirtualPorts.isVirtualOutput(config.midiOutputDestinationID)
                         ? "\(DAWHUIVirtualPorts.outputName) exists only in Relay on a Mac. On iPad, connect the DAW through Network MIDI below."
                         : "The selected MIDI output port is not currently available.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if DAWHUIVirtualPorts.isSupported && !usesRelayHUIPorts {
                    Button("Use Relay HUI ports (DAW on this Mac)") {
                        config.midiInputSourceID = DAWHUIVirtualPorts.inputID
                        config.midiOutputDestinationID = DAWHUIVirtualPorts.outputID
                        onPersist()
                    }
                    .dashboardLinkButtonStyle()
                }

                Button("Refresh MIDI devices") {
                    sources = MIDISourceDiscovery.currentSources()
                    destinations = MIDIDestinationDiscovery.currentDestinations()
                }
                .dashboardLinkButtonStyle()
            }

            ModuleSettingsSection("Network MIDI", footnote: NetworkMIDISessionPanel.remoteSetupHelp(for: config.dawType)) {
                NetworkMIDISessionPanel(
                    inputID: config.midiInputSourceID,
                    outputID: config.midiOutputDestinationID,
                    onUseSession: { inputID, outputID in
                        config.midiInputSourceID = inputID
                        config.midiOutputDestinationID = outputID
                        onPersist()
                        sources = MIDISourceDiscovery.currentSources()
                        destinations = MIDIDestinationDiscovery.currentDestinations()
                    }
                )
            }

            ModuleSettingsSection("Counter", footnote: displayHelpText) {
                ModuleSettingsRow("Source") {
                    Picker("Counter source", selection: Binding(
                        get: { counterSourceSelection },
                        set: { newValue in
                            applyCounterSourceSelection(newValue)
                        }
                    )) {
                        ForEach(selectableCounterSources) { source in
                            Text(source.title).tag(source)
                        }
                    }
                    .labelsHidden()
                }

                if isMTCActive {
                    TimecodeFrameRateRow(
                        channel: TimecodeService.shared.channel(forStoredSourceID: config.midiInputSourceID.map(Int.init) ?? -1)
                    )
                    .id(config.midiInputSourceID)
                }
            }

            ModuleSettingsAdvancedSection {
                Toggle("Show debug UI", isOn: Binding(
                    get: { config.showDebugUI },
                    set: { newValue in
                        config.showDebugUI = newValue
                        onPersist()
                    }
                ))
            }
        }
        .onAppear {
            normalizeDisplaySettingsIfNeeded()
        }
        .onChange(of: config.dawType) { _, _ in
            normalizeDisplaySettingsIfNeeded()
        }
    }

    private var profileInfo: some View {
        let info = config.dawType.profileInfo
        return VStack(alignment: .leading, spacing: 2) {
            Text("Protocol: \(info.protocolLabel)")
            Text("Counter: \(info.expectedCounterSource)")
            Text("Expected: \(info.supportedCounterFormats)")
            Text(info.troubleshootingNotes)
                .padding(.top, 2)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

enum DAWTransportModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .dawTransport }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        _ = tab
        _ = tile

        let configBinding = Binding<DAWTransportModuleConfiguration>(
            get: { module.wrappedValue.dawTransportConfig ?? DAWTransportModuleConfiguration.default() },
            set: { newValue in
                var updated = module.wrappedValue
                updated.dawTransportConfig = newValue
                module.wrappedValue = updated
            }
        )

        return AnyView(DAWTransportTileView(
            moduleId: module.wrappedValue.id,
            config: configBinding,
            isLiveMode: isLiveMode
        ))
    }
}

// MARK: - Transport changes for triggers and shared values

extension DAWTransportViewModel {
    /// After each status pass: record this tile's transport on the board and, when the phase
    /// changed, post it for DAW Transport triggers.
    fileprivate func publishTransportStatus() {
        guard let moduleId = reportingModuleId else { return }
        let known = hasKnownTransportPlayState
        let phase = DAWTransportPhase(isPlaying: isPlaying, recordState: recordState)
        DAWTransportStatusBoard.shared.update(moduleId, status: DAWTransportStatus(
            phase: known ? phase : nil,
            counter: displayedTimecode == DAWTransportConstants.timecodePlaceholder ? nil : displayedTimecode,
            connection: connectionState,
            dawName: configuration.dawType.title
        ))
        guard known else { return }
        let previous = lastReportedPhase
        guard previous != phase else { return }
        lastReportedPhase = phase
        // The first phase seen is a baseline, not a change: opening a dashboard while the DAW
        // is already rolling mustn't fire "Starts playing".
        guard let previous else { return }
        DAWTransportEvents.post(moduleId: moduleId, from: previous, to: phase)
    }
}

/// Where a DAW's transport is, read from its Play and Record lights.
nonisolated enum DAWTransportPhase: String, Equatable, Sendable {
    case stopped
    case playing
    case recording

    init(isPlaying: Bool, recordState: DAWRecordState) {
        if recordState == .recording { self = .recording }
        else if isPlaying { self = .playing }
        else { self = .stopped }
    }

    var isRolling: Bool { self != .stopped }

    /// The trigger events a change from `old` to `new` fires, in order.
    static func events(from old: DAWTransportPhase, to new: DAWTransportPhase) -> [DashboardGraph.DAWTransportTriggerConfig.Event] {
        guard old != new else { return [] }
        var events: [DashboardGraph.DAWTransportTriggerConfig.Event] = []
        if old == .recording { events.append(.recordStopped) }
        if !old.isRolling, new.isRolling { events.append(.playStarted) }
        if old.isRolling, !new.isRolling { events.append(.stopped) }
        if new == .recording { events.append(.recordStarted) }
        return events
    }
}

/// One DAW Transport tile's transport, for shared values.
struct DAWTransportStatus: Equatable {
    /// Nil until the DAW has sent its transport lights.
    var phase: DAWTransportPhase?
    var counter: String?
    var connection: DAWTransportConnectionState
    var dawName: String
}

/// The latest transport of every DAW Transport tile this session has shown, by module ID.
final class DAWTransportStatusBoard {
    static let shared = DAWTransportStatusBoard()
    private(set) var statuses: [UUID: DAWTransportStatus] = [:]

    func update(_ moduleId: UUID, status: DAWTransportStatus) {
        if statuses[moduleId] != status { statuses[moduleId] = status }
    }

    func remove(_ moduleId: UUID) {
        statuses.removeValue(forKey: moduleId)
    }
}

enum DAWTransportEvents {
    /// userInfo: `moduleId` (UUID), `from` and `to` (`DAWTransportPhase` raw values).
    static let phaseChanged = Notification.Name("relay.dawTransport.phaseChanged")

    static func post(moduleId: UUID, from: DAWTransportPhase, to: DAWTransportPhase) {
        NotificationCenter.default.post(name: phaseChanged, object: nil, userInfo: [
            "moduleId": moduleId, "from": from.rawValue, "to": to.rawValue
        ])
    }
}
