import SwiftUI

#if os(macOS)
import AppKit
#endif

struct DashboardTileCanvas: View {
    // There is deliberately no canvas-wide double-tap gesture here: a stray
    // double-tap on a tile must never exit Live Mode. Leaving Live Mode goes
    // only through its explicit control (toolbar / live menu / Cmd+L).

    /// Owned by the parent (`DashboardRootView`) so it can also read live drag
    /// state — e.g. to keep the selection action toolbar tracking a tile in
    /// real time while it's being dragged, instead of only after it commits.
    ///
    /// Plain `let`, not `@ObservedObject`/`@Bindable`: `DashboardTileInteractionSession`
    /// is `@Observable`, and this view's `body` does not read any of its
    /// per-frame gesture properties directly (the smart-guides read is
    /// isolated in `DashboardSmartGuidesLayer`, and per-tile drag/resize
    /// deltas are isolated in `DashboardTileLiveTransformHost` /
    /// `DashboardTileContainer`) -- so this view has nothing to observe here.
    let interactionSession: DashboardTileInteractionSession

    let tab: DashboardTab
    @Binding var selectedTileIDs: Set<UUID>
    @Binding var editingTileID: UUID?
    @Binding var isInspectorVisible: Bool
    /// Set when a tile should have its first module preselected the moment its
    /// settings inspector appears (currently only requested from double-click-to-edit).
    @Binding var pendingFirstModuleSelectTileID: UUID?
    @Binding var isDraggingTilesOnCanvas: Bool
    @Binding var selectionSource: TileSelectionSource
    @Binding var groupSelectionColor: Color?

    let sharedRosters: [DashboardRoster]
    let isLiveMode: Bool
    let liveModeReloadToken: UUID
    let allowTileOverlap: Bool
    let snapToGridEnabled: Bool
    let canvasSize: CGSize
    let canvasGuides: [CanvasGuide]
    let showGuidesEnabled: Bool
    let gridSizeSetting: Double
    let showGridEnabled: Bool
    let gridLineOpacity: Double
    let isPCORefreshing: Bool
    let viewportZoom: CGFloat

    /// The region of canvas space currently visible in the viewport
    /// (published by `DashboardCanvasViewportHost`, with hysteresis --
    /// see that type's doc comment). Defaults to `.infinite` ("cull
    /// nothing") for callers that don't sit inside a viewport host at all,
    /// e.g. the off-screen LAN-thumbnail renderer at the bottom of
    /// `DashboardRootView`, which needs every tile regardless of any
    /// on-screen viewport.
    var visibleCanvasRect: CGRect = .infinite

    /// Used only to compute tile bounding rects for the culling test in
    /// `DashboardCanvasVisibility.visibleTileIDs` -- matches the value
    /// `DashboardTileMetrics.effectiveSize` is called with everywhere else
    /// tile sizing is computed (`DashboardTileContainer`, `DashboardRootView`).
    var defaultTileSize: CGSize = CGSize(width: 260, height: 200)

    let disableDragging: Bool

    let actions: DashboardCanvasActionCoordinator
    /// Which collapsing tiles are open in this window.
    let foldState: TileFoldState
    var tileRemoteEditors: [UUID: [(name: String, color: Color)]] = [:]

    private struct TileRow: Identifiable {
        let id: UUID
        let snapshot: DashboardTileModel
        let isHidden: Bool
    }

    private func tileKindDiagnosticsKey(_ kind: DashboardTileKind) -> String {
        switch kind {
        case .empty: return "empty"
        case .person: return "person"
        case .pcoPlaceholder: return "pcoPlaceholder"
        case .time: return "time"
        }
    }

    private func prepareTileRowsForCanvas() -> [TileRow] {
        tab.tiles.map { tile in
            TileRow(id: tile.id, snapshot: tile, isHidden: tile.isHidden)
        }
    }

    static func withoutTiles(_ tab: DashboardTab) -> DashboardTab {
        var stripped = tab
        stripped.tiles = []
        return stripped
    }

    /// Open tiles sit above the ones they cover, the last opened on top. The selection only
    /// counts in Edit mode: a tile left selected must not cover an open one in Live Mode.
    static func hostZIndex(isLiveMode: Bool, isEditing: Bool, isSelected: Bool, openIndex: Int?, openCount: Int) -> Double {
        if !isLiveMode {
            if isEditing { return 3 }
            if isSelected { return 2 }
        }
        guard let openIndex else { return 1 }
        return 1 + Double(openIndex + 1) / Double(openCount + 1)
    }

    private func recordCanvasTileMount(_ tile: DashboardTileModel) {
        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.tileMount")
        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.tileMount.kind.\(tileKindDiagnosticsKey(tile.kind))")
    }

    var body: some View {
        GeometryReader { geo in
            // Prefer the user-defined canvas size; fall back to the GeometryReader size
            // during the first layout pass when canvasSize can be zero.
            let w = canvasSize.width > 0 ? canvasSize.width : geo.size.width
            let h = canvasSize.height > 0 ? canvasSize.height : geo.size.height

            ZStack(alignment: .topLeading) {
                if !isLiveMode, showGridEnabled, gridSizeSetting > 0, gridLineOpacity > 0 {
                    GridBackground(
                        gridSize: CGFloat(gridSizeSetting),
                        lineOpacity: gridLineOpacity
                    )
                    .frame(width: w, height: h, alignment: .topLeading)
                    .clipped()
                    .allowsHitTesting(false)
                    .zIndex(0)
                }

                let tileRows = prepareTileRowsForCanvas()
                // Most tiles get the tab without its tiles, so editing one tile doesn't
                // change an input of every other tile (see `DashboardTileContainer.tab`).
                let tabWithoutTiles = Self.withoutTiles(tab)

                // Feature-flagged (`DashboardFeatureFlags.canvasViewportCulling`,
                // default off) viewport culling: skip mounting tiles that are
                // both off-screen and safe to unmount. `cullingEnabled` and
                // `visibleIDs` are computed once per body evaluation, not
                // per-tile, and touch nothing on `interactionSession` -- see
                // the `isDraggingTilesOnCanvas` note below for why.
                let cullingEnabled = DashboardFeatureFlags.canvasViewportCulling
                let visibleIDs: Set<UUID>? = cullingEnabled
                    ? DashboardCanvasVisibility.visibleTileIDs(
                        tiles: tab.tiles, defaultTileSize: defaultTileSize, visibleRect: visibleCanvasRect)
                    : nil

                let openTileIDs = foldState.openTileIDs

                SwiftUI.ForEach(tileRows, id: \.id) { (row: TileRow) in
                    let tileID = row.id
                    let openIndex = row.snapshot.collapse == nil ? nil : openTileIDs.firstIndex(of: tileID)
                    let isEditingVisual = (editingTileID == tileID)
                    let isSelectedTile = selectedTileIDs.contains(tileID)
                    let remoteEditors = tileRemoteEditors[tileID] ?? []
                    let tileTab = (isSelectedTile || isEditingVisual || DashboardTileContainer.readsOtherTiles(row.snapshot))
                        ? tab
                        : tabWithoutTiles
                    let tileZoom = (isSelectedTile || isEditingVisual || !remoteEditors.isEmpty) ? viewportZoom : 1

                    // The mount decision itself lives in
                    // `DashboardCanvasCullingPolicy.shouldRender` (extracted
                    // so it's regression-tested independently of this view --
                    // see `DashboardCanvasCullingPolicyTests`). Note in
                    // particular that `isDraggingTilesOnCanvas` is a
                    // `@Binding<Bool>` toggled only at drag-begin/drag-end
                    // (see `DashboardTileContainer`'s
                    // `actions.draggingTilesChanged` calls), deliberately
                    // *not* `interactionSession.draggedTileID` -- reading
                    // that per-frame-reassigned property here would
                    // reintroduce the exact invalidation storm Task 2
                    // eliminated. `shouldRender`'s doc comment spells out the
                    // real cost this trades away: while any drag is in
                    // flight anywhere on the canvas, every previously-culled
                    // tile stays mounted for the gesture's whole duration,
                    // not just at its start and end.
                    let shouldRender = DashboardCanvasCullingPolicy.shouldRender(
                        tile: row.snapshot,
                        visibleTileIDs: visibleIDs,
                        isSelected: selectedTileIDs.contains(tileID),
                        isEditing: editingTileID == tileID,
                        isDraggingAnywhereOnCanvas: isDraggingTilesOnCanvas
                    )

                    if !row.isHidden, shouldRender {
                        DashboardTileLiveTransformHost(session: interactionSession, tileID: tileID) {
                            DashboardTileContainer(
                                tile: row.snapshot,
                                tab: tileTab,
                                interactionSession: interactionSession,
                                actions: actions,
                                sharedRosters: sharedRosters,
                                snapToGrid: snapToGridEnabled,
                                canvasSize: canvasSize,
                                guides: canvasGuides,
                                showGuidesEnabled: showGuidesEnabled,
                                gridSize: CGFloat(gridSizeSetting),
                                isSelected: isSelectedTile,
                                isLiveMode: isLiveMode,
                                liveModeReloadToken: liveModeReloadToken,
                                viewportZoom: tileZoom,
                                selectionOutlineColor: (selectionSource == .overviewGroup) ? groupSelectionColor : nil,
                                allowTileOverlap: allowTileOverlap,
                                draggingDisabled: disableDragging,
                                selectionCount: isSelectedTile ? selectedTileIDs.count : 0,
                                isPCORefreshing: isPCORefreshing,
                                isEditing: isEditingVisual,
                                isFolded: row.snapshot.collapse != nil && openIndex == nil,
                                foldState: foldState,
                                remoteEditors: remoteEditors
                            )
                        }
                        // The inner `.zIndex` in `DashboardTileContainer` only orders
                        // views inside this host, so raise the host itself to keep a
                        // selected (and therefore dragged -- drag-begin selects the
                        // tile) or edited tile above later siblings.
                        .zIndex(Self.hostZIndex(
                            isLiveMode: isLiveMode,
                            isEditing: isEditingVisual,
                            isSelected: isSelectedTile,
                            openIndex: openIndex,
                            openCount: openTileIDs.count
                        ))
                        .onAppear {
                            recordCanvasTileMount(row.snapshot)
                        }
                    }
                }

                DashboardSmartGuidesLayer(session: interactionSession, canvasSize: CGSize(width: w, height: h))
                    .zIndex(100)

                DashboardSnapRegionPreviewLayer(session: interactionSession, canvasSize: CGSize(width: w, height: h))
                    .zIndex(101)
            }
            .frame(width: w, height: h, alignment: .topLeading)
        }
    }
}
