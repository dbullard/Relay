import SwiftUI

/// The "Battery in Channel Names" card on a console's settings page: which Shure mic feeds
/// which console input, a live preview of what each input will show, and the options.
struct ConsoleBatteryNamesSection: View {
    let deviceID: UUID

    @ObservedObject private var store = ExternalDevicesStore.shared
    @ObservedObject private var service = ConsoleBatteryNameService.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var matchResult: MatchResult?
    @State private var matchSuccesses = 0
    @State private var removed: RemovedInput?
    @State private var showsOptions = false
    @State private var matchResultTask: Task<Void, Never>?
    @State private var undoTask: Task<Void, Never>?
    @State private var editingMappingID: UUID?

    private struct MatchResult: Equatable {
        let text: String
        let isSuccess: Bool
        var detail: String? = nil
    }

    private struct RemovedInput: Equatable {
        let mapping: ConsoleBatteryNameMapping
        let index: Int
        let wasRemembered: Bool
    }

    private var device: ExternalDeviceConfig? { store.device(withID: deviceID) }
    private var settings: ConsoleBatteryNameSettings { device?.batteryNames ?? ConsoleBatteryNameSettings() }

    private var listAnimation: Animation { .smooth(duration: 0.25) }

    var body: some View {
        if let device, let model = device.audioConsoleModel, let defaultLength = model.batteryNameLimit {
            let length = settings.nameLengthOverride ?? defaultLength
            GroupBox {
                VStack(alignment: .leading, spacing: 12) {
                    if settings.shouldOfferToTurnOn, device.isEnabled {
                        offer(length: length)
                            .transition(.opacity)
                    }

                    header(device: device)
                    peerWarnings

                    Divider()
                    mappingList(device: device, model: model, length: length)

                    Divider()
                    options(model: model, defaultLength: defaultLength)
                }
                .animation(listAnimation, value: settings.shouldOfferToTurnOn)
            } label: {
                Label("Battery in Channel Names", systemImage: "battery.75percent")
            }
        }
    }

    // MARK: Offer

    /// Shown once Relay has linked inputs by name and the feature is still off: a preview of
    /// what the console would show, and one tap to turn it on.
    private func offer(length: Int) -> some View {
        let linked = settings.effectiveMappings.filter(\.linkedByName)
        return VStack(alignment: .leading, spacing: 10) {
            Label {
                Text("Relay matched \(linked.count) mic\(linked.count == 1 ? "" : "s") to channels with the same name")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "wand.and.stars")
            }
            .font(.callout.weight(.semibold))

            HStack(spacing: 6) {
                ForEach(linked.prefix(4)) { mapping in
                    BatteryStripPreview(mapping: mapping, length: length, showsActualName: false, showsCaption: false)
                }
                if linked.count > 4 {
                    Text("+\(linked.count - 4) more")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Show each pack\u{2019}s battery level in these names, like \u{201C}Wes 80%\u{201D}?")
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
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Header

    private func header(device: ExternalDeviceConfig) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Show Shure battery levels in channel names", isOn: Binding(
                get: { settings.isEnabled },
                set: { isOn in update { $0.isEnabled = isOn } }
            ))
            .toggleStyle(.switch)
            .disabled(!device.isEnabled)

            Group {
                if !device.isEnabled {
                    Text("Turn this console on in Relay to use this.")
                        .foregroundStyle(.secondary)
                } else if settings.isEnabled {
                    statusLine
                } else {
                    Text("Each input shows its name plus the pack\u{2019}s level, like \u{201C}Wes 80%\u{201D}.")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.footnote)
        }
    }

    private var statusLine: some View {
        let hold = service.holdReasonByDevice[deviceID]
        let count = settings.effectiveMappings.count
        let (symbol, text, tint): (String, String, Color) = {
            if let hold {
                let detail = hold == ConsoleBatteryNameService.liveModeHold ? ": renaming starts when you go Live" : ""
                return ("pause.circle.fill", hold + detail, .secondary)
            }
            if count == 0 { return ("arrow.down.circle", "Link a mic below to start.", .secondary) }
            return ("dot.radiowaves.left.and.right",
                    "Live: \(count) input\(count == 1 ? " follows its pack" : "s follow their packs")", .green)
        }()
        return Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(text)
                    .foregroundStyle(tint)
                Text("Names go back to normal when you turn this off, leave Live mode or quit.")
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
        }
    }

    @ViewBuilder
    private var peerWarnings: some View {
        if settings.hasContent {
            ForEach(service.peersNotSharing.sorted { $0.value.name < $1.value.name }, id: \.key) { entry in
                Label("Not shared with \(entry.value.name): it \(entry.value.reason).",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    // MARK: Mappings

    private func mappingList(device: ExternalDeviceConfig, model: AudioConsoleModel, length: Int) -> some View {
        let consoleNames = ConsoleBatteryAutoMapper.consoleNames(for: device)
        let shureChannels = ConsoleBatteryAutoMapper.shureChannels(devices: store.devices, store: store)
        let highestInput = max(model.standardActionChannelRange.upperBound, consoleNames.keys.max() ?? 0,
                               settings.mappings.map(\.consoleChannel).max() ?? 0)
        return VStack(alignment: .leading, spacing: 14) {
            if settings.mappings.isEmpty {
                emptyState(hasShure: !shureChannels.isEmpty)
                    .transition(.opacity)
            }

            if !settings.mappings.isEmpty {
                Text(settings.isEnabled && service.holdReasonByDevice[deviceID] == nil
                     ? "What each input shows. Click one to change its mic or name."
                     : "What each input will show. Click one to change its mic or name.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136), spacing: 8, alignment: .top)],
                          alignment: .leading, spacing: 8) {
                    ForEach(settings.mappings.sorted { $0.consoleChannel < $1.consoleChannel }) { mapping in
                        tile(for: mapping, length: length, inputs: 1...max(1, highestInput),
                             consoleNames: consoleNames, shureChannels: shureChannels)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
                    }
                }
            }

            if let removed {
                undoBar(for: removed)
                    .transition(.opacity)
            }

            HStack(spacing: 12) {
                Button {
                    matchByName(consoleNames: consoleNames, shureChannels: shureChannels)
                } label: {
                    Label("Match by Name", systemImage: "wand.and.stars")
                }
                .buttonStyle(.bordered)
                .disabled(shureChannels.isEmpty)

                addMicMenu(consoleNames: consoleNames, shureChannels: shureChannels)

                if let matchResult {
                    Label {
                        Text(matchResult.text)
                    } icon: {
                        Image(systemName: matchResult.isSuccess ? "checkmark.circle.fill" : "info.circle")
                            .foregroundStyle(matchResult.isSuccess ? Color.green : Color.secondary)
                            .symbolEffect(.bounce, value: matchSuccesses)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .transition(.opacity)
                }
                Spacer(minLength: 0)
            }
            .controlSize(.small)

            if let detail = matchResult?.detail {
                Label(detail, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
    }

    /// Adds a row for a mic picked from the ones not linked yet, paired with the input of the
    /// same name if there is one.
    private func addMicMenu(consoleNames: [Int: String], shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]) -> some View {
        let used = Set(settings.mappings.map { "\($0.shureDeviceID)-\($0.shureChannel)" })
        let free = shureChannels.filter { !used.contains($0.key) }
        return Menu {
            if free.isEmpty {
                Text("Every mic is linked")
            } else {
                ForEach(free, id: \.key) { channel in
                    Button(label(for: channel)) {
                        addMapping(for: channel, consoleNames: consoleNames)
                    }
                }
            }
        } label: {
            Label("Add Mic", systemImage: "plus")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .disabled(shureChannels.isEmpty)
        .help("Pick a mic; Relay pairs it with the input of the same name if there is one.")
    }

    /// One input's strip, opening its editor in a popover.
    private func tile(for mapping: ConsoleBatteryNameMapping, length: Int, inputs: ClosedRange<Int>,
                      consoleNames: [Int: String], shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]) -> some View {
        let note = sharedNameNote(for: mapping, shureChannels: shureChannels)
        let isDuplicate = settings.mappings.first { $0.consoleChannel == mapping.consoleChannel }?.id != mapping.id
        let isEditing = Binding(
            get: { editingMappingID == mapping.id },
            set: { open in
                if open { editingMappingID = mapping.id } else if editingMappingID == mapping.id { editingMappingID = nil }
            }
        )
        return ConsoleBatteryMappingTile(
            mapping: mapping,
            length: length,
            showsActualName: settings.isEnabled,
            needsAttention: isDuplicate || mapping.baseName.isEmpty || note != nil,
            micName: micName(for: mapping),
            isEditing: isEditing
        )
        .popover(isPresented: isEditing, arrowEdge: .bottom) {
            ConsoleBatteryMappingRow(
                mapping: settings.mappings.first { $0.id == mapping.id } ?? mapping,
                length: length,
                showsActualName: settings.isEnabled,
                inputs: inputs,
                consoleNames: consoleNames,
                shureChannels: shureChannels,
                shureLabel: { pickerLabel(for: $0, excluding: mapping) },
                missingShureLabel: missingLabel(for: mapping),
                sharedNameNote: note,
                isDuplicateInput: isDuplicate,
                onChange: { updated in
                    update { settings in
                        guard let index = settings.mappings.firstIndex(where: { $0.id == updated.id }) else { return }
                        settings.mappings[index] = updated
                    }
                },
                onRemove: {
                    editingMappingID = nil
                    remove(mapping)
                }
            )
            .padding(14)
            .frame(width: 460)
        }
    }

    /// The receiver and channel feeding an input, for its strip.
    private func micName(for mapping: ConsoleBatteryNameMapping) -> String {
        let receiver = store.device(withID: mapping.shureDeviceID)?.name ?? "Missing receiver"
        return "\(receiver) CH \(mapping.shureChannel)"
    }

    private func emptyState(hasShure: Bool) -> some View {
        let (symbol, title, detail): (String, String, String) = {
            if !hasShure {
                return ("antenna.radiowaves.left.and.right.slash", "No Shure receivers yet",
                        "Add a Shure receiver in Devices, then link its mics here.")
            }
            if settings.autoLinkByName {
                return ("wand.and.stars", "Waiting for matching names",
                        "When a mic and a console input share a name, like \u{201C}Wes\u{201D}, Relay links them by itself. Match by Name links the ones it already knows.")
            }
            return ("wand.and.stars", "No mics linked yet",
                    "Match by Name pairs mics with inputs of the same name; Add Mic pairs one by hand.")
        }()
        return VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.callout.weight(.medium))
            Text(detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }

    private func undoBar(for removed: RemovedInput) -> some View {
        let name = removed.mapping.baseName.isEmpty
            ? "input \(removed.mapping.consoleChannel)"
            : "\u{201C}\(removed.mapping.baseName)\u{201D} (input \(removed.mapping.consoleChannel))"
        return HStack(spacing: 8) {
            Image(systemName: "minus.circle")
                .foregroundStyle(.secondary)
            Text("Removed \(name)")
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Undo", action: undoRemove)
                .buttonStyle(.borderless)
        }
        .font(.footnote)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func label(for channel: ConsoleBatteryAutoMapper.ShureChannel) -> String {
        guard let shureDevice = store.device(withID: channel.deviceID) else { return "Missing receiver" }
        return store.shureChannelDisplayLabel(device: shureDevice, channelIndex: channel.channel)
    }

    /// A mic's label in a row's picker, saying which other input it already feeds.
    private func pickerLabel(for channel: ConsoleBatteryAutoMapper.ShureChannel, excluding mapping: ConsoleBatteryNameMapping) -> String {
        let others = settings.mappings
            .filter { $0.id != mapping.id && $0.shureDeviceID == channel.deviceID && $0.shureChannel == channel.channel }
            .map(\.consoleChannel)
            .sorted()
        guard !others.isEmpty else { return label(for: channel) }
        return "\(label(for: channel)) (on input \(others.map(String.init).joined(separator: ", ")))"
    }

    /// When other packs carry the same name as this row's mic: which, so the user can check
    /// Relay picked the right one.
    private func sharedNameNote(for mapping: ConsoleBatteryNameMapping, shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]) -> String? {
        guard let mine = shureChannels.first(where: { $0.deviceID == mapping.shureDeviceID && $0.channel == mapping.shureChannel }),
              !ConsoleBatteryAutoMapper.isGeneric(mine.name) else { return nil }
        let key = ConsoleBatteryAutoMapper.normalized(mine.name)
        let twins = shureChannels.filter { $0.key != mine.key && ConsoleBatteryAutoMapper.normalized($0.name) == key }
        guard let twin = twins.first, let receiver = store.device(withID: twin.deviceID) else { return nil }
        let more = twins.count > 1 ? " and \(twins.count - 1) more" : ""
        return "\(receiver.name) CH \(twin.channel)\(more) is also named \u{201C}\(ConsoleBatteryNameFormat.strip(mine.name))\u{201D}. Pick the mic that feeds this input."
    }

    /// The mic picker's label for a channel no longer in the mic list.
    private func missingLabel(for mapping: ConsoleBatteryNameMapping) -> String {
        guard let shureDevice = store.device(withID: mapping.shureDeviceID) else { return "Missing receiver" }
        if shureDevice.isShureInEarTransmitter {
            return "\(shureDevice.name) CH \(mapping.shureChannel) (in-ear, no battery)"
        }
        return "Missing receiver"
    }

    // MARK: Actions

    private func matchByName(consoleNames: [Int: String], shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]) {
        let report = ConsoleBatteryAutoMapper.match(
            consoleNames: consoleNames, shureChannels: shureChannels, existing: settings.mappings,
            guessSharedMics: true
        )
        let suggestions = report.mappings
        withAnimation(listAnimation) { update { $0.addMappings(suggestions) } }
        var notes: [String] = []
        if !report.guessedMicNames.isEmpty {
            notes.append("More than one pack is named \(Self.quotedList(report.guessedMicNames)). Relay picked one for each; check the inputs marked in orange.")
        }
        if !report.sharedInputNames.isEmpty {
            notes.append("More than one input is named \(Self.quotedList(report.sharedInputNames)), so those mics weren\u{2019}t linked. Add them with Add Mic.")
        }
        let detail = notes.isEmpty ? nil : notes.joined(separator: " ")
        if suggestions.isEmpty {
            showMatchResult(MatchResult(
                text: consoleNames.isEmpty ? "Read the console\u{2019}s channel names first." : "Everything with a matching name is linked.",
                isSuccess: false,
                detail: detail
            ))
        } else {
            matchSuccesses += 1
            showMatchResult(MatchResult(
                text: "Linked \(suggestions.count) mic\(suggestions.count == 1 ? "" : "s")",
                isSuccess: true,
                detail: detail
            ))
        }
    }

    /// \u{201C}WL 1\u{201D}, \u{201C}WL 2\u{201D} and 2 more.
    private static func quotedList(_ names: [String]) -> String {
        ConsoleBatteryNameService.list(names.map { "\u{201C}\($0)\u{201D}" })
    }

    private func showMatchResult(_ result: MatchResult) {
        matchResultTask?.cancel()
        withAnimation(listAnimation) { matchResult = result }
        matchResultTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(result.detail == nil ? 4 : 12))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { matchResult = nil }
        }
    }

    private func addMapping(for shure: ConsoleBatteryAutoMapper.ShureChannel, consoleNames: [Int: String]) {
        let input = ConsoleBatteryAutoMapper.bestInput(for: shure, consoleNames: consoleNames, existing: settings.mappings)
        let added = ConsoleBatteryNameMapping(
            consoleChannel: input, shureDeviceID: shure.deviceID, shureChannel: shure.channel,
            baseName: ConsoleBatteryNameFormat.strip(consoleNames[input] ?? "")
        )
        withAnimation(listAnimation) {
            update { $0.mappings.append(added) }
        }
        // Open it once its strip is in place, so the input can be checked or changed.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            editingMappingID = added.id
        }
    }

    /// Removes at once and offers Undo for a few seconds, instead of asking first.
    private func remove(_ mapping: ConsoleBatteryNameMapping) {
        guard let index = settings.mappings.firstIndex(where: { $0.id == mapping.id }) else { return }
        let entry = RemovedInput(mapping: mapping, index: index,
                                 wasRemembered: settings.removedPairs.contains(mapping.pairKey))
        withAnimation(listAnimation) {
            update { $0.removeMapping(id: mapping.id) }
            removed = entry
        }
        undoTask?.cancel()
        undoTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.15)) { removed = nil }
        }
    }

    private func undoRemove() {
        guard let entry = removed else { return }
        undoTask?.cancel()
        withAnimation(listAnimation) {
            update { $0.restoreMapping(entry.mapping, at: entry.index, forgetRemoval: !entry.wasRemembered) }
            removed = nil
        }
    }

    // MARK: Options

    private func options(model: AudioConsoleModel, defaultLength: Int) -> some View {
        let length = settings.nameLengthOverride ?? defaultLength
        let summary = "Every \(settings.stepPercent)% \u{00B7} at most every \(Self.intervalText(settings.minimumInterval)) \u{00B7} \(length) characters"
        return DisclosureGroup(isExpanded: $showsOptions) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle("Link mics to inputs with the same name automatically", isOn: Binding(
                    get: { settings.autoLinkByName },
                    set: { isOn in update { $0.autoLinkByName = isOn } }
                ))
                .toggleStyle(.switch)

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
                        Text(Self.intervalText(interval)).tag(interval)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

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
                DeviceCardNote("\(model.batteryNameLimitSource) Relay cuts the name, never the level, to fit. AA packs only report bars, so they show \u{201C}3/5\u{201D}.")
                DeviceCardNote("Paired Relay computers share this setup; the one running automations does the renaming.")
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Text("Options")
                if !showsOptions {
                    Text(summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    private static func intervalText(_ interval: TimeInterval) -> String {
        interval < 60 ? "\(Int(interval)) s" : "\(Int(interval / 60)) min"
    }

    private func update(_ mutate: @escaping (inout ConsoleBatteryNameSettings) -> Void) {
        store.updateDevice(id: deviceID) { device in
            var settings = device.batteryNames ?? ConsoleBatteryNameSettings()
            mutate(&settings)
            device.batteryNames = settings
        }
    }
}

/// One console input and the Shure mic that feeds it, with a preview of what the input shows.
private struct ConsoleBatteryMappingRow: View {
    let mapping: ConsoleBatteryNameMapping
    let length: Int
    let showsActualName: Bool
    let inputs: ClosedRange<Int>
    let consoleNames: [Int: String]
    let shureChannels: [ConsoleBatteryAutoMapper.ShureChannel]
    let shureLabel: (ConsoleBatteryAutoMapper.ShureChannel) -> String
    let missingShureLabel: String
    let sharedNameNote: String?
    let isDuplicateInput: Bool
    let onChange: (ConsoleBatteryNameMapping) -> Void
    let onRemove: () -> Void

    @State private var baseDraft = ""
    @FocusState private var isEditingBase: Bool

    private func shureKey(_ deviceID: UUID, _ channel: Int) -> String { "\(deviceID.uuidString)#\(channel)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Picker("Mic", selection: Binding(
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
                .accessibilityLabel("Shure mic")

                Image(systemName: "arrow.right")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)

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
                        Text(consoleNames[input].map { "\(input) \u{00B7} \(ConsoleBatteryNameFormat.strip($0))" } ?? "Input \(input)")
                            .tag(input)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Console input")

                Spacer(minLength: 0)

                Button(role: .destructive, action: onRemove) {
                    Image(systemName: "minus.circle")
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Remove this input")
                .accessibilityLabel("Remove input \(mapping.consoleChannel)")
            }

            HStack(spacing: 8) {
                TextField("Name on console", text: $baseDraft)
                    .focused($isEditingBase)
                    .onSubmit(commitBase)
                    .frame(width: 120)
                    .controlSize(.small)
                    .help("The input\u{2019}s name without the level. Relay adds the level after it.")
                    .accessibilityLabel("Name on console")

                if isDuplicateInput {
                    Label("Input \(mapping.consoleChannel) is listed twice; this row is ignored.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if mapping.baseName.isEmpty {
                    Label("Type the name the console shows.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else {
                    BatteryStripPreview(mapping: mapping, length: length, showsActualName: showsActualName)
                    if mapping.linkedByName, sharedNameNote == nil {
                        Label("Linked by name", systemImage: "wand.and.stars")
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .font(.caption)

            if let sharedNameNote, !isDuplicateInput {
                Label(sharedNameNote, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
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

/// One linked input as a small scribble strip: its number, what it will show, and an orange
/// edge when it needs a look. Tapping it opens the full editor.
private struct ConsoleBatteryMappingTile: View {
    let mapping: ConsoleBatteryNameMapping
    let length: Int
    let showsActualName: Bool
    let needsAttention: Bool
    let micName: String
    @Binding var isEditing: Bool

    var body: some View {
        Button { isEditing = true } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("\(mapping.consoleChannel)")
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Text(micName)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if needsAttention {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                BatteryStripPreview(mapping: mapping, length: length, showsActualName: showsActualName,
                                    showsCaption: false, expands: true)
            }
            .padding(6)
            .background(.quaternary.opacity(isEditing ? 0.9 : 0.45), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(needsAttention ? Color.orange.opacity(0.7) : Color.clear, lineWidth: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Input \(mapping.consoleChannel) follows \(micName). Click to change it.")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Input \(mapping.consoleChannel), \(mapping.baseName), from \(micName)\(needsAttention ? ", needs checking" : "")")
        .accessibilityHint("Opens the editor")
    }
}

/// What a console input shows, drawn like a small scribble strip, with the pack's battery.
/// While Relay is renaming it shows the name actually sent; otherwise a live preview.
private struct BatteryStripPreview: View {
    let mapping: ConsoleBatteryNameMapping
    let length: Int
    let showsActualName: Bool
    var showsCaption = true
    var expands = false

    var body: some View {
        if let receiver = ExternalDevicesStore.shared.device(withID: mapping.shureDeviceID), receiver.kind == .shureWireless {
            LiveBatteryStrip(service: ShureWirelessService.shared(for: receiver.id), mapping: mapping,
                             length: length, showsActualName: showsActualName, showsCaption: showsCaption,
                             expands: expands)
        } else {
            BatteryStrip(text: ConsoleBatteryNameFormat.compose(base: mapping.baseName, level: .none, maxLength: length),
                         level: .none, isPreview: !showsActualName, showsCaption: showsCaption, expands: expands)
        }
    }
}

private struct LiveBatteryStrip: View {
    @ObservedObject var service: ShureWirelessService
    let mapping: ConsoleBatteryNameMapping
    let length: Int
    let showsActualName: Bool
    let showsCaption: Bool
    let expands: Bool

    var body: some View {
        let level = ConsoleBatteryNameService.liveReading(service, channel: mapping.shureChannel).level
        let sent = showsActualName ? mapping.lastSentName : nil
        BatteryStrip(
            text: sent ?? ConsoleBatteryNameFormat.compose(base: mapping.baseName, level: level, maxLength: length),
            level: sent.flatMap { ConsoleBatteryNameFormat.level(inName: $0) } ?? level,
            isPreview: sent == nil,
            showsCaption: showsCaption,
            expands: expands
        )
    }
}

private struct BatteryStrip: View {
    let text: String
    let level: ConsoleBatteryLevel
    let isPreview: Bool
    let showsCaption: Bool
    var expands = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 0...100, or nil with no reading.
    private var percent: Int? {
        switch level {
        case .percent(let value): return value
        case .bars(let bars): return bars * 20
        case .none: return nil
        }
    }

    /// Nil with no reading: an empty battery would read as 0%.
    private var symbol: String? {
        guard let percent else { return nil }
        switch percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private var tint: Color {
        guard let percent else { return .gray }
        if percent >= 50 { return .green }
        if percent >= 25 { return .yellow }
        return .red
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .foregroundStyle(tint)
                        .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                }
                Text(text)
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .contentTransition(reduceMotion ? .identity : .numericText())
                    .lineLimit(1)
            }
            .frame(maxWidth: expands ? .infinity : nil, alignment: .leading)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.white.opacity(0.08)))
            .animation(.smooth(duration: 0.25), value: text)

            if showsCaption {
                Text(isPreview ? "preview" : "on the console")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .help(percent == nil
              ? "No battery reading: the pack is off, out of range, or the receiver isn\u{2019}t connected. The input keeps its plain name."
              : (isPreview ? "What this input will show." : "What this input shows on the console now."))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isPreview ? "Preview: \(text)" : "Console shows \(text)")
    }
}

private extension ConsoleBatteryAutoMapper.ShureChannel {
    var channelKey: String { "\(deviceID.uuidString)#\(channel)" }
}
