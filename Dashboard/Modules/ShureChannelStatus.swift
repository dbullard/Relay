//
//  ShureChannelStatus.swift
//  Relay
//
//  The slower-changing details Shure receivers report about each channel, beyond battery,
//  RF bars and audio: signal strength per antenna, interference, encryption, which
//  transmitter is linked, its locks, and the receiver's gain and mute. Receivers send these
//  in their startup "GET 0 ALL" reply and again whenever one changes.
//
//  Strings and value ranges are from Shure's command string references for ULX-D, QLX-D,
//  SLX-D and Axient Digital.
//

import Combine
import Foundation
import SwiftUI

struct ShureChannelStatus: Equatable {
    /// Signal strength per antenna, in dBm, keyed "A", "B" (Axient Digital quad diversity
    /// adds "C" and "D").
    var antennaDBm: [String: Int] = [:]
    /// Antennas receiving right now (ULX-D/QLX-D report which diversity antennas are active).
    var activeAntennas: Set<String>?
    var interferenceDetected: Bool?
    /// True when the receiver reports an encryption mismatch with the transmitter.
    var encryptionProblem: Bool?
    /// The linked transmitter's model, e.g. "ULXD2" or "AD1".
    var transmitterModel: String?
    var menuLocked: Bool?
    var powerLocked: Bool?
    /// The receiver's audio gain in dB.
    var audioGainDB: Int?
    var isMuted: Bool?

    /// What `transmitterModel` means in words.
    var transmitterDescription: String? {
        guard let model = transmitterModel else { return nil }
        switch model {
        case "ULXD1", "QLXD1", "SLXD1", "AD1": return "\(model) bodypack"
        case "ULXD2", "QLXD2", "SLXD2", "AD2": return "\(model) handheld"
        case "ULXD6", "ULXD8": return "\(model) boundary/gooseneck"
        case "ADX1", "ADX1M": return "\(model) bodypack"
        case "ADX2", "ADX2FD": return "\(model) handheld"
        default: return model
        }
    }

    /// The locks in words, or nil when the receiver hasn't said.
    var lockDescription: String? {
        switch (menuLocked, powerLocked) {
        case (nil, nil): return nil
        case (true, true): return "Menu and power locked"
        case (true, _): return "Menu locked"
        case (_, true): return "Power locked"
        default: return "Unlocked"
        }
    }
}

enum ShureChannelStatusParser {
    /// The keys this parser reads; everything else is skipped without work.
    static let keys: Set<String> = [
        "RSSI", "RX_RF_LVL", "RF_ANTENNA",
        "RF_INT_DET", "INTERFERENCE_STATUS",
        "ENCRYPTION_WARNING", "ENCRYPTION_STATUS",
        "TX_TYPE", "TX_MODEL",
        "TX_MENU_LOCK", "TX_PWR_LOCK", "TX_LOCK",
        "AUDIO_GAIN", "AUDIO_MUTE"
    ]

    /// Receivers report gain as 0–60 with 18 meaning 0 dB.
    static let audioGainOffset = 18

    private static let antennaLetters = ["A", "B", "C", "D"]

    /// Applies one report line, split on spaces without its angle brackets (e.g.
    /// `["REP", "1", "TX_TYPE", "ULXD2"]`). Returns whether the channel's status changed.
    @discardableResult
    static func apply<S: StringProtocol>(_ parts: [S], to statuses: inout [Int: ShureChannelStatus]) -> Bool {
        guard parts.count >= 4 else { return false }
        let verb = parts[0].uppercased()
        guard let channel = Int(parts[1]), channel >= 1 else { return false }

        if verb == "SAMPLE" {
            return applySample(parts, channel: channel, to: &statuses)
        }
        guard verb == "REP" else { return false }
        let key = parts[2].uppercased()
        guard keys.contains(key) else { return false }
        let value = parts[3].uppercased()

        var status = statuses[channel] ?? ShureChannelStatus()
        let before = status
        switch key {
        case "RSSI":
            // Axient Digital: `REP 1 RSSI 1 083`, antenna then strength; dBm = value - 120.
            if parts.count >= 5, let antenna = Int(parts[3]), (1...4).contains(antenna), let raw = Int(parts[4]) {
                status.antennaDBm[antennaLetters[antenna - 1]] = raw - 120
            }
        case "RX_RF_LVL":
            // ULX-D/QLX-D: strength on a 0–115 scale; dBm = value - 128.
            if let raw = Int(parts[3]) {
                if parts.count >= 5, let second = Int(parts[4]) {
                    status.antennaDBm["A"] = raw - 128
                    status.antennaDBm["B"] = second - 128
                } else {
                    status.antennaDBm["RF"] = raw - 128
                }
            }
        case "RF_ANTENNA":
            // Which diversity antennas are receiving: AX, XB, AB, or XX for neither.
            if value.count == 2 {
                var active: Set<String> = []
                if value.first == "A" { active.insert("A") }
                if value.last == "B" { active.insert("B") }
                status.activeAntennas = active
            }
        case "RF_INT_DET":
            if value == "CRITICAL" { status.interferenceDetected = true } else if value == "NONE" { status.interferenceDetected = false }
        case "INTERFERENCE_STATUS":
            if value == "DETECTED" { status.interferenceDetected = true } else if value == "NONE" { status.interferenceDetected = false }
        case "ENCRYPTION_WARNING":
            if value == "ON" { status.encryptionProblem = true } else if value == "OFF" { status.encryptionProblem = false }
        case "ENCRYPTION_STATUS":
            if value == "ERROR" { status.encryptionProblem = true } else if value == "OK" { status.encryptionProblem = false }
        case "TX_TYPE", "TX_MODEL":
            status.transmitterModel = (value.hasPrefix("UNKN") || value.isEmpty) ? nil : value
        case "TX_MENU_LOCK":
            status.menuLocked = onOff(value)
        case "TX_PWR_LOCK":
            status.powerLocked = onOff(value)
        case "TX_LOCK":
            switch value {
            case "NONE": status.menuLocked = false; status.powerLocked = false
            case "MENU": status.menuLocked = true; status.powerLocked = false
            case "POWER": status.menuLocked = false; status.powerLocked = true
            case "ALL": status.menuLocked = true; status.powerLocked = true
            default: status.menuLocked = nil; status.powerLocked = nil
            }
        case "AUDIO_GAIN":
            if let raw = Int(parts[3]) { status.audioGainDB = raw - audioGainOffset }
        case "AUDIO_MUTE":
            status.isMuted = onOff(value)
        default:
            break
        }
        guard status != before else { return false }
        statuses[channel] = status
        return true
    }

    /// Axient Digital's per-channel SAMPLE line:
    /// `SAMPLE ch ALL qual audBitmap audPeak audRms rfAntStats rfBitmapA rfRssiA rfBitmapB rfRssiB`.
    private static func applySample<S: StringProtocol>(_ parts: [S], channel: Int, to statuses: inout [Int: ShureChannelStatus]) -> Bool {
        guard parts.count >= 12, parts[2].uppercased() == "ALL",
              let rssiA = Int(parts[9]), let rssiB = Int(parts[11]) else { return false }
        var status = statuses[channel] ?? ShureChannelStatus()
        let before = status
        status.antennaDBm["A"] = rssiA - 120
        status.antennaDBm["B"] = rssiB - 120
        guard status != before else { return false }
        statuses[channel] = status
        return true
    }

    private static func onOff(_ value: String) -> Bool? {
        switch value {
        case "ON": return true
        case "OFF": return false
        default: return nil
        }
    }
}

/// One receiver's channel details. Kept apart from the service's main telemetry so only the
/// views that show these details redraw when they change.
@MainActor
final class ShureChannelStatusStore: ObservableObject {
    @Published private(set) var byChannel: [Int: ShureChannelStatus] = [:]
    private var pending: [Int: ShureChannelStatus]?

    /// Applies one report line. Returns whether anything changed.
    @discardableResult
    func ingest<S: StringProtocol>(_ parts: [S]) -> Bool {
        var working = pending ?? byChannel
        guard ShureChannelStatusParser.apply(parts, to: &working) else { return false }
        pending = working
        return true
    }

    /// Publishes everything ingested since the last flush, once per batch of lines.
    func flush() {
        guard let pending else { return }
        self.pending = nil
        if pending != byChannel { byChannel = pending }
    }

    func status(for channel: Int) -> ShureChannelStatus? {
        byChannel[channel]
    }

    func reset() {
        pending = nil
        if !byChannel.isEmpty { byChannel = [:] }
    }
}

/// Interference and encryption warnings for one channel, shown on the Shure Wireless tile
/// only while the receiver reports one (Preview: not yet seen on real receivers). Observes the
/// channel-status store itself so the rest of the tile doesn't redraw with it.
struct ShureChannelWarningBadges: View {
    @ObservedObject var store: ShureChannelStatusStore
    let channel: Int
    var font: Font = .caption

    var body: some View {
        let warnings = Self.warnings(for: store.status(for: channel))
        if !warnings.isEmpty {
            HStack(spacing: 6) {
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(font.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// The warnings to show, in order.
    nonisolated static func warnings(for status: ShureChannelStatus?) -> [String] {
        var result: [String] = []
        if status?.interferenceDetected == true { result.append("Interference") }
        if status?.encryptionProblem == true { result.append("Encryption mismatch") }
        return result
    }
}
