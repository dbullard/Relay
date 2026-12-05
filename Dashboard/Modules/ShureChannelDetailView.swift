//
//  ShureChannelDetailView.swift
//  Relay
//
//  The popover a Shure Overview card opens: the transmitter, the RF per antenna,
//  interference and encryption, and, behind an "Allow changes" switch, the receiver's
//  gain and mute.
//

import SwiftUI

/// Builds the command strings the detail view sends.
enum ShureChannelCommands {
    /// Receivers accept gain from -18 to +42 dB.
    static let gainRange = -18...42

    nonisolated static func setGain(channel: Int, dB: Int) -> String {
        let clamped = min(max(dB, gainRange.lowerBound), gainRange.upperBound)
        return String(format: "SET %d AUDIO_GAIN %02d", channel, clamped + ShureChannelStatusParser.audioGainOffset)
    }

    nonisolated static func setMute(channel: Int, muted: Bool) -> String {
        "SET \(channel) AUDIO_MUTE \(muted ? "ON" : "OFF")"
    }
}

struct ShureChannelDetailView: View {
    let channelID: String
    @ObservedObject var viewModel: ShureOverviewViewModel

    @State private var allowChanges = false
    @State private var confirmMute = false
    @State private var sendFailed = false

    private let hub = ShureOverviewHub.shared

    private static var secondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    private var row: ShureOverviewChannelSnapshot? {
        viewModel.channels.first { $0.stableID == channelID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let row {
                header(row)
                Divider()
                if row.stableID.hasPrefix("sennheiser-") {
                    HStack(spacing: 6) {
                        Text("Sennheiser")
                            .font(.caption.weight(.semibold))
                        PreviewBadgeView(fontSize: 9)
                    }
                    Text("Sennheiser support hasn't been tested with real receivers yet. Antenna, encryption and receiver controls are available for Shure receivers.")
                        .font(.caption)
                        .foregroundStyle(Self.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    transmitterSection(row)
                    rfSection(row)
                    controlsSection(row)
                }
            } else {
                Text("This channel is no longer shown.")
                    .font(.callout)
                    .foregroundStyle(Self.secondary)
            }
        }
        .padding(14)
        .frame(width: 320)
    }

    private func header(_ row: ShureOverviewChannelSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(row.displayName)
                .font(.headline)
            Text([row.deviceName, "CH \(row.channelIndex)", row.frequency].compactMap { $0 }.joined(separator: " · "))
                .font(.caption.monospacedDigit())
                .foregroundStyle(Self.secondary)
            if !row.warningReasons.isEmpty {
                Text(row.warningReasons.joined(separator: ", "))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(row.hasCriticalReason || row.isConnectionLost ? .red : .orange)
            }
        }
    }

    // MARK: Transmitter

    private func transmitterSection(_ row: ShureOverviewChannelSnapshot) -> some View {
        let status = row.channelStatus
        return section("Transmitter") {
            detailLine("Model", status?.transmitterDescription ?? (row.transmitterState == .off ? "Off" : "Not reported"))
            if let minutes = row.batteryMinutesRemaining {
                detailLine("Battery", "\(row.batteryPercent.map { "\($0)% · " } ?? "")\(WirelessAlertEvaluator.durationText(minutes: minutes)) left")
            } else if let percent = row.batteryPercent {
                detailLine("Battery", "\(percent)%")
            }
            if let locks = status?.lockDescription {
                detailLine("Locks", locks)
            }
        }
    }

    // MARK: RF

    private func rfSection(_ row: ShureOverviewChannelSnapshot) -> some View {
        let status = row.channelStatus
        let antennas = (status?.antennaDBm ?? [:]).sorted { $0.key < $1.key }
        return section("RF") {
            if antennas.isEmpty {
                detailLine("Signal", row.rfBars.map { "\($0) of 5 bars" } ?? "Not reported")
            } else {
                ForEach(antennas, id: \.key) { antenna, dBm in
                    antennaLine(
                        label: antenna == "RF" ? "Signal" : "Antenna \(antenna)",
                        dBm: dBm,
                        isActive: status?.activeAntennas.map { $0.contains(antenna) }
                    )
                }
            }
            if let interference = status?.interferenceDetected {
                detailLine("Interference", interference ? "Detected" : "None", tint: interference ? .orange : nil)
            }
            if let encryption = status?.encryptionProblem {
                detailLine("Encryption", encryption ? "Mismatch: no audio" : "OK", tint: encryption ? .red : nil)
            }
        }
    }

    private func antennaLine(label: String, dBm: Int, isActive: Bool?) -> some View {
        // -100 dBm is about the noise floor; -40 dBm is a strong, close signal.
        let fraction = min(max(Double(dBm + 100) / 60, 0), 1)
        return HStack(spacing: 8) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Self.secondary)
                .frame(width: 84, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Self.secondary.opacity(0.2))
                    Capsule().fill(fraction < 0.25 ? Color.red : (fraction < 0.45 ? .orange : .green))
                        .frame(width: max(proxy.size.width * fraction, 3))
                }
            }
            .frame(height: 6)
            Text("\(dBm) dBm")
                .font(.caption.monospacedDigit())
                .frame(width: 64, alignment: .trailing)
            if let isActive {
                Image(systemName: isActive ? "circle.fill" : "circle")
                    .font(.system(size: 7))
                    .foregroundStyle(isActive ? Color.green : Self.secondary)
                    .help(isActive ? "Receiving on this antenna" : "Not receiving on this antenna")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(dBm) dBm\(isActive == true ? ", receiving" : "")")
    }

    // MARK: Controls

    @ViewBuilder
    private func controlsSection(_ row: ShureOverviewChannelSnapshot) -> some View {
        let status = row.channelStatus
        let gain = status?.audioGainDB
        let muted = status?.isMuted
        if gain != nil || muted != nil {
            section("Receiver") {
                Toggle("Allow changes", isOn: $allowChanges)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                if let gain {
                    HStack {
                        Text("Gain")
                            .font(.caption)
                            .foregroundStyle(Self.secondary)
                            .frame(width: 84, alignment: .leading)
                        Text(gain > 0 ? "+\(gain) dB" : "\(gain) dB")
                            .font(.callout.monospacedDigit())
                        Spacer()
                        Button {
                            send(ShureChannelCommands.setGain(channel: row.channelIndex, dB: gain - 1), readBack: "AUDIO_GAIN", row: row)
                        } label: {
                            Image(systemName: "minus")
                        }
                        .disabled(!allowChanges || gain <= ShureChannelCommands.gainRange.lowerBound)
                        .accessibilityLabel("Lower gain 1 dB")
                        Button {
                            send(ShureChannelCommands.setGain(channel: row.channelIndex, dB: gain + 1), readBack: "AUDIO_GAIN", row: row)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .disabled(!allowChanges || gain >= ShureChannelCommands.gainRange.upperBound)
                        .accessibilityLabel("Raise gain 1 dB")
                    }
                }
                if let muted {
                    HStack {
                        Text("Audio")
                            .font(.caption)
                            .foregroundStyle(Self.secondary)
                            .frame(width: 84, alignment: .leading)
                        Text(muted ? "Muted" : "On")
                            .font(.callout)
                            .foregroundStyle(muted ? Color.red : Color.primary)
                        Spacer()
                        Button(muted ? "Unmute" : "Mute") {
                            if muted {
                                send(ShureChannelCommands.setMute(channel: row.channelIndex, muted: false), readBack: "AUDIO_MUTE", row: row)
                            } else {
                                confirmMute = true
                            }
                        }
                        .disabled(!allowChanges)
                    }
                    .confirmationDialog(
                        "Mute \(row.displayName)?",
                        isPresented: $confirmMute,
                        titleVisibility: .visible
                    ) {
                        Button("Mute", role: .destructive) {
                            send(ShureChannelCommands.setMute(channel: row.channelIndex, muted: true), readBack: "AUDIO_MUTE", row: row)
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The receiver stops sending this mic's audio until it's unmuted.")
                    }
                }
                if sendFailed {
                    Text("Relay isn't connected to this receiver right now.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                Text("Changes go straight to the receiver. Frequency changes aren't offered here: a new frequency also has to be set on the transmitter and checked against the rest of the system.")
                    .font(.caption2)
                    .foregroundStyle(Self.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func send(_ command: String, readBack key: String, row: ShureOverviewChannelSnapshot) {
        sendFailed = !hub.send(command, toDevice: row.deviceID)
        if !sendFailed {
            // Read it back, so the popover shows what the receiver actually has.
            hub.send("GET \(row.channelIndex) \(key)", toDevice: row.deviceID)
        }
    }

    // MARK: Layout helpers

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Self.secondary)
                .textCase(.uppercase)
            content()
        }
    }

    private func detailLine(_ label: String, _ value: String, tint: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(Self.secondary)
                .frame(width: 84, alignment: .leading)
            Text(value)
                .font(.callout.monospacedDigit())
                .foregroundStyle(tint ?? .primary)
            Spacer(minLength: 0)
        }
    }
}
