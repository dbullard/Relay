import SwiftUI

/// The bar a collapsing tile folds to: its name, a short status and an arrow.
struct TileFoldBar: View {
    let tile: DashboardTileModel
    let name: String
    let isFolded: Bool
    let isLiveMode: Bool
    let onToggle: () -> Void

    private var style: TileTitleStyle { tile.titleStyle ?? .standard }
    private var pointsUp: Bool { Self.chevronPointsUp(collapse: tile.collapse ?? .down, isFolded: isFolded) }

    /// The arrow points the way the tile will move.
    static func chevronPointsUp(collapse: TileCollapse, isFolded: Bool) -> Bool {
        (collapse == .up) == isFolded
    }

    var body: some View {
        Group {
            if isLiveMode {
                Button(action: onToggle) {
                    row {
                        chevron
                            .padding(.trailing, TileFoldBarFace.trailingInset)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(TileFoldBarButtonStyle())
                .accessibilityValue(isFolded ? "collapsed" : "expanded")
            } else {
                // The rest of the bar selects, drags and renames the tile, as its name row does.
                row {
                    Button(action: onToggle) {
                        chevron
                            .frame(width: 44, height: tile.titleHeaderHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TileFoldBarButtonStyle())
                    .accessibilityLabel(isFolded ? "Open \(name)" : "Fold \(name)")
                }
            }
        }
        .frame(height: tile.titleHeaderHeight)
    }

    private func row(@ViewBuilder trailing: () -> some View) -> some View {
        TileFoldBarStatusReader(tile: tile, name: name, style: style, trailing: trailing())
    }

    private var chevron: some View {
        Image(systemName: "chevron.down")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white.opacity(0.75))
            .rotationEffect(.degrees(pointsUp ? 180 : 0))
            .frame(width: TileFoldBarFace.chevronWidth)
    }
}

private struct TileFoldBarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay {
                Color.white.opacity(configuration.isPressed ? 0.14 : 0)
                    .allowsHitTesting(false)
            }
    }
}

/// Reads the tile's buttons and music, so a change there redraws this and not the tile.
private struct TileFoldBarStatusReader<Trailing: View>: View {
    let tile: DashboardTileModel
    let name: String
    let style: TileTitleStyle
    let trailing: Trailing

    private var musicApps: [MusicPlayerApp] {
        (tile.modules ?? []).compactMap { module in
            guard case .musicPlayer(let model) = module.kind else { return nil }
            return model.app
        }
    }

    var body: some View {
        let buttons = ButtonBarState.all(
            in: tile,
            store: .shared,
            isLogging: SPLLoggingManager.shared.settings.isLogging
        )
        let apps = musicApps
        if apps.isEmpty {
            row(buttons: buttons, music: [])
        } else {
            TileFoldBarMusicReader(apps: apps) { music in
                row(buttons: buttons, music: music)
            }
        }
    }

    private func row(buttons: [ButtonBarState], music: [MusicBarState]) -> some View {
        let status = TileBarStatus.make(buttons: buttons, music: music)
        return HStack(spacing: 0) {
            TileFoldBarFace(
                name: name,
                style: style,
                status: status,
                isPlaying: music.contains { $0.playback == .playing && !$0.isFading }
            )
            .padding(.leading, TileFoldBarFace.leadingInset)
            .padding(.trailing, TileFoldBarFace.chevronGap)
            trailing
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TileFoldBarFace.background(style: style, status: status))
    }
}

private struct TileFoldBarMusicReader<Content: View>: View {
    let apps: [MusicPlayerApp]
    @ViewBuilder let content: ([MusicBarState]) -> Content

    @ObservedObject private var spotify = MusicPlayerHub.shared
    @ObservedObject private var account = MusicPlayerHub.account
    @ObservedObject private var appleMusic = MusicPlayerHub.appleMusic

    var body: some View {
        // Two modules for the same player say the same thing, so each player counts once.
        let shown = MusicPlayerHub.all.filter { apps.contains($0.app) }
        content(shown.map { hub in
            MusicBarState(
                playback: hub.snapshot.playback,
                trackTitle: hub.snapshot.track?.title,
                isFading: hub.isFading,
                failed: hub.lastError != nil
            )
        })
    }
}

/// The bar's words. The name gives way before the status does, and a failure gets its own line.
struct TileFoldBarFace: View {
    let name: String
    let style: TileTitleStyle
    let status: TileBarStatus
    let isPlaying: Bool

    static let leadingInset: CGFloat = 14
    static let trailingInset: CGFloat = 12
    static let chevronWidth: CGFloat = 16
    static let chevronGap: CGFloat = 10
    /// The width the bar needs besides its words.
    static let chromeWidth = leadingInset + chevronGap + chevronWidth + trailingInset
    static let messageSize: CGFloat = 14
    static let messageMinimumScale: CGFloat = 0.8

    static func background(style: TileTitleStyle, status: TileBarStatus) -> Color {
        if case .failure = status { return Color(red: 0.48, green: 0.11, blue: 0.09) }
        return style.style == .bar ? style.barColor.swiftUIColor : Color.white.opacity(0.1)
    }

    var body: some View {
        switch status {
        case .none:
            title
        case .info(let text):
            HStack(spacing: 10) {
                title
                    .frame(minWidth: 56)
                HStack(spacing: 6) {
                    if isPlaying {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)
                    }
                    Text(text)
                        .font(.system(size: 13, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .layoutPriority(1)
            }
        case .failure(let message):
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .accessibilityHidden(true)
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                Text(message)
                    .font(.system(size: Self.messageSize, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(Self.messageMinimumScale)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var title: some View {
        Text(name)
            .font(.system(size: style.fontSize, weight: style.fontWeight.swiftUIFontWeight))
            .foregroundStyle(style.color.swiftUIColor)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How the rename field sits on a tile's name row or bar, so the name stays put as it's edited.
struct TileRenameFieldLook: Equatable {
    var inset: CGFloat
    var alignment: TextJustificationStyle
    /// Covers the bar, whose name and status would show through behind the typing.
    var coversBar: Bool

    init(tile: DashboardTileModel) {
        coversBar = tile.collapse != nil
        inset = coversBar ? TileFoldBarFace.leadingInset : max(10, tile.resolvedContentPadding)
        alignment = coversBar ? .leading : (tile.titleStyle ?? .standard).alignment
    }
}

/// Folding hides whatever has the keyboard, so typing must stop going there.
@MainActor
enum TileFoldKeyboard {
    static func release() {
        #if os(macOS)
        DeleteKeyCatcher.takeKeyboard(in: NSApp.windows)
        #else
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
    }
}
