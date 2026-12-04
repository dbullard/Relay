//
//  DashboardTilePlacement.swift
//  Relay
//
//  Where a new tile goes on the canvas.
//

import CoreGraphics

enum DashboardTilePlacement {

    /// Top-left offset for a new tile of `tileSize` centred on `center` (canvas points), or
    /// the nearest free spot to it: the search walks outward in rings one tile (plus
    /// `spacing`) apart, and every candidate is kept inside the canvas.
    static func freeOffset(
        centeredOn center: CGPoint,
        tileSize: CGSize,
        existingRects: [CGRect],
        canvasSize: CGSize,
        spacing: CGFloat = 20
    ) -> CGSize {
        func clamped(_ offset: CGSize) -> CGSize {
            CGSize(
                width: min(max(offset.width, 0), max(0, canvasSize.width - tileSize.width)),
                height: min(max(offset.height, 0), max(0, canvasSize.height - tileSize.height))
            )
        }

        let start = clamped(CGSize(
            width: center.x - tileSize.width * 0.5,
            height: center.y - tileSize.height * 0.5
        ))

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
                if !existingRects.contains(where: { $0.intersects(rect) }) {
                    return candidate
                }
            }
        }
        return start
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

/// Last pointer position over the empty canvas, in viewport points. A class held in
/// `@State` so updating it on every mouse move doesn't re-render the dashboard.
final class CanvasPointerTracker {
    /// Last spot over the empty canvas; kept after the pointer leaves it.
    var viewportLocation: CGPoint?
    /// Whether the pointer is over the empty canvas right now.
    var isOverEmptyCanvas = false
}
