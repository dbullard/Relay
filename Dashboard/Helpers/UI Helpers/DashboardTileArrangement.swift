import Foundation
import CoreGraphics

/// A named fractional region of the canvas that a single tile can be sized and
/// repositioned to fill exactly (half/third/quarter — mirrors macOS's window-tiling
/// menu). Used by the selection action toolbar's "Size" picker.
enum CanvasFractionRegion: String, CaseIterable, Identifiable {
    case halfLeft, halfRight, halfTop, halfBottom
    case thirdLeft, thirdCenter, thirdRight
    case fourthColumn1, fourthColumn2, fourthColumn3, fourthColumn4
    case quarterTopLeft, quarterTopRight, quarterBottomLeft, quarterBottomRight
    case full

    var id: String { rawValue }

    /// The exact rect this region occupies within a canvas of the given size.
    func rect(in canvasSize: CGSize) -> CGRect {
        let w = canvasSize.width
        let h = canvasSize.height
        switch self {
        case .halfLeft:
            return CGRect(x: 0, y: 0, width: w / 2, height: h)
        case .halfRight:
            return CGRect(x: w / 2, y: 0, width: w / 2, height: h)
        case .halfTop:
            return CGRect(x: 0, y: 0, width: w, height: h / 2)
        case .halfBottom:
            return CGRect(x: 0, y: h / 2, width: w, height: h / 2)
        case .thirdLeft:
            return CGRect(x: 0, y: 0, width: w / 3, height: h)
        case .thirdCenter:
            return CGRect(x: w / 3, y: 0, width: w / 3, height: h)
        case .thirdRight:
            return CGRect(x: 2 * w / 3, y: 0, width: w / 3, height: h)
        case .fourthColumn1:
            return CGRect(x: 0, y: 0, width: w / 4, height: h)
        case .fourthColumn2:
            return CGRect(x: w / 4, y: 0, width: w / 4, height: h)
        case .fourthColumn3:
            return CGRect(x: 2 * w / 4, y: 0, width: w / 4, height: h)
        case .fourthColumn4:
            return CGRect(x: 3 * w / 4, y: 0, width: w / 4, height: h)
        case .quarterTopLeft:
            return CGRect(x: 0, y: 0, width: w / 2, height: h / 2)
        case .quarterTopRight:
            return CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2)
        case .quarterBottomLeft:
            return CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2)
        case .quarterBottomRight:
            return CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2)
        case .full:
            return CGRect(x: 0, y: 0, width: w, height: h)
        }
    }

    /// Human-readable label used as a tooltip / accessibility label in the picker.
    var label: String {
        switch self {
        case .halfLeft: return "Left Half"
        case .halfRight: return "Right Half"
        case .halfTop: return "Top Half"
        case .halfBottom: return "Bottom Half"
        case .thirdLeft: return "Left Third"
        case .thirdCenter: return "Center Third"
        case .thirdRight: return "Right Third"
        case .fourthColumn1: return "Column 1"
        case .fourthColumn2: return "Column 2"
        case .fourthColumn3: return "Column 3"
        case .fourthColumn4: return "Column 4"
        case .quarterTopLeft: return "Top Left"
        case .quarterTopRight: return "Top Right"
        case .quarterBottomLeft: return "Bottom Left"
        case .quarterBottomRight: return "Bottom Right"
        case .full: return "Full Canvas"
        }
    }

    /// Groups regions for the picker's sectioned layout.
    var section: String {
        switch self {
        case .halfLeft, .halfRight, .halfTop, .halfBottom:
            return "Half"
        case .thirdLeft, .thirdCenter, .thirdRight:
            return "Thirds"
        case .fourthColumn1, .fourthColumn2, .fourthColumn3, .fourthColumn4:
            return "Fourths"
        case .quarterTopLeft, .quarterTopRight, .quarterBottomLeft, .quarterBottomRight:
            return "Quarters"
        case .full:
            return "Full"
        }
    }

    /// Given a drag point in canvas coordinates, returns the region it's
    /// proximate to (within `edgeThreshold` of an edge/corner), or nil for
    /// the open middle of the canvas. All four corners resolve to quarters,
    /// checked before the top-edge case -- so `.full` only wins in the
    /// center portion of the top edge, not the corners, matching macOS's
    /// own quarter-tiling corners plus a separate top-edge maximize zone.
    static func proximityRegion(
        at point: CGPoint,
        canvasSize: CGSize,
        edgeThreshold: CGFloat
    ) -> CanvasFractionRegion? {
        let nearTop = point.y <= edgeThreshold
        let nearBottom = point.y >= canvasSize.height - edgeThreshold
        let nearLeft = point.x <= edgeThreshold
        let nearRight = point.x >= canvasSize.width - edgeThreshold

        if nearTop && nearLeft { return .quarterTopLeft }
        if nearTop && nearRight { return .quarterTopRight }
        if nearBottom && nearLeft { return .quarterBottomLeft }
        if nearBottom && nearRight { return .quarterBottomRight }
        if nearTop { return .full }
        if nearLeft { return .halfLeft }
        if nearRight { return .halfRight }
        if nearBottom { return .halfBottom }
        return nil
    }
}

enum DistributeAxis {
    case horizontal, vertical
}

/// Just enough of a tile's geometry to compute a distribute pass, decoupled from
/// `DashboardTileModel` so this logic has no SwiftUI/view dependencies. `size` is
/// the size the tile is drawn at: it lets tiles that sit roughly level count as one
/// row. Zero means unknown, and each tile is then ordered by its offset alone.
struct DistributableTile {
    let id: UUID
    let offset: CGSize
    var size: CGSize = .zero
}

enum TileDistribution {
    /// A grid shape: how many equal-width columns and equal-height rows a
    /// selection is split into. For horizontal distribution this is filled
    /// row-major (left-to-right, then top-to-bottom); for vertical,
    /// column-major (top-to-bottom, then left-to-right).
    struct GridShape: Equatable {
        let columns: Int
        let rows: Int
    }

    /// The grid shape for a selection of `count` tiles on `axis`, ignoring
    /// canvas size / minimum pane size (see `fittingShape` for the
    /// size-aware search `distribute` actually uses).
    ///
    /// `count <= 4` always returns a single strip (`columns: count, rows: 1`
    /// for horizontal; the transpose for vertical) — this matches
    /// `distribute`'s pre-grid behavior exactly, so 3-4 tile selections
    /// don't change. `count >= 5` returns a near-square split, biased wide
    /// for horizontal / tall for vertical: starting from `primary =
    /// ceil(sqrt(count))`, grow the biased dimension until it's >= the
    /// other. This always yields at least 2 rows (horizontal) or 2 columns
    /// (vertical) once `count >= 5`, since `ceil(sqrt(count))` grows
    /// strictly slower than `count` — so the single-strip/grid split above
    /// is the only place a strip can occur.
    static func idealShape(count: Int, axis: DistributeAxis) -> GridShape {
        guard count > 0 else { return GridShape(columns: 0, rows: 0) }

        if count <= 4 {
            switch axis {
            case .horizontal: return GridShape(columns: count, rows: 1)
            case .vertical: return GridShape(columns: 1, rows: count)
            }
        }

        let primary = Int(ceil(sqrt(Double(count))))
        switch axis {
        case .horizontal:
            var columns = primary
            var rows = Int(ceil(Double(count) / Double(columns)))
            while rows > columns {
                columns += 1
                rows = Int(ceil(Double(count) / Double(columns)))
            }
            return GridShape(columns: columns, rows: rows)
        case .vertical:
            var rows = primary
            var columns = Int(ceil(Double(count) / Double(rows)))
            while columns > rows {
                rows += 1
                columns = Int(ceil(Double(count) / Double(rows)))
            }
            return GridShape(columns: columns, rows: rows)
        }
    }

    /// `idealShape`, adjusted so every pane meets `DashboardTileMetrics`'s
    /// minimum tile size for `canvasSize`. If the ideal shape's panes are
    /// already big enough, returns it unchanged. Otherwise searches every
    /// other valid shape (one per possible `columns` value from 1 to
    /// `count`) for the one closest to the ideal shape's squareness whose
    /// panes still meet the minimum, tie-broken by the same axis bias as
    /// `idealShape`. Returns `nil` if no shape's panes meet the minimum.
    /// `gap` is the space left between neighbouring panes.
    static func fittingShape(count: Int, axis: DistributeAxis, canvasSize: CGSize, gap: CGFloat = 0) -> GridShape? {
        guard count > 0, canvasSize.width > 0, canvasSize.height > 0 else { return nil }

        func paneFits(_ shape: GridShape) -> Bool {
            let paneWidth = (canvasSize.width - gap * CGFloat(shape.columns - 1)) / CGFloat(shape.columns)
            let paneHeight = (canvasSize.height - gap * CGFloat(shape.rows - 1)) / CGFloat(shape.rows)
            return paneWidth >= DashboardTileMetrics.minWidth && paneHeight >= DashboardTileMetrics.minHeight
        }

        let ideal = idealShape(count: count, axis: axis)
        if paneFits(ideal) { return ideal }

        // NOTE: candidates are always parameterized as (columns, rows: ceil(count/columns)),
        // which is axis-correct for horizontal but not the "true" axis-aware parameterization
        // for vertical (where rows should be the primary/driving dimension). This is currently
        // harmless because the squareness + bias tie-break below dominates and lands on the
        // same answer either way — but that's an emergent property of the tie-break, not a
        // structural guarantee. If the tie-break logic changes, re-verify vertical correctness
        // (see testDistributeVerticallyStretchesThePartialLastColumnToFillTheCanvas).
        let candidates = (1...count).map { columns in
            GridShape(columns: columns, rows: Int(ceil(Double(count) / Double(columns))))
        }
        let fitting = candidates.filter(paneFits)
        guard !fitting.isEmpty else { return nil }

        func squareness(_ shape: GridShape) -> Int { abs(shape.columns - shape.rows) }
        func matchesBias(_ shape: GridShape) -> Bool {
            axis == .horizontal ? shape.columns >= shape.rows : shape.rows >= shape.columns
        }

        return fitting.min { lhs, rhs in
            let lhsSquareness = squareness(lhs)
            let rhsSquareness = squareness(rhs)
            if lhsSquareness != rhsSquareness { return lhsSquareness < rhsSquareness }
            let lhsBias = matchesBias(lhs)
            let rhsBias = matchesBias(rhs)
            if lhsBias != rhsBias { return lhsBias && !rhsBias }
            return lhs.columns < rhs.columns
        }
    }

    /// Whether `distribute` would succeed for `count` tiles on `axis` given
    /// `canvasSize` — i.e. whether any grid shape's panes meet the minimum
    /// tile size. Used to disable the toolbar's distribute buttons instead
    /// of letting them silently no-op.
    static func canDistribute(count: Int, axis: DistributeAxis, canvasSize: CGSize, gap: CGFloat = 0) -> Bool {
        guard count >= 2 else { return false }
        return fittingShape(count: count, axis: axis, canvasSize: canvasSize, gap: gap) != nil
    }

    /// The box `tiles` cover, from their offsets and drawn sizes.
    static func bounds(of tiles: [DistributableTile]) -> CGRect {
        let rects = tiles.map { CGRect(x: $0.offset.width, y: $0.offset.height, width: $0.size.width, height: $0.size.height) }
        guard let first = rects.first else { return .null }
        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    /// Fill: `tiles` resized into a grid of equal panes that fills the box they already
    /// cover (`bounds(of:)`), `gap` apart, in reading order. Tiles outside the selection
    /// aren't covered the way filling the whole canvas covered them, and the outer edges
    /// of the selection stay where they are. Empty if fewer than 2 tiles are given or
    /// the box is too small to give every tile the minimum tile size.
    static func fill(
        tiles: [DistributableTile],
        axis: DistributeAxis,
        gap: CGFloat = DashboardTilePlacement.gap
    ) -> [UUID: CGRect] {
        let area = bounds(of: tiles)
        guard !area.isNull else { return [:] }
        return distribute(tiles: tiles, axis: axis, in: area, gap: gap)
    }

    /// Distribute: `tiles` spread along `axis` with equal gaps between them, keeping
    /// their sizes, in their current order (`RectArrangement.evenlySpaced`, the same
    /// spacing Automation View's Distribute uses). Tiles closer than `minimumGap` are
    /// pushed apart. Only tiles that move are returned.
    static func spaced(
        tiles: [DistributableTile],
        axis: DistributeAxis,
        minimumGap: CGFloat = DashboardTilePlacement.gap
    ) -> [UUID: CGRect] {
        let rects = Dictionary(uniqueKeysWithValues: tiles.map {
            ($0.id, CGRect(x: $0.offset.width, y: $0.offset.height, width: $0.size.width, height: $0.size.height))
        })
        return RectArrangement.evenlySpaced(rects, axis: axis, minimumGap: minimumGap)
    }

    /// Divides `canvasSize` into a grid of equal panes and resizes/repositions
    /// every tile in `tiles` to exactly fill one pane, edge-to-edge, with no
    /// gaps or overlap. For 2-4 tiles this is a single row (horizontal) or
    /// column (vertical), matching the pre-grid behavior; for 5+ tiles it's
    /// a near-square grid (see `idealShape`). If the grid's cell count
    /// doesn't evenly divide `tiles.count`, the final row (horizontal) or
    /// column (vertical) has its tiles stretched to still span the full
    /// canvas extent rather than leaving a gap.
    ///
    /// Tiles are assigned to panes in reading order (see `readingOrder`), so a
    /// left-to-right/top-to-bottom arrangement is preserved even when the tiles
    /// aren't perfectly level. Pane edges are whole points, so 7 tiles on a
    /// 1000pt canvas don't land at 333.33.
    ///
    /// Returns an empty dictionary if fewer than 2 tiles are given, if
    /// `canvasSize` has zero width/height, or if no grid shape's panes would
    /// meet the minimum tile size — in which case distributing would just
    /// produce overlapping tiles.
    static func distribute(
        tiles: [DistributableTile],
        axis: DistributeAxis,
        canvasSize: CGSize
    ) -> [UUID: CGRect] {
        distribute(tiles: tiles, axis: axis, in: CGRect(origin: .zero, size: canvasSize))
    }

    /// `distribute(tiles:axis:canvasSize:)`, scoped to an arbitrary target
    /// rect instead of the whole canvas, with the axis inferred from the
    /// rect's own aspect ratio (wider-than-tall -> horizontal, taller-than-wide
    /// -> vertical) rather than passed explicitly -- used by option-drag
    /// snapping, where there's no separate axis picker mid-gesture. Returns
    /// nil if the region is too small to give every tile the minimum tile
    /// size (the same condition `distribute` itself returns an empty
    /// dictionary for), or if `regionRect` has zero width/height.
    static func distribute(tiles: [DistributableTile], into regionRect: CGRect, gap: CGFloat = 0) -> [UUID: CGRect]? {
        guard regionRect.width > 0, regionRect.height > 0 else { return nil }

        let axis: DistributeAxis = regionRect.width >= regionRect.height ? .horizontal : .vertical
        let frames = distribute(tiles: tiles, axis: axis, in: regionRect, gap: gap)
        return frames.isEmpty ? nil : frames
    }

    private static func distribute(
        tiles: [DistributableTile],
        axis: DistributeAxis,
        in area: CGRect,
        gap: CGFloat = 0
    ) -> [UUID: CGRect] {
        guard tiles.count >= 2, area.width > 0, area.height > 0 else { return [:] }
        guard let shape = fittingShape(count: tiles.count, axis: axis, canvasSize: area.size, gap: gap) else { return [:] }

        let sorted = readingOrder(tiles, axis: axis)
        let rects = panes(count: sorted.count, shape: shape, axis: axis, in: area, gap: gap, wholePoints: true)
        return Dictionary(uniqueKeysWithValues: zip(sorted.map(\.id), rects))
    }

    /// `count` panes filling `area` in `shape`, in reading order: row by row for
    /// horizontal (column by column for vertical), with a short last row or column
    /// stretched to fill, and `gap` between neighbouring panes (none at the area's
    /// edges). With `wholePoints`, inner pane edges land on whole points; the outer
    /// edges are exact, so the panes always reach the area's edges.
    private static func panes(
        count: Int,
        shape: GridShape,
        axis: DistributeAxis,
        in area: CGRect,
        gap: CGFloat = 0,
        wholePoints: Bool
    ) -> [CGRect] {
        let horizontal = axis == .horizontal
        let primaryCount = horizontal ? shape.columns : shape.rows
        let secondaryCount = horizontal ? shape.rows : shape.columns
        guard count > 0, primaryCount > 0, secondaryCount > 0 else { return [] }
        let (primaryStart, primaryEnd) = horizontal ? (area.minX, area.maxX) : (area.minY, area.maxY)
        let (secondaryStart, secondaryEnd) = horizontal ? (area.minY, area.maxY) : (area.minX, area.maxX)

        /// Pane `index` of `parts` equal panes along start...end, `gap` apart.
        func span(_ index: Int, of parts: Int, from start: CGFloat, to end: CGFloat) -> (CGFloat, CGFloat) {
            let cell = (end - start + gap) / CGFloat(parts)
            func snap(_ value: CGFloat) -> CGFloat { wholePoints ? value.rounded() : value }
            let lower = index <= 0 ? start : snap(start + cell * CGFloat(index))
            let upper = index >= parts - 1 ? end : snap(start + cell * CGFloat(index + 1) - gap)
            return (lower, upper)
        }

        return (0..<count).map { index in
            let line = index / primaryCount
            let positionInLine = index % primaryCount
            let tilesInThisLine = min(primaryCount, count - line * primaryCount)

            let (p0, p1) = span(positionInLine, of: tilesInThisLine, from: primaryStart, to: primaryEnd)
            let (s0, s1) = span(line, of: secondaryCount, from: secondaryStart, to: secondaryEnd)

            return horizontal
                ? CGRect(x: p0, y: s0, width: p1 - p0, height: s1 - s0)
                : CGRect(x: s0, y: p0, width: s1 - s0, height: p1 - p0)
        }
    }

    /// The order tiles fill panes in: row by row for horizontal (column by column for
    /// vertical), and along each row in the order you see them. Tiles count as one
    /// row when each one's middle is above the bottom of the row's first tile, so a
    /// row that's a few points off level keeps its left-to-right order. (Sorting by
    /// exact height first put the lowest tile of a row last.) A column of tiles
    /// distributed horizontally is one tile per row, so top-to-bottom becomes
    /// left-to-right.
    static func readingOrder(_ tiles: [DistributableTile], axis: DistributeAxis) -> [DistributableTile] {
        let horizontal = axis == .horizontal
        func along(_ t: DistributableTile) -> CGFloat { horizontal ? t.offset.width : t.offset.height }
        func crossMin(_ t: DistributableTile) -> CGFloat { horizontal ? t.offset.height : t.offset.width }
        func crossLength(_ t: DistributableTile) -> CGFloat { horizontal ? t.size.height : t.size.width }

        let indexed = tiles.enumerated().sorted { lhs, rhs in
            if crossMin(lhs.element) != crossMin(rhs.element) { return crossMin(lhs.element) < crossMin(rhs.element) }
            if along(lhs.element) != along(rhs.element) { return along(lhs.element) < along(rhs.element) }
            return lhs.offset < rhs.offset
        }

        var lines: [[(offset: Int, element: DistributableTile)]] = []
        var lineEnd: CGFloat = 0
        for entry in indexed {
            let middle = crossMin(entry.element) + crossLength(entry.element) / 2
            if !lines.isEmpty, middle < lineEnd {
                lines[lines.count - 1].append(entry)
            } else {
                lines.append([entry])
                lineEnd = crossMin(entry.element) + crossLength(entry.element)
            }
        }

        return lines.flatMap { line in
            line.sorted { lhs, rhs in
                if along(lhs.element) != along(rhs.element) { return along(lhs.element) < along(rhs.element) }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    /// Whether an option-drag-snap should treat `anchorID` as part of a multi-tile
    /// group rather than snapping it alone -- shared by the live preview
    /// (`DashboardTileContainer`) and the commit
    /// (`DashboardRootView.applySnapRegion`) so the two can never disagree
    /// about which tiles move. `distributable` is the tiles Distribute would
    /// move (see `distributableTiles`), so one shown tile selected with a
    /// hidden one is sized alone.
    static func isMultiTileSelection(anchorID: UUID, distributable: [DistributableTile]) -> Bool {
        distributable.count > 1 && distributable.contains { $0.id == anchorID }
    }

    /// The selected tiles Distribute arranges, in canvas order. Hidden tiles are left
    /// where they are: they can still be selected (from the Overview), but giving one
    /// a pane left an empty gap on the canvas.
    static func distributableTiles(
        in tiles: [DashboardTileModel],
        selectedTileIDs: Set<UUID>,
        size: (DashboardTileModel) -> CGSize
    ) -> [DistributableTile] {
        tiles
            .filter { selectedTileIDs.contains($0.id) && !$0.isHidden }
            .map { DistributableTile(id: $0.id, offset: $0.offset, size: size($0)) }
    }

    /// The panes `distribute` (or `fill`, with its `gap`) makes for `count` tiles in an
    /// area of `canvasSize`, scaled into a 1 × 1 square: what the toolbar's Fill icons
    /// draw. Uses the same shape search and pane math, so a short last row shows
    /// stretched.
    static func previewPanes(count: Int, axis: DistributeAxis, canvasSize: CGSize, gap: CGFloat = 0) -> [CGRect] {
        guard count > 0 else { return [] }
        guard canvasSize.width > 0, canvasSize.height > 0 else {
            let shape = idealShape(count: count, axis: axis)
            return panes(count: count, shape: shape, axis: axis, in: CGRect(x: 0, y: 0, width: 1, height: 1), wholePoints: false)
        }
        let shape = fittingShape(count: count, axis: axis, canvasSize: canvasSize, gap: gap)
            ?? idealShape(count: count, axis: axis)
        return panes(count: count, shape: shape, axis: axis, in: CGRect(origin: .zero, size: canvasSize), gap: gap, wholePoints: false)
            .map {
                CGRect(
                    x: $0.minX / canvasSize.width,
                    y: $0.minY / canvasSize.height,
                    width: $0.width / canvasSize.width,
                    height: $0.height / canvasSize.height
                )
            }
    }
}

/// Decides whether the selection action toolbar should render above or below the
/// current selection, so it never clips off the top of the visible viewport.
enum SelectionToolbarPlacement {
    /// Default local-space height budgeted for the toolbar's chrome, and the
    /// margin kept between it and the selection. Shared with
    /// `SelectionActionToolbarView`, which anchors itself at
    /// `defaultToolbarLocalHeight / 2 + defaultLocalMargin` above/below the
    /// selection — keeping both in one place so they can't silently drift apart.
    static let defaultToolbarLocalHeight: CGFloat = 40
    static let defaultLocalMargin: CGFloat = 20
    static let defaultAnchorOffset: CGFloat = defaultToolbarLocalHeight / 2 + defaultLocalMargin

    /// `topInset` is how far the main toolbar reaches down into the canvas (see
    /// `topInset(mainToolbarFrame:canvasMinY:)`): the selection toolbar flips below
    /// the selection rather than draw under it.
    static func shouldFlipBelow(
        selectionRect: CGRect,
        viewportZoom: CGFloat,
        viewportPanY: CGFloat,
        toolbarLocalHeight: CGFloat = defaultToolbarLocalHeight,
        localMargin: CGFloat = defaultLocalMargin,
        topInset: CGFloat = 0
    ) -> Bool {
        let zoom = max(0.0001, viewportZoom)
        // The toolbar is counter-scaled to a constant on-screen size, so its height
        // and margin are screen points; only the selection's edge scales with zoom.
        let screenY = (selectionRect.minY * zoom) + viewportPanY - toolbarLocalHeight - localMargin
        return screenY < max(0, topInset)
    }

    /// How far the main toolbar, floating over the canvas, reaches below the canvas's
    /// top edge. Both values are in the same (window) space; a hidden toolbar reports
    /// `.null` and covers nothing.
    static func topInset(mainToolbarFrame: CGRect, canvasMinY: CGFloat) -> CGFloat {
        guard !mainToolbarFrame.isNull, !mainToolbarFrame.isEmpty else { return 0 }
        return max(0, mainToolbarFrame.maxY - canvasMinY)
    }
}
