import SwiftUI

/// Settings for one music command (the Music Player automation node and Button tile
/// actions): what to do, and the playlist, volume or fade length it needs.
struct MusicActionSettingsView: View {
    @Binding var config: MusicActionConfig
    var showsHeader = true

    /// Typed text for the item, kept while it's being edited so a half-pasted link isn't
    /// thrown away; written to the config as typed.
    @State private var itemDraft: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHeader {
                Text(config.app.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            row("Command") {
                GraphPicker("Command", selection: $config.kind) {
                    ForEach(MusicActionConfig.Kind.allCases) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                .labelsHidden()
            }

            if config.kind == .playItem {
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
                } else if let uri = SpotifyURI.normalize(config.item), let kind = SpotifyURI.kindName(uri) {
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

    private var itemProblem: String? {
        guard case .failure(let error) = config.command else { return nil }
        return error.errorDescription
    }

    private var footnote: String {
        switch config.kind {
        case .playItem:
            return "In \(config.app.title), choose Share \u{203A} Copy link to playlist (or album, or song) and paste it here."
        case .fadeOut:
            return config.restoreVolume
                ? "Fades to silence, pauses, then puts \(config.app.title)\u{2019}s volume back so the next Play isn\u{2019}t silent."
                : "Fades to silence and pauses. \(config.app.title)\u{2019}s volume stays at 0."
        case .fadeIn:
            return "Sets \(config.app.title)\u{2019}s volume to 0, plays, then fades up."
        default:
            return "Controls the \(config.app.title) app on the Mac that runs automations. \(config.app.title) must be open."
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
