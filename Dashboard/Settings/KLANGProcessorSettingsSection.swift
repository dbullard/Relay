import SwiftUI

/// The KLANG part of a processor's settings page: what Relay reads from it, live.
struct KLANGProcessorSettingsSection: View {
    let deviceID: UUID
    let isEnabled: Bool

    @ObservedObject private var hub = KLANGProcessorHub.shared
    @State private var shownMix: Int?

    private var snapshot: KLANGProcessorClient.Snapshot? { hub.snapshot(for: deviceID) }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                statusRow
                if let snapshot, !snapshot.state.mixes.isEmpty {
                    Divider()
                    mixList(snapshot)
                    channelList(snapshot)
                }
                DeviceCardNote("Relay only reads from the processor and never changes a mix. It shows in KLANG's device list as \u{201C}Relay\u{201D}. Relay reads the mixes one at a time, so a change made on another device can take up to a minute to show here.")
            }
        } label: {
            Label("KLANG Processor", systemImage: "headphones")
        }
    }

    // MARK: Status

    private var statusRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle)
                    .font(.subheadline.weight(.semibold))
                if let detail = statusDetail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var statusColor: Color {
        guard isEnabled, let snapshot else { return .gray }
        switch snapshot.phase {
        case .online: return .green
        case .connecting: return .secondary
        case .notAnswering, .versionMismatch: return .orange
        case .failed: return .red
        }
    }

    private var statusTitle: String {
        guard isEnabled else { return "Turned Off" }
        guard let snapshot else { return "Not Reading" }
        switch snapshot.phase {
        case .online: return "Connected"
        case .connecting: return "Connecting\u{2026}"
        case .notAnswering: return "Not Answering"
        case .versionMismatch: return "Version Refused"
        case .failed: return "Can\u{2019}t Connect"
        }
    }

    private var statusDetail: String? {
        guard isEnabled else { return "Relay won\u{2019}t read this processor until you turn it back on." }
        guard let snapshot else { return "Enter the processor\u{2019}s IP address under Network." }
        switch snapshot.phase {
        case .failed(let reason):
            return reason
        case .versionMismatch:
            return "The processor didn\u{2019}t accept Relay\u{2019}s KLANG version (6.1.3). Update the processor to KOS 6.1 or later."
        case .notAnswering:
            return "Check that it\u{2019}s on and on the same network as this \(DeviceStatusCard.thisDevice), and that the IP is right."
        case .connecting:
            return "Waiting for the processor to answer."
        case .online:
            guard let unit = snapshot.state.unit else { return nil }
            var parts: [String] = []
            if !unit.unitName.isEmpty { parts.append(unit.unitName) }
            if !unit.product.isEmpty { parts.append(unit.product) }
            if !unit.kos.isEmpty { parts.append("KOS \(unit.kos)") }
            parts.append("\(unit.mixCount) mixes, \(unit.channelCount) inputs")
            return parts.joined(separator: " \u{00B7} ")
        }
    }

    // MARK: Mixes

    private func mixList(_ snapshot: KLANGProcessorClient.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Mixes")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(snapshot.state.sortedMixes, id: \.number) { mix in
                HStack(spacing: 8) {
                    Text("\(mix.number)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 22, alignment: .trailing)
                    Text(mix.name.isEmpty ? "Mix \(mix.number)" : mix.name)
                        .font(.callout)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(mixDetail(mix, followed: snapshot.followedMix == mix.number))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func mixDetail(_ mix: KLANGMix, followed: Bool) -> String {
        if mix.stateReadAt == nil { return followed ? "Reading\u{2026}" : "Not read yet" }
        var parts: [String] = []
        if let level = mix.outputLevelDB { parts.append(String(format: "Out %.1f dB", level)) }
        let muted = mix.channels.values.filter(\.isMuted).count
        if muted > 0 { parts.append("\(muted) muted") }
        return parts.joined(separator: " \u{00B7} ")
    }

    // MARK: Channels

    @ViewBuilder
    private func channelList(_ snapshot: KLANGProcessorClient.Snapshot) -> some View {
        let readMixes = snapshot.state.sortedMixes.filter { !$0.channels.isEmpty }
        if let first = readMixes.first {
            let selected = readMixes.first { $0.number == shownMix } ?? first
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    Picker("Mix", selection: Binding(get: { selected.number }, set: { shownMix = $0 })) {
                        ForEach(readMixes, id: \.number) { mix in
                            Text("\(mix.number) \u{00B7} \(mix.name)").tag(mix.number)
                        }
                    }
                    .pickerStyle(.menu)
                    ForEach(selected.sortedChannels.filter(\.isVisible), id: \.input) { channel in
                        channelRow(channel)
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("Channels")
                    .font(.callout)
            }
        }
    }

    private func channelRow(_ channel: KLANGChannel) -> some View {
        HStack(spacing: 8) {
            Text("\(channel.input)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 22, alignment: .trailing)
            if let argb = channel.colorARGB {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Self.color(argb: argb))
                    .frame(width: 4, height: 14)
                    .accessibilityHidden(true)
            }
            Text(channel.name.isEmpty ? "Input \(channel.input)" : channel.name)
                .font(.callout)
                .lineLimit(1)
            Spacer(minLength: 4)
            if channel.isSoloed { badge("S", .yellow) }
            if channel.isMuted { badge("M", .red) }
            Text(Self.gainText(channel.gainDB))
                .font(.caption.monospacedDigit())
                .foregroundStyle(channel.isMuted ? .tertiary : .secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(color)
            .frame(width: 16, height: 16)
            .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 3, style: .continuous))
            .accessibilityLabel(text == "M" ? "Muted" : "Soloed")
    }

    /// "−12.5 dB", or "Off" at the bottom of the fader.
    static func gainText(_ dB: Double) -> String {
        guard dB > -100 else { return "Off" }
        return String(format: "%.1f dB", dB).replacingOccurrences(of: "-", with: "\u{2212}")
    }

    static func color(argb: UInt32) -> Color {
        Color(
            red: Double((argb >> 16) & 0xFF) / 255,
            green: Double((argb >> 8) & 0xFF) / 255,
            blue: Double(argb & 0xFF) / 255
        )
    }
}
