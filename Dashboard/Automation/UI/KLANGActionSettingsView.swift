import SwiftUI

/// Settings for one KLANG command (the automation node and Button tile actions): which
/// processor, what to do, and to which mix and input.
struct KLANGActionSettingsView: View {
    @Binding var config: KLANGActionConfig
    let devices: [ExternalDeviceConfig]
    var showsHeader = true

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
            if showsHeader {
                Text("KLANG")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if devices.isEmpty {
                Label("Add a KLANG processor in Settings › External Devices.", systemImage: "exclamationmark.triangle.fill")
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

                row("Command") {
                    GraphPicker("Command", selection: $config.kind) {
                        ForEach(KLANGActionConfig.Kind.allCases, id: \.self) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                }

                if config.kind.needsMix {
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
                }

                if config.kind.needsInput {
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
                }

                commandFields

                if let problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                } else if config.kind.needsInput, state?.mixes[config.mix]?.channels.isEmpty ?? true {
                    Text("Relay lists the inputs once it has read this mix.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var commandFields: some View {
        switch config.kind {
        case .mute:
            row("Action") {
                GraphPicker("Action", selection: $config.muteMode) {
                    ForEach(KLANGMuteMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .graphPickerStyle(.segmented)
                .labelsHidden()
            }
        case .setLevel:
            row("Level") {
                Stepper(value: $config.levelDB, in: KLANGWrite.minGainDB...KLANGWrite.maxGainDB, step: 0.5) {
                    Text(Self.dB(config.levelDB))
                        .font(.callout.monospacedDigit())
                }
            }
        case .setMixLevel:
            row("Level") {
                Stepper(value: $config.levelDB, in: KLANGWrite.minOutputDB...KLANGWrite.maxOutputDB, step: 0.5) {
                    Text(Self.dB(min(config.levelDB, KLANGWrite.maxOutputDB)))
                        .font(.callout.monospacedDigit())
                }
            }
        case .nudgeLevel, .nudgeMix:
            row(config.nudgeDB >= 0 ? "Raise" : "Lower") {
                Stepper(value: $config.nudgeDB, in: -KLANGWrite.maxNudgeDB...KLANGWrite.maxNudgeDB, step: 0.5) {
                    Text(Self.dB(abs(config.nudgeDB)))
                        .font(.callout.monospacedDigit())
                }
            }
        case .recallSnapshot:
            row("Snapshot") {
                Stepper(value: $config.snapshotNumber, in: 1...999) {
                    Text("\(config.snapshotNumber)")
                        .font(.callout.monospacedDigit())
                }
            }
        case .cue, .cueOff, .nextSnapshot, .previousSnapshot:
            EmptyView()
        }
        switch config.kind {
        case .cue, .cueOff:
            Text("Plays the mix on the processor\u{2019}s cue output, as KLANG:app\u{2019}s Engineer Cue does. Musicians\u{2019} mixes don\u{2019}t change.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .recallSnapshot, .nextSnapshot, .previousSnapshot:
            Text("Changes every musician\u{2019}s mix. Snapshot recall hasn\u{2019}t been tested on a processor yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .setMixLevel, .nudgeMix:
            Text("Moves the mix\u{2019}s output level, as KLANG:app\u{2019}s mix master does. Relay keeps it at 0 dB or below.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        default:
            EmptyView()
        }
    }

    /// What in the settings would stop this command, said so it can be fixed.
    private var problem: String? {
        guard let device else { return nil }
        return KLANGProcessorHub.settingsProblem(config.command, device: device, control: control.settings(for: device.id))?
            .errorDescription
    }

    static func dB(_ value: Double) -> String {
        String(format: "%.1f dB", value).replacingOccurrences(of: "-", with: "\u{2212}")
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .opacity(0.8)
                .frame(width: 64, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
