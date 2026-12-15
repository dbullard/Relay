//
//  DashboardCompanionSettingsView.swift
//  Relay
//
//  Settings › Companion: the Companion computers Relay can press buttons on.
//

import SwiftUI

struct DashboardCompanionSettingsView: View {
    @ObservedObject private var store = CompanionProfilesStore.shared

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

                Text("Press Bitfocus Companion buttons and set its custom variables from automations and Button tiles.")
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
                            Text("In Companion, open Settings › Protocols and turn on the HTTP remote control. Then add the address of the computer that runs Companion here.")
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

    private func isFailed(_ profile: CompanionProfile) -> Bool {
        guard profile.isEnabled, case .failed = checks[profile.id] else { return false }
        return true
    }

    private func statusColor(_ profile: CompanionProfile) -> Color {
        guard profile.isEnabled else { return .gray.opacity(0.35) }
        switch checks[profile.id] {
        case .checking: return .yellow
        case .passed: return .green
        case .failed: return .red
        case nil: return .gray.opacity(0.6)
        }
    }

    private func statusText(_ profile: CompanionProfile) -> String {
        guard profile.isEnabled else { return "Off" }
        switch checks[profile.id] {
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
            checks[profile.id] = .passed("Connected · \(devices.count) \(devices.count == 1 ? "device" : "devices")")
        case .failure(.notSupported):
            checks[profile.id] = .passed("Something answered, but it didn't list its devices. That needs Companion 4.3 or later.")
        case .failure(let error):
            checks[profile.id] = .failed(error.localizedDescription)
            print("[Companion] Test failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Add and edit

private struct CompanionProfileEditorSheet: View {
    let isNew: Bool
    let onCancel: () -> Void
    let onSave: (CompanionProfile) -> Void

    @State private var working: CompanionProfile

    init(isNew: Bool, initial: CompanionProfile, onCancel: @escaping () -> Void, onSave: @escaping (CompanionProfile) -> Void) {
        self.isNew = isNew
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

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(isNew ? "Add" : "Save") {
                    guard let endpoint else { return }
                    working.endpoint = endpoint
                    onSave(working)
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(endpoint == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 420)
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
