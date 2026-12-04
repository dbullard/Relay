//
//  DashboardClipboard.swift
//  Relay
//
//  Copy and paste of canvas tiles and automation nodes through the system pasteboard, so
//  a copy can be pasted into another tab or another open dashboard.
//

import Foundation
import CoreGraphics
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Edit ▸ Copy / Cut / Paste, forwarded to the graph in Automation View.
enum DashboardClipboardCommand {
    case copy
    case cut
    case paste
}

/// Cut or Copy from a tile's context menu, for the tiles that menu acts on.
struct DashboardTileClipboardRequest {
    let command: DashboardClipboardCommand
    let tileIDs: Set<UUID>
}

/// Paste in a context menu. Its own view so whether there's anything to paste is read when
/// the menu opens, not when the view around it last redrew.
struct DashboardPasteMenuItem: View {
    let isAvailable: () -> Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Paste", systemImage: "doc.on.clipboard")
        }
        .disabled(!isAvailable())
    }
}

enum DashboardClipboard {
    static let tilesType = "app.relay.Relay.tiles"
    static let graphNodesType = "app.relay.Relay.graph-nodes"

    /// Copied automation nodes: the graph they came from (for their settings and the links
    /// between them), which of its nodes were copied, and where they sat.
    struct GraphNodes: Codable {
        var graph: Data
        var nodeIds: [UUID]
        var positions: [UUID: CGPoint]
    }

    // MARK: Tiles

    static func copyTiles(_ tiles: [DashboardTileModel]) {
        guard !tiles.isEmpty, let data = try? JSONEncoder().encode(tiles) else { return }
        write(data, type: tilesType)
    }

    static func pastedTiles() -> [DashboardTileModel]? {
        guard let data = read(type: tilesType) else { return nil }
        let tiles = try? JSONDecoder().decode([DashboardTileModel].self, from: data)
        return tiles?.isEmpty == false ? tiles : nil
    }

    static var hasTiles: Bool { contains(type: tilesType) }

    // MARK: Nodes

    static func copyGraphNodes(_ nodes: GraphNodes) {
        guard !nodes.nodeIds.isEmpty, let data = try? JSONEncoder().encode(nodes) else { return }
        write(data, type: graphNodesType)
    }

    static func pastedGraphNodes() -> GraphNodes? {
        guard let data = read(type: graphNodesType) else { return nil }
        return try? JSONDecoder().decode(GraphNodes.self, from: data)
    }

    static var hasGraphNodes: Bool { contains(type: graphNodesType) }

    // MARK: Pasteboard

    private static func write(_ data: Data, type: String) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(type))
        #else
        UIPasteboard.general.setData(data, forPasteboardType: type)
        #endif
    }

    private static func read(type: String) -> Data? {
        #if os(macOS)
        return NSPasteboard.general.data(forType: NSPasteboard.PasteboardType(type))
        #else
        return UIPasteboard.general.data(forPasteboardType: type)
        #endif
    }

    private static func contains(type: String) -> Bool {
        #if os(macOS)
        return NSPasteboard.general.availableType(from: [NSPasteboard.PasteboardType(type)]) != nil
        #else
        return UIPasteboard.general.contains(pasteboardTypes: [type])
        #endif
    }

    // MARK: Placement

    /// How far to move pasted items whose original positions were `rects`, given what's
    /// already there: onto `anchor` (the pointer, centring the group on it) when there is
    /// one, otherwise a step down and right each time the spot is taken, so pasting twice
    /// doesn't stack the copies exactly on top of each other.
    static func pasteDelta(
        for rects: [CGRect],
        existingOrigins: Set<CGPointKey>,
        anchor: CGPoint?,
        step: CGFloat
    ) -> CGSize {
        guard let first = rects.first else { return .zero }
        if let anchor {
            let bounds = rects.dropFirst().reduce(first) { $0.union($1) }
            return CGSize(width: anchor.x - bounds.midX, height: anchor.y - bounds.midY)
        }
        var delta = CGSize.zero
        for _ in 0..<50 {
            let origin = CGPointKey(CGPoint(x: first.minX + delta.width, y: first.minY + delta.height))
            if !existingOrigins.contains(origin) { break }
            delta.width += step
            delta.height += step
        }
        return delta
    }

    /// A point rounded to whole points, for "is something already here" checks.
    nonisolated struct CGPointKey: Hashable {
        let x: Int
        let y: Int
        init(_ point: CGPoint) {
            x = Int(point.x.rounded())
            y = Int(point.y.rounded())
        }
    }
}
