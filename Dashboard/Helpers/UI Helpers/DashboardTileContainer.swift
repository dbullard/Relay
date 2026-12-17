import SwiftUI

#if os(macOS)
import AppKit
#endif

#if os(iOS)
import UIKit
#endif

struct DashboardTileContainer: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Returns true if PCO is configured (serviceTypeID is non-nil) for this tab.
    private var isPCOConfiguredForTab: Bool {
        tab.serviceTypeID != nil
    }

    let tile: DashboardTileModel
    /// This tile's tab. Its `tiles` are left EMPTY unless the tile is selected, being
    /// edited, or holds a module that reads other tiles (see `readsOtherTiles`): an
    /// edit to one tile then doesn't change this input for every other tile, so they
    /// skip re-rendering. Read other tiles through `liveTab`, never `tab.tiles`.
    let tab: DashboardTab
    /// Plain `let`, not `@ObservedObject`/`@Bindable` -- `DashboardTileInteractionSession`
    /// is `@Observable`, so reads made in `body` (and in computed properties body
    /// calls) are tracked automatically. This container's own body does NOT read
    /// `draggedTileDelta`/`groupDragDelta` -- this tile's own live drag position
    /// comes from its private `@GestureState dragOffset` instead (see the `.offset()`
    /// call near the bottom of `body`), and a *group-drag follower's* position comes
    /// from the wrapping `DashboardTileLiveTransformHost`, not from here. This
    /// container still reads `groupResizeHeightDelta`/`groupResizeOffsetYDelta`/
    /// `groupResizeFollowerIDs` directly (see `groupResizeRenderHeightDelta` etc.
    /// below) and still writes `draggedTileID`/`draggedTileDelta`/`groupDragDelta` to
    /// the session from its gesture handlers -- other consumers (the follower relay
    /// above, the root view's selection-toolbar tracking, smart guides) need those
    /// writes even though this view no longer reads them back for its own rendering.
    let interactionSession: DashboardTileInteractionSession
    let actions: DashboardCanvasActionCoordinator
    let sharedRosters: [DashboardRoster]
    let snapToGrid: Bool
    let canvasSize: CGSize
    let guides: [CanvasGuide]
    let showGuidesEnabled: Bool
    let gridSize: CGFloat
    let isSelected: Bool
    let isLiveMode: Bool
    let liveModeReloadToken: UUID
    /// The canvas zoom for a selected/edited tile or one showing remote editors (its
    /// chrome is sized by it); 1 otherwise, so zooming doesn't re-render every tile.
    /// Gesture handlers use `liveViewportZoom`.
    let viewportZoom: CGFloat
    let selectionOutlineColor: Color?
    let allowTileOverlap: Bool
    let draggingDisabled: Bool
    /// Size of the canvas selection when this tile is part of it, else 0. A count,
    /// not the set, so changing the selection only re-renders the selected tiles.
    /// Handlers that need the members use `liveSelectedTileIDs`.
    let selectionCount: Int
    let isPCORefreshing: Bool
    let isEditing: Bool
    /// A collapsing tile showing only its bar.
    let isFolded: Bool
    /// Only used by button actions, never read while drawing: opening one tile must not
    /// redraw the rest. Drawing uses `isFolded`.
    let foldState: TileFoldState
    var remoteEditors: [(name: String, color: Color)] = []

    /// Synthetic `Binding` backed by the plain `tile` value for reads and
    /// `actions.setTile` for writes -- lets the ~40 child module-plugin
    /// views below keep receiving a fully-functional `Binding<DashboardTileModel>`
    /// even though `tile` itself is no longer a `@Binding`. Being a computed
    /// property (not stored), it's invisible to SwiftUI's structural
    /// comparison of this view's stored properties.
    private var tileBinding: Binding<DashboardTileModel> {
        Binding(
            get: { tile },
            set: { newValue in actions.setTile(tabID: tab.id, tileID: tile.id, to: newValue) }
        )
    }

    /// Synthetic `Binding` that reads the root's *live* tab (falling back to
    /// the plain `tab` value) and writes via `actions.setTab`. It must not
    /// read the captured `tab`: modules (e.g. the PCO rundown) set several
    /// tab fields in a row, and from long-running tasks. With a stale getter
    /// each write would replace the whole tab with the render-time copy,
    /// dropping fresh Planning Center data and undoing newer edits.
    private var tabBinding: Binding<DashboardTab> {
        actions.liveTabBinding(fallback: tab)
    }

    /// The root's current tab, with every tile. Falls back to `tab` (possibly
    /// without its tiles) only where the root can't resolve it, e.g. off-screen
    /// LAN snapshot renders, which don't take gestures.
    private var liveTab: DashboardTab {
        actions.currentTab(id: tab.id) ?? tab
    }

    /// The canvas selection right now (not as of this view's last render).
    private var liveSelectedTileIDs: Set<UUID> {
        actions.currentSelectedTileIDs() ?? (isSelected ? [tile.id] : [])
    }

    private var liveViewportZoom: CGFloat {
        actions.currentViewportZoom() ?? viewportZoom
    }

    private var isInMultiSelection: Bool {
        selectionCount > 1
    }

    /// Modules whose content depends on other tiles in the tab (Live Transcription
    /// shares recognizer slots across tiles; a Spectrograph can follow the tab's RTA).
    /// Their tiles get the whole tab so they re-render when other tiles change.
    static func readsOtherTiles(_ tile: DashboardTileModel) -> Bool {
        (tile.modules ?? []).contains { module in
            switch module.kind {
            case .liveTranscription, .spectrograph: return true
            default: return false
            }
        }
    }

    /// A move that began but whose gesture stopped tracking without `onEnded`
    /// clearing `didBeginDrag` was cancelled. Left alone, the canvas would stay in
    /// "dragging tiles" mode, which turns off the top toolbar's hit-testing, so
    /// taps on the toolbar would fall through to the tile underneath it.
    static func moveDragWasCancelled(gestureTracking: Bool, didBeginDrag: Bool) -> Bool {
        !gestureTracking && didBeginDrag
    }

    @GestureState private var dragOffset: CGSize = .zero
    /// True while the move `DragGesture` is tracking. `@GestureState` resets when
    /// the gesture ends *or* is cancelled, but `onEnded` runs only on a normal
    /// release, so this is how a cancelled move gets cleaned up. See
    /// `moveDragWasCancelled`.
    @GestureState private var isMoveGestureTracking: Bool = false
    /// Briefly masks the move gesture off, which makes SwiftUI cancel it. Set when
    /// a move's release never arrived (see `lostReleaseMonitor`).
    @State private var isMoveGestureSuspended: Bool = false
    #if os(macOS)
    /// Watches for a new press while this tile is moving. With one pointer that
    /// can't happen unless the release that should have ended the move was lost,
    /// as a touchscreen driver (FOH's UPDD, say) can. SwiftUI then keeps the
    /// move alive with no end or cancel, the canvas stays in "dragging tiles" mode,
    /// and taps on the top toolbar fall through to the tile underneath it.
    @State private var lostReleaseMonitor: Any?
    #endif
    @State private var lastDragTranslation: CGSize = .zero
    @State private var didBeginDrag: Bool = false
    @State private var isGroupResizeActive: Bool = false
    @State private var isTileResizeActive: Bool = false
    @State private var isPCORundownColumnResizeActive: Bool = false
    @State private var lastGroupResizeSize: CGSize = .zero
    @State private var lastGroupResizeOffsetY: CGFloat = 0
    /// Where the tile was released relative to where it settled (grid snap or an
    /// overlap rejection). The settle animation springs this back to zero.
    @State private var settleResidual: CGSize = .zero
    @State private var settleTrigger = 0
    #if os(iOS)
    @State private var snapFeedbackTrigger = 0
    #endif
    /// A click on one tile of a multi-selection collapses the selection to it,
    /// but only once a double-click (which edits the whole selection) is ruled out.
    @State private var pendingSelectionCollapse: Task<Void, Never>?
    /// Recognises a double-click from two single taps, so one exclusive tap gesture
    /// handles both (see the tap gesture in `tileContainerView`).
    @State private var tapSequence = DashboardTileTapSequence()
    /// Renaming the tile in place, after a double-click on its name row.
    @State private var isRenamingTitle = false
    @State private var titleDraft = ""
    @FocusState private var isTitleFieldFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func moduleKindDiagnosticsKey(_ kind: DashboardModuleKind) -> String {
        switch kind {
        case .person: return "person"
        case .pcoRundown: return "pcoRundown"
        case .pcoTeamAssignments: return "pcoTeamAssignments"
        case .rosterTeamAssignments: return "rosterTeamAssignments"
        case .shureWireless: return "shureWireless"
        case .shureOverview: return "shureOverview"
        case .sennheiserWireless: return "sennheiserWireless"
        case .proPresenter: return "proPresenter"
        case .resolume: return "resolume"
        case .time: return "time"
        case .timecode: return "timecode"
        case .dawTransport: return "dawTransport"
        case .rosterPicker: return "rosterPicker"
        case .text: return "text"
        case .image: return "image"
        case .document: return "document"
        case .ndi: return "ndi"
        case .webpage: return "webpage"
        case .youtubeStreamMonitor: return "youtubeStreamMonitor"
        case .separator: return "separator"
        case .liveTranscription: return "liveTranscription"
        case .dbReader: return "dbReader"
        case .button: return "button"
        case .rta: return "rta"
        case .spectrograph: return "spectrograph"
        case .consoleMeters: return "consoleMeters"
        case .klangCue: return "klangCue"
        case .musicPlayer: return "musicPlayer"
        case .pcoLive: return "pcoLive"
        case .unsupported: return "unsupported"
        }
    }

    private func recordCanvasModuleMount(_ module: DashboardModuleModel) {
        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.moduleMount")
        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.moduleMount.kind.\(moduleKindDiagnosticsKey(module.kind))")
        // Timestamped, per-event companion to the counters above -- lets an
        // exported log show *when* and on *which* tile a module remounted,
        // instead of just a session-long total. See CANVAS MOUNT TRACE.
        let tileIDSuffix = tile.id.uuidString.prefix(8)
        let moduleIDSuffix = module.id.uuidString.prefix(8)
        RelayDiagnosticsStore.shared.recordCanvasMount(
            "mount kind=\(moduleKindDiagnosticsKey(module.kind)) tile=\(tileIDSuffix) module=\(moduleIDSuffix)"
        )
    }

    /// Default tile size for this container. Kept local so this nested type
    /// does not depend on instance members of the parent DashboardRootView.
    private var defaultTileSize: CGSize {
        #if os(iOS)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isCompact = (horizontalSizeClass == .compact)
        let scale: CGFloat = (isPad && !isCompact) ? 0.9 : 1.0
        let base = CGSize(width: 260, height: 200)
        return CGSize(width: base.width * scale, height: base.height * scale)
        #else
        return CGSize(width: 260, height: 200)
        #endif
    }

    private var effectiveSize: CGSize {
        DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
    }

    private var tileCornerRadius: CGFloat {
        tile.cornerRadius
    }

    @ViewBuilder
    private func selectionOutlineLayer(size: CGSize) -> some View {
        let shouldShowSelectionChrome = (!isLiveMode && isSelected) || !activeSnapEdges.isEmpty
        if shouldShowSelectionChrome {
            let safeZoom = max(0.0001, viewportZoom)
            let outlineLineWidth = max(1, min(4, 2 / safeZoom))
            // Keep the selection stroke and resize handles in the same overlay layer
            // so the handles visually belong to the blue highlight outline.
            let outlineColor: Color = {
                if isOverlappingAnotherTile {
                    return .red
                }
                if isSelected, let override = selectionOutlineColor {
                    return override
                }
                return .accentColor
            }()

            ZStack {
                RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous)
                    .strokeBorder(
                        outlineColor,
                        lineWidth: (isSelected && !isLiveMode) ? outlineLineWidth : 0
                    )
                    // Selection ring stays at the tile's bounds even though the
                    // resize-handles layer below intentionally extends past them.
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(false)

                // Handles are already gated by isLiveMode and by `showsIndicator`.
                // This layer is intentionally sized larger than the tile so the
                // 44pt resize-handle hit halos remain reachable past the edges.
                // A folded tile is opened before it's resized.
                if !isFolded {
                    resizeHandlesLayer(size: size, interactionSession: interactionSession)
                }
            }
        }
    }

    @ViewBuilder
    private func remotePresenceOverlay(size: CGSize) -> some View {
        let safeZoom = max(0.0001, viewportZoom)
        let ringWidth = max(1.5, 2 / safeZoom)
        let primary = remoteEditors[0].color

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: tileCornerRadius, style: .continuous)
                .strokeBorder(primary, lineWidth: ringWidth)
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 2) {
                // Keyed by name (numbered when two editors share one), so a badge keeps
                // its identity when editors join or leave instead of shifting by position.
                ForEach(remotePresenceBadges, id: \.id) { badge in
                    Text(badge.name)
                        .font(.system(size: max(8, 10 / safeZoom), weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, 5 / safeZoom)
                        .padding(.vertical, 2 / safeZoom)
                        .background(badge.color)
                        .clipShape(RoundedRectangle(cornerRadius: 3 / safeZoom, style: .continuous))
                }
            }
            .offset(y: -(remoteEditors.count == 1 ? 20 : CGFloat(remoteEditors.count) * 18 + 4) / safeZoom)
            .allowsHitTesting(false)
        }
    }

    private var remotePresenceBadges: [(id: String, name: String, color: Color)] {
        var seen: [String: Int] = [:]
        return remoteEditors.map { editor in
            let occurrence = seen[editor.name, default: 0]
            seen[editor.name] = occurrence + 1
            return (id: "\(editor.name)#\(occurrence)", name: editor.name, color: editor.color)
        }
    }

    /// What a tile covers for the overlap checks: all of it, or just the bar of a collapsing one.
    private func overlapRect(of other: DashboardTileModel, movedBy delta: CGSize = .zero) -> CGRect {
        TileFoldLayout.overlapRect(
            tile: other,
            size: DashboardTileSnappingHelper.effectiveSize(for: other, defaultTileSize: defaultTileSize),
            offset: CGSize(width: other.offset.width + delta.width, height: other.offset.height + delta.height)
        )
    }

    private var isOverlappingAnotherTile: Bool {
        guard !allowTileOverlap, isSelected, !isLiveMode else { return false }
        // Other members of a multi-selection move with this tile, so their current
        // positions aren't obstacles while it's being dragged.
        let movesWithThisTile: Set<UUID> = (dragOffset != .zero && isInMultiSelection)
            ? liveSelectedTileIDs
            : []

        let currentRect = overlapRect(of: tile, movedBy: dragOffset)

        for other in liveTab.tiles where other.id != tile.id && !other.isHidden && !movesWithThisTile.contains(other.id) {
            if currentRect.intersects(overlapRect(of: other)) {
                return true
            }
        }

        return false
    }

    /// True when this tile is a non-anchor member of a group resize
    /// currently in progress (driven by the anchor tile's resize handle).
    private var isGroupResizeFollower: Bool {
        interactionSession.groupResizeFollowerIDs.contains(tile.id)
    }

    /// Height delta to layer on top of this tile's stored size while
    /// following a group resize. Zero otherwise.
    private var groupResizeRenderHeightDelta: CGFloat {
        isGroupResizeFollower ? interactionSession.groupResizeHeightDelta : 0
    }

    /// OffsetY delta to layer on top of this tile's stored offset while
    /// following a group resize. Zero otherwise.
    private var groupResizeRenderOffsetYDelta: CGFloat {
        isGroupResizeFollower ? interactionSession.groupResizeOffsetYDelta : 0
    }

    private func beginGroupResize() {
        isGroupResizeActive = true
        lastGroupResizeSize = effectiveSize
        lastGroupResizeOffsetY = tile.offset.height
        if shouldGroupResizeTogether() {
            interactionSession.beginGroupResize(followers: TileFoldLayout.groupResizeFollowers(
                of: tile.id,
                selected: liveSelectedTileIDs,
                in: liveTab.tiles,
                openTileIDs: foldState.openTileIDs
            ))
        }
    }

    private func endGroupResize() {
        isGroupResizeActive = false
    }

    /// Drops a move drag the tile can't make right now. During a resize the same
    /// mouse drag reaches the move gesture too (macOS sends it to both), and the
    /// resize owns the session: its group followers and height delta live there
    /// until `commitGroupResizeIfNeeded` applies them on mouse-up. Resetting it
    /// here wiped them a few events in, so the other selected tiles never resized.
    private func cancelMoveDrag() {
        didBeginDrag = false
        lastDragTranslation = .zero
        if !isTileResizeActive && !isGroupResizeActive {
            interactionSession.reset()
        }
        actions.draggingTilesChanged(false)
    }

    #if os(macOS)
    private func removeLostReleaseMonitor() {
        guard let monitor = lostReleaseMonitor else { return }
        NSEvent.removeMonitor(monitor)
        lostReleaseMonitor = nil
    }
    #endif

    /// Applies the session's accumulated group-resize deltas to every
    /// follower tile's stored model exactly once, then resets the session.
    /// Called from `onResizeEnded`.
    private func commitGroupResizeIfNeeded() {
        guard !interactionSession.groupResizeFollowerIDs.isEmpty else { return }

        let heightDelta = interactionSession.groupResizeHeightDelta
        let offsetYDelta = interactionSession.groupResizeOffsetYDelta
        let followerIDs = interactionSession.groupResizeFollowerIDs

        var updatedTab = liveTab
        for idx in updatedTab.tiles.indices where followerIDs.contains(updatedTab.tiles[idx].id) {
            var other = updatedTab.tiles[idx]

            if abs(heightDelta) > 0.1 {
                // Must match the size this follower is actually RENDERED at
                // (DashboardTileMetrics.effectiveSize). An auto-sized tile
                // takes its height from its modules (a PCO Rundown tile renders
                // at 260pt with no explicit size); basing the post-resize height
                // on the plain default tile size made the follower's committed
                // height jump, usually shrinking, when the drag ended.
                let currentSize = DashboardTileMetrics.effectiveSize(
                    for: other,
                    defaultTileSize: defaultTileSize
                )
                let newHeight = max(DashboardTileMetrics.minHeight, currentSize.height + heightDelta)
                other.size = CGSize(width: currentSize.width, height: newHeight)
            }

            if abs(offsetYDelta) > 0.1 {
                other.offset.height += offsetYDelta
            }

            updatedTab.tiles[idx] = other
        }
        actions.setTab(updatedTab)

        interactionSession.reset()
    }

    private func shouldGroupResizeTogether() -> Bool {
        isInMultiSelection
    }

    @ViewBuilder
    private func resizeHandlesLayer(size: CGSize, interactionSession: DashboardTileInteractionSession) -> some View {
        let others = liveTab.tiles.filter { $0.id != tile.id }.map { other in
            (tile: other, size: DashboardTileSnappingHelper.effectiveSize(for: other, defaultTileSize: defaultTileSize))
        }
        let otherTileRects = others.map { CGRect(origin: CGPoint(x: $0.tile.offset.width, y: $0.tile.offset.height), size: $0.size) }

        DashboardTileResizeHandlesLayer(
            size: size,
            tileSize: tile.size,
            defaultSize: defaultTileSize,
            isLiveMode: isLiveMode,
            isSelected: isSelected,
            isGroupResizeMode: isInMultiSelection,
            draggingDisabled: draggingDisabled,
            tileOffset: tile.offset,
            guides: guides,
            canvasSize: canvasSize,
            showGuidesEnabled: showGuidesEnabled,
            snapToGrid: snapToGrid,
            gridSize: gridSize,
            viewportZoom: viewportZoom,
            otherTileRects: otherTileRects,
            resizeObstacles: TileFoldLayout.resizeObstacles(for: tile, size: size, others: others),
            allowTileOverlap: allowTileOverlap,
            keepClear: TileFoldLayout.arrowRect(tile: tile, size: size),
            interactionSession: interactionSession,
            onResizeBegan: {
                isTileResizeActive = true
                actions.resizeBegan()
                beginGroupResize()
            },
            onResizeEnded: {
                isTileResizeActive = false
                commitGroupResizeIfNeeded()
                endGroupResize()
                actions.persist(reconcileGraphNodes: false)
            },
            onResizeChanged: handleResizeChanged
        )
    }

    /// Applies one resize-handle drag-changed event's full result -- new
    /// size and, when the dragged handle's orientation anchors the
    /// opposite edge, a new top and/or left offset -- as a SINGLE
    /// `actions.setTile` call.
    ///
    /// All affected fields are combined into one local `tile` snapshot
    /// before the single write. This is required because
    /// `ResizeHandle.applyResizeDrag` invokes `onResizeChanged` once per
    /// drag-changed event, synchronously, with no re-render in between --
    /// so a corner-handle drag that changes size AND an offset in the same
    /// event would, if each field were written via its own separate
    /// `actions.setTile` call, have each call read the same stale `tile`
    /// snapshot (since `tile` is a `let`, fixed for this whole render) and
    /// clobber whatever the previous call in the same event just wrote.
    private func handleResizeChanged(newSize: CGSize, newOffsetY: CGFloat?, newOffsetX: CGFloat?) {
        let previousSize = lastGroupResizeSize
        var updated = tile
        updated.size = newSize

        if let newOffsetY {
            updated.offset.height = newOffsetY
        }
        if let newOffsetX {
            updated.offset.width = newOffsetX
        }

        actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)

        if isGroupResizeActive,
           shouldGroupResizeTogether(),
           abs(newSize.height - previousSize.height) > 0.1 {
            let deltaHeight = newSize.height - previousSize.height
            interactionSession.groupResizeHeightDelta += deltaHeight
        }
        if isGroupResizeActive {
            lastGroupResizeSize = newSize
        }

        if let newOffsetY {
            let deltaTop = newOffsetY - lastGroupResizeOffsetY
            if isGroupResizeActive, shouldGroupResizeTogether() {
                interactionSession.groupResizeOffsetYDelta += deltaTop
            }
            if isGroupResizeActive {
                lastGroupResizeOffsetY = newOffsetY
            }
        }
    }

    private struct DragSnapResult {
        let translation: CGSize
        let snapEdges: Set<DashboardTileSnapEdge>
        let smartGuides: [SmartGuideLine]
    }

    @State private var activeSnapEdges: Set<DashboardTileSnapEdge> = []

    private func updateActiveSnapEdgesIfNeeded(_ snapEdges: Set<DashboardTileSnapEdge>) {
        guard activeSnapEdges != snapEdges else { return }

        DispatchQueue.main.async {
            guard self.activeSnapEdges != snapEdges else { return }
            let didEngageSnap = self.activeSnapEdges.isEmpty && !snapEdges.isEmpty
            self.activeSnapEdges = snapEdges
            if didEngageSnap {
                self.playSnapFeedback()
            }
        }
    }

    private func playSnapFeedback() {
        #if os(macOS)
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        #else
        snapFeedbackTrigger &+= 1
        #endif
    }

    /// Glides the just-committed tile from where it was released to where it
    /// settled. `residual` is release position minus committed position.
    private func settleAfterRelease(residual: CGSize, didSnap: Bool) {
        guard abs(residual.width) > 0.5 || abs(residual.height) > 0.5 else { return }
        if didSnap {
            playSnapFeedback()
        }
        guard !reduceMotion else { return }
        settleResidual = residual
        settleTrigger &+= 1
    }

    private func clearActiveSnapEdgesIfNeeded() {
        guard !activeSnapEdges.isEmpty else { return }
        activeSnapEdges.removeAll()
    }

    private func updateActiveSnapRegionIfNeeded(_ region: CanvasFractionRegion?, tileFrames: [UUID: CGRect]) {
        if interactionSession.activeSnapRegion != region {
            interactionSession.activeSnapRegion = region
        }
        if interactionSession.activeSnapTileFrames != tileFrames {
            interactionSession.activeSnapTileFrames = tileFrames
        }
    }

    private func clearActiveSnapRegionIfNeeded() {
        if interactionSession.activeSnapRegion != nil {
            interactionSession.activeSnapRegion = nil
        }
        if !interactionSession.activeSnapTileFrames.isEmpty {
            interactionSession.activeSnapTileFrames = [:]
        }
    }

    private var isTileSnapModifierActive: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        // On iOS, treat Snap-to-Grid enabled as "Shift held" so dragging live-snaps like macOS.
        snapToGrid
        #endif
    }

    private func dragSnapResult(
        rawTranslation: CGSize,
        tileSize: CGSize,
        isSnapModifierActive: Bool
    ) -> DragSnapResult {
        guard isSnapModifierActive else {
            return DragSnapResult(translation: rawTranslation, snapEdges: [], smartGuides: [])
        }

        var translation = rawTranslation
        var didSnapToGuideOrTile = false

        if showGuidesEnabled {
            let guideSnap = guideAndCanvasSnapResult(
                translation: translation,
                tileSize: tileSize
            )
            translation = guideSnap.translation
            didSnapToGuideOrTile = didSnapToGuideOrTile || !guideSnap.snapEdges.isEmpty
        }

        let proposedOffset = CGSize(
            width: tile.offset.width + translation.width,
            height: tile.offset.height + translation.height
        )
        let snapResult = DashboardTileSnappingHelper.snapOffsetToNearbyTiles(
            proposedOffset: proposedOffset,
            currentTileID: tile.id,
            in: liveTab,
            canvasSize: canvasSize,
            defaultTileSize: defaultTileSize
        )
        let snappedOffset = snapResult.offset

        let deltaX = snappedOffset.width - proposedOffset.width
        let deltaY = snappedOffset.height - proposedOffset.height

        if abs(deltaX) > 0.5 {
            didSnapToGuideOrTile = true
        }
        if abs(deltaY) > 0.5 {
            didSnapToGuideOrTile = true
        }

        translation = CGSize(
            width: snappedOffset.width - tile.offset.width,
            height: snappedOffset.height - tile.offset.height
        )

        // Live grid snapping while dragging when Snap to Grid is enabled and Shift is held (macOS)
        // or Snap-to-Grid is enabled (iOS). Skip grid snapping if guide or tile snapping already won.
        if snapToGrid, gridSize > 0, !didSnapToGuideOrTile {
            translation = gridSnappedTranslation(
                translation: translation
            )
        }

        let finalOffset = CGSize(
            width: tile.offset.width + translation.width,
            height: tile.offset.height + translation.height
        )
        return DragSnapResult(
            translation: translation,
            snapEdges: snapEdges(for: finalOffset, size: tileSize),
            smartGuides: snapResult.activeGuides
        )
    }

    private func guideAndCanvasSnapResult(
        translation: CGSize,
        tileSize: CGSize
    ) -> DragSnapResult {
        let rawX = tile.offset.width + translation.width
        let rawY = tile.offset.height + translation.height
        let left = rawX
        let right = rawX + tileSize.width
        let top = rawY
        let bottom = rawY + tileSize.height
        let snapThreshold: CGFloat = 30

        var snappedX = rawX
        var snappedY = rawY
        var bestDX = snapThreshold
        var bestDY = snapThreshold
        var horizontalEdge: DashboardTileSnapEdge?
        var verticalEdge: DashboardTileSnapEdge?

        if !guides.isEmpty {
            for guide in guides {
                switch guide.orientation {
                case .vertical:
                    let guideX = guide.position
                    let dxLeft = abs(guideX - left)
                    let dxRight = abs(guideX - right)
                    let dx = min(dxLeft, dxRight)
                    if dx < bestDX {
                        bestDX = dx
                        if dxLeft <= dxRight {
                            snappedX = guideX
                            horizontalEdge = .left
                        } else {
                            snappedX = guideX - tileSize.width
                            horizontalEdge = .right
                        }
                    }

                case .horizontal:
                    let guideY = guide.position
                    let dyTop = abs(guideY - top)
                    let dyBottom = abs(guideY - bottom)
                    let dy = min(dyTop, dyBottom)
                    if dy < bestDY {
                        bestDY = dy
                        if dyTop <= dyBottom {
                            snappedY = guideY
                            verticalEdge = .top
                        } else {
                            snappedY = guideY - tileSize.height
                            verticalEdge = .bottom
                        }
                    }
                }
            }
        }

        if canvasSize.width > 0 {
            let dxLeftEdge = abs(left)
            if dxLeftEdge < bestDX {
                bestDX = dxLeftEdge
                snappedX = 0
                horizontalEdge = .left
            }

            let dxRightEdge = abs(right - canvasSize.width)
            if dxRightEdge < bestDX {
                bestDX = dxRightEdge
                snappedX = canvasSize.width - tileSize.width
                horizontalEdge = .right
            }
        }

        if canvasSize.height > 0 {
            let dyTopEdge = abs(top)
            if dyTopEdge < bestDY {
                bestDY = dyTopEdge
                snappedY = 0
                verticalEdge = .top
            }

            let dyBottomEdge = abs(bottom - canvasSize.height)
            if dyBottomEdge < bestDY {
                bestDY = dyBottomEdge
                snappedY = canvasSize.height - tileSize.height
                verticalEdge = .bottom
            }
        }

        var edges: Set<DashboardTileSnapEdge> = []
        if bestDX < snapThreshold, let horizontalEdge {
            edges.insert(horizontalEdge)
        }
        if bestDY < snapThreshold, let verticalEdge {
            edges.insert(verticalEdge)
        }

        return DragSnapResult(
            translation: CGSize(
                width: snappedX - tile.offset.width,
                height: snappedY - tile.offset.height
            ),
            snapEdges: edges,
            smartGuides: []
        )
    }

    private func gridSnappedTranslation(translation: CGSize) -> CGSize {
        let proposedOffset = CGSize(
            width: tile.offset.width + translation.width,
            height: tile.offset.height + translation.height
        )
        let snappedX = (proposedOffset.width / gridSize).rounded() * gridSize
        let snappedY = (proposedOffset.height / gridSize).rounded() * gridSize

        return CGSize(
            width: snappedX - tile.offset.width,
            height: snappedY - tile.offset.height
        )
    }

    private func isInResizeHandleHitArea(_ point: CGPoint, size: CGSize) -> Bool {
        guard !isLiveMode, isSelected, !isFolded else { return false }
        if let arrow = TileFoldLayout.arrowRect(tile: tile, size: size), arrow.contains(point) { return false }

        // Match the resize handles' hit radius (constant on screen at any zoom) so
        // the move-drag gesture defers to them anywhere the resize cursor is shown.
        // The radius is capped by tile size, and an iPad handle sizes itself from the
        // stored size while the macOS surface uses the rendered one; taking the
        // smaller keeps this from blocking a move where no handle would pick it up.
        let hitRadius = min(
            DashboardTileResizeHitTarget.hitRadius(viewportZoom: viewportZoom, tileSize: size),
            DashboardTileResizeHitTarget.hitRadius(viewportZoom: viewportZoom, tileSize: tile.size ?? defaultTileSize)
        )
        let layout = DashboardTileResizeHandleLayout(size: size)

        func near(_ target: CGPoint) -> Bool {
            hypot(point.x - target.x, point.y - target.y) <= hitRadius
        }

        // In group-resize mode, `DashboardTileResizeHandlesLayer` only
        // renders and hit-tests the top/bottom edge handles (see its
        // `isGroupResizeMode` branch and the `allowedOrientations` filter
        // passed to `DashboardResizeInteractionSurface`) -- the corner and
        // left/right positions have no live handle behind them. Reserving
        // those positions here too, unconditionally, created a dead zone:
        // a drag started there was blocked from moving the tile (this
        // guard said "that's a resize handle") but no resize handle was
        // actually there to pick it up either, so the drag silently did
        // nothing -- or, once the cursor drifted a few points outside the
        // 14pt hit radius, fell into an ordinary (and group-following)
        // tile move, which read as the tile "randomly" moving instead of
        // resizing. Only reserve the positions that are actually live for
        // the current mode so the fallback to move-drag is consistent.
        if shouldGroupResizeTogether() {
            return near(layout.topEdge) || near(layout.bottomEdge)
        }

        return near(layout.topLeft)
            || near(layout.topRight)
            || near(layout.bottomRight)
            || near(layout.bottomLeft)
            || near(layout.leftEdge)
            || near(layout.rightEdge)
            || near(layout.topEdge)
            || near(layout.bottomEdge)
    }

    var body: some View {
        tileContainerView
    }

    @ViewBuilder
    private var tileContainerView: some View {
        let baseSize = effectiveSize
        let size = CGSize(
            width: baseSize.width,
            height: max(DashboardTileMetrics.minHeight, baseSize.height + groupResizeRenderHeightDelta)
        )
        // What's on screen: the whole tile, or just its bar. The modules always get `size`.
        let shownRect = TileFoldLayout.shownRect(tile: tile, size: size, isFolded: isFolded)
        let shownSize = shownRect.size
        let formatting = TileTextFormatting(
            fontSize: tile.textFontSize,
            fontWeight: tile.textFontWeight,
            textColor: tile.textColor,
            capitalization: tile.textCapitalization,
            justification: tile.textJustification,
            verticalAlignment: tile.textVerticalAlignment
        )
        let coreTile = DashboardTileShell(
            tile: tile,
            titleText: titleText,
            size: size,
            cornerRadius: tileCornerRadius,
            activeSnapEdges: activeSnapEdges,
            isLiveMode: isLiveMode,
            isFolded: isFolded,
            isRenaming: isRenamingTitle && !isLiveMode,
            onToggleFold: toggleFold
        ) {
            tileView(size: size)
                .environment(\.tileTextFormatting, formatting)
        }

        let interactiveTile = coreTile
            .overlay(alignment: tile.collapse == .up ? .bottom : .top) {
                if isRenamingTitle && !isLiveMode {
                    inlineTitleEditor
                }
            }
            // The tile body's hit shape. It must come before the overlays: applied
            // after them it clipped hit-testing to the tile's rectangle, so the half
            // of each resize handle's hit area that reaches past the edge never got
            // a click or touch.
            .contentShape(Rectangle())
            .overlay {
                if isSelected || !activeSnapEdges.isEmpty {
                    selectionOutlineLayer(size: shownSize)
                        .allowsHitTesting(!isLiveMode)
                }
            }
            .overlay {
                if !remoteEditors.isEmpty && !isLiveMode {
                    remotePresenceOverlay(size: shownSize)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .top) {
                if isTileResizeActive {
                    DashboardTileResizeSizeHUD(size: size)
                        .offset(y: -28)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isTileResizeActive)
            // This tile's OWN drag is rendered via `dragOffset`, SwiftUI's native
            // `@GestureState` -- private to this view instance, updated in lockstep
            // with the gesture recognizer, and never the cause of the invalidation
            // storm fixed elsewhere in this file (a `@GestureState` change never
            // invalidates sibling views). Regressed once (moved entirely to the
            // `interactionSession`-relayed path below, which added a cross-view
            // indirection and caused visible drag jitter), then restored.
            //
            // Only a *group-drag follower* (no gesture of its own) needs the
            // `interactionSession` relay, applied by the wrapping
            // `DashboardTileLiveTransformHost` via `.offset()` around this whole
            // view. `groupResizeRenderOffsetYDelta` is the comparatively rare
            // group-resize case, which also has no gesture of its own here.
            .offset(
                x: tile.offset.width + dragOffset.width,
                y: tile.offset.height + shownRect.minY + dragOffset.height + groupResizeRenderOffsetYDelta
            )
            // Released tiles that grid-snap or bounce back from an overlap glide to
            // their committed position instead of jumping: the tile starts where it
            // was dropped (`settleResidual`) and springs to zero offset. Not used
            // under Reduce Motion, where `settleTrigger` never changes.
            .keyframeAnimator(initialValue: CGSize.zero, trigger: settleTrigger) { content, residual in
                content.offset(residual)
            } keyframes: { _ in
                KeyframeTrack {
                    MoveKeyframe(settleResidual)
                    SpringKeyframe(CGSize.zero, duration: 0.3, spring: .init(duration: 0.3, bounce: 0))
                }
            }
            #if os(iOS)
            .sensoryFeedback(.alignment, trigger: snapFeedbackTrigger)
            #endif
            .zIndex(
                (isEditing)
                ? 15           // actively edited tiles on top of all tiles
                : (isSelected ? 10 : 0) // selected tiles above unselected tiles
            )
            .onChange(of: isPCORundownColumnResizeActive) { _, isActive in
                guard isActive else { return }
                didBeginDrag = false
                lastDragTranslation = .zero
                interactionSession.reset()
                actions.draggingTilesChanged(false)
            }
            .onChange(of: isMoveGestureTracking) { _, tracking in
                // A move that snaps straight back to where it started shows snap lines
                // without ever beginning a drag, so a cancel there has to clear them
                // too. A resize in progress owns the lines and clears its own.
                if !tracking, !isTileResizeActive, !interactionSession.activeSmartGuides.isEmpty {
                    interactionSession.activeSmartGuides.removeAll()
                }
                guard Self.moveDragWasCancelled(gestureTracking: tracking, didBeginDrag: didBeginDrag) else { return }
                clearActiveSnapEdgesIfNeeded()
                cancelMoveDrag()
            }
            #if os(macOS)
            .onChange(of: didBeginDrag) { _, began in
                removeLostReleaseMonitor()
                guard began else { return }
                lostReleaseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
                    // The move's release was lost: cancel the move (the gesture-state
                    // reset above does the cleanup), then let the gesture work again.
                    isMoveGestureSuspended = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { isMoveGestureSuspended = false }
                    return event
                }
            }
            .onDisappear { removeLostReleaseMonitor() }
            #endif
            .onChange(of: isLiveMode) { _, isLive in
                guard isLive,
                      isTileResizeActive
                        || isGroupResizeActive
                        || !interactionSession.groupResizeFollowerIDs.isEmpty
                else { return }
                isTileResizeActive = false
                endGroupResize()
                interactionSession.reset()
            }

        let dragGesture = DragGesture()
            .updating($dragOffset) { value, state, transaction in
                transaction.disablesAnimations = true
                guard !isLiveMode, !draggingDisabled, !isPCORundownColumnResizeActive, !isTileResizeActive else { return }
                guard !isInResizeHandleHitArea(value.startLocation, size: size) else { return }

                let snapResult = dragSnapResult(
                    rawTranslation: value.translation,
                    tileSize: size,
                    isSnapModifierActive: isTileSnapModifierActive
                )
                state = snapResult.translation

                updateActiveSnapEdgesIfNeeded(snapResult.snapEdges)
            }
            .updating($isMoveGestureTracking) { _, tracking, _ in
                tracking = true
            }
                .onChanged { value in
                    guard !isLiveMode, !draggingDisabled, !isPCORundownColumnResizeActive, !isTileResizeActive else {
                        cancelMoveDrag()
                        return
                    }
                    guard !isInResizeHandleHitArea(value.startLocation, size: size) else { return }
                    let snapResult = dragSnapResult(
                        rawTranslation: value.translation,
                        tileSize: size,
                        isSnapModifierActive: isTileSnapModifierActive
                    )
                    let currentTranslation = snapResult.translation
                    updateActiveSnapEdgesIfNeeded(snapResult.snapEdges)
                    interactionSession.activeSmartGuides = snapResult.smartGuides

                    let delta = CGSize(
                        width: currentTranslation.width - lastDragTranslation.width,
                        height: currentTranslation.height - lastDragTranslation.height
                    )

                    guard abs(delta.width) > 0.001 || abs(delta.height) > 0.001 else {
                        return
                    }

                    if !didBeginDrag {
                        didBeginDrag = true
                        actions.dragBegan(tileID: tile.id)
                        actions.draggingTilesChanged(true)
                        let selection = liveSelectedTileIDs
                        if selection.count > 1, selection.contains(tile.id) {
                            interactionSession.groupDragFollowerIDs = selection.subtracting([tile.id])
                        }
                    }

                    lastDragTranslation = currentTranslation
                    // Animation-disabled to match `dragOffset`'s `@GestureState` update
                    // above (`transaction.disablesAnimations = true`) -- without this,
                    // this `@Observable` write picks up whatever ambient transaction is
                    // active and lags visibly behind the tile's own animation-disabled
                    // render, which reads as the selection toolbar (anchored to this
                    // state) rubber-banding behind the dragged tile.
                    withTransaction(Transaction(animation: nil)) {
                        interactionSession.draggedTileID = tile.id
                        interactionSession.draggedTileDelta = currentTranslation
                        if !interactionSession.groupDragFollowerIDs.isEmpty {
                            interactionSession.groupDragDelta = currentTranslation
                        }
                    }

                    #if os(macOS)
                    if NSEvent.modifierFlags.contains(.option) {
                        // `tile.offset` is the tile's last *snapped* rendered position, and
                        // `currentTranslation` is this gesture's snap-quantized delta from
                        // `dragSnapResult` above -- neither alone tracks the raw cursor.
                        // Adding `value.location` (the cursor's position within the tile's
                        // own frame) on top looks like double-counting, but it's what
                        // cancels the snap quantization back out and recovers the true,
                        // unsnapped cursor position in canvas space. Don't simplify this.
                        let cursorInCanvas = CGPoint(
                            x: tile.offset.width + currentTranslation.width + value.location.x,
                            y: tile.offset.height + currentTranslation.height + value.location.y
                        )
                        // Fixed 32pt apparent on-screen threshold, normalized for zoom --
                        // same approach `SelectionActionToolbarView.chromeScale` uses to
                        // keep its own chrome a constant screen size regardless of zoom.
                        let edgeThreshold: CGFloat = 32 / max(0.0001, liveViewportZoom)

                        if let region = CanvasFractionRegion.proximityRegion(
                            at: cursorInCanvas,
                            canvasSize: canvasSize,
                            edgeThreshold: edgeThreshold
                        ) {
                            let distributable = TileDistribution.distributableTiles(
                                in: liveTab.tiles,
                                selectedTileIDs: liveSelectedTileIDs,
                                size: { DashboardTileMetrics.effectiveSize(for: $0, defaultTileSize: defaultTileSize) }
                            )
                            if TileDistribution.isMultiTileSelection(anchorID: tile.id, distributable: distributable) {
                                if let frames = TileDistribution.distribute(tiles: distributable, into: region.rect(in: canvasSize), gap: DashboardTilePlacement.gap) {
                                    updateActiveSnapRegionIfNeeded(region, tileFrames: frames)
                                } else {
                                    clearActiveSnapRegionIfNeeded()
                                }
                            } else {
                                updateActiveSnapRegionIfNeeded(region, tileFrames: [:])
                            }
                        } else {
                            clearActiveSnapRegionIfNeeded()
                        }
                    } else {
                        clearActiveSnapRegionIfNeeded()
                    }
                    #endif
                }
                .onEnded { value in
                    guard !isLiveMode, !draggingDisabled, !isPCORundownColumnResizeActive, !isTileResizeActive else {
                        cancelMoveDrag()
                        return
                    }
                    guard !isInResizeHandleHitArea(value.startLocation, size: size) else {
                        lastDragTranslation = .zero
                        clearActiveSnapEdgesIfNeeded()
                        interactionSession.activeSmartGuides.removeAll()
                        actions.draggingTilesChanged(false)
                        return
                    }

                    let finalTranslation = lastDragTranslation
                    lastDragTranslation = .zero
                    interactionSession.activeSmartGuides.removeAll()

                    // Clear live-tracking state now, synchronously, before the tile's
                    // own `offset` is committed below — avoids a frame where both the
                    // committed offset and a stale live delta would apply at once.
                    interactionSession.draggedTileID = nil
                    interactionSession.draggedTileDelta = .zero

                    #if os(macOS)
                    if let snapRegion = interactionSession.activeSnapRegion {
                        interactionSession.reset()
                        actions.snapCommit(anchorID: tile.id, region: snapRegion)
                        clearActiveSnapEdgesIfNeeded()
                        didBeginDrag = false
                        actions.draggingTilesChanged(false)
                        return
                    }
                    #endif

                    // Members of a group drag move with this tile, so they're excluded
                    // from its overlap check below and receive the same final (snapped
                    // or rejected) translation, keeping the group's spacing intact.
                    let groupFollowerIDs = interactionSession.groupDragFollowerIDs

                    let releasedX = tile.offset.width + finalTranslation.width
                    let releasedY = tile.offset.height + finalTranslation.height
                    var newX = releasedX
                    var newY = releasedY

                    #if os(macOS)
                    let isShiftDown = NSEvent.modifierFlags.contains(.shift)
                    #else
                    // On iOS, treat Snap-to-Grid enabled as "Shift held" so dragging live-snaps like macOS.
                    let isShiftDown = snapToGrid
                    #endif

                    func snap(_ v: CGFloat) -> CGFloat {
                        let step = gridSize
                        return (v / step).rounded() * step
                    }

                    if snapToGrid, !isShiftDown {
                        newX = snap(newX)
                        newY = snap(newY)
                    }

                    // Allow tiles to live outside the canvas bounds; use the
                    // "Bring All Tiles Into Canvas" command to recover.

                    var didRejectDrop = false
                    if !allowTileOverlap {
                        let proposedRect = overlapRect(of: tile, movedBy: CGSize(
                            width: newX - tile.offset.width,
                            height: newY - tile.offset.height
                        ))

                        var overlapsAnotherTile = false
                        for other in liveTab.tiles where other.id != tile.id && !groupFollowerIDs.contains(other.id) {
                            if proposedRect.intersects(overlapRect(of: other)) {
                                overlapsAnotherTile = true
                                break
                            }
                        }

                        if overlapsAnotherTile {
                            newX = tile.offset.width
                            newY = tile.offset.height
                            didRejectDrop = true
                        }
                    }

                    if !groupFollowerIDs.isEmpty {
                        actions.groupMoveCommit(
                            anchorID: tile.id,
                            translation: CGSize(width: newX - tile.offset.width, height: newY - tile.offset.height)
                        )
                        interactionSession.reset()
                    }

                    var updated = tile
                    updated.offset.width = newX
                    updated.offset.height = newY
                    actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)
                    settleAfterRelease(
                        residual: CGSize(width: releasedX - newX, height: releasedY - newY),
                        didSnap: !didRejectDrop
                    )

                    actions.persist(reconcileGraphNodes: false)
                    clearActiveSnapEdgesIfNeeded()

                    didBeginDrag = false
                    actions.draggingTilesChanged(false)
                }

        // One view tree for both modes: switching between two branches here would give
        // `interactiveTile` a new identity on every Live Mode toggle, rebuilding every
        // module (webpages reload, NDI reconnects, meters reset) at the moment of going live.
        // In Live Mode the editing gestures are masked off (`.subviews` keeps the module's
        // own controls working) and the context menu is empty, so none of it appears.
        let editingGestureMask: GestureMask = isLiveMode ? .subviews : .all
        let tileWithGestures = interactiveTile
            // Let explicit child controls, like rundown column resize handles,
            // own their drag gestures without also moving the entire tile.
            // Not while renaming in place, so dragging across the name selects text.
            .gesture(dragGesture, including: (isLiveMode || isMoveGestureSuspended || isRenamingTitle) ? .subviews : .gesture)
            // One exclusive single-tap gesture handles both click and double-click.
            // Exclusive (`.gesture`), so a Button or text field inside the tile wins
            // its own clicks and they don't select or open the tile. Single-count,
            // so a click selects at once: a `TapGesture(count: 2)` here would make
            // every click wait ~300ms for it to fail. `tapSequence` spots the
            // second click of a double-click instead.
            .gesture(
                SpatialTapGesture().onEnded { value in handleTileTap(at: value.location) },
                including: editingGestureMask
            )
            .contextMenu {
                if !isLiveMode {
                    DashboardTileContextMenu(
                        tile: tile,
                        isEmptyTile: isEmptyTile,
                        isLiveMode: isLiveMode,
                        gridSize: gridSize,
                        selectedTileIDs: liveSelectedTileIDs,
                        onEditRequested: { selectFirstModule in
                            actions.editRequested(tileID: tile.id, selectFirstModule: selectFirstModule)
                        },
                        onDelete: { actions.delete(tileID: tile.id) }
                    )
                }
            }

        tileWithGestures
            .modifier(
                DashboardTileAccessibilityModifier(
                    tile: tile,
                    modules: resolvedModules ?? [],
                    isSelected: isSelected,
                    isLiveMode: isLiveMode,
                    onSelect: { actions.primarySelect(tileID: tile.id) },
                    onEdit: {
                        if !isInMultiSelection {
                            actions.primarySelect(tileID: tile.id)
                        }
                        actions.editRequested(tileID: tile.id, selectFirstModule: false)
                    },
                    onDelete: { actions.delete(tileID: tile.id) },
                    onExitLiveMode: { actions.exitLiveMode() },
                    onMove: accessibilityMove,
                    onResize: accessibilityResize,
                    foldActionName: tile.collapse == nil ? nil : (isFolded ? "Open" : "Fold"),
                    onToggleFold: toggleFold
                )
            )
            // Removed .onChange and .sheet for showingTileEditor; editing now handled at root.
    }

    private static var doubleTapInterval: TimeInterval {
        #if os(macOS)
        NSEvent.doubleClickInterval
        #else
        0.3
        #endif
    }

    /// What the name row or bar says.
    private var titleText: String {
        let index = tab.tiles.firstIndex(where: { $0.id == tile.id })
        if tile.collapse != nil { return TileFoldLayout.barName(tile: tile, index: index) }
        return TileTitleHeader.text(
            name: tile.name,
            index: index,
            capitalization: (tile.titleStyle ?? .standard).capitalization
        )
    }

    private func toggleFold() {
        if foldState.isOpen(tile.id) { TileFoldKeyboard.release() }
        withAnimation(TileFoldState.animation(reduceMotion: reduceMotion)) {
            foldState.toggle(tile.id)
        }
    }

    private func handleTileTap(at location: CGPoint) {
        guard tapSequence.registerTap(at: Date(), doubleTapInterval: Self.doubleTapInterval) == .double else {
            handleSingleTap()
            return
        }
        pendingSelectionCollapse?.cancel()
        pendingSelectionCollapse = nil
        // A double-click on the name row renames the tile there, rather than opening it.
        // The tap gesture sits outside the `.offset` that places the tile on the canvas,
        // so its location includes that offset.
        let tileTopY = tile.offset.height + dragOffset.height + groupResizeRenderOffsetYDelta
        if !isLiveMode,
           TileFoldLayout.isInNameRow(tapY: location.y, tile: tile, size: effectiveSize, tileTopY: tileTopY) {
            actions.primarySelect(tileID: tile.id)
            titleDraft = tile.name
            isRenamingTitle = true
            return
        }
        if !isInMultiSelection {
            actions.primarySelect(tileID: tile.id)
        }
        actions.editRequested(tileID: tile.id, selectFirstModule: true)
    }

    /// The name row as a text field, drawn over the header in its own style.
    private var inlineTitleEditor: some View {
        let style = tile.titleStyle ?? .standard
        let look = TileRenameFieldLook(tile: tile)
        let isAtBottom = tile.collapse == .up
        return TextField(
            TileTitleHeader.text(
                name: "",
                index: tab.tiles.firstIndex(where: { $0.id == tile.id }),
                capitalization: .normal
            ),
            text: $titleDraft
        )
            .textFieldStyle(.plain)
            .font(.system(size: style.fontSize, weight: style.fontWeight.swiftUIFontWeight))
            .foregroundStyle(style.color.swiftUIColor)
            .multilineTextAlignment(TileTitleHeader.textAlignment(for: look.alignment))
            .lineLimit(1)
            .padding(.horizontal, look.inset)
            .frame(maxWidth: .infinity, alignment: TileTitleHeader.frameAlignment(for: look.alignment))
            .frame(height: tile.titleHeaderHeight)
            .background(style.style == .bar ? style.barColor.swiftUIColor : Color.black.opacity(0.6))
            .clipShape(UnevenRoundedRectangle(
                topLeadingRadius: isAtBottom && !isFolded ? 0 : tileCornerRadius,
                bottomLeadingRadius: isAtBottom || isFolded ? tileCornerRadius : 0,
                bottomTrailingRadius: isAtBottom || isFolded ? tileCornerRadius : 0,
                topTrailingRadius: isAtBottom && !isFolded ? 0 : tileCornerRadius,
                style: .continuous
            ))
            .focused($isTitleFieldFocused)
            .onSubmit { finishTitleRename(commit: true) }
            #if os(macOS)
            .onExitCommand { finishTitleRename(commit: false) }
            #endif
            .onChange(of: isTitleFieldFocused) { _, focused in
                if !focused { finishTitleRename(commit: true) }
            }
            // Deferred: asked for in onAppear itself, before the field is in the window,
            // macOS drops the request and the keys stay with whatever had focus.
            .onAppear { DispatchQueue.main.async { isTitleFieldFocused = true } }
            // Live Mode (or anything else) taking the field away keeps the typed name,
            // as clicking away does; otherwise the rename stayed pending until edit mode.
            .onDisappear { finishTitleRename(commit: true) }
            .accessibilityLabel("Tile name")
    }

    /// Ends in-place renaming; Return or clicking away keeps the name, Esc drops it.
    private func finishTitleRename(commit: Bool) {
        guard isRenamingTitle else { return }
        isRenamingTitle = false
        isTitleFieldFocused = false
        if commit {
            actions.renameTile(tileID: tile.id, name: titleDraft)
        }
    }

    private func handleSingleTap() {
        #if os(macOS)
        let extendsSelection = NSEvent.modifierFlags.contains(.shift)
        #else
        let extendsSelection = false
        #endif
        guard isInMultiSelection, !extendsSelection else {
            actions.primarySelect(tileID: tile.id)
            return
        }

        // Only this case waits: a double-click on a tile of a multi-selection edits
        // the whole selection, so collapsing it on the first click would break that.
        let interval = Self.doubleTapInterval
        let tileID = tile.id
        pendingSelectionCollapse?.cancel()
        pendingSelectionCollapse = Task { @MainActor in
            try? await Task.sleep(for: .seconds(interval))
            // A double-click cancels this (see `handleTileTap`).
            guard !Task.isCancelled else { return }
            actions.primarySelect(tileID: tileID)
        }
    }

    // MARK: VoiceOver move / resize

    /// Moves this tile (and the rest of its multi-selection) one step, through the
    /// same undo + group-move + commit path a drag uses.
    private func accessibilityMove(_ move: DashboardTileAccessibilityAdjustment.Move) {
        guard !isLiveMode, !draggingDisabled else { return }
        let liveTab = actions.currentTab(id: tab.id) ?? tab
        guard let current = liveTab.tiles.first(where: { $0.id == tile.id }) else { return }

        let step = DashboardTileAccessibilityAdjustment.step(snapToGrid: snapToGrid, gridSize: gridSize)
        let translation = DashboardTileAccessibilityAdjustment.translation(for: move, step: step)
        let selection = liveSelectedTileIDs
        let movingIDs: Set<UUID> = (selection.count > 1 && selection.contains(tile.id))
            ? selection
            : [tile.id]

        if !allowTileOverlap {
            let moved = liveTab.tiles.filter { movingIDs.contains($0.id) }.map { overlapRect(of: $0, movedBy: translation) }
            let obstacles = liveTab.tiles.filter { !movingIDs.contains($0.id) }.map { overlapRect(of: $0) }
            if DashboardTileAccessibilityAdjustment.overlaps(moved, obstacles: obstacles) {
                AccessibilityNotification.Announcement("Can't move, another tile is in the way").post()
                return
            }
        }

        actions.dragBegan(tileID: tile.id)
        if movingIDs.count > 1 {
            actions.groupMoveCommit(anchorID: tile.id, translation: translation)
        }
        var updated = current
        updated.offset.width += translation.width
        updated.offset.height += translation.height
        actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)
        actions.persist(reconcileGraphNodes: false)
        AccessibilityNotification.Announcement(
            "Position \(Int(updated.offset.width.rounded())), \(Int(updated.offset.height.rounded()))"
        ).post()
    }

    /// Resizes this tile one step through the same undo + commit path the resize
    /// handles use.
    private func accessibilityResize(_ resize: DashboardTileAccessibilityAdjustment.Resize) {
        guard !isLiveMode, !draggingDisabled else { return }
        guard !isFolded else {
            AccessibilityNotification.Announcement("Open the tile to resize it").post()
            return
        }
        let liveTab = actions.currentTab(id: tab.id) ?? tab
        guard let current = liveTab.tiles.first(where: { $0.id == tile.id }) else { return }

        let step = DashboardTileAccessibilityAdjustment.step(snapToGrid: snapToGrid, gridSize: gridSize)
        let currentSize = DashboardTileMetrics.effectiveSize(for: current, defaultTileSize: defaultTileSize)
        let newSize = DashboardTileAccessibilityAdjustment.resized(currentSize, by: resize, step: step)
        guard newSize != currentSize else {
            AccessibilityNotification.Announcement("Tile is at its minimum size").post()
            return
        }

        if !allowTileOverlap {
            let proposed = TileFoldLayout.overlapRect(tile: current, size: newSize, offset: current.offset)
            let obstacles = liveTab.tiles.filter { $0.id != tile.id }.map { overlapRect(of: $0) }
            if DashboardTileAccessibilityAdjustment.overlaps([proposed], obstacles: obstacles) {
                AccessibilityNotification.Announcement("Can't resize, another tile is in the way").post()
                return
            }
        }

        actions.resizeBegan()
        var updated = current
        updated.size = newSize
        actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)
        actions.persist(reconcileGraphNodes: false)
        AccessibilityNotification.Announcement(
            "Size \(Int(newSize.width.rounded())) by \(Int(newSize.height.rounded()))"
        ).post()
    }

    private func snapEdges(for offset: CGSize, size: CGSize) -> Set<DashboardTileSnapEdge> {
        var edges: Set<DashboardTileSnapEdge> = []
        let epsilon: CGFloat = 0.5
        let rect = CGRect(
            x: offset.width,
            y: offset.height,
            width: size.width,
            height: size.height
        )

        if showGuidesEnabled {
            for guide in guides {
                switch guide.orientation {
                case .vertical:
                    if abs(rect.minX - guide.position) <= epsilon {
                        edges.insert(.left)
                    }
                    if abs(rect.maxX - guide.position) <= epsilon {
                        edges.insert(.right)
                    }
                case .horizontal:
                    if abs(rect.minY - guide.position) <= epsilon {
                        edges.insert(.top)
                    }
                    if abs(rect.maxY - guide.position) <= epsilon {
                        edges.insert(.bottom)
                    }
                }
            }
        }

        if canvasSize.width > 0 {
            if abs(rect.minX - 0) <= epsilon {
                edges.insert(.left)
            }
            if abs(rect.maxX - canvasSize.width) <= epsilon {
                edges.insert(.right)
            }
        }
        if canvasSize.height > 0 {
            if abs(rect.minY - 0) <= epsilon {
                edges.insert(.top)
            }
            if abs(rect.maxY - canvasSize.height) <= epsilon {
                edges.insert(.bottom)
            }
        }

        for other in liveTab.tiles where other.id != tile.id && !other.isHidden {
            let otherSize = DashboardTileSnappingHelper.effectiveSize(
                for: other,
                defaultTileSize: defaultTileSize
            )
            let otherRect = CGRect(
                x: other.offset.width,
                y: other.offset.height,
                width: otherSize.width,
                height: otherSize.height
            )

            if abs(rect.minX - otherRect.minX) <= epsilon || abs(rect.minX - otherRect.maxX) <= epsilon {
                edges.insert(.left)
            }
            if abs(rect.maxX - otherRect.minX) <= epsilon || abs(rect.maxX - otherRect.maxX) <= epsilon {
                edges.insert(.right)
            }
            if abs(rect.minY - otherRect.minY) <= epsilon || abs(rect.minY - otherRect.maxY) <= epsilon {
                edges.insert(.top)
            }
            if abs(rect.maxY - otherRect.minY) <= epsilon || abs(rect.maxY - otherRect.maxY) <= epsilon {
                edges.insert(.bottom)
            }
        }

        return edges
    }

    private var resolvedModules: [DashboardModuleModel]? {
        if let modules = tile.modules, !modules.isEmpty {
            return modules
        }

        // Legacy fallback: synthesize a single module for older saved tiles.
        //
        // `id` is pinned to `tile.id` rather than left to default to a fresh
        // `UUID()` on every call. This is a computed property re-evaluated on
        // every body re-render of this container, so leaving it random meant
        // the synthesized module got a brand-new identity each time --
        // ForEach saw that as the old module disappearing and a new one
        // appearing, forcing SwiftUI to tear down and remount it (re-running
        // its full onAppear setup) on every single re-render instead of just
        // updating it in place. `tile.id` is stable and, since each tile only
        // ever synthesizes one such module, is guaranteed not to collide with
        // any other module's id.
        switch tile.kind {
        case .empty:
            return nil
        case .person(let personModel):
            return [DashboardModuleModel(kind: .person(personModel), order: 0, id: tile.id)]
        case .time:
            return [DashboardModuleModel(kind: .time, order: 0, id: tile.id, timeConfig: TimeModuleConfig.default())]
        case .pcoPlaceholder:
            // Treat legacy placeholders as their modern module equivalents.
            return [DashboardModuleModel(kind: .pcoRundown, order: 0, id: tile.id, pcoConfig: PCOModuleConfig.rundownDefault())]
        }
    }

    @ViewBuilder private func tileView(size: CGSize) -> some View {
        if let modules = resolvedModules, !modules.isEmpty {
            let plan = DashboardModuleLayoutPlan(
                modules: modules,
                layout: tile.moduleLayout,
                // The modules get the space below the name's header row.
                tileSize: tile.moduleAreaSize(for: size),
                contentPadding: tile.resolvedContentPadding,
                spacing: tile.resolvedModuleSpacing
            )

            DashboardTileModuleStack(
                plan: plan,
                alignment: DashboardTileModuleMetadata.contentAlignment(
                    horizontal: tile.textJustification,
                    vertical: tile.textVerticalAlignment
                ),
                moduleContent: { module, allocatedHeight in
                    let insets = plan.contentInsets(for: module, tileCornerRadius: tileCornerRadius)
                    return moduleView(
                        for: module,
                        // The content inset comes out of the module's height.
                        maxHeight: allocatedHeight.map { max(0, $0 - insets.top - insets.bottom) },
                        modulesSorted: plan.modules,
                        layout: plan.layout,
                        moduleCornerRadius: plan.moduleCornerRadius(tileCornerRadius: tileCornerRadius),
                        contentInsets: insets
                    )
                    .environment(\.moduleOverlayLayout, plan.overlayLayout(for: module, tileCornerRadius: tileCornerRadius))
                },
                onModuleAppear: { module in
                    recordCanvasModuleMount(module)
                }
            )
        } else {
            DashboardEmptyTilePlaceholder(contentPadding: tile.resolvedContentPadding)
        }
    }

    private var isEmptyTile: Bool {
        let hasModules = !(tile.modules?.isEmpty ?? true)
        return !hasModules && tile.kind == .empty
    }
    @ViewBuilder
    private func moduleView(
        for module: DashboardModuleModel,
        maxHeight: CGFloat?,
        modulesSorted: [DashboardModuleModel],
        layout: TileModuleLayout,
        moduleCornerRadius: CGFloat,
        contentInsets: EdgeInsets
    ) -> some View {
        let style = DashboardTileModuleMetadata.cornerStyle(
            for: module,
            modulesSorted: modulesSorted,
            layout: layout
        )
        // Always apply ModuleCorners so single modules get full rounding and
        // stacked modules use top/middle/bottom styles without fighting the
        // outer tile clip.
        let shouldClipForStack = true
        let liveModeInteractionAllowed = !isLiveMode || module.allowsInteractionLiveMode
        let shouldForceLiveReload: Bool = {
            switch module.kind {
            case .liveTranscription, .dbReader:
                return true
            default:
                return false
            }
        }()
        let liveReloadID = shouldForceLiveReload
            ? "\(module.id.uuidString)-\(liveModeReloadToken.uuidString)"
            : module.id.uuidString

        if !module.kind.isAvailableInCurrentBuild {
            UnavailableModuleView(
                title: DashboardTileModuleMetadata.label(for: module),
                message: module.kind.unavailableInCurrentBuildMessage
            )
            .modifier(
                ModuleCornerClip(
                    radius: moduleCornerRadius,
                    style: style,
                    enabled: shouldClipForStack,
                    insets: contentInsets
                )
            )
            .id(liveReloadID)
            .allowsHitTesting(false)
        } else {
            Group {
                switch module.kind {
        case .person:
            ZStack(alignment: .topTrailing) {
                if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                    let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                    plugin.tileView(
                        tab: tabBinding,
                        tile: tileBinding,
                        module: moduleBinding,
                        isLiveMode: isLiveMode
                    )
                    .frame(maxWidth: .infinity, alignment: .topLeading)

                }

                if isPCORefreshing {
                    ProgressView()
                        .scaleEffect(0.7)
                        .padding(4)
                        .background(Circle().fill(Color.black.opacity(0.6)))
                        .padding(4)
                }
            }
            .modifier(
                ModuleCornerClip(
                    radius: moduleCornerRadius,
                    style: style,
                    enabled: shouldClipForStack,
                    insets: contentInsets
                )
            )
        case .pcoRundown:
            let constrainedMaxHeight: CGFloat? = {
                guard let maxHeight, maxHeight < DashboardTileMetrics.pcoRundownNaturalHeight else {
                    return nil
                }
                return maxHeight
            }()
            Group {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                PCOTileView(
                    tab: tabBinding,
                    moduleConfig: moduleBinding.wrappedValue.pcoConfig,
                    moduleConfigBinding: Binding(
                        get: { moduleBinding.wrappedValue.pcoConfig ?? PCOModuleConfig.rundownDefault() },
                        set: { newValue in
                            var updated = moduleBinding.wrappedValue
                            updated.pcoConfig = newValue
                            moduleBinding.wrappedValue = updated
                        }
                    ),
                    onRundownColumnResizeActiveChanged: { isActive in
                        isPCORundownColumnResizeActive = isActive
                    }
                )
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: constrainedMaxHeight ?? .infinity,
                alignment: .topLeading
            )
            .clipped()
            .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
            .modifier(
                ModuleCornerClip(
                    radius: moduleCornerRadius,
                    style: style,
                    enabled: shouldClipForStack,
                    insets: contentInsets
                )
            )
        case .pcoTeamAssignments:
            // Reuse the same constrained-height treatment as Rundown so the
            // tile can size itself naturally when there's room.
            let constrainedMaxHeight: CGFloat? = {
                guard let maxHeight, maxHeight < DashboardTileMetrics.pcoRundownNaturalHeight else {
                    return nil
                }
                return maxHeight
            }()
            Group {
                if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                    let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                    plugin.tileView(
                        tab: tabBinding,
                        tile: tileBinding,
                        module: moduleBinding,
                        isLiveMode: isLiveMode
                    )
                }
            }
            .frame(
                maxWidth: .infinity,
                maxHeight: constrainedMaxHeight ?? .infinity,
                alignment: .topLeading
            )
            .clipped()
            .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
            .modifier(
                ModuleCornerClip(
                    radius: moduleCornerRadius,
                    style: style,
                    enabled: shouldClipForStack,
                    insets: contentInsets
                )
            )
        case .rosterTeamAssignments:
            Group {
                if tile.modules?.contains(where: { $0.id == module.id }) == true {
                    let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)
                    let configBinding = Binding<RosterTeamAssignmentsConfig>(
                        get: {
                            moduleBinding.wrappedValue.rosterTeamAssignmentsConfig
                                ?? RosterTeamAssignmentsConfig.defaults()
                        },
                        set: { newValue in
                            var updated = moduleBinding.wrappedValue
                            updated.rosterTeamAssignmentsConfig = newValue
                            moduleBinding.wrappedValue = updated
                        }
                    )

                    RosterTeamAssignmentsModuleView(
                        config: configBinding,
                        tab: tab,
                        sharedRosters: sharedRosters
                    )
                } else {
                    Text("Roster Team Assignments unavailable")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .modifier(
                ModuleCornerClip(
                    radius: moduleCornerRadius,
                    style: style,
                    enabled: shouldClipForStack,
                    insets: contentInsets
                )
            )
        case .shureWireless:
            // Render each Shure module from its own per-module configuration so
            // multiple Shure modules on the same tile can show different channels.
            if let modules = tile.modules,
               let idx = modules.firstIndex(where: { $0.id == module.id }) {

                // Snapshot the current per-module config, or use a default if missing.
                let cfg = tile.modules?[idx].shureConfig ?? ShureModuleConfig.default()

                // Only apply a vertical constraint to the Shure module when
                // the allocated maxHeight is smaller than its typical natural
                // height; otherwise we let it size itself and skip the fade.
                let constrainedMaxHeight: CGFloat? = {
                    guard let maxHeight, maxHeight < DashboardTileMetrics.shureNaturalHeight else {
                        return nil
                    }
                    return maxHeight
                }()

                ShureWirelessModuleView(
                    selectedChannel: Binding(
                        get: {
                            tile.modules?[idx].shureConfig?.selectedChannel
                        },
                        set: { newValue in
                            guard tile.modules?.indices.contains(idx) == true else { return }
                            var updated = tile
                            // Ensure there is a config, then update the selection.
                            if updated.modules?[idx].shureConfig == nil {
                                updated.modules?[idx].shureConfig = ShureModuleConfig.default()
                            }
                            updated.modules?[idx].shureConfig?.selectedChannel = newValue
                            actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)
                        }
                    ),
                    showsHeader: tile.showsTitle,
                    isLiveMode: isLiveMode,
                    showDeviceName: cfg.showDeviceName,
                    showChannelName: cfg.showChannelName,
                    showIPPort: cfg.showIPPort,
                    showFrequency: cfg.showFrequency,
                    showBattery: cfg.showBattery,
                    showRFStrength: cfg.showRFStrength,
                    showAudioMeter: cfg.showAudioMeter,
                    demoEnabled: cfg.demoEnabled,
                    demoIsIem: cfg.demoIsIem,
                    demoMicName: cfg.demoMicName,
                    demoDeviceName: cfg.demoDeviceName,
                    demoBatteryPercent: cfg.demoBatteryPercent,
                    demoFrequencyMHz: cfg.demoFrequencyMHz
                )
                // See ShureWirelessModulePlugin: each receiver gets its own view and service.
                .id(cfg.selectedChannel?.deviceID)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: constrainedMaxHeight ?? .infinity,
                    alignment: .topLeading
                )
                .clipped()
                .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            } else {
                // If we somehow can't resolve the backing module, show an empty
                // Shure module state so the UI remains stable.
                let cfg = ShureModuleConfig.default()
                let constrainedMaxHeight: CGFloat? = {
                    guard let maxHeight, maxHeight < DashboardTileMetrics.shureNaturalHeight else {
                        return nil
                    }
                    return maxHeight
                }()

                ShureWirelessModuleView(
                    selectedChannel: .constant(nil),
                    showsHeader: tile.showsTitle,
                    isLiveMode: isLiveMode,
                    showDeviceName: true,
                    showChannelName: true,
                    showIPPort: false,
                    showFrequency: true,
                    showBattery: true,
                    showRFStrength: true,
                    showAudioMeter: cfg.showAudioMeter,
                    demoEnabled: cfg.demoEnabled,
                    demoIsIem: cfg.demoIsIem,
                    demoMicName: cfg.demoMicName,
                    demoDeviceName: cfg.demoDeviceName,
                    demoBatteryPercent: cfg.demoBatteryPercent,
                    demoFrequencyMHz: cfg.demoFrequencyMHz
                )
                .frame(
                    maxWidth: .infinity,
                    maxHeight: constrainedMaxHeight ?? .infinity,
                    alignment: .topLeading
                )
                .clipped()
                .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }
        case .shureOverview:
            if let modules = tile.modules,
               let idx = modules.firstIndex(where: { $0.id == module.id }) {
                let constrainedMaxHeight: CGFloat? = {
                    guard let maxHeight, maxHeight < DashboardTileMetrics.shureNaturalHeight else {
                        return nil
                    }
                    return maxHeight
                }()

                ShureOverviewModuleView(
                    config: Binding(
                        get: { tile.modules?[idx].shureOverviewConfig ?? ShureOverviewModuleConfig.default() },
                        set: { newValue in
                            guard tile.modules?.indices.contains(idx) == true else { return }
                            var updated = tile
                            if updated.modules?[idx].shureOverviewConfig == nil {
                                updated.modules?[idx].shureOverviewConfig = ShureOverviewModuleConfig.default()
                            }
                            updated.modules?[idx].shureOverviewConfig = newValue
                            actions.setTile(tabID: tab.id, tileID: tile.id, to: updated)
                        }
                    ),
                    isLiveMode: isLiveMode,
                    serviceWindows: (actions.currentTab(id: tab.id) ?? tab).pcoServiceWindows
                )
                .frame(
                    maxWidth: .infinity,
                    maxHeight: constrainedMaxHeight ?? .infinity,
                    alignment: .topLeading
                )
                .clipped()
                .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            } else {
                let constrainedMaxHeight: CGFloat? = {
                    guard let maxHeight, maxHeight < DashboardTileMetrics.shureNaturalHeight else {
                        return nil
                    }
                    return maxHeight
                }()
                ShureOverviewModuleView(config: .constant(.default()), isLiveMode: isLiveMode)
                    .frame(
                        maxWidth: .infinity,
                        maxHeight: constrainedMaxHeight ?? .infinity,
                        alignment: .topLeading
                    )
                    .clipped()
                    .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
                    .modifier(
                        ModuleCornerClip(
                            radius: moduleCornerRadius,
                            style: style,
                            enabled: shouldClipForStack,
                            insets: contentInsets
                        )
                    )
            }
        case .sennheiserWireless:
            // Render via plugin just like other modern modules
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(
                    maxWidth: .infinity,
                    maxHeight: maxHeight ?? .infinity,
                    alignment: .topLeading
                )
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )

            }
        case .proPresenter:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )

            }

        case .resolume:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: true,
                        insets: contentInsets
                    )
                )
            }

        case .dbReader:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .button:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .liveTranscription:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .time, .timecode, .dawTransport:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                // Taller than its space (DAW Transport in a narrow column): keep the top and
                // fade the cut-off bottom, like Text, rather than cutting off the header too.
                .modifier(TopAnchoredOverflow(maxHeight: maxHeight))
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .rosterPicker:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .text:
            let constrainedMaxHeight: CGFloat? = {
                guard let maxHeight, maxHeight < DashboardTileMetrics.textModuleNaturalHeight else { return nil }
                return maxHeight
            }()

            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(
                    maxWidth: .infinity,
                    maxHeight: constrainedMaxHeight ?? .infinity,
                    alignment: .topLeading
                )
                .clipped()
                .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )

            }
//                .frame(
//                    maxWidth: .infinity,
//                    maxHeight: constrainedMaxHeight ?? .infinity,
//                    alignment: .topLeading
//                )
//                .clipped()
//                .overlay(bottomFadeOverlay(maxHeight: constrainedMaxHeight))
//                .modifier(
//                    ModuleCornerClip(
//                        radius: moduleCornerRadius,
//                        style: style,
//                        enabled: shouldClipForStack
//                    )
//                )

        case .document:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .image:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .ndi:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .webpage:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .youtubeStreamMonitor:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .unsupported:
            // Drawn by the unavailable-module placeholder above; never reached.
            EmptyView()

        case .rta, .spectrograph, .consoleMeters, .klangCue, .pcoLive, .musicPlayer:
            if let plugin = DashboardModuleRegistry.plugin(for: module.kind) {
                let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)
                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        case .separator:
            let moduleBinding = DashboardTileModuleBinding.binding(for: module, tile: tileBinding)

            if let plugin = DashboardModuleRegistry.plugin(for: moduleBinding.wrappedValue.kind) {
                plugin.tileView(
                    tab: tabBinding,
                    tile: tileBinding,
                    module: moduleBinding,
                    isLiveMode: isLiveMode
                )
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .modifier(
                    ModuleCornerClip(
                        radius: moduleCornerRadius,
                        style: style,
                        enabled: shouldClipForStack,
                        insets: contentInsets
                    )
                )
            }

        }
            }
            .allowsHitTesting(liveModeInteractionAllowed)
        }

    }
}

/// Turns a stream of single taps into single- and double-tap events, so a tile can
/// use one exclusive single-count tap gesture (instant select, child controls win)
/// and still recognise a double-click.
struct DashboardTileTapSequence {
    enum Kind: Equatable {
        case single
        case double
    }

    private var lastSingleTapAt: Date?

    /// A tap within `doubleTapInterval` of the previous single tap completes a
    /// double-tap; a third quick tap starts over as a single tap.
    mutating func registerTap(at now: Date, doubleTapInterval: TimeInterval) -> Kind {
        if let lastSingleTapAt, now.timeIntervalSince(lastSingleTapAt) <= doubleTapInterval {
            self.lastSingleTapAt = nil
            return .double
        }
        lastSingleTapAt = now
        return .single
    }
}

/// Caps a module at the height it was given without making it any taller: a module that
/// fits keeps its own height (so the tile's vertical alignment still places it), and one
/// that doesn't is clipped from the bottom with a fade, keeping its top in view.
struct TopAnchoredOverflow: ViewModifier {
    let maxHeight: CGFloat?

    func body(content: Content) -> some View {
        TopAnchoredOverflowLayout(maxHeight: maxHeight) { content }
            .clipped()
            .overlay(bottomFadeOverlay(maxHeight: maxHeight))
    }
}

/// The layout behind `TopAnchoredOverflow`. The child is offered the same size as before
/// (so text can still shrink to fit), and only its reported height is capped.
struct TopAnchoredOverflowLayout: Layout {
    let maxHeight: CGFloat?

    private func offered(_ proposal: ProposedViewSize) -> ProposedViewSize {
        guard let maxHeight else { return proposal }
        return ProposedViewSize(width: proposal.width, height: min(proposal.height ?? maxHeight, maxHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let size = child.sizeThatFits(offered(proposal))
        guard let maxHeight else { return size }
        return CGSize(width: size.width, height: min(size.height, max(0, maxHeight)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        // The same offer it was measured with; a child taller than that runs off the bottom.
        let offer = offered(ProposedViewSize(width: bounds.width, height: proposal.height ?? bounds.height))
        child.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: offer)
    }
}
