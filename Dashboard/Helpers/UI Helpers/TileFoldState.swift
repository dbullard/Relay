import Foundation
import Observation
import SwiftUI

/// Which collapsing tiles are open in this window. Never saved or synced, so each computer
/// opens its own.
@MainActor
@Observable
final class TileFoldState {
    /// The order they were opened in. The last one is drawn on top.
    private(set) var openTileIDs: [UUID] = []

    func isOpen(_ id: UUID) -> Bool { openTileIDs.contains(id) }

    func toggle(_ id: UUID) {
        if let index = openTileIDs.firstIndex(of: id) {
            openTileIDs.remove(at: index)
        } else {
            openTileIDs.append(id)
        }
    }

    /// A short glide that can be interrupted, or none under Reduce Motion.
    static func animation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.2, bounce: 0)
    }

    func foldAll() {
        // Writing an empty list over an empty list would still redraw the canvas.
        if !openTileIDs.isEmpty { openTileIDs = [] }
    }

    /// Folds the last opened of these tiles. Returns false when none of them is open.
    @discardableResult
    func foldLast(on tileIDs: Set<UUID>) -> Bool {
        guard let index = openTileIDs.lastIndex(where: tileIDs.contains) else { return false }
        openTileIDs.remove(at: index)
        return true
    }
}
