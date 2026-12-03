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
