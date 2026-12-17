import SwiftUI

/// Floating toolbar shown above (or, near the top of the canvas, below) the current
/// tile selection. Offers canvas-fraction sizing for a single selected tile, and
/// Fill (a grid inside the space the selection covers) for 2+ selected tiles.
/// Renders nothing when there's no selection.
struct SelectionActionToolbarView: View {
    /// The selection at its full size, which the numbers and Fill go by.
    let selectionRect: CGRect
    /// The part of it on screen, which the toolbar sits beside. Smaller when a tile is folded.
    let shownRect: CGRect
    let selectedTileCount: Int
    let viewportZoom: CGFloat
    let shouldFlipBelow: Bool
    let onApplyFractionRegion: (CanvasFractionRegion) -> Void
    let onFill: (DistributeAxis) -> Void

    @State private var isRegionPickerPresented = false

    private static let regionSections = ["Half", "Thirds", "Fourths", "Quarters", "Full"]

    private var safeZoom: CGFloat { max(0.0001, viewportZoom) }
    /// Keeps toolbar chrome a constant on-screen size at every canvas zoom. The
    /// toolbar renders inside the zoomed canvas layer, so it is counter-scaled by
    /// the full 1/zoom; the old 2x cap let it shrink below 50% zoom.
    private var chromeScale: CGFloat { 1 / safeZoom }

    /// Minimum on-screen hit size for the toolbar buttons.
    private static var minimumHitSize: CGFloat {
        #if os(iOS)
        return 44
        #else
        return 28
        #endif
    }

    private var showsSizeButton: Bool { selectedTileCount == 1 }
    private var showsFillButtons: Bool { selectedTileCount >= 2 }
    /// Fill works inside the box the selection covers, so that box decides whether
    /// every tile still gets the minimum size.
    private func canFill(_ axis: DistributeAxis) -> Bool {
        TileDistribution.canDistribute(
            count: selectedTileCount,
            axis: axis,
            canvasSize: selectionRect.size,
            gap: DashboardTilePlacement.gap
        )
    }
    /// The panes Fill would make for this selection, so the icon shows the real
    /// layout (7 tiles: 3 + 3 + 1, the last one full width).
    private func previewPanes(axis: DistributeAxis) -> [CGRect] {
        TileDistribution.previewPanes(
            count: selectedTileCount,
            axis: axis,
            canvasSize: selectionRect.size,
            gap: DashboardTilePlacement.gap
        )
    }
    private static let tooSmallHelp = "The selection is too small to fit these tiles at minimum size"

    /// The selection's current dimensions, rounded to whole points (e.g. "780 × 360").
    private var sizeLabel: String {
        "\(Int(selectionRect.width.rounded())) × \(Int(selectionRect.height.rounded()))"
    }

    var body: some View {
        if showsSizeButton || showsFillButtons {
            HStack(spacing: 8) {
                Text(sizeLabel)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Divider()
                    .frame(height: 14)

                if showsSizeButton {
                    Button {
                        isRegionPickerPresented = true
                    } label: {
                        Label("Size", systemImage: "rectangle.grid.2x2")
                            .frame(minWidth: Self.minimumHitSize, minHeight: Self.minimumHitSize)
                            .contentShape(Rectangle())
                    }
                    .popover(isPresented: $isRegionPickerPresented, arrowEdge: shouldFlipBelow ? .bottom : .top) {
                        regionPickerPopover
                    }
                }
                if showsFillButtons {
                    Button {
                        onFill(.horizontal)
                    } label: {
                        DistributeGridPreview(panes: previewPanes(axis: .horizontal))
                            .frame(minWidth: Self.minimumHitSize, minHeight: Self.minimumHitSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Fill Horizontally")
                    .tutorialAnchor("layoutBar.fillHorizontally")
                    .help(canFill(.horizontal) ? "Fill Horizontally" : Self.tooSmallHelp)
                    .disabled(!canFill(.horizontal))

                    Button {
                        onFill(.vertical)
                    } label: {
                        DistributeGridPreview(panes: previewPanes(axis: .vertical))
                            .frame(minWidth: Self.minimumHitSize, minHeight: Self.minimumHitSize)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Fill Vertically")
                    .help(canFill(.vertical) ? "Fill Vertically" : Self.tooSmallHelp)
                    .disabled(!canFill(.vertical))
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            // The buttons' hit frames already add height, so keep the bar close to
            // its `SelectionToolbarPlacement.defaultToolbarLocalHeight` budget.
            .padding(.vertical, 2)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
            )
            .shadow(radius: 6)
            .scaleEffect(chromeScale)
            .position(
                x: shownRect.midX,
                // The anchor offset is in toolbar points, so it scales with the chrome;
                // otherwise the counter-scaled toolbar would cover the selection when zoomed out.
                y: shouldFlipBelow
                    ? shownRect.maxY + SelectionToolbarPlacement.defaultAnchorOffset * chromeScale
                    : shownRect.minY - SelectionToolbarPlacement.defaultAnchorOffset * chromeScale
            )
            .allowsHitTesting(true)
        }
    }

    private var regionPickerPopover: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.regionSections, id: \.self) { section in
                Text(section)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    ForEach(CanvasFractionRegion.allCases.filter { $0.section == section }) { region in
                        Button {
                            onApplyFractionRegion(region)
                            isRegionPickerPresented = false
                        } label: {
                            CanvasFractionRegionPreview(region: region)
                                .frame(width: 40, height: 28)
                        }
                        .buttonStyle(.bordered)
                        .help(region.label)
                    }
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 220)
    }
}

/// A small diagram of the canvas with `region`'s exact target area filled in —
/// shows the user precisely where the tile will end up, rather than relying on
/// a generic (and, for thirds/quarters, ambiguous) icon.
private struct CanvasFractionRegionPreview: View {
    let region: CanvasFractionRegion

    /// Fixed preview canvas size; only the proportions matter here; the aspect
    /// ratio doesn't need to match the user's actual canvas.
    private static let previewSize = CGSize(width: 26, height: 16)

    var body: some View {
        let rect = region.rect(in: Self.previewSize)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: Self.previewSize.width, height: Self.previewSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

/// A small diagram of the panes the selection would be distributed into
/// (`TileDistribution.previewPanes`) — same visual language as
/// `CanvasFractionRegionPreview` (bordered canvas, accent-color fill), but
/// filling every pane instead of one target region, since distribute
/// affects the whole selection rather than positioning a single tile.
private struct DistributeGridPreview: View {
    /// Panes in a 1 × 1 square.
    let panes: [CGRect]

    /// Matches `CanvasFractionRegionPreview.previewSize` for visual consistency.
    private static let previewSize = CGSize(width: 26, height: 16)
    private static let cellSpacing: CGFloat = 1.5
    private static let outerPadding: CGFloat = 3

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
            Canvas { context, size in
                for pane in panes {
                    let rect = CGRect(
                        x: pane.minX * size.width,
                        y: pane.minY * size.height,
                        width: pane.width * size.width,
                        height: pane.height * size.height
                    )
                    // Half the gap on each side of a pane; less in a crowded icon so
                    // every pane stays visible.
                    let inset = min(Self.cellSpacing / 2, rect.width / 4, rect.height / 4)
                    context.fill(
                        Path(roundedRect: rect.insetBy(dx: inset, dy: inset), cornerRadius: 1, style: .continuous),
                        with: .color(.accentColor)
                    )
                }
            }
            .padding(Self.outerPadding - Self.cellSpacing / 2)
        }
        .frame(width: Self.previewSize.width, height: Self.previewSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
}

/// The main (top) toolbar's frame in window space, reported by
/// `DashboardTopToolbarView`, so the selection toolbar can flip below a selection
/// rather than draw under it (see `SelectionToolbarPlacement.topInset`). `.null`
/// while the toolbar is hidden.
struct DashboardMainToolbarFrameKey: PreferenceKey {
    static var defaultValue: CGRect = .null

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        guard !next.isNull else { return }
        value = value.isNull ? next : value.union(next)
    }
}

extension View {
    /// Reports this view's frame as the main toolbar's (`DashboardMainToolbarFrameKey`).
    func reportsDashboardMainToolbarFrame() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: DashboardMainToolbarFrameKey.self, value: proxy.frame(in: .global))
            }
        }
    }
}
