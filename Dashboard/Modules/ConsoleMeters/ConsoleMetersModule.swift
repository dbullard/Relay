import Combine
import SwiftUI

// MARK: - Model

/// Settings for a "Console Meters" module: which console, which input channels, and whether
/// to show channel names.
struct ConsoleMetersModuleModel: Codable, Equatable {
    var deviceID: UUID?
    var firstChannel: Int
    var channelCount: Int
    var showChannelNames: Bool

    static let maxChannel = X32MeterProtocol.inputChannelCount

    init(deviceID: UUID? = nil, firstChannel: Int = 1, channelCount: Int = 16, showChannelNames: Bool = true) {
        self.deviceID = deviceID
        self.firstChannel = firstChannel
        self.channelCount = channelCount
        self.showChannelNames = showChannelNames
        clamp()
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, firstChannel, channelCount, showChannelNames
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(UUID.self, forKey: .deviceID)
        firstChannel = try c.decodeIfPresent(Int.self, forKey: .firstChannel) ?? 1
        channelCount = try c.decodeIfPresent(Int.self, forKey: .channelCount) ?? 16
        showChannelNames = try c.decodeIfPresent(Bool.self, forKey: .showChannelNames) ?? true
        clamp()
    }

    /// Channel numbers shown, 1-based.
    var channels: ClosedRange<Int> { firstChannel...(firstChannel + channelCount - 1) }

    mutating func clamp() {
        firstChannel = min(max(1, firstChannel), Self.maxChannel)
        channelCount = min(max(1, channelCount), Self.maxChannel - firstChannel + 1)
    }

    /// The console this module reads: the one picked, or, when none is picked and exactly one
    /// X32/M32 is set up, that one. Nil when the pick is gone or there's nothing to default to.
    func resolvedDeviceID(in devices: [ExternalDeviceConfig]) -> UUID? {
        let consoles = devices.filter(Self.isSupportedConsole)
        if let deviceID { return consoles.contains { $0.id == deviceID } ? deviceID : nil }
        return consoles.count == 1 ? consoles[0].id : nil
    }

    /// Consoles that can feed this module: enabled or not, X32 and M32 only for now.
    static func isSupportedConsole(_ device: ExternalDeviceConfig) -> Bool {
        guard device.kind == .audioConsole,
              let id = device.consoleModelIdentifier,
              let model = AudioConsoleModel.from(identifier: id) else { return false }
        return model == .behringerX32 || model == .midasM32
    }
}

// MARK: - Plugin

struct ConsoleMetersModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .consoleMeters(ConsoleMetersModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>, tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>, isLiveMode: Bool
    ) -> AnyView {
        AnyView(ConsoleMetersTileView(module: module))
    }
}

// MARK: - Tile

struct ConsoleMetersTileView: View {
    @Binding var module: DashboardModuleModel

    @ObservedObject private var devicesStore = ExternalDevicesStore.shared
    /// False while this side of the flip container is hidden (Automation view showing).
    @Environment(\.prodLinkIsWorkEnabled) private var isWorkEnabled
    /// Offscreen thumbnail / LAN snapshot renders must not open a socket.
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering
    @State private var consumerID = UUID()

    private var model: ConsoleMetersModuleModel {
        if case .consoleMeters(let m) = module.kind { return m }
        return ConsoleMetersModuleModel()
    }

    private var device: ExternalDeviceConfig? {
        guard let id = model.resolvedDeviceID(in: devicesStore.devices) else { return nil }
        return devicesStore.devices.first { $0.id == id }
    }

    /// The console to read, when this tile should be reading one.
    private var registration: ConsoleMeterHub.Consumer? {
        guard isWorkEnabled, !isLANSnapshotRendering, let device, device.isEnabled else { return nil }
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else { return nil }
        return ConsoleMeterHub.Consumer(deviceID: device.id, host: host)
    }

    var body: some View {
        let model = model
        Group {
            if let device {
                let names = model.showChannelNames
                    ? ConsoleDeviceDataAdapter.syncedChannelNamesByChannel(deviceId: device.id)
                    : [:]
                if device.isEnabled {
                    ConsoleMeterBridgeView(
                        display: ConsoleMeterHub.shared.display(for: device.id),
                        consoleName: device.name,
                        host: device.host,
                        channels: model.channels,
                        channelNames: names
                    )
                } else {
                    placeholder("\(device.name) is turned off in Settings > Devices.", systemImage: "power")
                }
            } else if model.deviceID != nil {
                placeholder("This console was removed. Pick another X32 or M32 in the module settings.", systemImage: "exclamationmark.triangle")
            } else {
                placeholder("Pick an X32 or M32 console in the module settings.", systemImage: "slider.vertical.3")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: registration, initial: true) { _, newValue in
            if let newValue {
                ConsoleMeterHub.shared.register(consumerID, deviceID: newValue.deviceID, host: newValue.host)
            } else {
                ConsoleMeterHub.shared.unregister(consumerID)
            }
        }
        .onDisappear {
            ConsoleMeterHub.shared.unregister(consumerID)
        }
    }

    private func placeholder(_ text: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding()
    }
}

// MARK: - Bridge

/// A row of vertical input meters drawn in one Canvas. It observes only `display`, so it
/// redraws when a visible level or the status changes, and not otherwise.
struct ConsoleMeterBridgeView: View {
    let display: ConsoleMeterDisplay
    let consoleName: String
    let host: String
    let channels: ClosedRange<Int>
    let channelNames: [Int: String]

    /// Top and bottom of the scale, in dBFS.
    static let topDB: Float = 0
    static let bottomDB: Float = -60

    var body: some View {
        let levels = display.levelsDB
        let peaks = display.peaksDB
        let status = display.status
        VStack(spacing: 4) {
            Canvas { context, size in
                draw(in: &context, size: size, levels: levels, peaks: peaks, dimmed: status != .live)
            }
            .overlay {
                if let message = statusMessage(status) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(8)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding()
                }
            }
        }
        .padding(6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(consoleName) input meters, channels \(channels.lowerBound) to \(channels.upperBound)")
        .accessibilityValue(accessibilityValue(levels: levels, status: status))
    }

    private func statusMessage(_ status: ConsoleMeterDisplay.Status) -> String? {
        switch status {
        case .live: return nil
        case .connecting: return "Connecting to \(consoleName)…"
        case .stale: return "Meters stopped. Check \(consoleName) is on and reachable at \(host)."
        case .noData: return "No meter data from \(consoleName) at \(host)."
        case .failed(let reason): return reason
        }
    }

    private func accessibilityValue(levels: [Float], status: ConsoleMeterDisplay.Status) -> String {
        if let message = statusMessage(status) { return message }
        var loudest: (channel: Int, db: Float)?
        for channel in channels where channel - 1 < levels.count {
            let db = levels[channel - 1]
            if db > ConsoleMeterDisplay.floorDB, db > (loudest?.db ?? -.infinity) { loudest = (channel, db) }
        }
        guard let loudest else { return "No signal" }
        let name = channelNames[loudest.channel].map { " \($0)" } ?? ""
        return "Loudest: channel \(loudest.channel)\(name) at \(Int(loudest.db.rounded())) dB full scale"
    }

    private func fraction(_ db: Float) -> CGFloat {
        CGFloat((min(Self.topDB, max(Self.bottomDB, db)) - Self.bottomDB) / (Self.topDB - Self.bottomDB))
    }

    private static func color(for db: Float) -> Color {
        if db >= -3 { return .red }
        if db >= -12 { return .yellow }
        return .green
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, levels: [Float], peaks: [Float], dimmed: Bool) {
        let count = channels.count
        guard count > 0, size.width > 0, size.height > 0 else { return }
        let labelHeight: CGFloat = 14
        let meterHeight = max(1, size.height - labelHeight - 2)
        let slot = size.width / CGFloat(count)
        let gap = min(4, slot * 0.2)
        let barWidth = max(1, slot - gap)

        for (index, channel) in channels.enumerated() {
            let x = CGFloat(index) * slot + gap / 2
            let track = CGRect(x: x, y: 0, width: barWidth, height: meterHeight)
            context.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(.primary.opacity(0.08)))

            let level = channel - 1 < levels.count ? levels[channel - 1] : ConsoleMeterDisplay.floorDB
            let height = meterHeight * fraction(level)
            if height > 0 {
                let bar = CGRect(x: x, y: meterHeight - height, width: barWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 2),
                             with: .color(Self.color(for: level).opacity(dimmed ? 0.35 : 0.9)))
            }

            let peak = channel - 1 < peaks.count ? peaks[channel - 1] : ConsoleMeterDisplay.floorDB
            if peak > Self.bottomDB {
                let y = meterHeight * (1 - fraction(peak))
                context.fill(Path(CGRect(x: x, y: max(0, y - 1), width: barWidth, height: 2)),
                             with: .color(Self.color(for: peak)))
            }

            if let name = channelNames[channel], !name.isEmpty, barWidth >= 10 {
                var nameContext = context
                nameContext.translateBy(x: x + barWidth / 2, y: meterHeight - 4)
                nameContext.rotate(by: .degrees(-90))
                nameContext.draw(
                    Text(name).font(.system(size: min(11, barWidth * 0.7), weight: .medium)).foregroundStyle(.primary.opacity(0.85)),
                    at: .zero, anchor: .leading
                )
            }

            context.draw(
                Text("\(channel)").font(.system(size: min(10, max(7, slot * 0.45))).monospacedDigit()).foregroundStyle(.secondary),
                at: CGPoint(x: x + barWidth / 2, y: meterHeight + 2 + labelHeight / 2),
                anchor: .center
            )
        }
    }
}
