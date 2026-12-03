import SwiftUI

private struct PCORundownContentHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct PCORundownRowBottomsPreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Shrinks the rundown table to fit its tile, down to `minimumScale`, then shows
/// "+N more" for the rows that still don't fit.
///
/// Content is laid out at `tile width ÷ scale` and drawn scaled, so column widths
/// resolve against the unscaled width and still fill the tile. Sub-point height
/// changes are ignored and scale changes never animate, so a background refresh
/// doesn't make the tile twitch.
struct PCOScaledRundownContent<Content: View>: View {
    static var contentSpace: String { "pcoRundownContent" }
    private static var overflowFooterHeight: CGFloat { 24 }

    let minimumScale: CGFloat
    let captionFont: Font
    let onScaleChange: (CGFloat) -> Void
    let content: Content

    @State private var measuredHeight: CGFloat = 0
    @State private var availableHeight: CGFloat = 0
    @State private var rowBottoms: [String: CGFloat] = [:]

    init(
        minimumScale: CGFloat,
        captionFont: Font,
        onScaleChange: @escaping (CGFloat) -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.minimumScale = minimumScale
        self.captionFont = captionFont
        self.onScaleChange = onScaleChange
        self.content = content()
    }

    private var scale: CGFloat {
        PCOTeamAssignmentsOverflow.scale(
            availableHeight: availableHeight,
            contentHeight: measuredHeight,
            minimumScale: minimumScale
        )
    }

    private var hiddenRowCount: Int {
        guard PCOTeamAssignmentsOverflow.overflows(
            availableHeight: availableHeight,
            contentHeight: measuredHeight,
            minimumScale: minimumScale
        ) else { return 0 }
        return PCOTeamAssignmentsOverflow.hiddenRowCount(
            rowBottoms: Array(rowBottoms.values),
            scale: scale,
            availableHeight: availableHeight,
            footerHeight: Self.overflowFooterHeight
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = self.scale
            content
                .fixedSize(horizontal: false, vertical: true)
                .coordinateSpace(.named(Self.contentSpace))
                .background(
                    GeometryReader { contentGeometry in
                        Color.clear.preference(
                            key: PCORundownContentHeightPreferenceKey.self,
                            value: contentGeometry.size.height
                        )
                    }
                )
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: geometry.size.width / max(scale, 0.001), alignment: .topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transaction { $0.animation = nil }
        }
        .clipped()
        .mask(alignment: .top) {
            // While overflowing, stop drawing at the last row that fits so the rows
            // counted in "+N more" (and any header after them) aren't half-shown.
            if hiddenRowCount > 0 {
                Rectangle().frame(height: PCOTeamAssignmentsOverflow.visibleContentHeight(
                    rowBottoms: Array(rowBottoms.values),
                    scale: scale,
                    availableHeight: availableHeight,
                    footerHeight: Self.overflowFooterHeight
                ))
            } else {
                Rectangle()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
            guard PCOTeamAssignmentsOverflow.isMeaningfulChange(from: availableHeight, to: newHeight) else { return }
            availableHeight = newHeight
        }
        .onPreferenceChange(PCORundownContentHeightPreferenceKey.self) { newHeight in
            guard newHeight > 0,
                  PCOTeamAssignmentsOverflow.isMeaningfulChange(from: measuredHeight, to: newHeight) else { return }
            measuredHeight = newHeight
        }
        .onPreferenceChange(PCORundownRowBottomsPreferenceKey.self) { bottoms in
            rowBottoms = bottoms
        }
        .onChange(of: scale, initial: true) { _, newScale in
            onScaleChange(newScale)
        }
        .overlay(alignment: .bottomTrailing) {
            let hidden = hiddenRowCount
            if hidden > 0 {
                Text("+\(hidden) more")
                    .font(captionFont.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.7), in: Capsule())
                    .frame(height: Self.overflowFooterHeight)
                    .accessibilityLabel("\(hidden) more items not shown")
            }
        }
    }
}

extension View {
    /// Reports this rundown row's bottom edge so the "+N more" count can find hidden rows.
    func pcoRundownRowBottom(id: String) -> some View {
        background(
            GeometryReader { rowGeometry in
                Color.clear.preference(
                    key: PCORundownRowBottomsPreferenceKey.self,
                    value: [id: rowGeometry.frame(in: .named(PCOScaledRundownContent<EmptyView>.contentSpace)).maxY]
                )
            }
        )
    }
}
