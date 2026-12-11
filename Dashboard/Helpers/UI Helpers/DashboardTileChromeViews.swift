import SwiftUI

struct ModuleCornerClip: ViewModifier {
    let radius: CGFloat
    let style: ModuleCornerStyle
    let enabled: Bool
    /// Space added inside the clip so the module's content stays clear of the tile's edge
    /// and corners (`DashboardModuleLayoutPlan.contentInsets`).
    var insets: EdgeInsets = EdgeInsets()

    func body(content: Content) -> some View {
        if enabled {
            content
                .padding(insets)
                .clipShape(
                    ModuleCorners(
                        radius: radius,
                        style: style
                    )
                )
        } else {
            content.padding(insets)
        }
    }
}

/// The text a tile's header row shows.
enum TileTitleHeader {
    /// The tile's name, or "Tile 3" by position when it has none, with the style's
    /// capitalization applied.
    static func text(name: String, index: Int?, capitalization: TextCapitalizationStyle) -> String {
        let shown = TileEditorCopy.displayName(tileName: name, index: index)
        switch capitalization {
        case .normal: return shown
        case .uppercase: return shown.uppercased()
        case .lowercase: return shown.lowercased()
        case .titlecase: return shown.capitalized
        }
    }

    /// Whether a tap lands in the name row. `tapY` and `tileTopY` share one space:
    /// the tile's tap gesture sits outside the offset that places it on the canvas.
    static func isInNameRow(tapY: CGFloat, tileTopY: CGFloat, headerHeight: CGFloat) -> Bool {
        let y = tapY - tileTopY
        return y >= 0 && y < headerHeight
    }

    /// Where the name sits in its row. The header and the in-place editor share it, so
    /// the text stays put when a double-click turns the name into a field.
    static func frameAlignment(for alignment: TextJustificationStyle) -> Alignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    static func textAlignment(for alignment: TextJustificationStyle) -> TextAlignment {
        switch alignment {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

/// The tile's name as a row across the top of the tile. The modules sit below it, so it
/// never covers them. Its height is exactly `style.headerHeight`, which module layout
/// takes off the tile's height.
struct DashboardTileTitleHeader: View {
    let text: String
    let style: TileTitleStyle
    let contentPadding: CGFloat

    private var horizontalInset: CGFloat { max(10, contentPadding) }

    private var frameAlignment: Alignment { TileTitleHeader.frameAlignment(for: style.alignment) }
    private var textAlignment: TextAlignment { TileTitleHeader.textAlignment(for: style.alignment) }

    var body: some View {
        let label = Text(text)
            .font(.system(size: style.fontSize, weight: style.fontWeight.swiftUIFontWeight))
            .foregroundStyle(style.color.swiftUIColor)
            .multilineTextAlignment(textAlignment)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: frameAlignment)
            .padding(.horizontal, horizontalInset)

        VStack(spacing: 0) {
            switch style.style {
            case .text:
                label
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                    .frame(maxHeight: .infinity)
                if style.showsDivider {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 1)
                        .padding(.horizontal, horizontalInset)
                }
            case .bar:
                label
                    .padding(.vertical, 9)
                    .frame(maxHeight: .infinity)
                    .background(style.barColor.swiftUIColor)
            }
        }
        .frame(height: style.headerHeight)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

struct DashboardEmptyTilePlaceholder: View {
    let contentPadding: CGFloat

    private var hint: String {
        #if os(iOS)
        "Double-tap to add content and edit."
        #else
        "Double-click to add content and edit."
        #endif
    }

    var body: some View {
        VStack(spacing: 8) {
            DashboardSymbolImage("square.grid.2x2")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.7))
            Text("Empty Tile")
                .font(.headline)
                .foregroundStyle(.white)
            Text(hint)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.7))
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(contentPadding)
    }
}
