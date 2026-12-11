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
    var title: String = "Paste"
    var systemImage: String = "doc.on.clipboard"
    let isAvailable: () -> Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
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

    // MARK: Tile style

    /// Copy Style has its own pasteboard, as in Keynote and Pages: copying a style doesn't
    /// replace what Copy put on the clipboard. Named, so it still reaches another tab or
    /// dashboard.
    static let tileStyleType = "app.relay.Relay.tile-style"

    static func copyTileStyle(_ style: TileStyle) {
        guard let data = try? JSONEncoder().encode(style) else { return }
        #if os(macOS)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(tileStyleType))
        pasteboard.clearContents()
        pasteboard.setData(data, forType: NSPasteboard.PasteboardType(tileStyleType))
        #else
        UIPasteboard(name: UIPasteboard.Name(tileStyleType), create: true)?
            .setData(data, forPasteboardType: tileStyleType)
        #endif
        DashboardMenuState.shared.setHasCopiedTileStyle(true)
    }

    static func pastedTileStyle() -> TileStyle? {
        #if os(macOS)
        let data = NSPasteboard(name: NSPasteboard.Name(tileStyleType))
            .data(forType: NSPasteboard.PasteboardType(tileStyleType))
        #else
        let data = UIPasteboard(name: UIPasteboard.Name(tileStyleType), create: false)?
            .data(forPasteboardType: tileStyleType)
        #endif
        guard let data else { return nil }
        return try? JSONDecoder().decode(TileStyle.self, from: data)
    }

    static var hasTileStyle: Bool { pastedTileStyle() != nil }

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

/// A tile's look: what Edit ▸ Copy Style takes and Paste Style gives other tiles. Everything
/// on the inspector's Formatting tab except the tile's size and its module layout, which
/// depend on what's in the tile. A default (nil) is part of the look and is pasted too.
struct TileStyle: Codable, Equatable {
    var backgroundStyle: TileBackgroundStyle
    var backgroundOpacity: Double
    var cornerRadius: CGFloat
    var backgroundCustomColor: CodableColor?
    var backgroundGradient: TileGradientBackground?
    var showsTitle: Bool
    var contentPadding: CGFloat?
    var moduleSpacing: CGFloat?
    var textFontSize: Double?
    var textFontWeight: PersonFontWeight?
    var textColor: CodableColor?
    var textCapitalization: TextCapitalizationStyle?
    var textJustification: TextJustificationStyle?
    var textVerticalAlignment: TextVerticalAlignmentStyle?
    var border: TileBorder?
    var glow: TileGlow?
    var titleStyle: TileTitleStyle?

    init(tile: DashboardTileModel) {
        backgroundStyle = tile.backgroundStyle
        backgroundOpacity = tile.backgroundOpacity
        cornerRadius = tile.cornerRadius
        backgroundCustomColor = tile.backgroundCustomColor
        backgroundGradient = tile.backgroundGradient
        showsTitle = tile.showsTitle
        contentPadding = tile.contentPadding
        moduleSpacing = tile.moduleSpacing
        textFontSize = tile.textFontSize
        textFontWeight = tile.textFontWeight
        textColor = tile.textColor
        textCapitalization = tile.textCapitalization
        textJustification = tile.textJustification
        textVerticalAlignment = tile.textVerticalAlignment
        border = tile.border
        glow = tile.glow
        titleStyle = tile.titleStyle
    }

    /// The look a new tile starts with: what Reset Style puts back.
    static let standard = TileStyle(tile: DashboardTileModel(kind: .empty, offset: .zero))

    func apply(to tile: inout DashboardTileModel) {
        tile.backgroundStyle = backgroundStyle
        tile.backgroundOpacity = backgroundOpacity
        tile.cornerRadius = cornerRadius
        tile.backgroundCustomColor = backgroundCustomColor
        tile.backgroundGradient = backgroundGradient
        tile.showsTitle = showsTitle
        tile.contentPadding = contentPadding
        tile.moduleSpacing = moduleSpacing
        tile.textFontSize = textFontSize
        tile.textFontWeight = textFontWeight
        tile.textColor = textColor
        tile.textCapitalization = textCapitalization
        tile.textJustification = textJustification
        tile.textVerticalAlignment = textVerticalAlignment
        tile.border = border
        tile.glow = glow
        tile.titleStyle = titleStyle
    }
}
