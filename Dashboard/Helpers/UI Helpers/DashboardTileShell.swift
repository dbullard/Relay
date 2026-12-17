import SwiftUI

struct DashboardTileShell<Content: View>: View {
    let tile: DashboardTileModel
    let size: CGSize
    let cornerRadius: CGFloat
    let activeSnapEdges: Set<DashboardTileSnapEdge>
    let isLiveMode: Bool
    /// Only the bar of a collapsing tile shows.
    let isFolded: Bool
    /// The rename field is over the name row or bar.
    let isRenaming: Bool
    let onToggleFold: () -> Void
    /// What the header row shows when the tile's name is on, or the bar's name.
    let titleText: String
    let content: Content

    init(
        tile: DashboardTileModel,
        titleText: String,
        size: CGSize,
        cornerRadius: CGFloat,
        activeSnapEdges: Set<DashboardTileSnapEdge>,
        isLiveMode: Bool,
        isFolded: Bool,
        isRenaming: Bool = false,
        onToggleFold: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.tile = tile
        self.titleText = titleText
        self.size = size
        self.cornerRadius = cornerRadius
        self.activeSnapEdges = activeSnapEdges
        self.isLiveMode = isLiveMode
        self.isFolded = isFolded
        self.isRenaming = isRenaming
        self.onToggleFold = onToggleFold
        self.content = content()
    }

    var body: some View {
        // One view tree whether the tile is open, folded or shows its name: the modules are
        // always laid out at full size and stay mounted, so folding never restarts a meter,
        // a video or a web page.
        let moduleArea = tile.moduleAreaSize(for: size)
        let shown = TileFoldLayout.shownRect(tile: tile, size: size, isFolded: isFolded)
        let opensUp = tile.collapse == .up
        content
            .frame(width: moduleArea.width, height: moduleArea.height, alignment: .topLeading)
            .padding(opensUp ? .bottom : .top, tile.titleHeaderHeight)
            .opacity(isFolded ? 0 : 1)
            .disabled(isFolded)
            .allowsHitTesting(!isFolded)
            .accessibilityHidden(isFolded)
            .frame(width: shown.width, height: shown.height, alignment: opensUp ? .bottom : .top)
            .overlay(alignment: opensUp ? .bottom : .top) {
                // The rename field is partly see-through, so the old name would show behind it.
                header.opacity(isRenaming ? 0 : 1)
            }
            .background(
                DashboardTileBackgroundFill(
                    tile: tile,
                    cornerRadius: cornerRadius
                )
            )
            .background {
                // An open tile can cover others. Black is the canvas color, so a see-through
                // tile looks the same as before but stays readable on top of them.
                if tile.collapse != nil {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).fill(.black)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if let border = tile.border {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(border.color.swiftUIColor, lineWidth: border.width)
                        .allowsHitTesting(false)
                }
            }
            .background {
                // Behind the clip, so it can spread past the tile's edge.
                if let glow = tile.glow {
                    DashboardTileGlow(glow: glow, cornerRadius: cornerRadius)
                }
            }
            .overlay {
                DashboardTileSnapHighlightOverlay(
                    activeEdges: activeSnapEdges,
                    isLiveMode: isLiveMode
                )
            }
    }

    @ViewBuilder
    private var header: some View {
        if tile.collapse != nil {
            TileFoldBar(
                tile: tile,
                name: titleText,
                isFolded: isFolded,
                isLiveMode: isLiveMode,
                onToggle: onToggleFold
            )
        } else if tile.showsTitle {
            DashboardTileTitleHeader(
                text: titleText,
                style: tile.titleStyle ?? .standard,
                contentPadding: tile.resolvedContentPadding
            )
        }
    }
}

/// A tile's glow, drawn only outside the tile: a see-through tile shows what's behind it,
/// not the glow's color. It doesn't depend on the tile's content, so a module that redraws
/// often doesn't redraw the glow.
struct DashboardTileGlow: View {
    let glow: TileGlow
    let cornerRadius: CGFloat

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let color = glow.color.swiftUIColor
        shape
            .fill(color)
            .shadow(color: color.opacity(glow.strength.opacity), radius: glow.strength.radius)
            .mask {
                Rectangle()
                    .padding(-glow.strength.radius * 3)
                    .overlay {
                        shape.blendMode(.destinationOut)
                    }
                    .compositingGroup()
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
