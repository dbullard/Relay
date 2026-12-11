import Combine
import SwiftUI

// MARK: - Model

/// Settings for a "Console Meters" module: which console, which input channels, and how to
/// draw them.
struct ConsoleMetersModuleModel: Codable, Equatable {
    /// How the tile draws its meters.
    enum Style: String, Codable, CaseIterable {
        /// Bridge for wide tiles, rows for tall ones.
        case automatic
        /// Vertical meters side by side, like the console.
        case bridge
        /// One horizontal meter per row, with the full name.
        case rows

        var title: String {
            switch self {
            case .automatic: return "Automatic"
            case .bridge: return "Bridge"
            case .rows: return "Rows"
            }
        }
    }

    var deviceID: UUID?
    /// The range shown when `pickedChannels` is nil.
    var firstChannel: Int
    var channelCount: Int
    /// Channels picked one by one, ascending. Nil means the range. A pick that turns out to
    /// be a plain range is stored as the range.
    var pickedChannels: [Int]?
    var showChannelNames: Bool
    var style: Style
    /// dB number at the end of each row (rows only).
    var showDBValues: Bool
    var showPeakHold: Bool
    /// Compressor gain reduction and gate state per channel (DiGiCo only).
    var showDynamics: Bool

    /// Most meters one tile shows.
    static let maxChannelCount = 32
    /// Highest channel any supported console has (DiGiCo); X32/M32 stop at 32.
    static let maxChannel = digicoMaxChannel
    /// Highest DiGiCo input channel Relay asks for meters on.
    nonisolated static let digicoMaxChannel = 256

    init(
        deviceID: UUID? = nil, firstChannel: Int = 1, channelCount: Int = 16, pickedChannels: [Int]? = nil,
        showChannelNames: Bool = true, style: Style = .automatic, showDBValues: Bool = true, showPeakHold: Bool = true,
        showDynamics: Bool = true
    ) {
        self.deviceID = deviceID
        self.firstChannel = firstChannel
        self.channelCount = channelCount
        self.pickedChannels = pickedChannels
        self.showChannelNames = showChannelNames
        self.style = style
        self.showDBValues = showDBValues
        self.showPeakHold = showPeakHold
        self.showDynamics = showDynamics
        clamp()
    }

    private enum CodingKeys: String, CodingKey {
        case deviceID, firstChannel, channelCount, pickedChannels, showChannelNames, style, showDBValues, showPeakHold
        case showDynamics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        deviceID = try c.decodeIfPresent(UUID.self, forKey: .deviceID)
        firstChannel = try c.decodeIfPresent(Int.self, forKey: .firstChannel) ?? 1
        channelCount = try c.decodeIfPresent(Int.self, forKey: .channelCount) ?? 16
        pickedChannels = try c.decodeIfPresent([Int].self, forKey: .pickedChannels)
        showChannelNames = try c.decodeIfPresent(Bool.self, forKey: .showChannelNames) ?? true
        style = (try? c.decodeIfPresent(Style.self, forKey: .style)) ?? .automatic
        showDBValues = try c.decodeIfPresent(Bool.self, forKey: .showDBValues) ?? true
        showPeakHold = try c.decodeIfPresent(Bool.self, forKey: .showPeakHold) ?? true
        showDynamics = try c.decodeIfPresent(Bool.self, forKey: .showDynamics) ?? true
        clamp()
    }

    /// Channel numbers shown, 1-based and ascending.
    var channels: [Int] { pickedChannels ?? Array(firstChannel...(firstChannel + channelCount - 1)) }

    /// Keep the channels inside 1...`maxChannel` and at most `maxChannelCount` of them.
    mutating func clamp(maxChannel: Int = ConsoleMetersModuleModel.maxChannel) {
        let maxChannel = max(1, maxChannel)
        firstChannel = min(max(1, firstChannel), maxChannel)
        channelCount = min(max(1, channelCount), Self.maxChannelCount, maxChannel - firstChannel + 1)
        guard let picked = pickedChannels else { return }
        let kept = Array(Set(picked.filter { (1...maxChannel).contains($0) }).sorted().prefix(Self.maxChannelCount))
        guard let first = kept.first, let last = kept.last else {
            pickedChannels = nil
            return
        }
        if last - first + 1 == kept.count {
            // A plain range: store it as one, so the range fields and banks show it.
            firstChannel = first
            channelCount = kept.count
            pickedChannels = nil
        } else {
            pickedChannels = kept
        }
    }

    /// Show `first` through `last` (either order), cut to the console and to `maxChannelCount`.
    mutating func setRange(_ first: Int, _ last: Int, maxChannel: Int) {
        firstChannel = min(first, last)
        channelCount = abs(last - first) + 1
        pickedChannels = nil
        clamp(maxChannel: maxChannel)
    }

    /// Adds or removes one channel. The last channel can't be removed, and nothing is added
    /// past `maxChannelCount`.
    mutating func toggle(channel: Int, maxChannel: Int) {
        var limited = self
        limited.clamp(maxChannel: maxChannel)
        var shown = limited.channels
        if let index = shown.firstIndex(of: channel) {
            guard shown.count > 1 else { return }
            shown.remove(at: index)
        } else {
            guard shown.count < Self.maxChannelCount else { return }
            shown.append(channel)
        }
        pickedChannels = shown
        clamp(maxChannel: maxChannel)
    }

    /// The channels shown on `device`, cut to the channels it has.
    func channels(on device: ExternalDeviceConfig) -> [Int] {
        var limited = self
        limited.clamp(maxChannel: Self.maxChannel(for: device))
        return limited.channels
    }

    /// "Ch 5", "Ch 1–12" or "6 channels" ("Mix 5", "Mix 1–12" or "6 mixes" on a KLANG processor).
    static func summary(of channels: [Int], mixes: Bool = false) -> String {
        guard let first = channels.first, let last = channels.last else { return "" }
        let prefix = mixes ? "Mix" : "Ch"
        if channels.count == 1 { return "\(prefix) \(first)" }
        if last - first + 1 == channels.count { return "\(prefix) \(first)–\(last)" }
        return "\(channels.count) \(mixes ? "mixes" : "channels")"
    }

    /// The console this module reads: the one picked, or, when none is picked and exactly one
    /// X32/M32 is set up, that one. Nil when the pick is gone or there's nothing to default to.
    func resolvedDeviceID(in devices: [ExternalDeviceConfig]) -> UUID? {
        let consoles = devices.filter(Self.isSupportedConsole)
        if let deviceID { return consoles.contains { $0.id == deviceID } ? deviceID : nil }
        return consoles.count == 1 ? consoles[0].id : nil
    }

    /// Consoles that can feed this module, enabled or not: X32, M32, DiGiCo, WING, and KLANG
    /// processors (one meter per in-ear mix).
    static func isSupportedConsole(_ device: ExternalDeviceConfig) -> Bool {
        if isKLANG(device) { return true }
        guard let model = consoleModel(of: device) else { return false }
        return model == .behringerX32 || model == .midasM32 || model == .digico || model == .behringerWing
    }

    static func isDiGiCo(_ device: ExternalDeviceConfig) -> Bool {
        consoleModel(of: device) == .digico
    }

    static func isWing(_ device: ExternalDeviceConfig) -> Bool {
        consoleModel(of: device) == .behringerWing
    }

    /// On a KLANG processor the module's "channels" are its mixes.
    static func isKLANG(_ device: ExternalDeviceConfig) -> Bool {
        device.kind == .klangProcessor
    }

    /// Most mixes a KLANG processor has (KLANG:fabrik).
    static let klangMaxMix = 16

    /// Whether Relay can read compressor and gate activity from `device`: every supported console
    /// except a KLANG processor, which has no compressors or gates.
    static func readsDynamics(from device: ExternalDeviceConfig) -> Bool {
        isSupportedConsole(device) && !isKLANG(device)
    }

    /// Whether this module shows compressor and gate activity for `device`.
    func showsDynamics(on device: ExternalDeviceConfig) -> Bool {
        showDynamics && Self.readsDynamics(from: device)
    }

    /// Highest input channel the console has (on a KLANG processor, its highest mix).
    static func maxChannel(for device: ExternalDeviceConfig) -> Int {
        if isKLANG(device) { return klangMixCount(for: device) ?? klangMaxMix }
        if isDiGiCo(device) { return digicoMaxChannel }
        return isWing(device) ? WingMeterProtocol.channelCount : X32MeterProtocol.inputChannelCount
    }

    /// Channels worth listing for `device`: all 32 on an X32/M32, all 40 on a WING; on a DiGiCo, up to the
    /// highest channel its last sync named (all 256 when it has never synced).
    static func listedChannelCount(for device: ExternalDeviceConfig) -> Int {
        if isKLANG(device) { return klangMixCount(for: device) ?? 12 }
        guard isDiGiCo(device) else { return maxChannel(for: device) }
        let highest = device.digicoInputChannels.map(\.channel).max() ?? digicoMaxChannel
        return min(digicoMaxChannel, max(1, highest))
    }

    /// How many mixes the KLANG processor said it has, or nil before Relay has heard from it.
    static func klangMixCount(for device: ExternalDeviceConfig) -> Int? {
        let count = KLANGProcessorHub.shared.snapshot(for: device.id)?.state.mixCount ?? 0
        return count > 0 ? min(klangMaxMix, count) : nil
    }

    /// Where to read `device`'s meters, or nil when it has no address.
    static func meterEndpoint(for device: ExternalDeviceConfig) -> ConsoleMeterEndpoint? {
        let host = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, isSupportedConsole(device) else { return nil }
        if isKLANG(device) { return .klang(host: host) }
        if isDiGiCo(device) {
            return .digico(
                host: host,
                port: device.port > 0 ? device.port : 9000,
                replyPort: device.digicoReceivePort.flatMap { $0 > 0 ? $0 : nil } ?? 8000
            )
        }
        return isWing(device) ? .wing(host: host) : .x32(host: host)
    }

    /// Channel names from the console's last sync.
    static func channelNames(for device: ExternalDeviceConfig) -> [Int: String] {
        if isKLANG(device) {
            let mixes = KLANGProcessorHub.shared.snapshot(for: device.id)?.state.mixes ?? [:]
            return mixes.compactMapValues { $0.name.isEmpty ? nil : $0.name }
        }
        if isDiGiCo(device) {
            return Dictionary(
                device.digicoInputChannels.map { ($0.channel, $0.name) },
                uniquingKeysWith: { first, _ in first }
            )
        }
        return ConsoleDeviceDataAdapter.syncedChannelNamesByChannel(deviceId: device.id)
    }

    private static func consoleModel(of device: ExternalDeviceConfig) -> AudioConsoleModel? {
        guard device.kind == .audioConsole, let id = device.consoleModelIdentifier else { return nil }
        return AudioConsoleModel.from(identifier: id)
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
        guard isWorkEnabled, !isLANSnapshotRendering, let device, device.isEnabled,
              let endpoint = ConsoleMetersModuleModel.meterEndpoint(for: device) else { return nil }
        return ConsoleMeterHub.Consumer(
            deviceID: device.id, endpoint: endpoint, channels: model.channels(on: device),
            showsDynamics: model.showsDynamics(on: device)
        )
    }

    var body: some View {
        let model = model
        Group {
            if let device {
                let names = model.showChannelNames ? ConsoleMetersModuleModel.channelNames(for: device) : [:]
                if device.isEnabled {
                    ConsoleMeterBridgeView(
                        display: ConsoleMeterHub.shared.display(for: device.id),
                        consoleName: device.name,
                        host: device.host,
                        channels: model.channels(on: device),
                        channelNames: names,
                        isMixes: ConsoleMetersModuleModel.isKLANG(device),
                        style: model.style,
                        showDBValues: model.showDBValues,
                        showPeakHold: model.showPeakHold,
                        showDynamics: model.showsDynamics(on: device)
                    )
                } else {
                    placeholder("\(device.name) is turned off in Settings › External Devices.", systemImage: "power")
                }
            } else if model.deviceID != nil {
                placeholder("This console was removed. Pick another console in the module settings.", systemImage: "exclamationmark.triangle")
            } else {
                placeholder("Pick an X32, M32, DiGiCo or KLANG processor in the module settings.", systemImage: "slider.vertical.3")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: registration, initial: true) { _, newValue in
            if let newValue {
                ConsoleMeterHub.shared.register(consumerID, newValue)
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

/// A console's input meters: a header with the console's status, then either vertical
/// meters side by side ("bridge") or one horizontal meter per row ("rows").
///
/// This view reads only `display.status`. The meter canvases read the levels, so at meter
/// rate only they redraw; names, numbers and layout don't.
struct ConsoleMeterBridgeView: View {
    let display: ConsoleMeterDisplay
    let consoleName: String
    let host: String
    let channels: [Int]
    let channelNames: [Int: String]
    /// The meters are a KLANG processor's mixes rather than console inputs.
    var isMixes = false
    var style: ConsoleMetersModuleModel.Style = .automatic
    var showDBValues = true
    var showPeakHold = true
    /// Compressor gain reduction and gate state beside each meter.
    var showDynamics = false

    /// Top and bottom of the scale, in dBFS.
    static let topDB: Float = 0
    static let bottomDB: Float = -60
    /// Scale marks, in dBFS.
    static let ticksDB: [Float] = [0, -6, -12, -24, -40, -60]
    /// Colour changes, in dBFS.
    static let yellowFromDB: Float = -12
    static let redFromDB: Float = -3
    /// The clip light comes on when the peak reaches this.
    static let clipDB: Float = -0.5

    static let bridgeScaleWidth: CGFloat = 24
    static let rowsScaleHeight: CGFloat = 12
    /// Gain reduction drawn as a full meter, in dB (the console's own GR meter stops at 18).
    static let gainReductionFullScaleDB: Float = 18

    var body: some View {
        let status = display.status
        VStack(alignment: .leading, spacing: 6) {
            header(status: status)
            GeometryReader { geometry in
                let size = geometry.size
                switch Self.resolvedStyle(style, size: size, count: channels.count) {
                case .rows:
                    rows(size: size)
                case .bridge, .automatic:
                    bridge(size: size)
                }
            }
            .opacity(status == .live ? 1 : 0.45)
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
        .padding(8)
    }

    /// Bridge or rows for `style` in a meter area of `size`. Automatic picks rows when the
    /// area is about as tall as it is wide (or taller) and each row gets room for its name,
    /// and the bridge otherwise, unless bridge meters would be thinner than a row would be.
    static func resolvedStyle(_ style: ConsoleMetersModuleModel.Style, size: CGSize, count: Int) -> ConsoleMetersModuleModel.Style {
        guard style == .automatic else { return style }
        let count = CGFloat(max(1, count))
        let rowHeight = (size.height - rowsScaleHeight) / count
        let slotWidth = (size.width - bridgeScaleWidth) / count
        if size.width <= size.height * 1.3, rowHeight >= 16 { return .rows }
        if slotWidth >= 14 { return .bridge }
        return rowHeight >= 12 ? .rows : .bridge
    }

    // MARK: Header

    private func header(status: ConsoleMeterDisplay.Status) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusColor(status))
                .frame(width: 7, height: 7)
            Text(consoleName)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
            Spacer(minLength: 4)
            Text(ConsoleMetersModuleModel.summary(of: channels, mixes: isMixes))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .accessibilityHidden(true)
    }

    private func statusColor(_ status: ConsoleMeterDisplay.Status) -> Color {
        switch status {
        case .live: return .green
        case .connecting: return .secondary
        case .stale, .noData: return .orange
        case .failed: return .red
        }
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

    private var hasNames: Bool {
        channels.contains { !(channelNames[$0] ?? "").isEmpty }
    }

    private var accessibilityLabel: String {
        "\(consoleName) \(isMixes ? "mix" : "input") meters, \(ConsoleMetersModuleModel.summary(of: channels, mixes: isMixes))"
    }

    // MARK: Bridge layout

    private func bridge(size: CGSize) -> some View {
        let count = CGFloat(max(1, channels.count))
        let slot = max(1, (size.width - Self.bridgeScaleWidth) / count)
        let showNames = hasNames && slot >= 14
        let nameHeight: CGFloat = showNames ? 14 : 0
        let numberHeight: CGFloat = 12
        let meterHeight = max(1, size.height - nameHeight - numberHeight - 4)
        let labelSize = min(11, max(8, slot * 0.5))

        return VStack(spacing: 2) {
            ConsoleBridgeMeters(
                display: display, channels: channels, showPeakHold: showPeakHold, showDynamics: showDynamics,
                accessibilityLabel: accessibilityLabel, channelNames: channelNames
            )
            .frame(height: meterHeight)
            if showNames {
                labelRow(slot: slot, height: nameHeight) { channel in
                    Text(channelNames[channel] ?? "")
                        .font(.system(size: labelSize, weight: .medium))
                        .foregroundStyle(.primary)
                }
            }
            labelRow(slot: slot, height: numberHeight) { channel in
                Text("\(channel)")
                    .font(.system(size: min(10, labelSize)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func labelRow<Label: View>(slot: CGFloat, height: CGFloat, @ViewBuilder label: @escaping (Int) -> Label) -> some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.bridgeScaleWidth)
            ForEach(channels, id: \.self) { channel in
                label(channel)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 1)
                    .frame(width: slot, height: height)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    // MARK: Rows layout

    private func rows(size: CGSize) -> some View {
        let count = CGFloat(max(1, channels.count))
        let rowHeight = max(1, (size.height - Self.rowsScaleHeight) / count)
        let fontSize = min(15, max(9, rowHeight * 0.55))
        let showNames = hasNames
        let nameWidth = min(150, max(56, size.width * 0.3))

        return HStack(spacing: 6) {
            VStack(spacing: 0) {
                ForEach(channels, id: \.self) { channel in
                    Text("\(channel)")
                        .font(.system(size: max(9, fontSize - 2)))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(height: rowHeight)
                }
                Spacer(minLength: Self.rowsScaleHeight)
            }
            .frame(minWidth: 18, alignment: .trailing)
            if showNames {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(channels, id: \.self) { channel in
                        Text(channelNames[channel] ?? "")
                            .font(.system(size: fontSize, weight: .medium))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: rowHeight)
                    }
                    Spacer(minLength: Self.rowsScaleHeight)
                }
                .frame(width: nameWidth)
            }
            ConsoleRowMeters(
                display: display, channels: channels, showPeakHold: showPeakHold,
                showDBValues: showDBValues, showDynamics: showDynamics, valueFontSize: min(12, fontSize),
                accessibilityLabel: accessibilityLabel, channelNames: channelNames
            )
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Meter drawing

/// Shared pieces of the two meter canvases.
enum ConsoleMeterDrawing {
    static func fraction(_ db: Float) -> CGFloat {
        let top = ConsoleMeterBridgeView.topDB, bottom = ConsoleMeterBridgeView.bottomDB
        return CGFloat((min(top, max(bottom, db)) - bottom) / (top - bottom))
    }

    static func color(for db: Float) -> Color {
        if db >= ConsoleMeterBridgeView.redFromDB { return .red }
        if db >= ConsoleMeterBridgeView.yellowFromDB { return .yellow }
        return .green
    }

    static func level(_ values: [Float], _ channel: Int) -> Float {
        channel >= 1 && channel - 1 < values.count ? values[channel - 1] : ConsoleMeterDisplay.floorDB
    }

    static func tickLabel(_ db: Float) -> String { "\(Int(db))" }

    static func dynamics(_ values: [ConsoleChannelDynamics], _ channel: Int) -> ConsoleChannelDynamics {
        channel >= 1 && channel - 1 < values.count ? values[channel - 1] : .none
    }

    /// How much of a gain reduction meter `db` fills.
    static func gainReductionFraction(_ db: Float) -> CGFloat {
        CGFloat(min(1, max(0, db / ConsoleMeterBridgeView.gainReductionFullScaleDB)))
    }

    static let gainReductionColor = Color.orange

    /// Gate light: green open, yellow while closing or partly shut, red shut.
    static func gateColor(_ attenuationDB: Float) -> Color {
        if attenuationDB == ConsoleChannelDynamics.gateShut { return .red }
        return attenuationDB < 3 ? .green : .yellow
    }

    /// The scale marks to label along `length` points: from 0 dB down, skipping any whose
    /// label would sit closer than `minGap` to one already kept, but always keeping the
    /// bottom mark.
    static func labeledTicks(length: CGFloat, minGap: CGFloat) -> [Float] {
        let ticks = ConsoleMeterBridgeView.ticksDB.sorted(by: >)
        var kept: [Float] = []
        var lastPosition: CGFloat?
        for (index, tick) in ticks.enumerated() {
            let position = length * fraction(tick)
            let isBottom = index == ticks.count - 1
            if let lastPosition, abs(lastPosition - position) < minGap {
                guard isBottom else { continue }
                kept.removeLast()
            }
            kept.append(tick)
            lastPosition = position
        }
        return kept
    }

    /// "Loudest: channel 3 Snare at -12 dB full scale", or "No signal", then the channel with
    /// the most gain reduction when any compressor is working.
    static func accessibilityValue(
        levels: [Float], channels: [Int], names: [Int: String], dynamics: [ConsoleChannelDynamics] = []
    ) -> String {
        var loudest: (channel: Int, db: Float)?
        var squeezed: (channel: Int, db: Float)?
        for channel in channels {
            let db = level(levels, channel)
            if db > ConsoleMeterDisplay.floorDB, db > (loudest?.db ?? -.infinity) { loudest = (channel, db) }
            if let gr = self.dynamics(dynamics, channel).gainReductionDB, gr >= 1, gr > (squeezed?.db ?? 0) {
                squeezed = (channel, gr)
            }
        }
        var text = "No signal"
        if let loudest {
            let name = names[loudest.channel].map { " \($0)" } ?? ""
            text = "Loudest: channel \(loudest.channel)\(name) at \(Int(loudest.db.rounded())) dB full scale"
        }
        if let squeezed {
            let name = names[squeezed.channel].map { " \($0)" } ?? ""
            text += ". Most gain reduction: channel \(squeezed.channel)\(name), \(Int(squeezed.db.rounded())) dB"
        }
        return text
    }
}

/// Vertical segmented meters with a dB scale on the left and a clip light over each meter.
/// With dynamics on, each meter shares its slot with a thin gain reduction meter that fills
/// down from the top, with the gate light above it.
struct ConsoleBridgeMeters: View {
    let display: ConsoleMeterDisplay
    let channels: [Int]
    let showPeakHold: Bool
    var showDynamics = false
    let accessibilityLabel: String
    let channelNames: [Int: String]

    /// Narrowest meter slot that still gets a gain reduction meter beside it.
    static let minDynamicsBarWidth: CGFloat = 9

    var body: some View {
        let levels = display.levelsDB
        let peaks = display.peaksDB
        let dynamics = showDynamics ? display.dynamics : []
        Canvas { context, size in
            draw(in: &context, size: size, levels: levels, peaks: peaks, dynamics: dynamics)
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(ConsoleMeterDrawing.accessibilityValue(
            levels: levels, channels: channels, names: channelNames, dynamics: dynamics
        ))
    }

    private func draw(
        in context: inout GraphicsContext, size: CGSize, levels: [Float], peaks: [Float], dynamics: [ConsoleChannelDynamics]
    ) {
        let count = channels.count
        let scaleWidth = ConsoleMeterBridgeView.bridgeScaleWidth
        guard count > 0, size.width > scaleWidth, size.height > 12 else { return }
        let clipHeight: CGFloat = 5
        let trackTop = clipHeight + 3
        let trackHeight = size.height - trackTop
        let slot = (size.width - scaleWidth) / CGFloat(count)
        let gap = min(4, slot * 0.2)
        let slotBarWidth = max(1, slot - gap)
        // With dynamics: the level meter keeps about two thirds, the GR meter takes the rest.
        let drawsDynamics = showDynamics && slotBarWidth >= Self.minDynamicsBarWidth
        let dynamicsGap: CGFloat = drawsDynamics ? 1.5 : 0
        let barWidth = drawsDynamics ? (slotBarWidth * 0.66).rounded() : slotBarWidth
        let dynamicsWidth = slotBarWidth - barWidth - dynamicsGap

        // Scale: labels on the left, faint lines across the meters.
        let labeled = Set(ConsoleMeterDrawing.labeledTicks(length: trackHeight, minGap: 11))
        for tick in ConsoleMeterBridgeView.ticksDB {
            let y = trackTop + trackHeight * (1 - ConsoleMeterDrawing.fraction(tick))
            context.fill(Path(CGRect(x: scaleWidth, y: y - 0.5, width: size.width - scaleWidth, height: 1)),
                         with: .color(.primary.opacity(0.06)))
            guard labeled.contains(tick) else { continue }
            context.draw(
                Text(ConsoleMeterDrawing.tickLabel(tick)).font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary),
                at: CGPoint(x: scaleWidth - 4, y: min(max(y, 5), size.height - 5)), anchor: .trailing
            )
        }

        // Segments 3 pt tall with 1 pt gaps; a plain bar when there's no room for them.
        let segmentPitch: CGFloat = 4
        let segmentCount = Int(trackHeight / segmentPitch)
        let segmented = segmentCount >= 10
        var green = Path(), yellow = Path(), red = Path()

        for (index, channel) in channels.enumerated() {
            let x = scaleWidth + CGFloat(index) * slot + gap / 2
            let level = ConsoleMeterDrawing.level(levels, channel)
            let peak = ConsoleMeterDrawing.level(peaks, channel)

            let clip = CGRect(x: x, y: 0, width: barWidth, height: clipHeight)
            context.fill(Path(roundedRect: clip, cornerRadius: 1.5),
                         with: .color(peak >= ConsoleMeterBridgeView.clipDB ? .red : .primary.opacity(0.08)))

            let track = CGRect(x: x, y: trackTop, width: barWidth, height: trackHeight)
            context.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(.primary.opacity(0.06)))

            let levelFraction = ConsoleMeterDrawing.fraction(level)
            if segmented {
                for segment in 0..<segmentCount {
                    let top = CGFloat(segment + 1) / CGFloat(segmentCount)
                    guard levelFraction >= top - 0.5 / CGFloat(segmentCount) else { break }
                    let y = trackTop + trackHeight - CGFloat(segment + 1) * trackHeight / CGFloat(segmentCount)
                    let rect = CGRect(x: x, y: y + 1, width: barWidth, height: trackHeight / CGFloat(segmentCount) - 1)
                    let db = ConsoleMeterBridgeView.bottomDB + Float(top) * (ConsoleMeterBridgeView.topDB - ConsoleMeterBridgeView.bottomDB)
                    switch ConsoleMeterDrawing.color(for: db) {
                    case .red: red.addRect(rect)
                    case .yellow: yellow.addRect(rect)
                    default: green.addRect(rect)
                    }
                }
            } else if levelFraction > 0 {
                let height = trackHeight * levelFraction
                let bar = CGRect(x: x, y: trackTop + trackHeight - height, width: barWidth, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(ConsoleMeterDrawing.color(for: level).opacity(0.9)))
            }

            if showPeakHold, peak > ConsoleMeterBridgeView.bottomDB {
                let y = trackTop + trackHeight * (1 - ConsoleMeterDrawing.fraction(peak))
                context.fill(Path(CGRect(x: x, y: max(trackTop, y - 1), width: barWidth, height: 2)),
                             with: .color(ConsoleMeterDrawing.color(for: peak)))
            }

            if drawsDynamics {
                let dynamicsX = x + barWidth + dynamicsGap
                let channelDynamics = ConsoleMeterDrawing.dynamics(dynamics, channel)
                if let attenuation = channelDynamics.gateAttenuationDB {
                    let light = CGRect(x: dynamicsX, y: 0, width: dynamicsWidth, height: clipHeight)
                    context.fill(Path(roundedRect: light, cornerRadius: 1.5),
                                 with: .color(ConsoleMeterDrawing.gateColor(attenuation)))
                }
                if let gainReduction = channelDynamics.gainReductionDB {
                    let track = CGRect(x: dynamicsX, y: trackTop, width: dynamicsWidth, height: trackHeight)
                    context.fill(Path(roundedRect: track, cornerRadius: 1.5), with: .color(.primary.opacity(0.06)))
                    let height = trackHeight * ConsoleMeterDrawing.gainReductionFraction(gainReduction)
                    if height > 0 {
                        let bar = CGRect(x: dynamicsX, y: trackTop, width: dynamicsWidth, height: height)
                        context.fill(Path(roundedRect: bar, cornerRadius: 1.5),
                                     with: .color(ConsoleMeterDrawing.gainReductionColor.opacity(0.9)))
                    }
                }
            }
        }
        if segmented {
            context.fill(green, with: .color(.green.opacity(0.9)))
            context.fill(yellow, with: .color(.yellow.opacity(0.9)))
            context.fill(red, with: .color(.red.opacity(0.9)))
        }
    }
}

/// One horizontal meter per row, with an optional dB number at the end of each and a dB
/// scale underneath. With dynamics on, each row also gets a gate light and a short gain
/// reduction meter between its level meter and the number.
struct ConsoleRowMeters: View {
    let display: ConsoleMeterDisplay
    let channels: [Int]
    let showPeakHold: Bool
    let showDBValues: Bool
    var showDynamics = false
    let valueFontSize: CGFloat
    let accessibilityLabel: String
    let channelNames: [Int: String]

    /// Narrowest canvas that still gets the dynamics column.
    static let minDynamicsWidth: CGFloat = 160
    static let gateLightSize: CGFloat = 6
    static let gainReductionWidth: CGFloat = 32

    var body: some View {
        let levels = display.levelsDB
        let peaks = display.peaksDB
        let dynamics = showDynamics ? display.dynamics : []
        Canvas { context, size in
            draw(in: &context, size: size, levels: levels, peaks: peaks, dynamics: dynamics)
        }
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(ConsoleMeterDrawing.accessibilityValue(
            levels: levels, channels: channels, names: channelNames, dynamics: dynamics
        ))
    }

    private func draw(
        in context: inout GraphicsContext, size: CGSize, levels: [Float], peaks: [Float], dynamics: [ConsoleChannelDynamics]
    ) {
        let count = channels.count
        let scaleHeight = ConsoleMeterBridgeView.rowsScaleHeight
        guard count > 0, size.width > 20, size.height > scaleHeight else { return }
        let rowHeight = (size.height - scaleHeight) / CGFloat(count)
        let valueWidth: CGFloat = showDBValues ? max(26, valueFontSize * 2.6) : 0
        let drawsDynamics = showDynamics && size.width >= Self.minDynamicsWidth
        // Gate light, a gap, then the GR meter, with a gap on each side of the column.
        let dynamicsWidth: CGFloat = drawsDynamics ? 6 + Self.gateLightSize + 4 + Self.gainReductionWidth : 0
        let barsWidth = max(1, size.width - valueWidth - (showDBValues ? 6 : 0) - dynamicsWidth)
        let barHeight = min(12, max(3, rowHeight * 0.45))
        let yellowX = barsWidth * ConsoleMeterDrawing.fraction(ConsoleMeterBridgeView.yellowFromDB)
        let redX = barsWidth * ConsoleMeterDrawing.fraction(ConsoleMeterBridgeView.redFromDB)

        // Scale: faint lines down through the rows, labels underneath.
        let ticks = ConsoleMeterBridgeView.ticksDB
        let labeled = Set(ConsoleMeterDrawing.labeledTicks(length: barsWidth, minGap: 24))
        for tick in ticks {
            let x = barsWidth * ConsoleMeterDrawing.fraction(tick)
            context.fill(Path(CGRect(x: x - 0.5, y: 0, width: 1, height: rowHeight * CGFloat(count))),
                         with: .color(.primary.opacity(0.05)))
            guard labeled.contains(tick) else { continue }
            let anchor: UnitPoint = tick == ticks.min() ? .leading : (tick == ticks.max() ? .trailing : .center)
            context.draw(
                Text(ConsoleMeterDrawing.tickLabel(tick)).font(.system(size: 9)).monospacedDigit().foregroundStyle(.secondary),
                at: CGPoint(x: x, y: size.height - scaleHeight / 2), anchor: anchor
            )
        }

        if drawsDynamics {
            context.draw(
                Text("GR").font(.system(size: 9)).foregroundStyle(.secondary),
                at: CGPoint(x: barsWidth + 6 + Self.gateLightSize + 4, y: size.height - scaleHeight / 2), anchor: .leading
            )
        }

        for (index, channel) in channels.enumerated() {
            let centerY = rowHeight * (CGFloat(index) + 0.5)
            let top = centerY - barHeight / 2
            let level = ConsoleMeterDrawing.level(levels, channel)
            let peak = ConsoleMeterDrawing.level(peaks, channel)

            let track = CGRect(x: 0, y: top, width: barsWidth, height: barHeight)
            context.fill(Path(roundedRect: track, cornerRadius: 2), with: .color(.primary.opacity(0.06)))

            let levelX = barsWidth * ConsoleMeterDrawing.fraction(level)
            if levelX > 0 {
                var row = context
                row.clip(to: Path(roundedRect: track, cornerRadius: 2))
                row.fill(Path(CGRect(x: 0, y: top, width: min(levelX, yellowX), height: barHeight)), with: .color(.green.opacity(0.9)))
                if levelX > yellowX {
                    row.fill(Path(CGRect(x: yellowX, y: top, width: min(levelX, redX) - yellowX, height: barHeight)), with: .color(.yellow.opacity(0.9)))
                }
                if levelX > redX {
                    row.fill(Path(CGRect(x: redX, y: top, width: levelX - redX, height: barHeight)), with: .color(.red.opacity(0.9)))
                }
            }

            if showPeakHold, peak > ConsoleMeterBridgeView.bottomDB {
                let x = barsWidth * ConsoleMeterDrawing.fraction(peak)
                context.fill(Path(CGRect(x: max(0, x - 1), y: top, width: 2, height: barHeight)),
                             with: .color(ConsoleMeterDrawing.color(for: peak)))
            }

            if drawsDynamics {
                let channelDynamics = ConsoleMeterDrawing.dynamics(dynamics, channel)
                let lightX = barsWidth + 6
                if let attenuation = channelDynamics.gateAttenuationDB {
                    let light = CGRect(x: lightX, y: centerY - Self.gateLightSize / 2,
                                       width: Self.gateLightSize, height: Self.gateLightSize)
                    context.fill(Path(ellipseIn: light), with: .color(ConsoleMeterDrawing.gateColor(attenuation)))
                }
                if let gainReduction = channelDynamics.gainReductionDB {
                    let grTrack = CGRect(x: lightX + Self.gateLightSize + 4, y: top,
                                         width: Self.gainReductionWidth, height: barHeight)
                    context.fill(Path(roundedRect: grTrack, cornerRadius: 2), with: .color(.primary.opacity(0.06)))
                    let width = grTrack.width * ConsoleMeterDrawing.gainReductionFraction(gainReduction)
                    if width > 0 {
                        context.fill(Path(roundedRect: CGRect(x: grTrack.minX, y: top, width: width, height: barHeight), cornerRadius: 2),
                                     with: .color(ConsoleMeterDrawing.gainReductionColor.opacity(0.9)))
                    }
                }
            }

            if showDBValues {
                // Below the bottom of the scale the bar is empty, so the number is too.
                let text = level >= ConsoleMeterBridgeView.bottomDB ? "\(Int(level.rounded()))" : "–"
                context.draw(
                    Text(text).font(.system(size: valueFontSize)).monospacedDigit().foregroundStyle(.secondary),
                    at: CGPoint(x: size.width, y: centerY), anchor: .trailing
                )
            }
        }
    }
}
