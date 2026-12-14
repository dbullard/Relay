import SwiftUI

// MARK: - Model

/// Settings for a "KLANG Cue" module: one button per in-ear mix that puts the mix on the
/// processor's cue output (KLANG:app's Engineer Cue), and a button that turns cue off.
struct KLANGCueModuleModel: Codable, Equatable {
    var deviceID: UUID?
    /// Mixes shown, ascending. Nil means every mix the processor has.
    var mixes: [Int]?
    /// Buttons per row; 0 fits as many as the tile's width allows.
    var columns: Int
    var showsOffButton: Bool
    /// Pressing the cued mix again turns cue off.
    var tapCuedMixToTurnOff: Bool
    /// Buttons also work outside Live Mode.
    var worksWhileEditing: Bool

    static let maxColumns = 8

    init(
        deviceID: UUID? = nil, mixes: [Int]? = nil, columns: Int = 0, showsOffButton: Bool = true,
        tapCuedMixToTurnOff: Bool = true, worksWhileEditing: Bool = false
    ) {
        self.deviceID = deviceID
        self.mixes = mixes
        self.columns = columns
        self.showsOffButton = showsOffButton
        self.tapCuedMixToTurnOff = tapCuedMixToTurnOff
        self.worksWhileEditing = worksWhileEditing
        clamp()
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, mixes, columns, showsOffButton, tapCuedMixToTurnOff, worksWhileEditing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try? c.decodeIfPresent(UUID.self, forKey: .deviceID)
        mixes = try? c.decodeIfPresent([Int].self, forKey: .mixes)
        columns = (try? c.decodeIfPresent(Int.self, forKey: .columns)) ?? 0
        showsOffButton = (try? c.decodeIfPresent(Bool.self, forKey: .showsOffButton)) ?? true
        tapCuedMixToTurnOff = (try? c.decodeIfPresent(Bool.self, forKey: .tapCuedMixToTurnOff)) ?? true
        worksWhileEditing = (try? c.decodeIfPresent(Bool.self, forKey: .worksWhileEditing)) ?? false
        clamp()
    }

    mutating func clamp() {
        columns = min(max(columns, 0), Self.maxColumns)
        if let picked = mixes {
            let cleaned = Array(Set(picked.filter { $0 >= 1 && $0 <= ConsoleMetersModuleModel.klangMaxMix })).sorted()
            mixes = cleaned
        }
    }

    static func isKLANG(_ device: ExternalDeviceConfig) -> Bool { device.kind == .klangProcessor }

    /// The processor this tile cues: the one picked, or the only one set up.
    func resolvedDeviceID(in devices: [ExternalDeviceConfig]) -> UUID? {
        let processors = devices.filter { Self.isKLANG($0) }
        if let deviceID { return processors.contains { $0.id == deviceID } ? deviceID : nil }
        return processors.count == 1 ? processors[0].id : nil
    }

    /// Mix numbers shown, given how many mixes the processor has (0 when not yet known).
    func shownMixes(mixCount: Int) -> [Int] {
        let count = mixCount > 0 ? mixCount : ConsoleMetersModuleModel.klangMaxMix
        if let mixes { return mixes.filter { $0 <= count } }
        return Array(1...count)
    }
}

// MARK: - Plugin

struct KLANGCueModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .klangCue(KLANGCueModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        AnyView(KLANGCueTileView(module: module, isLiveMode: isLiveMode))
    }
}

// MARK: - Tile

/// One button per mix; the mix Relay last cued is lit. Pressing a button sends Engineer Cue
/// through `KLANGProcessorHub.perform`, so Settings > Devices decides whether it's allowed.
struct KLANGCueTileView: View {
    @Binding var module: DashboardModuleModel
    let isLiveMode: Bool

    @ObservedObject private var devicesStore = ExternalDevicesStore.shared
    @ObservedObject private var hub = KLANGProcessorHub.shared
    @ObservedObject private var control = KLANGControlStore.shared
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering
    @State private var message: String?
    @State private var messageID = UUID()

    private var model: KLANGCueModuleModel {
        if case .klangCue(let m) = module.kind { return m }
        return KLANGCueModuleModel()
    }

    private var device: ExternalDeviceConfig? {
        guard let id = model.resolvedDeviceID(in: devicesStore.devices) else { return nil }
        return devicesStore.devices.first { $0.id == id }
    }

    var body: some View {
        Group {
            if let device {
                if device.isEnabled {
                    content(device: device)
                } else {
                    ModuleEmptyState("\(device.name) is turned off", systemImage: "power", hint: "Turn it on in Settings › External Devices.")
                }
            } else if model.deviceID != nil {
                ModuleEmptyState("Processor removed", systemImage: "exclamationmark.triangle", hint: "Choose another in this tile's settings.")
            } else {
                ModuleEmptyState("No processor chosen", systemImage: "headphones", hint: "Choose a KLANG processor in this tile's settings.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(device: ExternalDeviceConfig) -> some View {
        let model = model
        let snapshot = hub.snapshot(for: device.id)
        let state = snapshot?.state
        let isOnline = snapshot?.phase == .online
        let cued = hub.cuedMixes[device.id]
        let mixes = model.shownMixes(mixCount: state?.mixCount ?? 0)
        let blocked = blockedReason(device: device, isOnline: isOnline)

        VStack(alignment: .leading, spacing: 8) {
            // Redrawn every 2 s so a processor that goes quiet shows as such even when
            // nothing else on the tile changes.
            TimelineView(.periodic(from: .now, by: 2)) { context in
                header(device: device, health: snapshot.map {
                    ConnectionHealthCenter.klangEntry(id: device.id, name: device.name, phase: $0.phase, lastHeardAt: $0.lastHeardAt, now: context.date)
                }, cued: cued, state: state)
            }

            GeometryReader { proxy in
                let spacing: CGFloat = 6
                let layout = gridLayout(size: proxy.size, count: mixes.count, spacing: spacing)
                let grid = LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: layout.columns), spacing: spacing) {
                    ForEach(mixes, id: \.self) { mix in
                        mixButton(mix: mix, name: state?.mixes[mix]?.name ?? "", isCued: cued == mix, height: layout.rowHeight, device: device, disabled: blocked != nil)
                    }
                }
                // Too many mixes to fit even at the smallest buttons: scroll them rather than
                // drawing them over the Cue Off button and out of the tile.
                if layout.scrolls {
                    ScrollView(.vertical) { grid }
                        .scrollIndicators(.automatic)
                } else {
                    grid
                }
            }
            .clipped()

            if model.showsOffButton {
                Button {
                    send(.cue(mix: 0), device: device)
                } label: {
                    Label("Cue Off", systemImage: "speaker.slash")
                        .font(.callout.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 30)
                }
                .buttonStyle(.bordered)
                .disabled(blocked != nil)
            }

            if let line = message ?? blocked {
                Text(line)
                    .font(.caption)
                    .foregroundStyle(message != nil ? Color.yellow : Color.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(10)
    }

    private func header(device: ExternalDeviceConfig, health: ConnectionHealthEntry?, cued: Int?, state: KLANGProcessorState?) -> some View {
        let healthState = health?.state ?? .connecting
        return HStack(spacing: 6) {
            Circle()
                .fill(Self.dotColor(healthState))
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(device.name)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            if healthState == .online {
                Text(cueStatus(cued: cued, state: state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(health?.detail ?? healthState.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Self.dotColor(healthState))
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    static func dotColor(_ state: ConnectionHealthState) -> Color {
        switch state {
        case .online: return .green
        case .connecting, .stale: return .orange
        case .offline: return .red
        }
    }

    private func cueStatus(cued: Int?, state: KLANGProcessorState?) -> String {
        guard let cued else { return "Cue off" }
        let name = state?.mixes[cued]?.name ?? ""
        return "Cueing " + (name.isEmpty ? "Mix \(cued)" : name)
    }

    private func mixButton(mix: Int, name: String, isCued: Bool, height: CGFloat, device: ExternalDeviceConfig, disabled: Bool) -> some View {
        let label = name.isEmpty ? "Mix \(mix)" : name
        return Button {
            let turnOff = isCued && model.tapCuedMixToTurnOff
            send(.cue(mix: turnOff ? 0 : mix), device: device)
        } label: {
            VStack(spacing: 1) {
                Text(label)
                    .font(.callout.weight(isCued ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if !name.isEmpty {
                    Text("\(mix)")
                        .font(.caption2.monospacedDigit())
                        .opacity(0.7)
                }
            }
            .frame(maxWidth: .infinity, minHeight: height)
            .foregroundStyle(isCued ? Color.black : Color.primary)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isCued ? Color.yellow : Color.primary.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(isCued ? 0 : 0.12))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
        .accessibilityLabel(label)
        .accessibilityValue(isCued ? "Cued" : "")
        .accessibilityAddTraits(isCued ? .isSelected : [])
    }

    /// Why the buttons can't be pressed now, said so it can be fixed; nil when they can.
    private func blockedReason(device: ExternalDeviceConfig, isOnline: Bool) -> String? {
        if isLANSnapshotRendering { return nil }
        if !isLiveMode && !model.worksWhileEditing { return "Cue buttons work in Live Mode." }
        if let problem = KLANGProcessorHub.settingsProblem(.cue(mix: 0), device: device, control: control.settings(for: device.id)) {
            return problem.errorDescription
        }
        if !isOnline { return "Waiting for \(device.name) to answer." }
        return nil
    }

    private func columnCount(width: CGFloat, count: Int) -> Int {
        guard count > 0 else { return 1 }
        if model.columns > 0 { return min(model.columns, count) }
        return max(1, min(count, Int(width / 96)))
    }

    /// Columns and button height for the mix grid. With columns left on automatic, narrower
    /// buttons (down to about 60 pt) are used before the grid has to scroll, so a tile at its
    /// default size shows every mix.
    private func gridLayout(size: CGSize, count: Int, spacing: CGFloat) -> (columns: Int, rowHeight: CGFloat, scrolls: Bool) {
        let minRow: CGFloat = 28
        func rows(_ columns: Int) -> Int { max(1, Int(ceil(Double(count) / Double(max(columns, 1))))) }
        func needed(_ columns: Int) -> CGFloat {
            let r = rows(columns)
            return CGFloat(r) * minRow + spacing * CGFloat(r - 1)
        }
        var columns = columnCount(width: size.width, count: count)
        if model.columns == 0 {
            let widest = max(columns, min(count, Int(size.width / 60)))
            while columns < widest && needed(columns) > size.height { columns += 1 }
        }
        let r = rows(columns)
        let fitted = (size.height - spacing * CGFloat(r - 1)) / CGFloat(r)
        return (columns, min(max(minRow, fitted), 64), needed(columns) > size.height + 0.5)
    }

    private func send(_ command: KLANGCommand, device: ExternalDeviceConfig) {
        switch KLANGProcessorHub.shared.perform(command, deviceID: device.id, source: "Cue tile") {
        case .success:
            show(nil)
        case .failure(let refusal):
            show(refusal.localizedDescription)
        }
    }

    private func show(_ text: String?) {
        message = text
        guard text != nil else { return }
        let id = UUID()
        messageID = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(5))
            if messageID == id { message = nil }
        }
    }
}
