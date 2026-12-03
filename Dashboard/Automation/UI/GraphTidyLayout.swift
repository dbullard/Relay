//
//  GraphTidyLayout.swift
//  Relay
//
//  Edit ▸ Arrange ▸ Tidy Up in Automation View: lays nodes out left to right in the order
//  their links run, as a pure function so it can be tested without the graph view.
//

import Foundation
import CoreGraphics

enum GraphTidyLayout {
    /// New centre positions for `sizes.keys`.
    ///
    /// Linked nodes go in columns by link depth (a node sits one column right of the
    /// furthest node feeding it), each column ordered to follow the nodes feeding it, and
    /// the block starts at `origin` (top-left). Nodes with no links among these go in a
    /// grid underneath. `currentCenters` breaks ties so the result keeps the existing
    /// top-to-bottom order where it can. Links in a loop don't push nodes rightward forever:
    /// depth stops growing at the node count.
    static func layout<ID: Hashable>(
        sizes: [ID: CGSize],
        currentCenters: [ID: CGPoint],
        links: [(from: ID, to: ID)],
        origin: CGPoint,
        columnGap: CGFloat = 100,
        rowGap: CGFloat = 40
    ) -> [ID: CGPoint] {
        let ids = Array(sizes.keys)
        guard !ids.isEmpty else { return [:] }

        let edges = links.filter { $0.from != $0.to && sizes[$0.from] != nil && sizes[$0.to] != nil }
        var linked = Set<ID>()
        var parents: [ID: [ID]] = [:]
        for edge in edges {
            linked.insert(edge.from)
            linked.insert(edge.to)
            parents[edge.to, default: []].append(edge.from)
        }

        func currentY(_ id: ID) -> CGFloat { currentCenters[id]?.y ?? 0 }
        func currentX(_ id: ID) -> CGFloat { currentCenters[id]?.x ?? 0 }

        // Longest-path depth, capped so a loop can't grow it without end.
        var depth: [ID: Int] = Dictionary(uniqueKeysWithValues: linked.map { ($0, 0) })
        let cap = max(0, linked.count - 1)
        for _ in 0..<max(1, linked.count) {
            var changed = false
            for edge in edges {
                let candidate = (depth[edge.from] ?? 0) + 1
                if candidate <= cap, candidate > (depth[edge.to] ?? 0) {
                    depth[edge.to] = candidate
                    changed = true
                }
            }
            if !changed { break }
        }

        var columns: [[ID]] = []
        for id in linked {
            let d = depth[id] ?? 0
            while columns.count <= d { columns.append([]) }
            columns[d].append(id)
        }
        columns.removeAll { $0.isEmpty }

        var result: [ID: CGPoint] = [:]
        var columnLeft = origin.x
        var linkedBottom = origin.y

        for column in columns {
            // Follow the nodes feeding each one (their new heights), else the current order.
            let ordered = column.sorted { lhs, rhs in
                let l = averageParentY(lhs, parents: parents, placed: result) ?? currentY(lhs)
                let r = averageParentY(rhs, parents: parents, placed: result) ?? currentY(rhs)
                if l != r { return l < r }
                if currentY(lhs) != currentY(rhs) { return currentY(lhs) < currentY(rhs) }
                return currentX(lhs) < currentX(rhs)
            }
            let columnWidth = ordered.map { sizes[$0]?.width ?? 0 }.max() ?? 0
            var top = origin.y
            for id in ordered {
                let size = sizes[id] ?? .zero
                result[id] = CGPoint(x: columnLeft + columnWidth / 2, y: top + size.height / 2)
                top += size.height + rowGap
            }
            linkedBottom = max(linkedBottom, top - rowGap)
            columnLeft += columnWidth + columnGap
        }

        // Unlinked nodes: a roughly square grid below the linked block, in reading order.
        let loose = ids.filter { !linked.contains($0) }.sorted { lhs, rhs in
            if currentY(lhs) != currentY(rhs) { return currentY(lhs) < currentY(rhs) }
            return currentX(lhs) < currentX(rhs)
        }
        guard !loose.isEmpty else { return result }

        let perRow = max(1, Int(Double(loose.count).squareRoot().rounded(.up)))
        var rowTop = columns.isEmpty ? origin.y : linkedBottom + rowGap * 2
        var index = 0
        while index < loose.count {
            let row = loose[index..<min(index + perRow, loose.count)]
            let rowHeight = row.map { sizes[$0]?.height ?? 0 }.max() ?? 0
            var left = origin.x
            for id in row {
                let size = sizes[id] ?? .zero
                result[id] = CGPoint(x: left + size.width / 2, y: rowTop + size.height / 2)
                left += size.width + columnGap
            }
            rowTop += rowHeight + rowGap
            index += perRow
        }
        return result
    }

    private static func averageParentY<ID: Hashable>(_ id: ID, parents: [ID: [ID]], placed: [ID: CGPoint]) -> CGFloat? {
        let ys = (parents[id] ?? []).compactMap { placed[$0]?.y }
        guard !ys.isEmpty else { return nil }
        return ys.reduce(0, +) / CGFloat(ys.count)
    }
}
