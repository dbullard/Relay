import Foundation

/// Wording used by the tile editor (inspector) that is worth keeping consistent and testable.
enum TileEditorCopy {
    static let untitledTileName = "Untitled Tile"

    /// What a tile is called wherever it's listed: its name, or "Tile 3" (its place in
    /// the tab's drawing order, counted from 1) when it has none. The Overview, the
    /// inspector header and the Create Group sheet all use this, so an unnamed tile
    /// has one name. `untitledTileName` is only for when the position isn't known.
    static func displayName(tileName: String, index: Int?) -> String {
        let trimmed = tileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        guard let index else { return untitledTileName }
        return "Tile \(index + 1)"
    }

    /// A new tile's name: "Tile N", one past both the tab's tile count and the highest
    /// "Tile N" already used, so it never repeats a name another tile shows.
    static func nextTileName(in tiles: [DashboardTileModel]) -> String {
        let highestUsed = tiles.compactMap { tile -> Int? in
            let name = tile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard name.hasPrefix("Tile ") else { return nil }
            let digits = name.dropFirst("Tile ".count)
            guard !digits.isEmpty, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber) else { return nil }
            return Int(digits)
        }.max() ?? 0
        return "Tile \(max(tiles.count, highestUsed) + 1)"
    }

    /// The editor header: the tile's display name, or "3 Tiles" when several tiles are selected.
    static func headerTitle(tileName: String, tileIndex: Int? = nil, selectedTileCount: Int) -> String {
        if selectedTileCount > 1 {
            return "\(selectedTileCount) Tiles"
        }
        return displayName(tileName: tileName, index: tileIndex)
    }

    /// Undo menu name for a change to a module's settings, e.g. "Change Sennheiser Settings".
    static func moduleSettingsActionName(_ moduleName: String) -> String {
        "Change \(moduleName) Settings"
    }
}
