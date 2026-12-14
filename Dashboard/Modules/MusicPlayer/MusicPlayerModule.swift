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

    private var player: some View {
        let snapshot = hub.snapshot
        let model = model
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                if model.showsArtwork {
                    artwork(snapshot.track?.artworkURL)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.track?.title.nonEmpty ?? "Nothing loaded")
                        .font(.headline)
                        .lineLimit(2)
                        .foregroundStyle(snapshot.track == nil ? .secondary : .primary)
                    if let artist = snapshot.track?.artist.nonEmpty {
                        Text(artist)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let from = snapshot.contextName?.nonEmpty {
                        Text("From \(from)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .accessibilityLabel("Playing from \(from)")
                    }
                    Text(statusLine(snapshot))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let duration = snapshot.track?.duration, duration > 0 {
                progress(snapshot: snapshot, duration: duration)
            }

            transport(snapshot: snapshot)

            if model.showsVolume || model.showsFadeOutButton {
                HStack(spacing: 8) {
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
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.yellow)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !controlsEnabled {
                Text("Controls work in Live Mode.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(10)
    }

    private func statusLine(_ snapshot: MusicPlayerSnapshot) -> String {
        if hub.isFading { return "Fading\u{2026}" }
        var parts: [String] = [snapshot.deviceName ?? model.app.appName]
        switch snapshot.playback {
        case .playing: parts.append("Playing")
        case .paused: parts.append("Paused")
        case .stopped: parts.append("Stopped")
        }
        if snapshot.shuffling { parts.append("Shuffle") }
        return parts.joined(separator: " \u{00B7} ")
    }

    private func artwork(_ url: URL?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        return ZStack {
            shape.fill(Color.primary.opacity(0.08))
            Image(systemName: "music.note")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: reduceMotion ? nil : .easeOut(duration: 0.2))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().transition(.opacity)
                    }
                }
            }
        }
        .frame(width: 56, height: 56)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .accessibilityHidden(true)
    }

    private func progress(snapshot: MusicPlayerSnapshot, duration: Double) -> some View {
        TimelineView(.periodic(from: .now, by: snapshot.isPlaying ? 0.5 : 3600)) { context in
            let position = snapshot.position(at: context.date)
            VStack(spacing: 2) {
                ProgressView(value: min(position, duration), total: duration)
                    .progressViewStyle(.linear)
                    .tint(.primary.opacity(0.7))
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

    private func transport(snapshot: MusicPlayerSnapshot) -> some View {
        HStack(spacing: 8) {
            transportButton("backward.fill", label: "Previous Track") { hub.send(.previous, source: "Music tile") }
            transportButton(snapshot.isPlaying ? "pause.fill" : "play.fill",
                            label: snapshot.isPlaying ? "Pause" : "Play", prominent: true,
                            // The play triangle looks left of centre without a nudge.
                            opticalOffset: snapshot.isPlaying ? 0 : 1.5) {
                hub.send(.toggle, source: "Music tile")
            }
            transportButton("forward.fill", label: "Next Track") { hub.send(.next, source: "Music tile") }
            if model.app.supportsPlaylists && model.showsPlaylists {
                playlistsMenu(snapshot: snapshot)
            }
        }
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
                .font(.body)
                .frame(minWidth: 28, minHeight: 36)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.bordered)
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
            Text(hub.isFading ? "Stop Fade" : "Fade Out")
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .frame(minHeight: 28)
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .disabled(!controlsEnabled || (!snapshot.isPlaying && !hub.isFading))
        .help("Fade to silence over \(MusicFade.secondsText(model.fadeOutSeconds)), then pause and put the volume back")
    }

    private func transportButton(_ systemImage: String, label: String, prominent: Bool = false,
                                 opticalOffset: CGFloat = 0, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(prominent ? .title3 : .body)
                .contentTransition(.symbolEffect(.replace))
                .offset(x: opticalOffset)
                .frame(maxWidth: .infinity, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(prominent ? .accentColor : nil)
        .disabled(!controlsEnabled)
        .accessibilityLabel(label)
    }

    private func volumeRow(snapshot: MusicPlayerSnapshot) -> some View {
        let current = Double(snapshot.volume ?? 0)
        return HStack(spacing: 6) {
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
            .disabled(!controlsEnabled || snapshot.volume == nil)
            .accessibilityLabel("Volume")
            Text("\(Int((draggingVolume ?? current).rounded()))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 26, alignment: .trailing)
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
