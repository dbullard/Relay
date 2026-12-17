import SwiftUI

/// Which way a collapsing tile opens from its bar.
enum TileCollapse: String, Codable, Equatable, CaseIterable {
    /// The bar is the tile's top edge.
    case down
    /// The bar is the tile's bottom edge.
    case up
}

/// Where a collapsing tile's bar goes. The tile's saved size is its open size, bar included.
enum TileFoldLayout {
    /// Tall enough to press on an iPad.
    static let minimumBarHeight: CGFloat = 44

    /// The part of the tile on screen, in the tile's own space.
    static func shownRect(tile: DashboardTileModel, size: CGSize, isFolded: Bool) -> CGRect {
        guard isFolded, tile.collapse != nil else { return CGRect(origin: .zero, size: size) }
        return nameRowRect(tile: tile, size: size)
    }

    /// The bar, or the name row on a tile that doesn't collapse, in the tile's own space.
    static func nameRowRect(tile: DashboardTileModel, size: CGSize) -> CGRect {
        let height = min(tile.titleHeaderHeight, size.height)
        let y = tile.collapse == .up ? size.height - height : 0
        return CGRect(x: 0, y: y, width: size.width, height: height)
    }

    /// The bar's arrow, which resize handles must leave clear. It stops short of the tile's
    /// edges, so the corner beside it can still be dragged. Nil on a tile that doesn't collapse.
    static func arrowRect(tile: DashboardTileModel, size: CGSize) -> CGRect? {
        guard tile.collapse != nil else { return nil }
        let row = nameRowRect(tile: tile, size: size)
        let edge: CGFloat = 12
        return CGRect(
            x: row.maxX - 44,
            y: tile.collapse == .up ? row.minY : row.minY + edge,
            width: 44 - edge,
            height: max(0, row.height - edge)
        )
    }

    /// The part of the canvas no other tile may cover when overlap is off. Other tiles can
    /// sit in the space a folded tile leaves, so a collapsing tile only claims its bar.
    static func overlapRect(tile: DashboardTileModel, size: CGSize, offset: CGSize) -> CGRect {
        shownRect(tile: tile, size: size, isFolded: true)
            .offsetBy(dx: offset.width, dy: offset.height)
    }

    /// What stops a resize when overlap is off. A collapsing tile may open over the tiles below
    /// its bar, so only the ones beside the bar are in its way.
    static func resizeObstacles(
        for tile: DashboardTileModel,
        size: CGSize,
        others: [(tile: DashboardTileModel, size: CGSize)]
    ) -> [CGRect] {
        let rects = others.map { overlapRect(tile: $0.tile, size: $0.size, offset: $0.tile.offset) }
        guard tile.collapse != nil else { return rects }
        let bar = overlapRect(tile: tile, size: size, offset: tile.offset)
        return rects.filter { $0.minY < bar.maxY && bar.minY < $0.maxY }
    }

    /// Whether only the tile's bar is on screen.
    static func isFolded(_ tile: DashboardTileModel, openTileIDs: [UUID]) -> Bool {
        tile.collapse != nil && !openTileIDs.contains(tile.id)
    }

    /// The tiles a selection box touches. A folded tile counts only where its bar is, so a box
    /// around the tiles in the space it leaves doesn't pick it up too.
    static func tileIDs(
        touching box: CGRect,
        in tiles: [DashboardTileModel],
        openTileIDs: [UUID],
        size: (DashboardTileModel) -> CGSize
    ) -> Set<UUID> {
        Set(tiles.filter { tile in
            shownRect(tile: tile, size: size(tile), isFolded: isFolded(tile, openTileIDs: openTileIDs))
                .offsetBy(dx: tile.offset.width, dy: tile.offset.height)
                .intersects(box)
        }.map(\.id))
    }

    /// The selected tiles a group resize changes besides the one being dragged. A folded tile
    /// is opened before it's resized, so a change nobody can see isn't made to it.
    static func groupResizeFollowers(
        of resizedID: UUID,
        selected: Set<UUID>,
        in tiles: [DashboardTileModel],
        openTileIDs: [UUID]
    ) -> Set<UUID> {
        let folded = tiles.filter { isFolded($0, openTileIDs: openTileIDs) }.map(\.id)
        return selected.subtracting(folded).subtracting([resizedID])
    }

    /// Whether a tap lands on the tile's name or bar. `tapY` and `tileTopY` share one space.
    static func isInNameRow(tapY: CGFloat, tile: DashboardTileModel, size: CGSize, tileTopY: CGFloat) -> Bool {
        let row = nameRowRect(tile: tile, size: size)
        return TileTitleHeader.isInNameRow(tapY: tapY, tileTopY: tileTopY + row.minY, headerHeight: row.height)
    }

    /// The tile's name, or its first module's when it has none.
    static func barName(tile: DashboardTileModel, index: Int?) -> String {
        var name = tile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, let first = tile.modules?.min(by: { $0.order < $1.order }) {
            name = DashboardTileModuleMetadata.label(for: first)
        }
        return TileTitleHeader.text(
            name: name,
            index: index,
            capitalization: (tile.titleStyle ?? .standard).capitalization
        )
    }

    /// Whether opening the tile would show almost nothing beyond the bar.
    static func needsMoreHeight(tile: DashboardTileModel, size: CGSize) -> Bool {
        tile.collapse != nil && size.height - tile.titleHeaderHeight < 44
    }
}

/// Where a selected tile is, for the toolbar above the selection.
struct SelectedTileRects: Equatable {
    /// The tile's saved size, which the toolbar's numbers and Fill go by.
    let open: CGRect
    /// Its bar, or nil on a tile that doesn't collapse.
    let bar: CGRect?

    init(tile: DashboardTileModel, size: CGSize) {
        open = CGRect(origin: CGPoint(x: tile.offset.width, y: tile.offset.height), size: size)
        bar = tile.collapse == nil ? nil : TileFoldLayout.overlapRect(tile: tile, size: size, offset: tile.offset)
    }
}

/// The selection's full area, and the part of it on screen.
struct TileSelectionArea: Equatable {
    let full: CGRect
    let shown: CGRect

    /// Nil when nothing is selected.
    init?(tiles: [UUID: SelectedTileRects], openTileIDs: [UUID], movedBy: (UUID) -> CGSize) {
        guard !tiles.isEmpty else { return nil }
        var full = CGRect.null
        var shown = CGRect.null
        for (id, rects) in tiles {
            let delta = movedBy(id)
            let onScreen = openTileIDs.contains(id) ? rects.open : rects.bar ?? rects.open
            full = full.union(rects.open.offsetBy(dx: delta.width, dy: delta.height))
            shown = shown.union(onScreen.offsetBy(dx: delta.width, dy: delta.height))
        }
        self.full = full
        self.shown = shown
    }
}
