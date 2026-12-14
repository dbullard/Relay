import SwiftUI

/// Settings for one music command (the Music Player automation node and Button tile
/// actions): what to do, and the playlist, volume or fade length it needs.
struct MusicActionSettingsView: View {
    @Binding var config: MusicActionConfig

    /// Typed text for the item, kept while it's being edited so a half-pasted link isn't
    /// thrown away; written to the config as typed.
    @State private var itemDraft: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Player") {
                GraphPicker("Player", selection: $config.app) {
                    ForEach(MusicPlayerApp.onThisMac) { app in
                        Text(app.pickerTitle).tag(app)
                    }
                    Divider()
                    ForEach(MusicPlayerApp.throughAccount) { app in
                        Text(app.pickerTitle).tag(app)
                    }
                }
                .labelsHidden()
            }

            row("Command") {
                GraphPicker("Command", selection: $config.kind) {
                    ForEach(MusicActionConfig.Kind.allCases) { kind in
                        Text(kind == .playItem && !config.app.playsLinks ? "Play Playlist" : kind.title).tag(kind)
                    }
                }
                .labelsHidden()
            }

            if config.kind == .playItem, config.app.supportsPlaylists {
                row("Playlist") {
                    MusicPlaylistMenu(app: config.app, selectedURI: selectedURI) { playlist in
                        itemDraft = nil
                        var v = config
                        v.item = playlist.uri
                        config = v
                    }
                }
            }

            if config.kind == .playItem, config.app.playsLinks {
                row("Link") {
                    TextField("Spotify link or URI", text: Binding(
                        get: { itemDraft ?? config.item },
                        set: { text in
                            itemDraft = text
                            var v = config
                            v.item = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            config = v
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                }
                if let problem = itemProblem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                } else if config.app.playsLinks, let uri = SpotifyURI.normalize(config.item), let kind = SpotifyURI.kindName(uri) {
                    Text("Plays the \(kind) from the start.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if config.kind.needsVolume {
                row("Volume") {
                    Stepper(value: $config.volume, in: 0...100, step: 5) {
                        Text("\(config.volume)%")
                            .font(.callout.monospacedDigit())
                    }
                }
            }

            if config.kind.needsSeconds {
                row("Over") {
                    Stepper(value: $config.seconds, in: 0...MusicActionConfig.maxSeconds, step: 1) {
                        Text(MusicFade.secondsText(config.seconds))
                            .font(.callout.monospacedDigit())
                    }
                }
            }

            if config.kind == .fadeOut {
                Toggle("Put the volume back after pausing", isOn: $config.restoreVolume)
                    .font(.caption)
            }

            Text(footnote)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var selectedURI: String? {
        config.app == .appleMusic ? AppleMusicURI.normalize(config.item) : SpotifyURI.normalize(config.item)
    }

    private var itemProblem: String? {
        guard case .failure(let error) = config.command else { return nil }
        return error.errorDescription
    }

    private var footnote: String {
        switch config.kind {
        case .playItem where config.app == .appleMusic:
            return "Plays one of the Music app\u{2019}s playlists on this Mac, from the start."
        case .playItem where config.app == .spotifyAccount:
            return "Choose one of the account\u{2019}s playlists, or paste a link: in Spotify, Share \u{203A} Copy link to playlist (or album, or song)."
        case .playItem:
            return "In Spotify, choose Share \u{203A} Copy link to playlist (or album, or song) and paste it here."
        case .fadeOut:
            return config.restoreVolume
                ? "Fades to silence, pauses, then puts \(config.app.appName)\u{2019}s volume back so the next Play isn\u{2019}t silent."
                : "Fades to silence and pauses. \(config.app.appName)\u{2019}s volume stays at 0."
        case .fadeIn:
            return "Sets \(config.app.appName)\u{2019}s volume to 0, plays, then fades up."
        default:
            switch config.app {
            case .spotify:
                return "Controls the Spotify app on the Mac that runs automations. Spotify must be open."
            case .appleMusic:
                return "Controls the Music app on the Mac that runs automations. Music must be open."
            case .spotifyAccount:
                return "Controls Spotify on the computer chosen in Settings \u{203A} Music, through the signed-in account. Spotify must be open there."
            }
        }
    }

    private func row<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.caption)
                .opacity(0.8)
                .frame(width: 64, alignment: .leading)
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A menu of a player's playlists (the signed-in Spotify account's, or the Music app's on
/// this Mac). Shows the chosen one's name, and loads the list when it first appears.
struct MusicPlaylistMenu: View {
    /// The URI chosen now, if any.
    var selectedURI: String?
    var onPick: (MusicPlaylist) -> Void

    @ObservedObject private var hub: MusicPlayerHub

    init(app: MusicPlayerApp, selectedURI: String?, onPick: @escaping (MusicPlaylist) -> Void) {
        self.selectedURI = selectedURI
        self.onPick = onPick
        _hub = ObservedObject(wrappedValue: .hub(for: app))
    }

    var body: some View {
        Menu {
            if hub.playlists.isEmpty {
                Text(emptyText)
            } else {
                ForEach(hub.playlists) { playlist in
                    Button {
                        onPick(playlist)
                    } label: {
                        if playlist.uri == selectedURI {
                            Label(playlist.name, systemImage: "checkmark")
                        } else {
                            Text(playlist.name)
                        }
                    }
                }
            }
            Divider()
            Button("Reload Playlists") { hub.loadPlaylists(force: true) }
        } label: {
            Text(title)
                .lineLimit(1)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("Playlist")
        .accessibilityValue(title)
        .onAppear { hub.loadPlaylists() }
        .help(hub.playlistProblem ?? "")
    }

    private var title: String {
        if let selectedURI, let match = hub.playlists.first(where: { $0.uri == selectedURI }) {
            return match.name
        }
        if hub.isLoadingPlaylists && hub.playlists.isEmpty { return "Loading\u{2026}" }
        if hub.playlistProblem != nil && hub.playlists.isEmpty { return "Playlists unavailable" }
        return "Choose\u{2026}"
    }

    private var emptyText: String {
        if let problem = hub.playlistProblem { return problem }
        if hub.isLoadingPlaylists { return "Loading\u{2026}" }
        return "No playlists."
    }
}
