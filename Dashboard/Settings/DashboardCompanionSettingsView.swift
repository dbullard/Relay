//
//  DashboardCompanionSettingsView.swift
//  Relay
//
//  Settings › Companion: the Companion computers Relay can press buttons on, read values from
//  and watch the devices of.
//

import SwiftUI

struct DashboardCompanionSettingsView: View {
    @ObservedObject private var store = CompanionProfilesStore.shared
    @ObservedObject private var monitor = CompanionMonitor.shared

    @State private var editing: CompanionProfile?
    @State private var deleting: CompanionProfile?
    @State private var checks: [UUID: Check] = [:]

    private enum Check: Equatable {
        case checking
        case passed(String)
        case failed(String)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Companion")
                        .font(.title2.bold())
                    Text("Preview")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Text("Press Bitfocus Companion buttons and set its custom variables from automations and Button tiles. Use its values as Relay variables, and see when a device it controls stops working.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Connections")
                                .font(.headline)
                            Spacer()
                            Button {
                                editing = CompanionProfile(name: "", endpoint: CompanionEndpoint(host: ""))
                            } label: {
                                Label("Add Companion", systemImage: "plus")
                            }
                        }

                        if store.profiles.isEmpty {
                            Text("In Companion, open Settings › Protocols and turn on HTTP API. Then add the address of the computer that runs Companion here.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        ForEach(store.profiles) { profile in
                            if profile.id != store.profiles.first?.id { Divider() }
                            row(profile)
                        }
                    }
                    .padding(4)
                }

                Text("Anyone on your network can use Companion's remote control. Its admin password doesn't protect it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .sheet(item: $editing) { profile in
            CompanionProfileEditorSheet(
                isNew: !store.profiles.contains { $0.id == profile.id },
                initial: profile,
                onCancel: { editing = nil },
                onSave: { saved in
                    if let index = store.profiles.firstIndex(where: { $0.id == saved.id }) {
                        store.profiles[index] = saved
                    } else {
                        store.profiles.append(saved)
                    }
                    editing = nil
                    Task { await check(saved) }
                }
            )
        }
        .confirmationDialog(
            "Delete “\(deleting?.displayName ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { profile in
            Button("Delete", role: .destructive) {
                store.profiles.removeAll { $0.id == profile.id }
                checks[profile.id] = nil
            }
        } message: { _ in
            Text("Automations and buttons that use it will stop working until you choose another connection.")
        }
        .task {
            for profile in store.profiles where profile.isEnabled { await check(profile) }
        }
    }

    private func row(_ profile: CompanionProfile) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Circle()
                .fill(statusColor(profile))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(profile.displayName)
                    .lineLimit(1)
                Text(verbatim: "\(profile.endpoint.host):\(profile.endpoint.port)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(statusText(profile))
                    .font(.caption)
                    .foregroundStyle(isFailed(profile) ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
                if let values = valuesText(profile) {
                    Text(values)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button("Test") { Task { await check(profile) } }
                .disabled(!profile.isEnabled || checks[profile.id] == .checking)
            Button("Edit…") { editing = profile }
            Button {
                deleting = profile
            } label: {
                Image(systemName: "trash")
            }
            .help("Delete this connection")
            .accessibilityLabel("Delete \(profile.displayName)")
            Toggle("Use \(profile.displayName)", isOn: enabledBinding(profile))
                .labelsHidden()
                .toggleStyle(.switch)
        }
        .padding(.vertical, 4)
    }

    private func enabledBinding(_ profile: CompanionProfile) -> Binding<Bool> {
        Binding(
            get: { store.profiles.first { $0.id == profile.id }?.isEnabled ?? false },
            set: { isOn in
                guard let index = store.profiles.firstIndex(where: { $0.id == profile.id }) else { return }
                store.profiles[index].isEnabled = isOn
                let updated = store.profiles[index]
                if isOn { Task { await check(updated) } } else { checks[profile.id] = nil }
            }
        )
    }

    // MARK: Status

    /// What the last test said, unless the regular reading has said something newer.
    private func status(_ profile: CompanionProfile) -> Check? {
        let check = checks[profile.id]
        guard check != .checking, let reading = monitor.readings[profile.id] else { return check }
        switch reading.link {
        case .failed(let error): return .failed(error.readingDescription)
        case .connected:
            if let devices = reading.devices { return .passed(Self.connectedText(devices)) }
            if case .passed = check { return check }
            return .passed("Connected")
        }
    }

    private static func connectedText(_ devices: [CompanionDevice]) -> String {
        "Connected · \(devices.count) \(devices.count == 1 ? "device" : "devices")"
    }

    private func valuesText(_ profile: CompanionProfile) -> String? {
        guard profile.isEnabled, !profile.watchedValues.isEmpty else { return nil }
        let count = profile.watchedValues.count
        let missing = monitor.readings[profile.id]?.missing.count ?? 0
        return "Reading \(count) \(count == 1 ? "value" : "values")" + (missing > 0 ? " · \(missing) not found in Companion" : "")
    }

    private func isFailed(_ profile: CompanionProfile) -> Bool {
        guard profile.isEnabled, case .failed = status(profile) else { return false }
        return true
    }

    private func statusColor(_ profile: CompanionProfile) -> Color {
        guard profile.isEnabled else { return .gray.opacity(0.35) }
        switch status(profile) {
        case .checking: return .yellow
        case .passed: return .green
        case .failed: return .red
        case nil: return .gray.opacity(0.6)
        }
    }

    private func statusText(_ profile: CompanionProfile) -> String {
        guard profile.isEnabled else { return "Off" }
        switch status(profile) {
        case .checking: return "Testing…"
        case .passed(let text), .failed(let text): return text
        case nil: return "Not tested yet"
        }
    }

    /// Asks Companion for its devices, which presses nothing.
    private func check(_ profile: CompanionProfile) async {
        checks[profile.id] = .checking
        let result = await CompanionClient().devices(at: profile.endpoint)
        // Ignore the answer if the connection was edited, turned off or deleted meanwhile.
        guard let current = store.profiles.first(where: { $0.id == profile.id }),
              current.endpoint == profile.endpoint, current.isEnabled else { return }
        switch result {
        case .success(let devices):
            checks[profile.id] = .passed(Self.connectedText(devices))
        case .failure(.notSupported):
            checks[profile.id] = .passed("Something answered, but it didn't list its devices. That needs Companion 4.3 or later.")
        case .failure(let error):
            checks[profile.id] = .failed(error.readingDescription)
            print("[Companion] Test failed: \(error.readingDescription)")
        }
    }
}

// MARK: - Add and edit

private struct CompanionProfileEditorSheet: View {
    @ObservedObject private var monitor = CompanionMonitor.shared

    let isNew: Bool
    let initial: CompanionProfile
    let onCancel: () -> Void
    let onSave: (CompanionProfile) -> Void

    @State private var working: CompanionProfile
    @State private var newValue = ""
    @State private var newValueProblem: String?
    /// What Companion said about a value just added, before saving starts the regular reading.
    @State private var firstAnswers: [CompanionVariable: String] = [:]

    init(isNew: Bool, initial: CompanionProfile, onCancel: @escaping () -> Void, onSave: @escaping (CompanionProfile) -> Void) {
        self.isNew = isNew
        self.initial = initial
        self.onCancel = onCancel
        self.onSave = onSave
        _working = State(initialValue: initial)
    }

    /// The address as typed or pasted. A port in it wins over the Port field.
    private var endpoint: CompanionEndpoint? {
        guard var typed = CompanionEndpoint(userInput: working.endpoint.host) else { return nil }
        if typed.port == CompanionEndpoint.defaultPort { typed.port = min(max(working.endpoint.port, 1), 65535) }
        return typed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "Add Companion" : "Edit Companion")
                .font(.title3.bold())

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow {
                    Text("Name")
                    TextField("Name", text: $working.name, prompt: Text("Companion"))
                }
                GridRow {
                    Text("Address")
                    TextField("Address", text: $working.endpoint.host, prompt: Text("192.168.1.20 or name.local"))
                        .autocorrectionDisabled()
#if os(iOS)
                        .textInputAutocapitalization(.never)
#endif
                }
                GridRow {
                    Text("Port")
                    DeferredNumberField("Port", value: $working.endpoint.port, formatter: Self.portFormatter)
                        .frame(width: 100)
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)

            Text("Use the address of the computer that runs Companion. Its port is 8000 unless someone changed it.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Divider()
            valuesToRead

            // Only for the Companion that is being read now: a new address may have other devices.
            if working.isEnabled, endpoint == initial.endpoint, let reading = monitor.readings[working.id] {
                Divider()
                devices(reading)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    guard let endpoint else { return }
                    // Return also lands here: don't drop a value that was typed but not added.
                    guard newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || addValue() else { return }
                    working.endpoint = endpoint
                    onSave(working)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(endpoint == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 460)
    }

    // MARK: Values to read

    private var valuesToRead: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Values to read")
                .font(.headline)
            Text("Relay offers each one as a variable. In Companion, copy it from the Variables page.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if working.watchedValues.count > 4 {
                ScrollView { valueRows }
                    .frame(height: 200)
            } else {
                valueRows
            }

            HStack {
                TextField("Companion variable", text: $newValue, prompt: Text(verbatim: "$(atem:pgm1_input)"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
#if os(iOS)
                    .textInputAutocapitalization(.never)
#endif
                Button("Add Value") { _ = addValue() }
                    .disabled(newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if let newValueProblem {
                Label(newValueProblem, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: newValue) { newValueProblem = nil }
    }

    private var valueRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(working.watchedValues, id: \.self) { variable in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: variable.token)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: currentText(variable))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    if let name = relayName(variable) {
                        Text(verbatim: name)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                            .help("Use this in Relay")
                    }
                    Button {
                        working.watchedValues.removeAll { $0 == variable }
                        firstAnswers[variable] = nil
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .help("Stop reading this value")
                    .accessibilityLabel(Text(verbatim: "Stop reading \(variable.token)"))
                }
            }
        }
    }

    /// Adds what was typed and asks Companion for it once, so a wrong name shows right away.
    private func addValue() -> Bool {
        newValueProblem = working.addWatchedValue(newValue)
        guard newValueProblem == nil, let variable = working.watchedValues.last else { return false }
        newValue = ""
        if let endpoint, working.isEnabled {
            firstAnswers[variable] = "Reading…"
            Task {
                switch await CompanionClient().value(of: variable, at: endpoint) {
                case .success(let text): firstAnswers[variable] = Self.shown(text)
                case .failure(.variableNotFound): firstAnswers[variable] = Self.notFound
                case .failure(let error): firstAnswers[variable] = error.readingDescription
                }
            }
        }
        return true
    }

    private static let notFound = "Not found in Companion"

    private static func shown(_ text: String) -> String { text.isEmpty ? "Empty" : text }

    private func currentText(_ variable: CompanionVariable) -> String {
        if endpoint == initial.endpoint, let reading = monitor.readings[working.id] {
            if reading.missing.contains(variable) { return Self.notFound }
            if let value = reading.values[variable] {
                return Self.shown(value.displayValue) + (reading.link == .connected ? "" : " · not connected")
            }
        }
        return firstAnswers[variable] ?? "Not read yet"
    }

    /// The variable's name in Relay, once it has one.
    private func relayName(_ variable: CompanionVariable) -> String? {
        let key = SharedValueCatalog.companionKey(for: variable, profileID: working.id)
        return SharedValueStore.shared.snapshot.values.first { $0.binding == .system(key: key) }?.token
    }

    // MARK: Devices

    private func devices(_ reading: CompanionReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Devices")
                .font(.headline)
            if let devices = reading.devices, !devices.isEmpty {
                Text("When one stops working, Relay shows it in the toolbar. Turn off the ones you don't want to hear about.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if devices.count > 4 {
                    ScrollView { deviceRows(devices, isCurrent: reading.link == .connected) }
                        .frame(height: 160)
                } else {
                    deviceRows(devices, isCurrent: reading.link == .connected)
                }
            } else {
                Text(noDevicesText(reading))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func noDevicesText(_ reading: CompanionReading) -> String {
        if case .failed(let error) = reading.link { return error.readingDescription }
        return reading.listsDevices ? "Companion doesn't control any devices yet." : CompanionError.notSupported.localizedDescription
    }

    private func deviceRows(_ devices: [CompanionDevice], isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(devices.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }, id: \.id) { device in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: device.label)
                            .lineLimit(1)
                        Text(verbatim: isCurrent ? Self.statusText(device) : "Not known: Companion isn't answering")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Toggle(isOn: reportsProblems(device)) { Text(verbatim: "Show problems with \(device.label)") }
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .help("Show problems with this device")
                }
                .padding(.trailing, devices.count > 4 ? 12 : 0)
            }
        }
    }

    private static func statusText(_ device: CompanionDevice) -> String {
        guard device.enabled else { return "Turned off in Companion" }
        guard let health = ConnectionHealthCenter.companionDeviceHealth(device) else { return "No status" }
        return [health.state.label, health.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private func reportsProblems(_ device: CompanionDevice) -> Binding<Bool> {
        Binding(
            get: { !working.ignoredDeviceIDs.contains(device.id) },
            set: { isOn in
                working.ignoredDeviceIDs.removeAll { $0 == device.id }
                if !isOn { working.ignoredDeviceIDs.append(device.id) }
            }
        )
    }

    private static let portFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.usesGroupingSeparator = false
        formatter.minimum = 1
        formatter.maximum = 65535
        formatter.maximumFractionDigits = 0
        return formatter
    }()
}
