import Foundation
import SwiftUI

/// Stable, reference-identity-comparable home for the tile-canvas action
/// closures that used to be constructor parameters on `DashboardTileCanvas`
/// and `DashboardTileContainer`.
///
/// SwiftUI compares class references by identity (`===`), not structurally,
/// so a `DashboardCanvasActionCoordinator` instance is always "the same" to
/// SwiftUI's diffing across renders -- unlike a closure literal, which is a
/// "new" value every time it's constructed even if its captured behavior is
/// identical. `DashboardRootView` creates exactly one of these per canvas
/// (via plain `@State`, not `@StateObject` -- nothing here needs to trigger
/// a SwiftUI update, it only needs a stable identity) and reassigns its
/// closures on every render. That reassignment is cheap (a handful of
/// property writes) and invisible to view diffing, because it happens
/// inside a class, not as part of comparing `DashboardTileContainer`'s
/// stored properties.
@MainActor
final class DashboardCanvasActionCoordinator {
    // MARK: Tile-canvas level (previously DashboardTileCanvas's 6 closures)

    var onExitLiveMode: (() -> Void)?
    var onGroupMoveCommit: ((UUID, CGSize) -> Void)?
    var onSnapCommit: ((UUID, CanvasFractionRegion) -> Void)?
    var onPushUndoSnapshot: ((String) -> Void)?
    var onSaveTabs: (() -> Void)?
    var onScheduleTabsSaveDebounced: ((Bool) -> Void)?
    var onFocusTileForInspector: ((UUID) -> Void)?

    // MARK: Per-tile level (previously DashboardTileContainer's 11 closures)

    var onPrimarySelect: ((UUID) -> Void)?
    var onContextSelect: ((UUID) -> Void)?
    var onDragBegan: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onPersist: ((Bool) -> Void)?
    var onUndoSnapshot: ((String) -> Void)?
    var onResizeBegan: (() -> Void)?
    var onEditRequested: ((UUID, Bool) -> Void)?
    var onDraggingTilesChanged: ((Bool) -> Void)?

    // MARK: Tile/tab mutation (previously the write side of @Binding var tile/tab)

    var onSetTile: ((UUID, UUID, DashboardTileModel) -> Void)?
    var onSetTab: ((DashboardTab) -> Void)?
    /// Writes any tab by its id. `onSetTab` writes only the tab the main window is showing;
    /// a screen can show another one.
    var onReplaceTab: ((DashboardTab) -> Void)?
    /// Read side of the tab binding: returns the root's *current* value for a
    /// tab ID. Without it, a module binding can only return the tab value
    /// captured at the container's last render. Each `tab.x = v` write through
    /// that binding then copies the stale tab, changes one field and replaces
    /// the whole tab, which undoes earlier writes and any change made since.
    var onGetTab: ((UUID) -> DashboardTab?)?
    /// The root's current canvas selection and zoom. Tiles get only a selection
    /// count and (when unselected) a placeholder zoom, so they don't all re-render
    /// when either changes; gesture handlers read the real values through these.
    var onGetSelectedTileIDs: (() -> Set<UUID>)?
    var onGetViewportZoom: (() -> CGFloat)?

    init() {}

    // MARK: Forwarding calls -- every one is a safe no-op if unconfigured.

    func exitLiveMode() { onExitLiveMode?() }
    func groupMoveCommit(anchorID: UUID, translation: CGSize) { onGroupMoveCommit?(anchorID, translation) }
    func snapCommit(anchorID: UUID, region: CanvasFractionRegion) { onSnapCommit?(anchorID, region) }
    func pushUndoSnapshot(_ title: String) { onPushUndoSnapshot?(title) }
    func saveTabs() { onSaveTabs?() }
    func scheduleTabsSaveDebounced(reconcileGraphNodes: Bool) { onScheduleTabsSaveDebounced?(reconcileGraphNodes) }
    func focusTileForInspector(tileID: UUID) { onFocusTileForInspector?(tileID) }

    func primarySelect(tileID: UUID) { onPrimarySelect?(tileID) }
    func contextSelect(tileID: UUID) { onContextSelect?(tileID) }
    func dragBegan(tileID: UUID) { onDragBegan?(tileID) }
    func delete(tileID: UUID) { onDelete?(tileID) }
    func persist(reconcileGraphNodes: Bool) { onPersist?(reconcileGraphNodes) }
    func undoSnapshot(_ title: String) { onUndoSnapshot?(title) }
    func resizeBegan() { onResizeBegan?() }
    func editRequested(tileID: UUID, selectFirstModule: Bool) { onEditRequested?(tileID, selectFirstModule) }
    func draggingTilesChanged(_ isDragging: Bool) { onDraggingTilesChanged?(isDragging) }

    func setTile(tabID: UUID, tileID: UUID, to newValue: DashboardTileModel) { onSetTile?(tabID, tileID, newValue) }
    func setTab(_ newValue: DashboardTab) { onSetTab?(newValue) }
    func replaceTab(_ newValue: DashboardTab) { onReplaceTab?(newValue) }
    func currentTab(id: UUID) -> DashboardTab? { onGetTab?(id) }
    func currentSelectedTileIDs() -> Set<UUID>? { onGetSelectedTileIDs?() }
    func currentViewportZoom() -> CGFloat? { onGetViewportZoom?() }

    /// A `Binding` for module views that reads the live tab from the root on
    /// every access (falling back to `fallback` when the root can't resolve
    /// it yet, e.g. before configuration or after deletion) and writes through
    /// `setTab`. Several writes in a row, or a write after an `await`, then
    /// apply on top of the latest tab instead of putting back an old copy.
    func liveTabBinding(fallback: DashboardTab) -> Binding<DashboardTab> {
        let tabID = fallback.id
        return Binding(
            get: { [weak self] in self?.currentTab(id: tabID) ?? fallback },
            set: { [weak self] newValue in self?.setTab(newValue) }
        )
    }

    // MARK: Screens

    /// The coordinator for a screen (a tab shown full screen on another display). Taps change
    /// tiles through the main dashboard, the same way Live Mode taps do, so each change saves
    /// and runs automations once. Everything that edits (select, drag, resize, snap, delete,
    /// inspector, leaving Live Mode) does nothing. A View-only shared tab takes no writes.
    /// Forwards to `main`'s closures at call time, since the dashboard reassigns them each render.
    static func screen(
        forwardingTo main: DashboardCanvasActionCoordinator,
        isViewOnly: @escaping (UUID) -> Bool
    ) -> DashboardCanvasActionCoordinator {
        let screen = DashboardCanvasActionCoordinator()
        screen.onSetTile = { [weak main] tabID, tileID, newValue in
            guard !isViewOnly(tabID) else { return }
            main?.setTile(tabID: tabID, tileID: tileID, to: newValue)
        }
        screen.onSetTab = { [weak main] newValue in
            guard !isViewOnly(newValue.id) else { return }
            main?.replaceTab(newValue)
        }
        screen.onGetTab = { [weak main] tabID in main?.currentTab(id: tabID) }
        screen.onPersist = { [weak main] reconcile in main?.persist(reconcileGraphNodes: reconcile) }
        screen.onSaveTabs = { [weak main] in main?.saveTabs() }
        screen.onScheduleTabsSaveDebounced = { [weak main] reconcile in main?.scheduleTabsSaveDebounced(reconcileGraphNodes: reconcile) }
        screen.onPushUndoSnapshot = { [weak main] title in main?.pushUndoSnapshot(title) }
        screen.onUndoSnapshot = { [weak main] title in main?.undoSnapshot(title) }
        screen.onGetSelectedTileIDs = { [] }
        return screen
    }
}
