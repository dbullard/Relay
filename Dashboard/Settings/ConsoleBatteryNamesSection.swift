import SwiftUI

/// The "Battery in Channel Names" card on a console's settings page: which Shure channel
/// feeds which console input, and how often Relay renames them.
struct ConsoleBatteryNamesSection: View {
    let deviceID: UUID

    @ObservedObject private var store = ExternalDevicesStore.shared
    @ObservedObject private var service = ConsoleBatteryNameService.shared
    @State private var matchMessage: String?

    private var device: ExternalDeviceConfig? { store.device(withID: deviceID) }
    private var settings: ConsoleBatteryNameSettings { device?.batteryNames ?? ConsoleBatteryNameSettings() }

    var body: some View {
        if let device, let model = device.audioConsoleModel, let defaultLength = model.batteryNameLimit {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    if settings.shouldOfferToTurnOn, device.isEnabled {
                        offer
                    }

                    Toggle("Show Shure battery levels in channel names", isOn: Binding(
                        get: { settings.isEnabled },
                        set: { isOn in update { $0.isEnabled = isOn } }
                    ))
                    .disabled(!device.isEnabled)

                    if settings.isEnabled {
                        statusRow
                    }

                    if settings.hasContent {
                        ForEach(service.peersNotSharing.sorted { $0.value.name < $1.value.name }, id: \.key) { entry in
                            Label("Not shared with \(entry.value.name): it \(entry.value.reason).",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                    }

                    Divider()
                    mappingList(device: device, model: model)

                    Divider()
                    optionRows(model: model, defaultLength: defaultLength)

                    DeviceCardNote("Each input shows its name plus the pack\u{2019}s level, like \u{201C}Wes 80%\u{201D}. AA packs only report bars, so they show \u{201C}Wes 3/5\u{201D}. A pack that\u{2019}s off or out of range shows the plain name. Relay renames only in Live mode, cuts the name (never the level) to fit, and puts the names back when you turn this off, leave Live mode or quit. Paired Relay computers share this setup; the one running automations does the renaming.")
                }
            } label: {
                Label("Battery in Channel Names", systemImage: "battery.75percent")
            }
        }
    }

    // MARK: Offer

    /// Shown once Relay has linked inputs by name and the feature is still off.
    private var offer: some View {
        let linked = settings.effectiveMappings.filter(\.linkedByName)
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text("Relay linked \(ConsoleBatteryNameService.list(linked.map(\.baseName))) to Shure channels with the same name.")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "wand.and.stars")
            }
            .font(.callout.weight(.medium))
            Text("Show each pack\u{2019}s battery level in these channel names?")
                .font(.footnote)
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Button("Turn On") { update { $0.isEnabled = true } }
                    .buttonStyle(.borderedProminent)
                Button("Not Now") { update { $0.offerDismissed = true } }
                    .buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Status

    private var statusRow: some View {
        let hold = service.holdReasonByDevice[deviceID]
        return Label(hold ?? (settings.effectiveMappings.isEmpty ? "Add an input below to start." : "Renaming inputs as levels change."),
                     systemImage: hold == nil ? "checkmark.circle.fill" : "pause.circle")
            .font(.footnote)
            .foregroundStyle(hold == nil ? Color.green : Color.secondary)
    }

    // MARK: Mappings

    private func mappingList(device: ExternalDeviceConfig, model: AudioConsoleModel) -> some View {
        let consoleNames = ConsoleBatteryAutoMapper.consoleNames(for: device)
        let shureChannels = ConsoleBatteryAutoMapper.shureChannels(devices: store.devices, store: store)
        let highestInput = max(model.standardActionChannelRange.upperBound, consoleNames.keys.max() ?? 0,
                               settings.mappings.map(\.consoleChannel).max() ?? 0)
        return VStack(alignment: .leading, spacing: 8) {
            if settings.mappings.isEmpty {
                DeviceCardNote(shureChannels.isEmpty
                    ? "Add a Shure receiver in Devices first."
                    : settings.autoLinkByName
                        ? "No inputs yet. Relay pairs Shure mics with console inputs of the same name by itself as names come in today (read from the console, or sent by Planning Center to the console and the mics). Match by Name also uses older names; Add Input pairs one by hand."
                        : "No inputs yet. Match by Name pairs Shure channels with console inputs that have the same name; Add Input pairs one by hand.")
            } else {
                ForEach(settings.mappings) { mapping in
                    ConsoleBatteryMappingRow(
                        mapping: mapping,
                        inputs: 1...max(1, highestInput),
                        consoleNames: consoleNames,
                        shureChannels: shureChannels,
                        shureLabel: { label(for: $0) },
                        missingShureLabel: missingLabel(for: mapping),
                        isDuplicateInput: settings.mappings.first { $0.consoleChannel == mapping.consoleChannel }?.id != mapping.id,
                        onChange: { updated in
                            update { settings in
                                guard let index = settings.mappings.firstIndex(where: { $0.id == updated.id }) else { return }
                                settings.mappings[index] = updated
                            }
                        },
                        onRemove: {
                            update { $0.removeMapping(id: mapping.id) }
                        }
                    )
                }
            }

            HStack(spacing: 12) {
                Button {
                    let suggestions = ConsoleBatteryAutoMapper.suggest(
                        consoleNames: consoleNames, shureChannels: shureChannels, existing: settings.mappings
                    )
                    update { $0.addMappings(suggestions) }
                    matchMessage = suggestions.isEmpty
                        ? (consoleNames.isEmpty ? "Read the console\u{2019}s channel names first." : "No new matches.")
                        : "Added \(suggestions.count) input\(suggestions.count == 1 ? "" : "s")."
                } label: {
                    Label("Match by Name", systemImage: "wand.and.stars")
                }
                .disabled(shureChannels.isEmpty)

                Button {
                    addMapping(consoleNames: consoleNames, shureChannels: shureChannels)
                } label: {
                    Label("Add Input", systemImage: "plus")
                }
                .disabled(shureChannels.isEmpty)

                if let matchMessage {
                    Text(matchMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .buttonStyle(.borderless)
        }
    }

    private func label(for channel: ConsoleBatteryAutoMapper.ShureChannel) -> String {
        guard let shureDevice = store.device(withID: channel.deviceID) else { return "Missing receiver" }
        return store.shureChannelDisplayLabel(device: shureDevice, channelIndex: channel.channel)
    }

    /// The Shure picker's label for a channel no longer in the mic list.
    private func missingLabel(for mapping: ConsoleBatteryNameMapping) -> String {
        guard let shureDevice = store.device(withID: mapping.shureDeviceID) else { return "Missing receiver" }
        if shureDevice.isShureInEarTransmitter {
            return "\(shureDevice.name) CH \(mapping.shureChannel) (in-ear, no battery)"
        }
        return "Missing receiver"
    }

    private func addMapping(consoleNames: [Int: String], shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]) {
        let usedShure = Set(settings.mappings.map { "\($0.shureDeviceID)-\($0.shureChannel)" })
        let shure = shureChannels.first { !usedShure.contains("\($0.deviceID)-\($0.channel)") } ?? shureChannels.first
        guard let shure else { return }
        let usedInputs = Set(settings.mappings.map(\.consoleChannel))
        let input = consoleNames.keys.sorted().first { !usedInputs.contains($0) } ?? ((usedInputs.max() ?? 0) + 1)
        update {
            $0.mappings.append(ConsoleBatteryNameMapping(
                consoleChannel: input, shureDeviceID: shure.deviceID, shureChannel: shure.channel,
                baseName: ConsoleBatteryNameFormat.strip(consoleNames[input] ?? "")
            ))
        }
    }

    // MARK: Options

    private func optionRows(model: AudioConsoleModel, defaultLength: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Link mics to inputs with the same name automatically", isOn: Binding(
                get: { settings.autoLinkByName },
                set: { isOn in update { $0.autoLinkByName = isOn } }
            ))

            Picker("Rename when the level moves", selection: Binding(
                get: { settings.stepPercent },
                set: { step in update { $0.stepPercent = step } }
            )) {
                ForEach(ConsoleBatteryNameSettings.stepChoices, id: \.self) { step in
                    Text("\(step)%").tag(step)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            Picker("At most once per input every", selection: Binding(
                get: { settings.minimumInterval },
                set: { interval in update { $0.minimumInterval = interval } }
            )) {
                ForEach(ConsoleBatteryNameSettings.intervalChoices, id: \.self) { interval in
                    Text(interval < 60 ? "\(Int(interval)) s" : "\(Int(interval / 60)) min").tag(interval)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            let length = settings.nameLengthOverride ?? defaultLength
            HStack(spacing: 8) {
                Stepper("Name length: \(length) characters", value: Binding(
                    get: { length },
                    set: { newValue in update { $0.nameLengthOverride = newValue == defaultLength ? nil : newValue } }
                ), in: 4...32)
                .fixedSize()
                if settings.nameLengthOverride != nil {
                    Button("Reset") { update { $0.nameLengthOverride = nil } }
                        .buttonStyle(.borderless)
                        .font(.footnote)
                }
            }
            DeviceCardNote(model.batteryNameLimitSource)
        }
    }

    private func update(_ mutate: @escaping (inout ConsoleBatteryNameSettings) -> Void) {
        store.updateDevice(id: deviceID) { device in
            var settings = device.batteryNames ?? ConsoleBatteryNameSettings()
            mutate(&settings)
            device.batteryNames = settings
        }
    }
}

/// One console input and the Shure channel that feeds it.
private struct ConsoleBatteryMappingRow: View {
    let mapping: ConsoleBatteryNameMapping
    let inputs: ClosedRange<Int>
    let consoleNames: [Int: String]
    let shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]
    let shureLabel: (ConsoleBatteryAutoMapper.ShureChannel) -> String
    let missingShureLabel: String
    let isDuplicateInput: Bool
    let onChange: (ConsoleBatteryNameMapping) -> Void
    let onRemove: () -> Void

    @State private var baseDraft = ""
    @FocusState private var isEditingBase: Bool

    private func shureKey(_ deviceID: UUID, _ channel: Int) -> String { "\(deviceID.uuidString)#\(channel)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Picker("Input", selection: Binding(
                    get: { mapping.consoleChannel },
                    set: { input in
                        var updated = mapping
                        updated.consoleChannel = input
                        updated.baseName = ConsoleBatteryNameFormat.strip(consoleNames[input] ?? "")
                        updated.lastSentName = nil
                        updated.linkedByName = false
                        onChange(updated)
                    }
                )) {
                    ForEach(Array(inputs), id: \.self) { input in
                        Text(consoleNames[input].map { "\(input) \u{00B7} \(ConsoleBatteryNameFormat.strip($0))" } ?? "\(input)")
                            .tag(input)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Console input")

                TextField("Name on console", text: $baseDraft)
                    .focused($isEditingBase)
                    .onSubmit(commitBase)
                    .frame(minWidth: 80, maxWidth: 140)
                    .accessibilityLabel("Name on console")

                Image(systemName: "arrow.left")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

                Picker("Shure channel", selection: Binding(
                    get: { shureKey(mapping.shureDeviceID, mapping.shureChannel) },
                    set: { key in
                        guard let channel = shureChannels.first(where: { shureKey($0.deviceID, $0.channel) == key }) else { return }
                        var updated = mapping
                        updated.shureDeviceID = channel.deviceID
                        updated.shureChannel = channel.channel
                        updated.linkedByName = false
                        onChange(updated)
                    }
                )) {
                    if !shureChannels.contains(where: { $0.deviceID == mapping.shureDeviceID && $0.channel == mapping.shureChannel }) {
                        Text(missingShureLabel).tag(shureKey(mapping.shureDeviceID, mapping.shureChannel))
                    }
                    ForEach(shureChannels, id: \.channelKey) { channel in
                        Text(shureLabel(channel)).tag(shureKey(channel.deviceID, channel.channel))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityLabel("Shure channel")

                Spacer(minLength: 0)

                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
                .help("Remove this input")
                .accessibilityLabel("Remove input \(mapping.consoleChannel)")
            }

            HStack(spacing: 6) {
                if isDuplicateInput {
                    Label("Input \(mapping.consoleChannel) is already listed above; this row is ignored.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if mapping.baseName.isEmpty {
                    Label("Type the name the console shows, or read the console\u{2019}s names first.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    Text("Console shows: \(mapping.lastSentName ?? mapping.baseName)")
                        .foregroundStyle(.secondary)
                    if mapping.linkedByName {
                        Label("Linked by name", systemImage: "wand.and.stars")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption)
        }
        .onAppear { baseDraft = mapping.baseName }
        .onChange(of: mapping.baseName) { _, newValue in
            if !isEditingBase { baseDraft = newValue }
        }
        .onChange(of: isEditingBase) { _, editing in
            if !editing { commitBase() }
        }
    }

    private func commitBase() {
        let base = ConsoleBatteryNameFormat.strip(baseDraft)
        baseDraft = base
        guard base != mapping.baseName else { return }
        var updated = mapping
        updated.baseName = base
        onChange(updated)
    }
}

private extension ConsoleBatteryAutoMapper.ShureChannel {
    var channelKey: String { "\(deviceID.uuidString)#\(channel)" }
}
