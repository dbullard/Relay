//
//  RectArrangement.swift
//  Relay
//
//  Align, match size and spacing for a selection of rects, shared by canvas tiles
//  (Edit ▸ Arrange on the canvas) and automation nodes (Edit ▸ Arrange in Automation View).
//

import Foundation
import CoreGraphics

/// Edit ▸ Arrange ▸ Align: which edge or centre line of the selection to line up on.
enum ArrangeAlignment: String, CaseIterable {
    case left
    case centerHorizontally
    case right
    case top
    case centerVertically
    case bottom

    var title: String {
        switch self {
        case .left: return "Left Edges"
        case .centerHorizontally: return "Horizontal Centers"
        case .right: return "Right Edges"
        case .top: return "Top Edges"
        case .centerVertically: return "Vertical Centers"
        case .bottom: return "Bottom Edges"
        }
    }
}

/// Edit ▸ Arrange ▸ Match Size: which dimension to copy from the largest selected tile.
enum ArrangeMatchDimension: String, CaseIterable {
    case width
    case height
    case both

    var title: String {
        switch self {
        case .width: return "Width"
        case .height: return "Height"
        case .both: return "Width and Height"
        }
    }
}

/// An Edit ▸ Arrange command for the automation graph, forwarded by the root view.
enum GraphArrangeCommand {
    case align(ArrangeAlignment)
    case distribute(DistributeAxis)
    case tidyUp
}

enum RectArrangement {
    /// Each rect moved so its `alignment` edge (or centre line) lines up with the same edge of
    /// the selection's bounding box. Only rects that move are returned.
    static func aligned<ID: Hashable>(_ rects: [ID: CGRect], to alignment: ArrangeAlignment) -> [ID: CGRect] {
        guard rects.count >= 2 else { return [:] }
        let bounds = rects.values.dropFirst().reduce(rects.values.first!) { $0.union($1) }

        var moved: [ID: CGRect] = [:]
        for (id, rect) in rects {
            var origin = rect.origin
            switch alignment {
            case .left: origin.x = bounds.minX
            case .centerHorizontally: origin.x = bounds.midX - rect.width / 2
            case .right: origin.x = bounds.maxX - rect.width
            case .top: origin.y = bounds.minY
            case .centerVertically: origin.y = bounds.midY - rect.height / 2
            case .bottom: origin.y = bounds.maxY - rect.height
            }
            if origin != rect.origin {
                moved[id] = CGRect(origin: origin, size: rect.size)
            }
        }
        return moved
    }

    /// Each rect resized to the largest width and/or height in the selection, keeping its
    /// top-left corner. Only rects that change are returned.
    static func matchedSize<ID: Hashable>(_ rects: [ID: CGRect], dimension: ArrangeMatchDimension) -> [ID: CGRect] {
        guard rects.count >= 2 else { return [:] }
        let maxWidth = rects.values.map(\.width).max() ?? 0
        let maxHeight = rects.values.map(\.height).max() ?? 0

        var resized: [ID: CGRect] = [:]
        for (id, rect) in rects {
            var size = rect.size
            if dimension != .height { size.width = maxWidth }
            if dimension != .width { size.height = maxHeight }
            if size != rect.size {
                resized[id] = CGRect(origin: rect.origin, size: size)
            }
        }
        return resized
    }

    /// Rects spread along `axis` with equal gaps between them, in their current order. The
    /// first and last stay put unless the gap would drop below `minimumGap`, in which case the
    /// row grows from the first rect. Only rects that move are returned.
    static func evenlySpaced<ID: Hashable>(
        _ rects: [ID: CGRect],
        axis: DistributeAxis,
        minimumGap: CGFloat = 0
    ) -> [ID: CGRect] {
        guard rects.count >= 3 || (rects.count == 2 && minimumGap > 0) else { return [:] }
        let horizontal = axis == .horizontal

        let ordered = rects.sorted { lhs, rhs in
            let l = horizontal ? lhs.value.minX : lhs.value.minY
            let r = horizontal ? rhs.value.minX : rhs.value.minY
            return l < r
        }
        guard let first = ordered.first?.value, let last = ordered.last?.value else { return [:] }

        let start = horizontal ? first.minX : first.minY
        let end = horizontal ? last.maxX : last.maxY
        let totalLength = ordered.reduce(CGFloat(0)) { $0 + (horizontal ? $1.value.width : $1.value.height) }
        let gap = max(minimumGap, (end - start - totalLength) / CGFloat(ordered.count - 1))

        var moved: [ID: CGRect] = [:]
        var cursor = start
        for (id, rect) in ordered {
            var origin = rect.origin
            if horizontal { origin.x = cursor } else { origin.y = cursor }
            cursor += (horizontal ? rect.width : rect.height) + gap
            if abs(origin.x - rect.origin.x) > 0.5 || abs(origin.y - rect.origin.y) > 0.5 {
                moved[id] = CGRect(origin: origin, size: rect.size)
            }
        }
        return moved
    }
}
