//
//  ShureChargersView.swift
//  Relay
//
//  The Shure Overview's chargers chip, the popover listing every bay, and the settings rows
//  for adding chargers.
//

import SwiftUI

/// What the chargers chip says.
struct ShureChargersSummary: Equatable {
    let text: String
    let systemImage: String
    let tone: ShureChargerBay.Tone

    init(configs: [ShureChargerConfig], states: [UUID: ShureChargerState]) {
        let watched = configs.compactMap { states[$0.id] }
        let offline = watched.filter { if case .offline = $0.connection { return true } else { return false } }.count
        let problems = watched.reduce(0) { $0 + $1.problemCount }
        let charging = watched.reduce(0) { $0 + $1.chargingCount }
        let full = watched.reduce(0) { $0 + $1.fullCount }

        if problems > 0 {
            text = problems == 1 ? "1 battery to check" : "\(problems) batteries to check"
            systemImage = "exclamationmark.triangle.fill"
            tone = .bad
        } else if offline > 0 {
            text = offline == 1 ? "Charger offline" : "\(offline) chargers offline"
            systemImage = "bolt.slash.fill"
            tone = .warning
        } else if charging > 0 {
            text = "\(charging) charging · \(full) full"
            systemImage = "battery.75percent"
            tone = .charging
        } else if full > 0 {
            text = "\(full) full"
            systemImage = "battery.100percent.bolt"
            tone = .good
        } else {
            text = "Chargers"
            systemImage = "battery.0percent"
            tone = .empty
        }
    }

    static func tint(_ tone: ShureChargerBay.Tone) -> Color {
        switch tone {
        case .good: return .green
        case .charging: return .blue
        case .warning: return .orange
        case .bad: return .red
        case .empty: return .gray
        }
    }
}

struct ShureChargersChip: View {
    let configs: [ShureChargerConfig]
    let font: Font
    @ObservedObject private var hub = ShureChargerHub.shared
    @State private var showDetails = false

    var body: some View {
        let summary = ShureChargersSummary(configs: configs, states: hub.states)
        let tint = ShureChargersSummary.tint(summary.tone)
        Button {
            showDetails = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: summary.systemImage)
                Text(summary.text)
                    .monospacedDigit()
            }
            .font(font.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(tint.opacity(0.12), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Battery chargers")
        .accessibilityLabel("Chargers, \(summary.text)")
        .popover(isPresented: $showDetails, arrowEdge: .bottom) {
            ShureChargersDetailView(configs: configs)
        }
    }
}

struct ShureChargersDetailView: View {
    let configs: [ShureChargerConfig]
    @ObservedObject private var hub = ShureChargerHub.shared

    private static var secondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    Text("Chargers")
                        .font(.headline)
                    PreviewBadgeView(fontSize: 9)
                }
                ForEach(configs) { config in
                    chargerView(config, state: hub.states[config.id])
                }
            }
            .padding(14)
        }
        .frame(width: 360)
        .frame(maxHeight: 480)
    }

    private func chargerView(_ config: ShureChargerConfig, state: ShureChargerState?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(config.name.isEmpty ? (state?.deviceName ?? config.host) : config.name)
                    .font(.callout.weight(.semibold))
                if let model = state?.model {
                    Text(model)
                        .font(.caption)
                        .foregroundStyle(Self.secondary)
                }
                Spacer()
                connectionLabel(state?.connection ?? .connecting)
            }
            if let state, !state.bays.isEmpty {
                ForEach(state.sortedBays) { bay in
                    bayRow(bay)
                }
            } else if case .connected = state?.connection {
                Text("Waiting for the charger to report its bays.")
                    .font(.caption)
                    .foregroundStyle(Self.secondary)
            }
        }
    }

    @ViewBuilder
    private func connectionLabel(_ connection: ShureChargerState.Connection) -> some View {
        switch connection {
        case .connected:
            EmptyView()
        case .connecting:
            Text("Connecting…")
                .font(.caption)
                .foregroundStyle(Self.secondary)
        case .offline(let reason):
            Text("Offline")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
                .help(reason)
        }
    }

    private func bayRow(_ bay: ShureChargerBay) -> some View {
        let summary = bay.summary
        let tint = ShureChargersSummary.tint(summary.tone)
        return HStack(spacing: 10) {
            Text("Bay \(bay.index)")
                .font(.caption)
                .foregroundStyle(Self.secondary)
                .frame(width: 44, alignment: .leading)
            Image(systemName: batteryIcon(bay))
                .foregroundStyle(tint)
                .frame(width: 22)
            Text(summary.text)
                .font(.callout.monospacedDigit())
                .foregroundStyle(summary.tone == .bad ? tint : .primary)
            Spacer(minLength: 4)
            if bay.hasBattery, let health = bay.healthPercent {
                Text("Health \(health)%")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(health < 70 ? Color.orange : Self.secondary)
                    .help(bay.cycleCount.map { "\($0) charge cycles" } ?? "Battery health")
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func batteryIcon(_ bay: ShureChargerBay) -> String {
        guard bay.hasBattery else { return "battery.0percent" }
        let percent = bay.isFull ? 100 : (bay.chargePercent ?? 0)
        let level: String
        switch percent {
        case 88...: level = "100"
        case 63..<88: level = "75"
        case 38..<63: level = "50"
        case 13..<38: level = "25"
        default: level = "0"
        }
        return bay.summary.tone == .charging ? "battery.\(level)percent.bolt" : "battery.\(level)percent"
    }
}

/// Settings rows for the chargers a tile shows.
struct ShureChargersSettingsSection: View {
    @Binding var chargers: [ShureChargerConfig]
    var onPersist: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Chargers")
                    .font(.headline)
                PreviewBadgeView(fontSize: 9)
            }
            ForEach($chargers) { $charger in
                HStack(spacing: 6) {
                    TextField("Name", text: $charger.name)
                        .frame(maxWidth: 140)
                    TextField("IP address", text: $charger.host)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.numbersAndPunctuation)
                        #endif
                    Button {
                        chargers.removeAll { $0.id == charger.id }
                        onPersist()
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove \(charger.name.isEmpty ? "charger" : charger.name)")
                }
                .textFieldStyle(.roundedBorder)
                .onSubmit(onPersist)
            }
            Button {
                chargers.append(ShureChargerConfig())
                onPersist()
            } label: {
                Label("Add charger", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            Text("Shure SBC220, SBC240 and SBC840 networked chargers. Relay connects on port 2202 while this tile is live. Preview: not yet tested with a real charger.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
