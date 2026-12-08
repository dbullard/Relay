import SwiftUI

/// The KLANG part of a processor's settings page: what Relay reads from it, live, and
/// what Relay may change on it.
struct KLANGProcessorSettingsSection: View {
    let deviceID: UUID
    let isEnabled: Bool

    @ObservedObject private var hub = KLANGProcessorHub.shared
    @ObservedObject private var control = KLANGControlStore.shared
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
                Divider()
                controlSection
                DeviceCardNote(note)
            }
        } label: {
            Label("KLANG Processor", systemImage: "headphones")
        }
    }

    private var settings: KLANGControlSettings { control.settings(for: deviceID) }

    private var note: String {
        let reading = "Relay shows in KLANG\u{2019}s device list as \u{201C}Relay\u{201D}. It reads the mixes one at a time, so a change made on another device can take up to a minute to show here."
        guard settings.isEnabled else { return "Relay only reads from the processor and never changes a mix. " + reading }
        return "Relay changes only what\u{2019}s allowed above, and only when an automation, button or Cue tile asks. " + reading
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

    // MARK: Control

    @ViewBuilder
    private var controlSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(
                get: { settings.isEnabled },
                set: { control.setEnabled($0, for: deviceID) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Let Relay Control This Processor")
                        .font(.callout)
                    Text("Automations, buttons and the KLANG Cue tile can then send the commands you allow. This only applies to this \(DeviceStatusCard.thisDevice).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if settings.isEnabled {
                permissionList
                if settings.allowsMutes || settings.allowsLevels {
                    allowedMixList
                }
            }
            recentChanges
        }
    }

    private var permissionList: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Commands Relay May Send")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(KLANGPermission.allCases, id: \.self) { permission in
                Toggle(isOn: Binding(
                    get: { control.settings(for: deviceID).allows(permission) },
                    set: { control.set(permission, allowed: $0, for: deviceID) }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(permission.title)
                            .font(.callout)
                        Text(Self.permissionDetail(permission))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.leading, 4)
    }

    static func permissionDetail(_ permission: KLANGPermission) -> String {
        switch permission {
        case .mutes: return "Mute and unmute inputs in the mixes allowed below."
        case .levels: return "Set and nudge input levels, and nudge whole mixes, in the mixes allowed below."
        case .cue: return "Play any mix on the processor\u{2019}s cue output. Musicians\u{2019} mixes don\u{2019}t change."
        case .snapshots: return "Recall snapshots. This changes every mix at once, and hasn\u{2019}t been tested on a processor yet."
        }
    }

    private var controlMixes: [(number: Int, name: String)] {
        let state = snapshot?.state
        let count = max(state?.mixCount ?? 0, settings.allowedMixes.max() ?? 0)
        guard count > 0 else { return [] }
        return (1...count).map { number in
            let name = state?.mixes[number]?.name ?? ""
            return (number, name.isEmpty ? "Mix \(number)" : name)
        }
    }

    @ViewBuilder
    private var allowedMixList: some View {
        let mixes = controlMixes
        VStack(alignment: .leading, spacing: 4) {
            Text("Mixes Relay May Change (Mutes and Levels)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if mixes.isEmpty {
                Text("The mixes show here once Relay has connected to the processor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(mixes, id: \.number) { mix in
                Toggle(isOn: Binding(
                    get: { settings.allowedMixes.contains(mix.number) },
                    set: { control.setMix(mix.number, allowed: $0, for: deviceID) }
                )) {
                    HStack(spacing: 8) {
                        Text("\(mix.number)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 22, alignment: .trailing)
                        Text(mix.name)
                            .font(.callout)
                            .lineLimit(1)
                    }
                }
                .accessibilityLabel("Allow changes to mix \(mix.number), \(mix.name)")
            }
        }
        .padding(.leading, 4)
    }

    @ViewBuilder
    private var recentChanges: some View {
        let entries = control.entries(for: deviceID)
        if !entries.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(entries.prefix(20)) { entry in
                        logRow(entry)
                    }
                    Button("Clear Changes", role: .destructive) {
                        control.clearLog(for: deviceID)
                    }
                    .font(.caption)
                }
                .padding(.top, 4)
            } label: {
                Text("Changes Relay Sent (\(entries.count))")
                    .font(.callout)
            }
        }
    }

    private func logRow(_ entry: KLANGControlLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.statusSymbol(entry.status))
                .foregroundStyle(Self.statusColor(entry.status))
                .font(.caption)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.summary)
                    .font(.callout)
                    .lineLimit(2)
                Text([entry.date.formatted(date: .abbreviated, time: .standard), entry.source, Self.statusText(entry)]
                    .filter { !$0.isEmpty }
                    .joined(separator: " \u{00B7} "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func statusText(_ entry: KLANGControlLogEntry) -> String {
        let base: String
        switch entry.status {
        case .sent: base = "Checking\u{2026}"
        case .confirmed: base = "Confirmed"
        case .notApplied: base = "Didn\u{2019}t take"
        case .unconfirmed: base = "Not confirmed"
        case .delivered: base = "Sent"
        case .notSent: base = "Not sent"
        }
        guard let detail = entry.detail, !detail.isEmpty, entry.status != .confirmed else { return base }
        return "\(base): \(detail)"
    }

    static func statusSymbol(_ status: KLANGControlLogEntry.Status) -> String {
        switch status {
        case .sent: return "clock"
        case .confirmed: return "checkmark.circle.fill"
        case .notApplied, .notSent: return "exclamationmark.triangle.fill"
        case .unconfirmed: return "questionmark.circle"
        case .delivered: return "paperplane"
        }
    }

    static func statusColor(_ status: KLANGControlLogEntry.Status) -> Color {
        switch status {
        case .sent, .unconfirmed, .delivered: return .secondary
        case .confirmed: return .green
        case .notApplied, .notSent: return .orange
        }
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
