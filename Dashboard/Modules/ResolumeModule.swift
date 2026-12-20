//
//  ResolumeModule.swift
//  Relay
//
//  The Resolume tile: what is playing on each layer (or one chosen layer), with the clip's
//  thumbnail and time left. Data comes from `ResolumePlaybackMonitor`.
//

import SwiftUI
import Foundation
import Combine

// MARK: - Config

public enum ResolumeDisplayMode: String, CaseIterable, Identifiable, Codable {
    case finalOutput
    case timecode
    case clipList
    case customPath

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .finalOutput: return "Final Output"
        case .timecode:    return "Timecode"
        case .clipList:    return "Clip List"
        case .customPath:  return "Custom Path"
        }
    }

    /// Default “poll path” per mode.
    /// Update these to match the exact endpoints you decide to use.
    public var defaultPath: String {
        switch self {
        case .finalOutput: return "/api/v1/composition"
        case .timecode:    return "/api/v1/composition"
        case .clipList:    return "/api/v1/composition"
        case .customPath:  return "/api/v1/composition"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "finalOutput", "final_output", "final-output":
            self = .finalOutput
        case "timecode":
            self = .timecode
        case "clipList", "clip_list", "clips":
            self = .clipList
        case "customPath":
            self = .customPath
        case "composition", "layers", "parameters":
            self = .finalOutput
        default:
            self = .finalOutput
        }
    }
}

/// What a Resolume tile shows. Stored apart from the old `ResolumeDisplayMode`, which older
/// files hold in any state because nothing has read it for a long time.
enum ResolumeTileView: String, CaseIterable, Identifiable, Codable {
    /// The layers with something playing, or one chosen layer.
    case nowPlaying
    /// Every layer, with its state.
    case allLayers

    var id: String { rawValue }

    var label: String {
        switch self {
        case .nowPlaying: return "Now playing"
        case .allLayers: return "All layers"
        }
    }
}

struct ResolumeModuleModel: Codable, Equatable {
    var profileID: UUID?
    var displayMode: ResolumeDisplayMode
    var deckID: Int?
    var layerID: Int?
    var clipID: Int?

    init(
        profileID: UUID? = nil,
        displayMode: ResolumeDisplayMode = .finalOutput,
        deckID: Int? = nil,
        layerID: Int? = nil,
        clipID: Int? = nil
    ) {
        self.profileID = profileID
        self.displayMode = displayMode
        self.deckID = deckID
        self.layerID = layerID
        self.clipID = clipID
    }

    static func `default`() -> ResolumeModuleModel {
        ResolumeModuleModel()
    }
}
// MARK: - Plugin wrapper

/// Renders a Resolume module from its `resolumeConfig`.
struct ResolumeModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .resolume(ResolumeModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        // `resolumeConfig` may be optional on the model; seed a default if needed.
        var cfg = module.wrappedValue.resolumeConfig ?? ResolumeModuleConfig()
        // Keep config id aligned with the module id so lookups/logging stay consistent.
        cfg.id = module.wrappedValue.id
        if module.wrappedValue.resolumeConfig == nil {
            module.wrappedValue.resolumeConfig = cfg
        }
        var legacyLayerID: Int?
        if case .resolume(let model) = module.wrappedValue.kind { legacyLayerID = model.layerID }
        return AnyView(
            ResolumeModuleView(config: cfg, layerSelection: cfg.resolvedLayerSelection(legacyLayerID: legacyLayerID))
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(10)
        )
    }
}

public struct ResolumeModuleConfig: Codable, Equatable, Identifiable {
    public var id: UUID = UUID()

    /// If set, the module will use the corresponding saved profile from Settings → Resolume.
    public var profileID: UUID? = nil

    /// Fallback endpoint used when profileID is nil or cannot be resolved.
    public var endpoint: ResolumeEndpoint

    /// How often the tile re-reads the composition (clips, names, lengths). Positions in
    /// between come over the WebSocket. Use `clampedPollIntervalSeconds`.
    public var pollIntervalSeconds: Double = 1.5

    /// Old view modes. Still decoded and saved so older files round-trip; nothing reads them.
    public var displayMode: ResolumeDisplayMode = .finalOutput
    public var customPath: String = "/api/v1/composition"
    public var showDebugJSONPreview: Bool = false

    public var showTitle: Bool = true
    public var showThumbnails: Bool = true
    public var thumbnailSize: Double = 44

    /// Nil when the saved data has no layer choice (older files), so an old `layerID` can
    /// still be honoured. Read and write `layerSelection`.
    var storedLayerSelection: ResolumeLayerSelection? = nil

    /// Which layer the tile shows: one layer, or all layers with something playing.
    var layerSelection: ResolumeLayerSelection {
        get { storedLayerSelection ?? .all }
        set { storedLayerSelection = newValue }
    }

    /// Nil when the saved data has no view (files from before there was a choice), which means
    /// Now playing. Read and write `view`.
    var storedView: ResolumeTileView? = nil

    var view: ResolumeTileView {
        get { storedView ?? .nowPlaying }
        set { storedView = newValue }
    }

    /// All layers view: also list the layers with nothing playing.
    var showsEmptyLayers: Bool = true

    /// All layers view: how many seconds before a clip ends its time is highlighted. 0 is off.
    var endWarningSeconds: Int = 30
    static let endWarningChoices = [0, 10, 30, 60]

    /// What a newly added tile starts with. Saved tiles without settings use `init()` instead,
    /// so they keep the view they had.
    static func newTile() -> ResolumeModuleConfig {
        var config = ResolumeModuleConfig()
        config.view = .allLayers
        return config
    }

    var clampedPollIntervalSeconds: Double {
        guard pollIntervalSeconds.isFinite else { return 1.5 }
        return min(max(pollIntervalSeconds, 1), 10)
    }

    /// The layer choice, falling back to an old saved `ResolumeModuleModel.layerID`.
    func resolvedLayerSelection(legacyLayerID: Int?) -> ResolumeLayerSelection {
        if let storedLayerSelection { return storedLayerSelection }
        if let legacyLayerID { return .layer(index: legacyLayerID, name: nil) }
        return .all
    }

    enum CodingKeys: String, CodingKey {
        case id, profileID, endpoint, pollIntervalSeconds, displayMode, customPath
        case showTitle, showDebugJSONPreview, showThumbnails, thumbnailSize
        case storedLayerSelection = "layerSelection"
        case storedView = "view"
        case showsEmptyLayers, endWarningSeconds
    }

    public init(
        profileID: UUID? = nil,
        endpoint: ResolumeEndpoint = .init(host: "127.0.0.1", port: 8080),
        pollIntervalSeconds: Double = 1.5,
        displayMode: ResolumeDisplayMode = .finalOutput,
        customPath: String = "/api/v1/composition",
        showTitle: Bool = true,
        showDebugJSONPreview: Bool = false,
        showThumbnails: Bool = true,
        thumbnailSize: Double = 44
    ) {
        self.profileID = profileID
        self.endpoint = endpoint
        self.pollIntervalSeconds = pollIntervalSeconds
        self.displayMode = displayMode
        self.customPath = customPath
        self.showTitle = showTitle
        self.showDebugJSONPreview = showDebugJSONPreview
        self.showThumbnails = showThumbnails
        self.thumbnailSize = thumbnailSize
    }
}

/// Which layer a Resolume tile shows. Layers are numbered from 1, as in Resolume; the name is
/// the one seen when the layer was chosen, so the settings can say when it has gone.
enum ResolumeLayerSelection: Codable, Equatable, Hashable {
    case all
    case layer(index: Int, name: String?)
}

extension ResolumeModuleConfig {
    /// Every field is optional so older saved tiles keep loading.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
        profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
        endpoint = try c.decodeIfPresent(ResolumeEndpoint.self, forKey: .endpoint) ?? endpoint
        pollIntervalSeconds = try c.decodeIfPresent(Double.self, forKey: .pollIntervalSeconds) ?? pollIntervalSeconds
        displayMode = try c.decodeIfPresent(ResolumeDisplayMode.self, forKey: .displayMode) ?? displayMode
        customPath = try c.decodeIfPresent(String.self, forKey: .customPath) ?? customPath
        showTitle = try c.decodeIfPresent(Bool.self, forKey: .showTitle) ?? showTitle
        showDebugJSONPreview = try c.decodeIfPresent(Bool.self, forKey: .showDebugJSONPreview) ?? showDebugJSONPreview
        showThumbnails = try c.decodeIfPresent(Bool.self, forKey: .showThumbnails) ?? showThumbnails
        thumbnailSize = try c.decodeIfPresent(Double.self, forKey: .thumbnailSize) ?? thumbnailSize
        storedLayerSelection = try c.decodeIfPresent(ResolumeLayerSelection.self, forKey: .storedLayerSelection)
        // A view this version doesn't know (from a newer Relay) falls back to Now playing.
        storedView = try? c.decodeIfPresent(ResolumeTileView.self, forKey: .storedView)
        showsEmptyLayers = try c.decodeIfPresent(Bool.self, forKey: .showsEmptyLayers) ?? showsEmptyLayers
        endWarningSeconds = try c.decodeIfPresent(Int.self, forKey: .endWarningSeconds) ?? endWarningSeconds
    }
}

extension ResolumeModuleModel {
    private enum CodingKeys: String, CodingKey {
        case profileID, displayMode, deckID, layerID, clipID
    }

    /// Every field is optional so older saved tiles keep loading.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            profileID: try c.decodeIfPresent(UUID.self, forKey: .profileID),
            displayMode: try c.decodeIfPresent(ResolumeDisplayMode.self, forKey: .displayMode) ?? .finalOutput,
            deckID: try c.decodeIfPresent(Int.self, forKey: .deckID),
            layerID: try c.decodeIfPresent(Int.self, forKey: .layerID),
            clipID: try c.decodeIfPresent(Int.self, forKey: .clipID)
        )
    }
}

// MARK: - Rows

/// One line of the tile: a layer and the clip playing on it, if any.
nonisolated struct ResolumeTileRow: Equatable {
    var layerIndex: Int
    var layerName: String
    var clip: ResolumeClipSlot?
}

nonisolated enum ResolumeTileRows {
    /// `.all`: the layers with something playing, top layer first (empty when nothing plays).
    /// `.layer`: that one layer, found by number, whether or not anything plays on it.
    static func rows(for composition: ResolumeComposition, selection: ResolumeLayerSelection) -> [ResolumeTileRow] {
        switch selection {
        case .all:
            return composition.layers
                .filter { $0.playingClip != nil }
                .sorted { $0.index > $1.index }
                .map { ResolumeTileRow(layerIndex: $0.index, layerName: $0.name, clip: $0.playingClip) }
        case .layer(let index, _):
            guard let layer = composition.layers.first(where: { $0.index == index }) else {
                return [ResolumeTileRow(layerIndex: index, layerName: missingLayerName(index), clip: nil)]
            }
            return [ResolumeTileRow(layerIndex: index, layerName: layer.name, clip: layer.playingClip)]
        }
    }

    /// What to call the chosen layer: its current name, or the saved one before anything has loaded.
    static func layerLabel(for selection: ResolumeLayerSelection, in composition: ResolumeComposition?) -> String {
        switch selection {
        case .all:
            return "All layers"
        case .layer(let index, let savedName):
            guard let composition else { return savedName ?? "Layer \(index)" }
            return composition.layers.first(where: { $0.index == index })?.name ?? missingLayerName(index)
        }
    }

    static func missingLayerName(_ index: Int) -> String { "Layer \(index) (not found)" }
}

// MARK: - Module View

/// What is playing in Resolume: one row per layer (or one large row for a chosen layer), with
/// the clip's thumbnail, name and counter.
struct ResolumeModuleView: View {
    let config: ResolumeModuleConfig
    let layerSelection: ResolumeLayerSelection

    @Environment(\.tileTextFormatting) private var tileTextFormatting
    /// Shared with every other view of the same Resolume (main window, screens), so a tile
    /// shown twice polls once.
    @StateObject private var lease = ResolumeMonitorLease()
    private var monitor: ResolumePlaybackMonitor { lease.monitor }
    @ObservedObject private var profilesStore = ResolumeConnection.shared.profilesStore

    init(config: ResolumeModuleConfig, layerSelection: ResolumeLayerSelection? = nil) {
        self.config = config
        self.layerSelection = layerSelection ?? config.layerSelection
    }

    private struct MonitorKey: Equatable {
        var endpoint: ResolumeEndpoint
        var interval: Double
    }

    private var endpoint: ResolumeEndpoint {
        profilesStore.effectiveEndpoint(for: config.profileID) ?? config.endpoint
    }

    private var monitorKey: MonitorKey {
        MonitorKey(endpoint: endpoint, interval: config.clampedPollIntervalSeconds)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch config.view {
            case .nowPlaying:
                header
                content
            case .allLayers:
                allLayersHeader
                content
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { startMonitor() }
        .onDisappear { lease.release() }
        .onChange(of: monitorKey) { _, _ in startMonitor() }
    }

    private func startMonitor() {
        lease.acquire(endpoint: monitorKey.endpoint, pollInterval: monitorKey.interval)
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if config.showTitle {
                Text(applyCapitalization(title))
                    .font(.system(size: baseFontSize * 0.75, weight: primaryFontWeight))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if let bpm = monitor.composition?.bpm, bpm > 0 {
                Text(String(format: "%.0f BPM", bpm))
                    .font(.system(size: baseFontSize * 0.55, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(secondaryColor)
            }
            statusDot
        }
    }

    private var title: String {
        if let name = monitor.composition?.name, !name.isEmpty { return name }
        return profilesStore.effectiveProfileName(for: config.profileID) ?? "Resolume"
    }

    private var statusDot: some View {
        let (color, label): (Color, String) = {
            switch monitor.staleness {
            case .failed: return (.red, "Can't reach Resolume")
            case .stale: return (.orange, "Resolume isn't answering")
            case .live: return monitor.lastSuccessAt == nil ? (.gray, "Connecting to Resolume") : (.green, "Connected to Resolume")
            }
        }()
        return Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .help(label)
            .accessibilityLabel(label)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch monitor.staleness {
        case .failed(let reason):
            failedView(reason: reason)
        case .live, .stale:
            if let composition = monitor.composition {
                let isStale = monitor.staleness != .live
                if config.view == .allLayers {
                    allLayers(composition)
                        .liveDataStatus(
                            isConnected: !isStale,
                            isReconnecting: isStale,
                            lastUpdate: monitor.lastSuccessAt,
                            staleAfter: nil,
                            showsBadge: false
                        )
                } else {
                    playback(composition)
                        .liveDataStatus(
                            isConnected: !isStale,
                            isReconnecting: isStale,
                            lastUpdate: monitor.lastSuccessAt,
                            staleAfter: nil,
                            badgeFont: .system(size: baseFontSize * 0.5, weight: .regular)
                        )
                }
            } else {
                Text(applyCapitalization("Connecting to \(endpoint.display)…"))
                    .font(.system(size: messageSize(0.6)))
                    .foregroundStyle(secondaryColor)
            }
        }
    }

    // MARK: All layers

    private var allLayersHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if config.showTitle {
                Text(applyCapitalization(title))
                    .font(.system(size: max(11, baseFontSize * 0.75), weight: primaryFontWeight))
                    .foregroundStyle(primaryColor)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            Spacer(minLength: 4)
            // Gives up the BPM, then the deck, before squeezing the title.
            ViewThatFits(in: .horizontal) {
                if let deckText, let bpmText { headerDetail("\(deckText) · \(bpmText)") }
                if let deckText { headerDetail(deckText) }
                if let bpmText, deckText == nil { headerDetail(bpmText) }
                Color.clear.frame(width: 0, height: 0)
            }
            switch monitor.staleness {
            case .live:
                statusDot
            case .failed:
                // The content says what is wrong.
                EmptyView()
            case .stale:
                LiveDataStatusHeaderBadge(
                    isConnected: false,
                    isReconnecting: true,
                    lastUpdate: monitor.lastSuccessAt,
                    staleAfter: nil,
                    font: .system(size: max(11, baseFontSize * 0.5))
                )
            }
        }
    }

    private var deckText: String? {
        monitor.composition?.deckName.map { applyCapitalization("Deck: \($0)") }
    }

    private var bpmText: String? {
        guard let bpm = monitor.composition?.bpm, bpm > 0 else { return nil }
        return String(format: "%.0f BPM", bpm)
    }

    private func headerDetail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: max(11, baseFontSize * 0.5), weight: .medium))
            .monospacedDigit()
            .foregroundStyle(secondaryColor)
            .lineLimit(1)
            .fixedSize()
    }

    private func allLayers(_ composition: ResolumeComposition) -> some View {
        ResolumeAllLayersView(
            rows: ResolumeLayerOverview.rows(for: composition, showsEmpty: config.showsEmptyLayers),
            hasLayers: !composition.layers.isEmpty,
            outputWarning: ResolumeLayerOverview.outputWarning(for: composition),
            warningSeconds: config.endWarningSeconds,
            thumbnailBase: config.showThumbnails ? endpoint.baseURL : nil,
            thumbnailHeight: CGFloat(config.thumbnailSize) * 0.75,
            style: ResolumeAllLayersView.Style(
                baseFontSize: baseFontSize,
                weight: primaryFontWeight,
                primary: primaryColor,
                secondary: secondaryColor,
                capitalize: applyCapitalization
            ),
            positionMs: { monitor.positionMs(for: $0) }
        )
    }

    // MARK: Now playing

    @ViewBuilder
    private func playback(_ composition: ResolumeComposition) -> some View {
        let rows = ResolumeTileRows.rows(for: composition, selection: layerSelection)
        if rows.isEmpty {
            Text(applyCapitalization("Nothing playing"))
                .font(.system(size: baseFontSize * 0.7))
                .foregroundStyle(secondaryColor)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if case .layer = layerSelection, let row = rows.first {
            rowView(row, large: true)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows, id: \.layerIndex) { row in
                    rowView(row, large: false)
                }
            }
        }
    }

    private func rowView(_ row: ResolumeTileRow, large: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if config.showThumbnails {
                thumbnail(for: row.clip, size: CGFloat(config.thumbnailSize) * (large ? 1.5 : 1))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(applyCapitalization(rowLabel(row)))
                    .font(.system(size: baseFontSize * (large ? 0.6 : 0.5), weight: .medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                if let clip = row.clip {
                    TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                        counter(for: clip, large: large)
                    }
                } else {
                    Text(applyCapitalization("Nothing playing"))
                        .font(.system(size: baseFontSize * (large ? 1.0 : 0.7)))
                        .foregroundStyle(secondaryColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func rowLabel(_ row: ResolumeTileRow) -> String {
        guard let clip = row.clip else { return row.layerName }
        let clipName = clip.name.isEmpty ? "Clip \(clip.clipIndex)" : clip.name
        return "\(row.layerName) · \(clipName)"
    }

    @ViewBuilder
    private func counter(for clip: ResolumeClipSlot, large: Bool) -> some View {
        let bigSize = baseFontSize * (large ? 2.0 : 1.15)
        if let counter = ResolumeCounter.make(
            positionMs: monitor.positionMs(for: clip),
            durationMs: clip.durationMs,
            playsOnce: clip.playsOnce
        ) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if counter.isLooping {
                        Text(applyCapitalization("Looping"))
                            .font(.system(size: bigSize * 0.45, weight: .medium))
                            .foregroundStyle(secondaryColor)
                        Text(counter.played)
                            .font(.system(size: bigSize, weight: primaryFontWeight))
                    } else {
                        Text(counter.timeLeft ?? counter.played)
                            .font(.system(size: bigSize, weight: primaryFontWeight))
                    }
                    if clip.isPaused {
                        Text(applyCapitalization("Paused"))
                            .font(.system(size: bigSize * 0.4, weight: .semibold))
                            .foregroundStyle(.orange)
                    }
                }
                .monospacedDigit()
                .foregroundStyle(primaryColor)
                .lineLimit(1)
                .minimumScaleFactor(0.5)

                Text("\(counter.played) / \(counter.length ?? "")")
                    .font(.system(size: baseFontSize * (large ? 0.55 : 0.45)))
                    .monospacedDigit()
                    .foregroundStyle(secondaryColor)

                ProgressView(value: counter.progress ?? 0)
                    .progressViewStyle(.linear)
                    .tint(primaryColor)
            }
        } else {
            // Generators and stills have no length: say it's on, without a counter.
            Text(applyCapitalization(clip.isPaused ? "Paused" : "Playing"))
                .font(.system(size: bigSize * 0.6, weight: primaryFontWeight))
                .foregroundStyle(primaryColor)
        }
    }

    private func thumbnail(for clip: ResolumeClipSlot?, size: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return Group {
            if let url = clip?.thumbnailURL(base: endpoint.baseURL) {
                AsyncImage(url: url) { phase in
                    if case .success(let image) = phase {
                        image.resizable().scaledToFill()
                    } else {
                        shape.fill(Color.secondary.opacity(0.12))
                    }
                }
                // Same URL, new picture: reload when Resolume says the thumbnail changed.
                .id(clip?.thumbnailLastUpdate)
            } else {
                shape.fill(Color.secondary.opacity(0.08))
            }
        }
        .frame(width: max(20, size), height: max(20, size))
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .accessibilityHidden(true)
    }

    private func failedView(reason: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(applyCapitalization("Can't reach Resolume"), systemImage: "bolt.horizontal.circle")
                .font(.system(size: messageSize(0.7), weight: .semibold))
                .foregroundStyle(primaryColor)
            Text(reason)
                .font(.system(size: messageSize(0.5)))
                .foregroundStyle(secondaryColor)
                .lineLimit(3)
            Text(endpoint.display)
                .font(.system(size: messageSize(0.45)))
                .monospacedDigit()
                .foregroundStyle(secondaryColor)
            Button("Retry") { monitor.retryNow() }
                .controlSize(retryControlSize)
        }
    }

    /// Now playing keeps the sizes it always had; All layers keeps its text readable.
    private func messageSize(_ scale: CGFloat) -> CGFloat {
        let size = baseFontSize * scale
        return config.view == .allLayers ? max(ResolumeAllLayersView.Style.minimumFontSize, size) : size
    }

    private var retryControlSize: ControlSize {
        guard config.view == .allLayers else { return .small }
        #if os(iOS)
        return .large
        #else
        return .regular
        #endif
    }

    // MARK: Text formatting

    private var baseFontSize: CGFloat {
        CGFloat(tileTextFormatting?.fontSize ?? 24)
    }

    private var primaryFontWeight: Font.Weight {
        (tileTextFormatting?.fontWeight ?? .semibold).swiftUIFontWeight
    }

    private var primaryColor: Color {
        tileTextFormatting?.textColor?.swiftUIColor ?? Color.white
    }

    private var secondaryColor: Color {
        primaryColor.opacity(0.7)
    }

    private func applyCapitalization(_ string: String) -> String {
        switch tileTextFormatting?.capitalization ?? .normal {
        case .normal: return string
        case .uppercase: return string.uppercased()
        case .lowercase: return string.lowercased()
        case .titlecase: return string.capitalized
        }
    }
}

// MARK: - Settings View (for DashboardTileEditView)

public struct ResolumeModuleSettingsView: View {
    @Binding public var config: ResolumeModuleConfig

    @ObservedObject private var profilesStore = ResolumeConnection.shared.profilesStore
    /// Layers as last read from Resolume. Kept when a later read fails.
    @State private var layers: [ResolumeLayer] = []
    @State private var layerLoadError: String?
    @State private var isLoadingLayers = false

    public init(config: Binding<ResolumeModuleConfig>) {
        self._config = config
    }

    private var endpoint: ResolumeEndpoint {
        profilesStore.effectiveEndpoint(for: config.profileID) ?? config.endpoint
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("Source") {
                profileRow
                // With no profiles the module still reads its own address, so its layer can be picked.
                if profilesStore.profiles.isEmpty {
                    layerRow
                }
            }

            ModuleSettingsSection("Layers", footnote: viewFootnote) {
                ModuleSettingsRow("View") {
                    Picker("View", selection: $config.view) {
                        ForEach(ResolumeTileView.allCases) { view in
                            Text(view.label).tag(view)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if config.view == .allLayers {
                    Toggle("Show empty layers", isOn: $config.showsEmptyLayers)
                    ModuleSettingsRow("Warn before end") {
                        Picker("Warn before end", selection: $config.endWarningSeconds) {
                            ForEach(endWarningChoices, id: \.self) { seconds in
                                Text(Self.endWarningLabel(seconds)).tag(seconds)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            }

            ModuleSettingsSection("Display") {
                Toggle("Show title", isOn: $config.showTitle)
                Toggle("Show thumbnails", isOn: $config.showThumbnails)
                if config.showThumbnails {
                    HStack(spacing: 12) {
                        Text("Thumbnail size")
                        Slider(value: $config.thumbnailSize, in: 24...96, step: 2)
                        Text(String(format: "%.0f pt", config.thumbnailSize))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 40, alignment: .trailing)
                    }
                }
            }

            ModuleSettingsSection(
                "Refresh",
                footnote: "How often clip names and lengths are re-read. Time counters update live in between."
            ) {
                HStack(spacing: 12) {
                    Text("Every")
                    Slider(
                        value: Binding(
                            get: { config.clampedPollIntervalSeconds },
                            set: { config.pollIntervalSeconds = $0 }
                        ),
                        in: 1...10,
                        step: 0.5
                    )
                    Text(String(format: "%.1f s", config.clampedPollIntervalSeconds))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 40, alignment: .trailing)
                }
            }
        }
        .task(id: endpoint) { await loadLayers() }
    }

    // MARK: View

    private var viewFootnote: String {
        switch config.view {
        case .nowPlaying: return "Shows only the layers with something playing, or one layer you pick."
        case .allLayers: return "Shows every layer, including ones that are empty, faded or bypassed."
        }
    }

    /// The usual choices, plus a saved one that isn't among them.
    private var endWarningChoices: [Int] {
        Set(ResolumeModuleConfig.endWarningChoices + [config.endWarningSeconds]).sorted()
    }

    static func endWarningLabel(_ seconds: Int) -> String {
        switch seconds {
        case ...0: return "Off"
        case 60: return "1 minute"
        default: return "\(seconds) seconds"
        }
    }

    // MARK: Profile

    @ViewBuilder
    private var profileRow: some View {
        ModuleSourcePicker(
            "Profile",
            options: profilesStore.profiles.map {
                ModuleSourceOption(id: $0.id, name: $0.name.isEmpty ? $0.displayHostPort : $0.name)
            },
            selection: Binding<UUID?>(
                get: { config.profileID ?? ResolumeProfilesStore.effectiveProfile(for: nil, in: profilesStore.profiles)?.id },
                set: { config.profileID = $0 }
            ),
            allowsNone: false,
            emptyMessage: "No Resolume profiles yet, so this reads \(endpoint.display).",
            page: .resolume
        ) {
            Text(endpoint.display)
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .onAppear {
                    if config.profileID == nil {
                        config.profileID = ResolumeProfilesStore.effectiveProfile(for: nil, in: profilesStore.profiles)?.id
                            ?? profilesStore.profiles.first?.id
                    }
                }
            layerRow
        }
    }

    // MARK: Layer

    /// The saved choice, matched to the current layer list by number so a renamed layer still
    /// shows as selected.
    private var pickerSelection: ResolumeLayerSelection {
        guard case .layer(let index, _) = config.layerSelection,
              let layer = layers.first(where: { $0.index == index }) else { return config.layerSelection }
        return .layer(index: layer.index, name: layer.name)
    }

    /// An extra entry for a saved layer that isn't in the current list.
    private var savedLayerNotListed: (selection: ResolumeLayerSelection, label: String)? {
        guard case .layer(let index, let name) = config.layerSelection,
              !layers.contains(where: { $0.index == index }) else { return nil }
        let label = layers.isEmpty
            ? (name ?? "Layer \(index)")
            : ResolumeTileRows.missingLayerName(index)
        return (config.layerSelection, label)
    }

    /// Only Now playing can be narrowed to one layer.
    @ViewBuilder
    private var layerRow: some View {
        if config.view == .nowPlaying {
            layerPicker
        }
    }

    private var layerPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            ModuleSettingsRow("Layer") {
                Picker("Layer", selection: Binding<ResolumeLayerSelection>(
                    get: { pickerSelection },
                    set: { config.layerSelection = $0 }
                )) {
                    Text("All playing layers").tag(ResolumeLayerSelection.all)
                    ForEach(layers, id: \.index) { layer in
                        Text("\(layer.index) · \(layer.name)")
                            .tag(ResolumeLayerSelection.layer(index: layer.index, name: layer.name))
                    }
                    if let saved = savedLayerNotListed {
                        Text(saved.label).tag(saved.selection)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                Button {
                    Task { await loadLayers() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(isLoadingLayers)
                .help("Read the layer list from Resolume again")
                .accessibilityLabel("Reload layers")
            }
            if let layerLoadError {
                ModuleSettingsFootnote(layerLoadError)
            }
        }
    }

    private func loadLayers() async {
        let endpoint = endpoint
        isLoadingLayers = true
        defer { isLoadingLayers = false }
        do {
            let data = try await ResolumeConnectionCore().requestData(endpoint: endpoint, path: "/api/v1/composition")
            let json = (try JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
            guard endpoint == self.endpoint else { return }
            layers = ResolumeComposition.parse(json).layers
            layerLoadError = nil
        } catch is CancellationError {
            return
        } catch {
            guard endpoint == self.endpoint else { return }
            layerLoadError = "Couldn't read layers from \(endpoint.display). Showing the last list."
        }
    }
}
