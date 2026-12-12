import SwiftUI

// Pieces of the Console Meters module settings. The tile edit view lays them out in its
// sections (`moduleSettings_consoleMeters`).

/// One line saying whether meters are arriving from the console.
struct ConsoleMeterStatusLine: View {
    let device: ExternalDeviceConfig
    let display: ConsoleMeterDisplay

    var body: some View {
        let (color, text) = describe(display.status)
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private func describe(_ status: ConsoleMeterDisplay.Status) -> (Color, String) {
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard device.isEnabled else { return (.secondary, "Turned off in Settings › External Devices") }
        guard !host.isEmpty else { return (.orange, "No address set in Settings › External Devices") }
        guard ConsoleMeterHub.shared.runningDeviceIDs.contains(device.id) else {
            return (.secondary, "Meters start when the module is on screen · \(host)")
        }
        switch status {
        case .live: return (.green, "Meters live · \(host)")
        case .connecting: return (.secondary, "Connecting to \(host)…")
        case .stale: return (.orange, "Meters stopped · \(host)")
        case .noData: return (.orange, "No meters from \(host)")
        case .failed(let reason): return (.red, reason)
        }
    }
}

/// Bank buttons, a typed range, and a list to tick channels one by one.
struct ConsoleMeterChannelsEditor: View {
    let model: ConsoleMetersModuleModel
    /// Highest channel the console has.
    let maxChannel: Int
    /// Channels worth listing and offering banks for.
    let listedCount: Int
    let names: [Int: String]
    let onChange: (ConsoleMetersModuleModel) -> Void

    @State private var search = ""

    static let bankSize = 8
    /// Banks shown as buttons; the rest go in a menu.
    static let visibleBanks = 4

    private var shown: [Int] {
        var limited = model
        limited.clamp(maxChannel: maxChannel)
        return limited.channels
    }

    private var banks: [ClosedRange<Int>] {
        stride(from: 1, through: max(1, listedCount), by: Self.bankSize).map { first in
            first...min(first + Self.bankSize - 1, listedCount)
        }
    }

    var body: some View {
        let shown = shown
        VStack(alignment: .leading, spacing: 10) {
            bankButtons(shown: shown)
            rangeFields(shown: shown)
            channelList(shown: shown)
        }
    }

    // MARK: Banks

    private func bankButtons(shown: [Int]) -> some View {
        let banks = banks
        let current: ClosedRange<Int>? = model.pickedChannels == nil ? shown.first.flatMap { first in shown.last.map { first...$0 } } : nil
        return HStack(spacing: 6) {
            ForEach(banks.prefix(Self.visibleBanks), id: \.lowerBound) { bank in
                Button {
                    setRange(bank.lowerBound, bank.upperBound)
                } label: {
                    Text("\(bank.lowerBound)–\(bank.upperBound)")
                        .font(.caption)
                        .monospacedDigit()
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(
                            Capsule().fill(bank == current ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Channels \(bank.lowerBound) to \(bank.upperBound)")
                .accessibilityAddTraits(bank == current ? .isSelected : [])
            }
            if banks.count > Self.visibleBanks {
                Menu {
                    ForEach(banks.dropFirst(Self.visibleBanks), id: \.lowerBound) { bank in
                        Button("\(bank.lowerBound)–\(bank.upperBound)") { setRange(bank.lowerBound, bank.upperBound) }
                    }
                } label: {
                    Text("More")
                        .font(.caption)
                }
                .fixedSize()
            }
        }
    }

    // MARK: Range

    private func rangeFields(shown: [Int]) -> some View {
        let first = shown.first ?? 1
        let last = shown.last ?? first
        return HStack(spacing: 6) {
            Text("From")
            TextField("First", value: Binding(get: { first }, set: { setRange($0, max($0, last)) }), format: .number)
                .multilineTextAlignment(.center)
                .frame(width: 52)
                .accessibilityLabel("First channel")
            Text("to")
            TextField("Last", value: Binding(get: { last }, set: { setRange(min(first, $0), $0) }), format: .number)
                .multilineTextAlignment(.center)
                .frame(width: 52)
                .accessibilityLabel("Last channel")
            if model.pickedChannels != nil {
                Text("Picked")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Channels picked one by one. Typing a range or choosing a bank replaces them.")
            }
        }
        .textFieldStyle(.roundedBorder)
        .monospacedDigit()
    }

    // MARK: List

    private func channelList(shown: [Int]) -> some View {
        let picked = Set(shown)
        let isFull = shown.count >= ConsoleMetersModuleModel.maxChannelCount
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        let listed = (1...max(1, listedCount)).filter { channel in
            query.isEmpty
                || "\(channel)".hasPrefix(query)
                || (names[channel]?.lowercased().contains(query) ?? false)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Search names", text: $search)
                    .textFieldStyle(.roundedBorder)
                Text("\(shown.count) shown")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(listed, id: \.self) { channel in
                        let isOn = picked.contains(channel)
                        Button {
                            var updated = model
                            updated.toggle(channel: channel, maxChannel: maxChannel)
                            onChange(updated)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isOn ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
                                Text("\(channel)")
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, alignment: .leading)
                                Text(names[channel] ?? "")
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .font(.callout)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 26)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isOn ? shown.count == 1 : isFull)
                        .accessibilityLabel(names[channel].map { "Channel \(channel), \($0)" } ?? "Channel \(channel)")
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                    }
                }
            }
            .frame(height: 200)
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12))
            )
            if isFull {
                Text("Showing the most a module can: \(ConsoleMetersModuleModel.maxChannelCount).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func setRange(_ first: Int, _ last: Int) {
        var updated = model
        updated.setRange(first, last, maxChannel: maxChannel)
        onChange(updated)
    }
}
