//
//  DashboardTilePlacement.swift
//  Relay
//
//  Where a new tile goes on the canvas.
//

import CoreGraphics
import Foundation

enum DashboardTilePlacement {

    /// The space Add Tile leaves between a new tile and the tiles around it.
    static let gap: CGFloat = 20

    /// Top-left offset for a new tile of `tileSize` centred on `center` (canvas points), or
    /// the nearest free spot to it: the search walks outward in rings one tile (plus
    /// `spacing`) apart, and every candidate is kept inside the canvas.
    ///
    /// `visibleRect` (canvas points) is the part of the view nothing floats over: a free spot
    /// wholly inside it wins over a nearer one under the toolbar, the inspector or off screen.
    /// Without one there, the nearest free spot anywhere on the canvas is used.
    static func freeOffset(
        centeredOn center: CGPoint,
        tileSize: CGSize,
        existingRects: [CGRect],
        canvasSize: CGSize,
        visibleRect: CGRect? = nil,
        spacing: CGFloat = 20
    ) -> CGSize {
        if let visibleRect,
           let visible = nearestFreeOffset(
               centeredOn: center,
               tileSize: tileSize,
               existingRects: existingRects,
               canvasSize: canvasSize,
               spacing: spacing,
               accepts: { visibleRect.contains($0) }
           ) {
            return visible
        }
        return nearestFreeOffset(
            centeredOn: center,
            tileSize: tileSize,
            existingRects: existingRects,
            canvasSize: canvasSize,
            spacing: spacing,
            accepts: { _ in true }
        ) ?? startOffset(centeredOn: center, tileSize: tileSize, canvasSize: canvasSize)
    }

    private static func clampedOffset(_ offset: CGSize, tileSize: CGSize, canvasSize: CGSize) -> CGSize {
        CGSize(
            width: min(max(offset.width, 0), max(0, canvasSize.width - tileSize.width)),
            height: min(max(offset.height, 0), max(0, canvasSize.height - tileSize.height))
        )
    }

    private static func startOffset(centeredOn center: CGPoint, tileSize: CGSize, canvasSize: CGSize) -> CGSize {
        clampedOffset(
            CGSize(width: center.x - tileSize.width * 0.5, height: center.y - tileSize.height * 0.5),
            tileSize: tileSize,
            canvasSize: canvasSize
        )
    }

    /// The ring search behind `freeOffset`, keeping only spots `accepts` allows.
    private static func nearestFreeOffset(
        centeredOn center: CGPoint,
        tileSize: CGSize,
        existingRects: [CGRect],
        canvasSize: CGSize,
        spacing: CGFloat,
        accepts: (CGRect) -> Bool
    ) -> CGSize? {
        func clamped(_ offset: CGSize) -> CGSize {
            clampedOffset(offset, tileSize: tileSize, canvasSize: canvasSize)
        }

        let start = startOffset(centeredOn: center, tileSize: tileSize, canvasSize: canvasSize)

        let stepX = tileSize.width + spacing
        let stepY = tileSize.height + spacing
        let maxRows = Int(ceil(canvasSize.height / max(stepY, 1)))
        let maxCols = Int(ceil(canvasSize.width / max(stepX, 1)))
        let maxRing = max(maxRows, maxCols, 0)

        for ring in 0...maxRing {
            var candidates: [CGSize] = []
            for dy in -ring...ring {
                for dx in -ring...ring where abs(dx) == ring || abs(dy) == ring {
                    candidates.append(clamped(CGSize(
                        width: start.width + CGFloat(dx) * stepX,
                        height: start.height + CGFloat(dy) * stepY
                    )))
                }
            }
            // Within a ring, the spot closest to the click wins (beside it before diagonal);
            // on a tie, below before above and right before left.
            candidates.sort { lhs, rhs in
                let l = distanceSquared(lhs, start), r = distanceSquared(rhs, start)
                if l != r { return l < r }
                if lhs.height != rhs.height { return lhs.height > rhs.height }
                return lhs.width > rhs.width
            }
            for candidate in candidates {
                let rect = CGRect(origin: CGPoint(x: candidate.width, y: candidate.height), size: tileSize)
                if accepts(rect), !existingRects.contains(where: { $0.intersects(rect) }) {
                    return candidate
                }
            }
        }
        return nil
    }

    /// The part of the canvas a new tile should land in: the view, less what floats over
    /// its edges (`insets`, in view points), converted to canvas points. `nil` when the
    /// view isn't laid out yet or nothing is left once the insets are taken off.
    static func visibleCanvasRect(
        viewportSize: CGSize,
        insets: (top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat),
        pan: CGSize,
        zoom: CGFloat
    ) -> CGRect? {
        let width = viewportSize.width - insets.leading - insets.trailing
        let height = viewportSize.height - insets.top - insets.bottom
        guard width > 0, height > 0 else { return nil }
        let topLeft = canvasPoint(fromViewport: CGPoint(x: insets.leading, y: insets.top), pan: pan, zoom: zoom)
        let bottomRight = canvasPoint(
            fromViewport: CGPoint(x: insets.leading + width, y: insets.top + height),
            pan: pan,
            zoom: zoom
        )
        return CGRect(x: topLeft.x, y: topLeft.y, width: bottomRight.x - topLeft.x, height: bottomRight.y - topLeft.y)
    }

    /// How far to move a group of tiles at `rects` so a copy of it lands on free canvas:
    /// where it is when that's free (pasting into another tab), otherwise the nearest free
    /// spot beside the group. `nil` when there's no free spot big enough.
    static func freeGroupDelta(
        for rects: [CGRect],
        existingRects: [CGRect],
        canvasSize: CGSize,
        spacing: CGFloat = 20
    ) -> CGSize? {
        guard let first = rects.first else { return nil }
        let bounds = rects.dropFirst().reduce(first) { $0.union($1) }
        let offset = freeOffset(
            centeredOn: CGPoint(x: bounds.midX, y: bounds.midY),
            tileSize: bounds.size,
            existingRects: existingRects,
            canvasSize: canvasSize,
            spacing: spacing
        )
        let placed = CGRect(origin: CGPoint(x: offset.width, y: offset.height), size: bounds.size)
        guard !existingRects.contains(where: { $0.intersects(placed) }) else { return nil }
        return CGSize(width: offset.width - bounds.minX, height: offset.height - bounds.minY)
    }

    private static func distanceSquared(_ a: CGSize, _ b: CGSize) -> CGFloat {
        let dx = a.width - b.width, dy = a.height - b.height
        return dx * dx + dy * dy
    }

    /// Canvas point under a point in the canvas viewport.
    static func canvasPoint(fromViewport point: CGPoint, pan: CGSize, zoom: CGFloat) -> CGPoint {
        let safeZoom = max(0.0001, zoom)
        return CGPoint(x: (point.x - pan.width) / safeZoom, y: (point.y - pan.height) / safeZoom)
    }
}

/// A tile Add Tile just placed: where it went and the canvas point it was aimed at, so it
/// can be moved again if it grows into a neighbour before anyone moves it.
struct FreshTilePlacement: Equatable {
    let tileID: UUID
    var offset: CGSize
    let center: CGPoint
}

/// Last pointer position over the empty canvas, in viewport points. A class held in
/// `@State` so updating it on every mouse move doesn't re-render the dashboard.
final class CanvasPointerTracker {
    /// Last spot over the empty canvas; kept after the pointer leaves it.
    var viewportLocation: CGPoint?
    /// Whether the pointer is over the empty canvas right now.
    var isOverEmptyCanvas = false
}
