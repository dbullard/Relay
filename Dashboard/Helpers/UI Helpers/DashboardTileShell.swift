import SwiftUI

struct DashboardTileShell<Content: View>: View {
    let tile: DashboardTileModel
    let size: CGSize
    let cornerRadius: CGFloat
    let activeSnapEdges: Set<DashboardTileSnapEdge>
    let isLiveMode: Bool
    /// What the header row shows when the tile's name is on.
    let titleText: String
    let content: Content

    init(
        tile: DashboardTileModel,
        titleText: String,
        size: CGSize,
        cornerRadius: CGFloat,
        activeSnapEdges: Set<DashboardTileSnapEdge>,
        isLiveMode: Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.tile = tile
        self.titleText = titleText
        self.size = size
        self.cornerRadius = cornerRadius
        self.activeSnapEdges = activeSnapEdges
        self.isLiveMode = isLiveMode
        self.content = content()
    }

    var body: some View {
        // One VStack whether or not the name shows, so turning it on or off doesn't
        // rebuild the modules.
        VStack(spacing: 0) {
            if tile.showsTitle {
                DashboardTileTitleHeader(
                    text: titleText,
                    style: tile.titleStyle ?? .standard,
                    contentPadding: tile.resolvedContentPadding
                )
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
            .frame(
                width: size.width,
                height: size.height,
                alignment: .topLeading
            )
            .background(
                DashboardTileBackgroundFill(
                    tile: tile,
                    cornerRadius: cornerRadius
                )
            )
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
