import SwiftUI

/// Settings for a KLANG Mute action node: which processor, mix and input, and what to do.
struct KLANGMuteActionSettingsView: View {
    @Binding var config: DashboardGraph.KLANGMuteActionConfig
    let devices: [ExternalDeviceConfig]

    @ObservedObject private var hub = KLANGProcessorHub.shared
    @ObservedObject private var control = KLANGControlStore.shared

    private var device: ExternalDeviceConfig? { devices.first { $0.id == config.deviceId } }
    private var state: KLANGProcessorState? { config.deviceId.flatMap { hub.snapshot(for: $0)?.state } }

    private var mixChoices: [(number: Int, label: String)] {
        let count = max(state?.mixCount ?? 0, config.mix)
        return (1...max(1, count)).map { number in
            let name = state?.mixes[number]?.name ?? (number == config.mix ? config.mixName : "")
            return (number, name.isEmpty ? "Mix \(number)" : "\(number) \u{00B7} \(name)")
        }
    }

    private var inputChoices: [(number: Int, label: String)] {
        let channels = state?.mixes[config.mix]?.sortedChannels.filter(\.isVisible) ?? []
        var choices = channels.map { channel in
            (number: channel.input, label: channel.name.isEmpty ? "Input \(channel.input)" : "\(channel.input) \u{00B7} \(channel.name)")
        }
        if !choices.contains(where: { $0.number == config.input }) {
            let name = config.channelName.isEmpty ? "Input \(config.input)" : "\(config.input) \u{00B7} \(config.channelName)"
            choices.append((config.input, channels.isEmpty ? name : "\(name) (not found)"))
            choices.sort { $0.number < $1.number }
        }
        return choices
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("KLANG")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if devices.isEmpty {
                Label("Add a KLANG processor in Settings > Devices.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
            } else {
                row("Processor") {
                    GraphPicker("Processor", selection: $config.deviceId) {
                        Text("Choose\u{2026}").tag(UUID?.none)
                        ForEach(devices, id: \.id) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                    }
                    .labelsHidden()
                }

                row("Mix") {
                    GraphPicker("Mix", selection: Binding(
                        get: { config.mix },
                        set: { mix in
                            var v = config
                            v.mix = mix
                            v.mixName = state?.mixes[mix]?.name ?? ""
                            config = v
                        }
                    )) {
                        ForEach(mixChoices, id: \.number) { choice in
                            Text(choice.label).tag(choice.number)
                        }
                    }
                    .labelsHidden()
                }

                row("Input") {
                    GraphPicker("Input", selection: Binding(
                        get: { config.input },
                        set: { input in
                            var v = config
                            v.input = input
                            v.channelName = state?.mixes[config.mix]?.channels[input]?.name ?? ""
                            config = v
                        }
                    )) {
                        ForEach(inputChoices, id: \.number) { choice in
                            Text(choice.label).tag(choice.number)
                        }
                    }
                    .labelsHidden()
                }

                row("Action") {
                    GraphPicker("Action", selection: $config.mode) {
                        ForEach(KLANGMuteMode.allCases, id: \.self) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .graphPickerStyle(.segmented)
                    .labelsHidden()
                }

                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state?.mixes[config.mix]?.channels.isEmpty ?? true {
                    Text("Relay lists the inputs once it has read this mix.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    /// What would stop this node from running, said so it can be fixed.
    private var problem: String? {
        guard let device else { return nil }
        let settings = control.settings(for: device.id)
        if !settings.isEnabled {
            return "Control is off for \(device.name). Turn on \u{201C}Let Relay Change Mutes\u{201D} in Settings > Devices."
        }
        if !settings.allows(mix: config.mix) {
            return "Mix \(config.mix) isn\u{2019}t allowed on \(device.name). Allow it in Settings > Devices."
        }
        return nil
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .opacity(0.8)
                .frame(width: 60, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
