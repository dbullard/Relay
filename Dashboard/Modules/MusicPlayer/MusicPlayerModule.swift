import SwiftUI
#if os(macOS)
import AppKit
#endif

// MARK: - Model

/// Settings for a "Music Player" module: what's playing in Spotify (on this Mac, or on a
/// computer signed in to the Spotify account), with play, skip, volume and a fade-out button.
struct MusicPlayerModuleModel: Codable, Equatable {
    var app: MusicPlayerApp
    var showsArtwork: Bool
    var showsVolume: Bool
    var showsFadeOutButton: Bool
    /// Spotify account and Apple Music: a Playlists menu next to the transport buttons.
    var showsPlaylists: Bool
    /// Length of the tile's Fade Out.
    var fadeOutSeconds: Double
    /// Controls also work outside Live Mode.
    var worksWhileEditing: Bool

    init(
        app: MusicPlayerApp = .spotify, showsArtwork: Bool = true, showsVolume: Bool = true,
        showsFadeOutButton: Bool = true, showsPlaylists: Bool = true, fadeOutSeconds: Double = 5,
        worksWhileEditing: Bool = false
    ) {
        self.app = app
        self.showsArtwork = showsArtwork
        self.showsVolume = showsVolume
        self.showsFadeOutButton = showsFadeOutButton
        self.showsPlaylists = showsPlaylists
        self.fadeOutSeconds = fadeOutSeconds
        self.worksWhileEditing = worksWhileEditing
        clamp()
    }

    private enum CodingKeys: String, CodingKey {
        case app, showsArtwork, showsVolume, showsFadeOutButton, showsPlaylists, fadeOutSeconds, worksWhileEditing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        app = (try? c.decodeIfPresent(String.self, forKey: .app)).flatMap { $0.flatMap(MusicPlayerApp.init(rawValue:)) } ?? .spotify
        showsArtwork = (try? c.decodeIfPresent(Bool.self, forKey: .showsArtwork)) ?? true
        showsVolume = (try? c.decodeIfPresent(Bool.self, forKey: .showsVolume)) ?? true
        showsFadeOutButton = (try? c.decodeIfPresent(Bool.self, forKey: .showsFadeOutButton)) ?? true
        showsPlaylists = (try? c.decodeIfPresent(Bool.self, forKey: .showsPlaylists)) ?? true
        fadeOutSeconds = (try? c.decodeIfPresent(Double.self, forKey: .fadeOutSeconds)) ?? 5
        worksWhileEditing = (try? c.decodeIfPresent(Bool.self, forKey: .worksWhileEditing)) ?? false
        clamp()
    }

    mutating func clamp() {
        if !fadeOutSeconds.isFinite { fadeOutSeconds = 5 }
        fadeOutSeconds = min(max(fadeOutSeconds, 1), MusicActionConfig.maxSeconds)
    }
}

// MARK: - Plugin

struct MusicPlayerModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .musicPlayer(MusicPlayerModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        AnyView(MusicPlayerTileView(module: module, isLiveMode: isLiveMode))
    }
}

// MARK: - Tile

/// Picks the hub for the tile's player, so a change of player in the settings swaps it.
struct MusicPlayerTileView: View {
    @Binding var module: DashboardModuleModel
    let isLiveMode: Bool

    var body: some View {
        let app: MusicPlayerApp = {
            if case .musicPlayer(let m) = module.kind { return m.app }
            return .spotify
        }()
        MusicPlayerTileContent(module: $module, isLiveMode: isLiveMode, hub: .hub(for: app))
    }
}

/// Now playing, transport, volume and Fade Out for the tile's player. Every press goes
/// through `MusicPlayerHub`, the same path as automations and Button tiles.
struct MusicPlayerTileContent: View {
    @Binding var module: DashboardModuleModel
    let isLiveMode: Bool

    @ObservedObject var hub: MusicPlayerHub
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    /// Volume while the slider is being dragged, so reads don't fight the finger.
    @State private var draggingVolume: Double?

    private var model: MusicPlayerModuleModel {
        if case .musicPlayer(let m) = module.kind { return m }
        return MusicPlayerModuleModel()
    }

    private var controlsEnabled: Bool {
        isLANSnapshotRendering || isLiveMode || model.worksWhileEditing
    }

    var body: some View {
        Group {
            switch hub.snapshot.availability {
            case .unsupported:
                ModuleEmptyState("Plays through \(model.app.title) on a Mac", systemImage: "music.note",
                                 hint: "Add this tile on the Mac that runs \(model.app.title).")
            case .notInstalled:
                ModuleEmptyState("\(model.app.title) isn\u{2019}t installed", systemImage: "music.note",
                                 hint: "Install the \(model.app.title) app on this Mac.")
            case .notRunning:
                setupState("\(model.app.title) isn\u{2019}t open", systemImage: "music.note",
                           hint: nil, button: "Open \(model.app.title)") { hub.openApp() }
            case .needsPermission:
                setupState("Allow Relay to control \(model.app.title)", systemImage: "lock.open",
                           hint: "macOS asks once.", button: "Allow Control") { hub.requestPermission() }
            case .permissionDenied:
                setupState("Relay can\u{2019}t control \(model.app.title)", systemImage: "lock",
                           hint: "Turn on \(model.app.title) under Relay in Privacy & Security \u{203A} Automation.",
                           button: "Open Settings") { MusicPlayerTileView.openAutomationSettings() }
            case .signedOut:
                setupState("Not signed in to Spotify", systemImage: "person.crop.circle",
                           hint: "Sign in under Settings \u{203A} Music.",
                           button: "Open Music Settings\u{2026}") { ModuleSourceSettingsPage.music.open() }
            case .deviceOffline:
                setupState(hub.snapshot.deviceName.map { "\($0) isn\u{2019}t available" } ?? "Nothing is playing Spotify",
                           systemImage: "wifi.slash",
                           hint: "Open Spotify on the music computer, signed in to the same account.",
                           button: "Check Again") { hub.refresh() }
            case .ready:
                player
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { hub.startMonitoring() }
    }

    // MARK: Player

    /// Sizes that follow the tile: artwork beside the controls when the tile is wide and tall
    /// enough, a compact header otherwise.
    private struct Layout {
        let isSideBySide: Bool
        let artSize: CGFloat
        let isLarge: Bool
        let padding: CGFloat
        let spacing: CGFloat

        init(size: CGSize, showsArtwork: Bool) {
            padding = size.width < 320 ? 12 : 16
            // The controls keep at least this much width beside the artwork.
            let controlsWidth: CGFloat = 300
            let sideArt = min(size.height - padding * 2, size.width * 0.4, 280,
                              size.width - padding * 2 - (padding + 4) - controlsWidth)
            isSideBySide = showsArtwork && sideArt >= 120 && size.width >= size.height * 1.15
            if isSideBySide {
                artSize = sideArt
            } else {
                artSize = max(44, min(size.width * 0.2, size.height * 0.26, 96))
            }
            isLarge = size.width >= 380 && size.height >= 240
            spacing = isLarge ? 14 : 8
        }
    }

    private var player: some View {
        GeometryReader { geometry in
            let layout = Layout(size: geometry.size, showsArtwork: model.showsArtwork)
            let snapshot = hub.snapshot
            Group {
                if layout.isSideBySide {
                    HStack(alignment: .center, spacing: layout.padding + 4) {
                        artwork(snapshot.track?.artworkURL, size: layout.artSize)
                        controls(snapshot: snapshot, layout: layout, showsHeaderArt: false)
                    }
                } else {
                    controls(snapshot: snapshot, layout: layout, showsHeaderArt: model.showsArtwork)
                }
            }
            .padding(layout.padding)
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private func controls(snapshot: MusicPlayerSnapshot, layout: Layout, showsHeaderArt: Bool) -> some View {
        VStack(alignment: .leading, spacing: layout.spacing) {
            HStack(alignment: .top, spacing: 12) {
                if showsHeaderArt {
                    artwork(snapshot.track?.artworkURL, size: layout.artSize)
                }
                nowPlaying(snapshot: snapshot, layout: layout)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if model.app.supportsPlaylists && model.showsPlaylists {
                    playlistsMenu(snapshot: snapshot)
                }
            }

            if let duration = snapshot.track?.duration, duration > 0 {
                progress(snapshot: snapshot, duration: duration)
            }

            transport(snapshot: snapshot, layout: layout)

            if model.showsVolume || model.showsFadeOutButton {
                HStack(spacing: 10) {
                    if model.showsVolume {
                        volumeRow(snapshot: snapshot)
                    } else {
                        Spacer(minLength: 0)
                    }
                    if model.showsFadeOutButton {
                        fadeOutButton(snapshot: snapshot)
                    }
                }
            }

            if let error = hub.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !controlsEnabled {
                Text("Controls work in Live Mode.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }

    private func nowPlaying(snapshot: MusicPlayerSnapshot, layout: Layout) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(snapshot.track?.title.nonEmpty ?? "Nothing loaded")
                .font(layout.isLarge ? .title2.weight(.semibold) : .headline)
                .lineLimit(2)
                .foregroundStyle(snapshot.track == nil ? .secondary : .primary)
                .contentTransition(.opacity)
            if let artist = snapshot.track?.artist.nonEmpty {
                Text(artist)
                    .font(layout.isLarge ? .body : .callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let from = snapshot.contextName?.nonEmpty {
                Text(from)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .accessibilityLabel("Playing from \(from)")
            }
            // Drops the shuffle icon, then the computer, before anything gets cut off.
            ViewThatFits(in: .horizontal) {
                statusLine(snapshot, showsDevice: true, showsShuffle: true).fixedSize()
                statusLine(snapshot, showsDevice: true, showsShuffle: false).fixedSize()
                statusLine(snapshot, showsDevice: false, showsShuffle: false)
            }
            .padding(.top, 2)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: snapshot.track?.title)
    }

    /// Playing state, then where it's playing, then shuffle: the operator's at-a-glance line.
    private func statusLine(_ snapshot: MusicPlayerSnapshot, showsDevice: Bool, showsShuffle: Bool) -> some View {
        let state: (text: String, color: Color) = {
            if hub.isFading { return ("Fading", .orange) }
            switch snapshot.playback {
            case .playing: return ("Playing", .green)
            case .paused: return ("Paused", .secondary)
            case .stopped: return ("Stopped", .secondary)
            }
        }()
        return HStack(spacing: 6) {
            Circle()
                .fill(state.color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(state.text)
                .foregroundStyle(.secondary)
            if showsDevice {
                Text("\u{00B7}")
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
                Label(snapshot.deviceName ?? model.app.appName,
                      systemImage: model.app.isOnThisMac ? "desktopcomputer" : "hifispeaker.fill")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.secondary)
            }
            if showsShuffle && snapshot.shuffling {
                Image(systemName: "shuffle")
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Shuffle on")
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    /// The album art with a soft glow of its own colours underneath, as Now Playing does.
    private func artwork(_ url: URL?, size: CGFloat) -> some View {
        let radius = max(6, size * 0.06)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            shape.fill(Color.primary.opacity(0.08))
            Image(systemName: "music.note")
                .font(.system(size: size * 0.32, weight: .light))
                .foregroundStyle(.tertiary)
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().transition(.opacity)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .background {
            if let url, !reduceTransparency, !isLANSnapshotRendering {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                            .frame(width: size, height: size)
                            .clipShape(shape)
                            .blur(radius: size * 0.12)
                            .opacity(0.55)
                            .offset(y: size * 0.05)
                            .scaleEffect(0.94)
                    }
                }
            }
        }
        .shadow(color: .black.opacity(0.25), radius: size * 0.05, y: size * 0.02)
        .accessibilityHidden(true)
    }

    private func progress(snapshot: MusicPlayerSnapshot, duration: Double) -> some View {
        TimelineView(.periodic(from: .now, by: snapshot.isPlaying ? 0.5 : 3600)) { context in
            let position = min(snapshot.position(at: context.date), duration)
            VStack(spacing: 4) {
                Capsule()
                    .fill(Color.primary.opacity(0.15))
                    .frame(height: 4)
                    .overlay(alignment: .leading) {
                        GeometryReader { bar in
                            Capsule()
                                .fill(Color.primary.opacity(0.8))
                                .frame(width: max(4, bar.size.width * position / duration))
                        }
                    }
                HStack {
                    Text(MusicFade.clock(position))
                    Spacer()
                    Text("\u{2212}" + MusicFade.clock(max(0, duration - position)))
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Position")
            .accessibilityValue("\(MusicFade.clock(position)) of \(MusicFade.clock(duration))")
        }
    }

    private func transport(snapshot: MusicPlayerSnapshot, layout: Layout) -> some View {
        let playSize: CGFloat = layout.isLarge ? 54 : 42
        return HStack(spacing: layout.isLarge ? 28 : 18) {
            Spacer(minLength: 0)
            transportButton("backward.fill", label: "Previous Track", size: playSize) {
                hub.send(.previous, source: "Music tile")
            }
            Button {
                hub.send(.toggle, source: "Music tile")
            } label: {
                Image(systemName: snapshot.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: playSize * 0.4, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
                    // The play triangle looks left of centre without a nudge.
                    .offset(x: snapshot.isPlaying ? 0 : playSize * 0.04)
                    .foregroundStyle(.background)
                    .frame(width: playSize, height: playSize)
                    .background(Circle().fill(Color.primary))
                    .contentShape(Circle())
            }
            .buttonStyle(MusicTransportButtonStyle())
            .disabled(!controlsEnabled)
            .accessibilityLabel(snapshot.isPlaying ? "Pause" : "Play")
            transportButton("forward.fill", label: "Next Track", size: playSize) {
                hub.send(.next, source: "Music tile")
            }
            Spacer(minLength: 0)
        }
    }

    private func transportButton(_ systemImage: String, label: String, size: CGFloat,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: max(44, size), height: max(44, size))
                .contentShape(Circle())
        }
        .buttonStyle(MusicTransportButtonStyle(showsPressedFill: true))
        .disabled(!controlsEnabled)
        .accessibilityLabel(label)
    }

    /// Starts one of the player's playlists (on the chosen computer, for the Spotify account).
    /// The list loads the first time the tile shows.
    private func playlistsMenu(snapshot: MusicPlayerSnapshot) -> some View {
        Menu {
            if hub.playlists.isEmpty {
                Text(hub.playlistProblem ?? (hub.isLoadingPlaylists ? "Loading\u{2026}" : "No playlists."))
            } else {
                ForEach(hub.playlists) { playlist in
                    Button {
                        hub.send(.playItem(uri: playlist.uri), source: "Music tile")
                    } label: {
                        if playlist.uri == snapshot.contextURI {
                            Label(playlist.name, systemImage: "speaker.wave.2.fill")
                        } else {
                            Text(playlist.name)
                        }
                    }
                }
            }
            Divider()
            Button("Reload Playlists") { hub.loadPlaylists(force: true) }
        } label: {
            Image(systemName: "music.note.list")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 32, height: 32)
                .background(Circle().fill(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(!controlsEnabled)
        .accessibilityLabel("Playlists")
        .help("Play a playlist")
        .onAppear { hub.loadPlaylists() }
    }

    private func fadeOutButton(snapshot: MusicPlayerSnapshot) -> some View {
        Button {
            if hub.isFading {
                hub.cancelFade()
            } else {
                hub.send(.fade(to: 0, seconds: model.fadeOutSeconds, pauseAtEnd: true, restoreVolume: true), source: "Music tile")
            }
        } label: {
            // The words when there's room, the icon alone when the tile is narrow.
            ViewThatFits(in: .horizontal) {
                Label(fadeTitle, systemImage: fadeSymbol)
                    .labelStyle(.titleAndIcon)
                    .fixedSize()
                Label(fadeTitle, systemImage: fadeSymbol)
                    .labelStyle(.iconOnly)
            }
            .font(.callout.weight(.medium))
            .lineLimit(1)
            .frame(minHeight: 24)
            .padding(.horizontal, 2)
        }
        .accessibilityLabel(fadeTitle)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(hub.isFading ? .orange : nil)
        .layoutPriority(1)
        .disabled(!controlsEnabled || (!snapshot.isPlaying && !hub.isFading))
        .help("Fade to silence over \(MusicFade.secondsText(model.fadeOutSeconds)), then pause and put the volume back")
    }

    private var fadeTitle: String { hub.isFading ? "Stop Fade" : "Fade Out" }
    private var fadeSymbol: String { hub.isFading ? "stop.fill" : "speaker.wave.1.fill" }

    private func volumeRow(snapshot: MusicPlayerSnapshot) -> some View {
        let current = Double(snapshot.volume ?? 0)
        let shown = draggingVolume ?? current
        return HStack(spacing: 8) {
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { draggingVolume ?? current },
                    set: { draggingVolume = $0 }
                ),
                in: 0...100,
                onEditingChanged: { editing in
                    if !editing, let value = draggingVolume {
                        hub.send(.setVolume(Int(value.rounded())), source: "Music tile")
                        draggingVolume = nil
                    }
                }
            )
            .controlSize(.small)
            .tint(.primary.opacity(0.8))
            .frame(minWidth: 80)
            .disabled(!controlsEnabled || snapshot.volume == nil)
            .accessibilityLabel("Volume")
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("\(Int(shown.rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 24, alignment: .trailing)
        }
    }

    // MARK: Setup states

    private func setupState(_ title: String, systemImage: String, hint: String?, button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            ModuleEmptyState(title, systemImage: systemImage, hint: hint)
                .fixedSize(horizontal: false, vertical: true)
            if isLANSnapshotRendering {
                EmptyView()
            } else if controlsEnabled {
                Button(button, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            } else {
                // While editing, a click selects the tile instead of reaching this button,
                // so point to the same button in the tile's settings.
                Text("Use \u{201C}\(button)\u{201D} in the tile\u{2019}s settings, or in Live Mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

}

/// Round transport buttons: they sink a little under the finger (never below 0.95) and dim
/// when they can't be used. Next and Previous also show a faint circle while pressed.
private struct MusicTransportButtonStyle: ButtonStyle {
    var showsPressedFill = false

    func makeBody(configuration: Configuration) -> some View {
        TransportLabel(configuration: configuration, showsPressedFill: showsPressedFill)
    }

    private struct TransportLabel: View {
        let configuration: ButtonStyleConfiguration
        let showsPressedFill: Bool
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .background {
                    if showsPressedFill {
                        Circle().fill(Color.primary.opacity(configuration.isPressed ? 0.12 : 0))
                    }
                }
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .opacity(isEnabled ? 1 : 0.4)
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
        }
    }
}

extension MusicPlayerTileView {
    static func openAutomationSettings() {
        #if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Settings status

/// The tile settings' status row: whether Relay can control the app, with the same setup
/// button the tile shows. The tile's own button only takes clicks in Live Mode (or with
/// Allow while editing on), so setup has to be reachable from the settings too.
struct MusicPlayerSetupStatusView: View {
    let app: MusicPlayerApp
    /// The row's name ("Status"; "Spotify app" where several players are listed).
    var label: String = "Status"
    @ObservedObject var hub: MusicPlayerHub

    init(app: MusicPlayerApp, label: String = "Status", hub: MusicPlayerHub? = nil) {
        self.app = app
        self.label = label
        self.hub = hub ?? .hub(for: app)
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            ModuleSettingsRow(label) {
                Label(status.text, systemImage: status.symbol)
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(status.isReady ? Color.green : Color.secondary)
                    .lineLimit(1)
            }
            if let button = status.buttonTitle {
                Button(button, action: perform)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .onAppear { hub.startMonitoring() }
    }

    private var status: MusicPlayerSetupStatus { MusicPlayerSetupStatus(app: app, hub: hub) }

    private func perform() { status.perform() }
}

/// What a player's setup looks like now, and the one button that moves it along: shared by
/// the tile settings' status row and Settings › Music.
struct MusicPlayerSetupStatus {
    let app: MusicPlayerApp
    let hub: MusicPlayerHub

    var text: String {
        switch hub.snapshot.availability {
        case .unsupported: return "Only on a Mac"
        case .notInstalled: return "Not installed"
        case .notRunning: return "Not open"
        case .needsPermission: return "Not allowed yet"
        case .permissionDenied: return "Turned off in System Settings"
        case .signedOut: return "Not signed in"
        case .deviceOffline: return hub.snapshot.deviceName.map { "\($0) is offline" } ?? "Not playing anywhere"
        case .ready:
            if let device = hub.snapshot.deviceName { return "Connected to \(device)" }
            return app.isOnThisMac ? "Allowed" : "Connected"
        }
    }

    var symbol: String {
        switch hub.snapshot.availability {
        case .unsupported: return "desktopcomputer"
        case .notInstalled: return "xmark.circle"
        case .notRunning: return "moon.zzz"
        case .needsPermission: return "lock.open"
        case .permissionDenied: return "lock"
        case .signedOut: return "person.crop.circle"
        case .deviceOffline: return "wifi.slash"
        case .ready: return "checkmark.circle.fill"
        }
    }

    var isReady: Bool { hub.snapshot.availability == .ready }

    /// Needs the person to do something (as opposed to waiting on an app to open).
    var needsAttention: Bool {
        [.needsPermission, .permissionDenied, .notInstalled].contains(hub.snapshot.availability)
    }

    /// Nil when nothing here helps (signing in has its own button in Settings › Music).
    var buttonTitle: String? {
        switch hub.snapshot.availability {
        case .notRunning: return "Open \(app.appName)"
        case .needsPermission: return "Allow Control"
        case .permissionDenied: return "Open System Settings"
        case .deviceOffline: return "Check Again"
        default: return nil
        }
    }

    func perform() {
        switch hub.snapshot.availability {
        case .notRunning: hub.openApp()
        case .needsPermission: hub.requestPermission()
        case .permissionDenied: MusicPlayerTileView.openAutomationSettings()
        case .deviceOffline: hub.refresh()
        default: break
        }
    }
}
