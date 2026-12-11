import Foundation

/// Pure, UUID-addressed resolution and replacement for dashboard tabs and tiles.
///
/// Array offsets are never a safe identity for dashboard data: tabs reorder,
/// tiles are deleted, and SwiftUI bindings outlive the render pass that created
/// them. Everything here resolves the current index from a stable UUID at the
/// moment of the write, and reports `false` rather than guessing when the
/// target no longer exists.
enum DashboardTabIdentityMutation {
    static func index(of tabID: UUID, in tabs: [DashboardTab]) -> Int? {
        tabs.firstIndex { $0.id == tabID }
    }

    @discardableResult
    static func replaceTab(_ newValue: DashboardTab, withID tabID: UUID, in tabs: inout [DashboardTab]) -> Bool {
        guard let index = index(of: tabID, in: tabs) else { return false }
        tabs[index] = newValue
        return true
    }

    /// The tab holding the tile: `preferredTabID` when it does, else the first that does.
    /// The inspector commits a typed name as it goes away, which on a tab switch is after
    /// the other tab is selected.
    static func tabID(containingTile tileID: UUID, preferring preferredTabID: UUID?, in tabs: [DashboardTab]) -> UUID? {
        if let preferredTabID,
           let preferred = tabs.first(where: { $0.id == preferredTabID }),
           preferred.tiles.contains(where: { $0.id == tileID }) {
            return preferredTabID
        }
        return tabs.first { $0.tiles.contains { $0.id == tileID } }?.id
    }

    /// The tile renamed to `name` (trimmed), or nil when the tile is gone or the name
    /// wouldn't change, so committing an untouched name field adds no undo step.
    static func renamedTile(_ tileID: UUID, tabID: UUID, to name: String, in tabs: [DashboardTab]) -> DashboardTileModel? {
        guard let tabIndex = index(of: tabID, in: tabs),
              var tile = tabs[tabIndex].tiles.first(where: { $0.id == tileID }) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed != tile.name else { return nil }
        tile.name = trimmed
        return tile
    }

    @discardableResult
    static func replaceTile(_ newValue: DashboardTileModel, tabID: UUID, tileID: UUID, in tabs: inout [DashboardTab]) -> Bool {
        guard let tabIndex = index(of: tabID, in: tabs),
              let tileIndex = tabs[tabIndex].tiles.firstIndex(where: { $0.id == tileID }) else { return false }
        tabs[tabIndex].tiles[tileIndex] = newValue
        return true
    }
}
