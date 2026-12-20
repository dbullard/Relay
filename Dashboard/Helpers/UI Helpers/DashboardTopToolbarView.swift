//
//  DashboardTopToolbarView.swift
//  Relay
//
//  Extracted from DashboardRootView.topToolbar() to keep DashboardRootView.swift smaller.
//  This view is intentionally “dumb UI”: it receives bindings + closures from DashboardRootView.
//

import SwiftUI

/// The tab strip's selection slide. Tab switching is frequent, so it stays short and
/// ends on time (a spring keeps re-laying out the window until it settles).
enum DashboardTabSelectionAnimation {
    static let standard: Animation = .easeInOut(duration: 0.2)
}
import UniformTypeIdentifiers

struct DashboardTopToolbarView: View {

    // MARK: - Inputs (state + dependencies)

    @ObservedObject var lanService: LANSharedTabsService

    @Binding var tabs: [DashboardTab]
    @Binding var selectedTabIndex: Int

    @Binding var selectedLANShareId: String?
    @Binding var selectedLANDeviceName: String?

    @Binding var lanMirrorReferenceCanvasSize: CGSize?
    let recomputeLANMirrorScale: () -> Void

    let lanSharingEnabled: Bool
    let isGraphMode: Bool


    // Tile/Inspector state
    @Binding var isTileOverviewVisible: Bool
    @Binding var isInspectorVisible: Bool
    @Binding var editingTileID: UUID?
    @Binding var selectedTileIDs: Set<UUID>

    // Used by inspector focus logic
    let focusTileForInspector: (_ tileID: UUID) -> Void
    let bindingForEditingTile: () -> Binding<DashboardTileModel>?
    let clearEditFocusOffsetsX: () -> Void

    // Deleting tiles (needed by selection bar)
    let deleteTilesWithIDs: (_ ids: Set<UUID>) -> Void
    let deleteSelectedTiles: () -> Void
    /// Notifies the parent when the user is interacting with tab UI (e.g. renaming a tab).
    /// Used to pause LAN polling so background updates don't dismiss menus or steal focus.
    let onTabInteractionChanged: (Bool) -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let canUndo: Bool
    let canRedo: Bool
    // PCO config
    @Binding var showingPCOConfigForTab: Bool
    @Binding var showingRosters: Bool

    // Settings
    @Binding var showingSettings: Bool

    @EnvironmentObject var saveState: DashboardSaveState
    @Environment(\.colorScheme) private var colorScheme

    @Binding var isLiveMode: Bool

#if os(iOS)
    @Binding var snapToGridEnabled: Bool
    @Binding var showGridEnabled: Bool
    @Binding var showGuidesEnabled: Bool
    @Binding var iPadAutoHideToolbarEnabled: Bool
    @Binding var isTutorialPresented: Bool
#endif

    // Canvas size (current tab effective size and document-level default)
    let canvasSize: CGSize
    let documentDefaultCanvasSize: CGSize

    // Mirror tab disables local edits
    let isMirrorTabSelected: Bool

    // Tab operations
    let reorderLocalTabs: (_ draggedID: UUID, _ onto: UUID) -> Void
    let duplicateTab: (_ at: Int) -> Void
    let deleteTab: (_ at: Int) -> Void
    let addTab: () -> Void
    let presentCanvasSizeForTab: (_ tabIndex: Int) -> Void
    let makeSyncedTab: (_ at: Int) -> Void
    let stopSyncingTab: (_ at: Int) -> Void
    let reconnectSyncedTab: (_ at: Int) -> Void
    let joinSyncedTab: (_ manifest: SyncedTabManifest) -> Void

    // LAN operations
    let openLANMirror: (_ manifest: LANSharedTabManifest) async -> Void
    let beginLANImport: (_ manifest: LANSharedTabManifest) -> Void

    // Graph/Canvas toggle
    let toggleGraphCanvas: () -> Void
    /// Fires a global “send all” action in Graph view (caller wires to GraphDashboardView logic).
    let sendAllToConsoles: () -> Void = {}
    // MARK: - Presentation (macOS pill HUD)

    /// When true on macOS, the toolbar is shown as a floating pill that reveals via a top-edge hot zone.
    var usesPillHUD: Bool = true

    /// Height of the invisible hot zone at the very top edge that reveals the pill HUD.
    var hotZoneHeight: CGFloat = 10

    /// Auto-hide delay (seconds) after the cursor leaves the pill HUD.
    var autoHideDelay: Double = 2.0

    /// When false, the pill HUD will not auto-hide.
    /// Driven by the View/Edit menu toggle via this persisted preference.
    @AppStorage("dashboard_toolbar_autohide_enabled")
    private var autoHideEnabled: Bool = false

    @AppStorage("dashboard_show_system_usage")
    private var showSystemUsage: Bool = false
    @AppStorage("dashboard_view_mode")
    private var dashboardViewMode: String = "canvas"
    @AppStorage("dashboard_has_hidden_tiles")
    private var dashboardHasHiddenTiles: Bool = false
    @AppStorage("dashboard_has_hidden_nodes")
    private var dashboardHasHiddenNodes: Bool = false

    // MARK: - Local UI state

    @State private var renamingTabID: UUID? = nil
    @FocusState private var focusedRenameTabID: UUID?
    @State private var renamingDraftName: String = ""
    @State private var draggingLocalTabID: UUID? = nil
    @State private var localTabFrames: [UUID: CGRect] = [:]

    private struct LocalTabFramePreferenceKey: PreferenceKey {
        static var defaultValue: [UUID: CGRect] = [:]

        static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
            value.merge(nextValue(), uniquingKeysWith: { _, new in new })
        }
    }
    
    @State private var pendingDeleteLocalTabIndex: Int? = nil
    @State private var showDeleteTabConfirm: Bool = false
    
    @State private var isPillVisible: Bool = true
    @State private var isHoveringPill: Bool = false
    @State private var hideTask: Task<Void, Never>? = nil
    @State private var savedLabelVisible: Bool = false
    @State private var savedHideTask: Task<Void, Never>? = nil
    /// `lastSavedAt` when the current write began. "Saved" only shows if a write
    /// moved it forward: a failed or cancelled save ends without touching it.
    @State private var lastSavedAtWhenSaveBegan: Date? = nil
    @State private var isFlipHoldActive: Bool = false
    @State private var flipHoldTask: Task<Void, Never>? = nil

    @State private var canSendAllToConsoles: Bool = false
    @State private var lanOpenToken: UUID = UUID()
    @State private var showAutomationScopePopover: Bool = false
    #if os(macOS)
    @State private var isMorePopoverPresented: Bool = false
    #endif

    @Namespace private var selectionChipNamespace
    // While renaming, freeze LAN-driven UI so frequent LAN publishes don’t disturb TextField selection.
    @State private var frozenLANRemoteTabs: [LANSharedTabManifest] = []
    @State private var frozenLANPeerCount: Int = 0

    @State private var tabsScrollContentWidth: CGFloat = 0
    @State private var tabsScrollContainerWidth: CGFloat = 0
    @State private var tabsScrollMinX: CGFloat = 0

    #if os(macOS)
    @State private var hoveringLocalTabID: UUID? = nil
    #endif

    /// True if a tab is currently being renamed.
    private var isRenamingTab: Bool { renamingTabID != nil }

    // MARK: - Tab rename helpers

    private func beginRename(tabID: UUID, currentName: String) {
        // Mark interaction active so parent can pause LAN/polling.
        onTabInteractionChanged(true)

        // Freeze LAN UI state during rename to prevent periodic selection clearing.
        frozenLANRemoteTabs = lanService.remoteTabs
        frozenLANPeerCount = lanService.peers.count

        // Keep the pill visible and prevent any pending auto-hide while editing.
        hideTask?.cancel()
        hideTask = nil
        flipHoldTask?.cancel()
        flipHoldTask = nil
        isFlipHoldActive = true
        showPillHUD()

        renamingDraftName = currentName
        renamingTabID = tabID

        // Focus on next runloop tick so the TextField is definitely in the hierarchy.
        DispatchQueue.main.async {
            focusedRenameTabID = tabID
        }
    }

    private func commitRename(at idx: Int, tabID: UUID) {
        guard tabs.indices.contains(idx), tabs[idx].id == tabID else {
            cancelRename()
            return
        }
        let trimmed = renamingDraftName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            tabs[idx].name = trimmed
        }
        cancelRename()
    }

    private func cancelRename() {
        renamingTabID = nil
        focusedRenameTabID = nil
        renamingDraftName = ""
        isFlipHoldActive = false
        onTabInteractionChanged(false)
    }

    @ViewBuilder
    private func toolbarClusterDivider(height: CGFloat) -> some View {
        Capsule(style: .continuous)
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: height)
            .accessibilityHidden(true)
    }

    // Segmented-pill animation state (Liquid Glass style)
    @Namespace private var tabSelectionNamespace
    @State private var lastSelectedTabIndex: Int = 0
    @State private var isSelectionPulsing: Bool = false
    @State private var selectionPulseDirection: CGFloat = 1.0
    @State private var selectionPulseTask: Task<Void, Never>? = nil

#if os(iOS)
    private final class CommandsMenuState {
        var isLikelyOpen: Bool = false
    }
    @State private var commandsMenuState = CommandsMenuState()
    @State private var isCommandsPopoverPresented: Bool = false
    @State private var commandsMenuResumeTask: Task<Void, Never>? = nil
    @State private var isIPadToolbarVisible: Bool = true
    @State private var iPadHideTask: Task<Void, Never>? = nil
    /// Width the floating toolbar is laid out in (narrower while the tile overview is open).
    @State private var iPadToolbarAvailableWidth: CGFloat = 0
#endif

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Bounded and short: every frame of this slide re-lays out the window's whole hosting
    /// view, and the old spring (response 0.34) took ~1 s to settle, costing ~30% of the
    /// main thread for that second after each tab switch on a large canvas.
    private var selectionPillAnimation: Animation {
        DashboardTabSelectionAnimation.standard
    }

    // MARK: - Helpers
    
    private func requestDeleteTab(at index: Int) {
        guard tabs.indices.contains(index) else { return }
        guard tabs[index].lanMirrorShareId == nil else { return } // local only
        pendingDeleteLocalTabIndex = index
        showDeleteTabConfirm = true
    }

    // MARK: - Actions shared by the toolbar buttons, tab menus and the menu bar

    /// Selects the tab (like clicking it), then opens Tab Settings once the context menu
    /// has dismissed.
    private func openTabSettings(forTabAt index: Int) {
        guard tabs.indices.contains(index) else { return }
        selectedLANShareId = nil
        selectedLANDeviceName = nil
        if selectedTabIndex != index {
            withAnimation(selectionPillAnimation) {
                selectedTabIndex = index
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            showingPCOConfigForTab = true
        }
    }

    private func toggleTileOverview() {
        withAnimation(.easeInOut(duration: 0.25)) {
            isTileOverviewVisible.toggle()
        }
    }

    private func toggleInspector() {
        withAnimation(.easeInOut(duration: 0.25)) {
            if isInspectorVisible {
                isInspectorVisible = false
                editingTileID = nil
                clearEditFocusOffsetsX()
            } else {
                openInspectorOnSelection()
            }
        }
    }

    /// Opens the inspector on the tile already being edited if it's still selected,
    /// otherwise on the first selected tile.
    private func openInspectorOnSelection() {
        if let currentEditing = bindingForEditingTile(),
           selectedTileIDs.contains(currentEditing.wrappedValue.id) {
            let id = currentEditing.wrappedValue.id
            isInspectorVisible = true
            focusTileForInspector(id)
        } else if let firstSelectedID = selectedTileIDs.first {
            editingTileID = firstSelectedID
            isInspectorVisible = true
            focusTileForInspector(firstSelectedID)
        }
    }

    private var isMirrorOrLANTabSelected: Bool {
        selectedLANShareId != nil || selectedTabSafe?.lanMirrorShareId != nil
    }

    /// Menu bar commands that need the toolbar's own state (inline rename, the delete
    /// confirmation) or mirror its buttons. The toolbar isn't shown in Live Mode, so none
    /// of these run there.
    private var menuCommandReceivers: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: .dashboardToggleTileOverviewRequested)) { _ in
                guard canToggleOverview || isTileOverviewVisible else { return }
                toggleTileOverview()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardToggleInspectorRequested)) { _ in
                guard !isGraphMode, !isMirrorOrLANTabSelected,
                      canToggleInspector || isInspectorVisible else { return }
                toggleInspector()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardEditSelectedTilesRequested)) { _ in
                guard !isGraphMode, !isMirrorOrLANTabSelected, canToggleInspector else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    openInspectorOnSelection()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardRenameSelectedTabRequested)) { _ in
                guard !isGraphMode, !isRenamingTab, selectedLANShareId == nil,
                      let tab = selectedTabSafe, tab.lanMirrorShareId == nil else { return }
                beginRename(tabID: tab.id, currentName: tab.name)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardDeleteSelectedTabRequested)) { _ in
                guard selectedLANShareId == nil, hasSelectedTab, tabs.count > 1 else { return }
                if tabs[selectedTabIndex].lanMirrorShareId != nil {
                    // Mirrored tabs have no confirmation (matches their context menu).
                    deleteTab(selectedTabIndex)
                } else {
                    requestDeleteTab(at: selectedTabIndex)
                }
            }
    }
    private var hasSelectedTab: Bool {
        tabs.indices.contains(selectedTabIndex)
    }

    private var selectedTabSafe: DashboardTab? {
        hasSelectedTab ? tabs[selectedTabIndex] : nil
    }

    private var selectedTabID: UUID? {
        selectedTabSafe?.id
    }

    private var selectedLocalTabFrame: CGRect? {
        guard let selectedTabID else { return nil }
        return localTabFrames[selectedTabID]
    }

    private var hasTilesInTab: Bool {
        (selectedTabSafe?.tiles.isEmpty == false)
    }

    /// Automation view always has the panel (an empty graph shows how to add a node);
    /// Canvas view needs a tile to list.
    private var canToggleOverview: Bool { isGraphMode || hasTilesInTab }
    private var canToggleInspector: Bool { !selectedTileIDs.isEmpty }

    /// Hit area for the tab close "x" (minimum target: 28 pt macOS, 44 pt iPad).
    private var tabCloseHitSize: CGFloat {
        #if os(macOS)
        28
        #else
        44
        #endif
    }


   
    #if os(iOS)
    private var iOSToolbarIconW: CGFloat { 42 }
    private var iOSToolbarIconH: CGFloat { 38 }
    #endif

    // MARK: - Pill HUD animations

    /// Same spring for showing and hiding, so the pill doesn't snap away faster than it came.
    private var pillShowAnimation: Animation {
        .spring(duration: 0.3, bounce: 0)
    }

    private var pillHideAnimation: Animation {
        pillShowAnimation
    }

    private var pillTransition: AnyTransition {
        // Reduce Motion: fade in place instead of sliding from the top edge.
        if reduceMotion { return .opacity }
        #if os(macOS)
        // Avoid opacity-based transitions on glass materials to prevent flashing.
        return .asymmetric(
            insertion: .move(edge: .top)
                .combined(with: .scale(scale: 0.985, anchor: .top)),
            removal: .move(edge: .top)
                .combined(with: .scale(scale: 0.99, anchor: .top))
        )
        #else
        return .asymmetric(
            insertion: .move(edge: .top)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.985, anchor: .top)),
            removal: .move(edge: .top)
                .combined(with: .opacity)
                .combined(with: .scale(scale: 0.99, anchor: .top))
        )
        #endif
    }

    private func showPillHUD() {
        hideTask?.cancel()
        hideTask = nil
        withAnimation(pillShowAnimation) {
            isPillVisible = true
        }
    }

    private func hidePillHUD() {
        withAnimation(pillHideAnimation) {
            isPillVisible = false
        }
    }

    /// Schedules the pill HUD to auto-hide after `delay`, cancelling any
    /// previously-scheduled hide first. Re-checks hover/rename state when it fires,
    /// since either may have changed during the delay.
    private func scheduleAutoHidePillHUD(after delay: Double) {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if !isHoveringPill && renamingTabID == nil {
                hidePillHUD()
            }
        }
    }

    /// Cancels every delayed task owned by this view so none of them fire after
    /// the view disappears (tab switch, window close, etc.).
    private func cancelAllScheduledToolbarTasks() {
        hideTask?.cancel()
        hideTask = nil
        savedHideTask?.cancel()
        savedHideTask = nil
        flipHoldTask?.cancel()
        flipHoldTask = nil
        selectionPulseTask?.cancel()
        selectionPulseTask = nil
        #if os(iOS)
        commandsMenuResumeTask?.cancel()
        commandsMenuResumeTask = nil
        iPadHideTask?.cancel()
        iPadHideTask = nil
        #endif
    }

    private func triggerSelectionPulse(from oldIndex: Int, to newIndex: Int) {
        // The squash-and-stretch pulse is decorative motion; skip it under Reduce Motion.
        guard !reduceMotion else { return }
        selectionPulseDirection = (newIndex >= oldIndex) ? 1.0 : -1.0
        isSelectionPulsing = true
        // Short pulse; keep it subtle so it feels Apple, not “cartoon”.
        selectionPulseTask?.cancel()
        selectionPulseTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.16)) {
                isSelectionPulsing = false
            }
        }
    }

    private func beginFlipHold() {
        // During the flip animation, keep the pill visible and prevent auto-hide.
        hideTask?.cancel()
        hideTask = nil

        flipHoldTask?.cancel()
        flipHoldTask = nil

        isFlipHoldActive = true
        showPillHUD()

        // Release the hold shortly after the flip typically completes.
        flipHoldTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled else { return }

            // Release hold and, if the user isn't hovering the pill, allow it to auto-hide again.
            isFlipHoldActive = false

            // If auto-hide is disabled, keep the pill visible.
            guard autoHideEnabled else {
                hideTask?.cancel()
                hideTask = nil
                showPillHUD()
                return
            }

            // If the cursor isn't over the pill, schedule a normal auto-hide.
            if usesPillHUD && !isHoveringPill {
                scheduleAutoHidePillHUD(after: 0.25)
            }
        }
    }

    private func deviceIconName(for kind: LANDeviceKind?, fallbackDeviceName: String) -> String {
        LANDeviceKind.iconName(for: kind, fallbackDeviceName: fallbackDeviceName)
    }

    // MARK: - LAN tabs grouping (avoid toolbar spam)

    private let lanInlineThresholdPerDevice: Int = 2

    private struct LANDeviceKey: Hashable {
        let name: String
        let kind: LANDeviceKind?
    }

    private func deviceKey(for manifest: LANSharedTabManifest) -> LANDeviceKey {
        LANDeviceKey(name: manifest.deviceName, kind: manifest.deviceKind)
    }

    private func selectLANManifest(_ manifest: LANSharedTabManifest) {
        // Treat LAN selection as an interaction so parent can pause polling.
        // IMPORTANT: Menu selections (device dropdown) can dismiss/rebuild views immediately;
        // defer the async open slightly so it runs after the menu has fully dismissed.
        onTabInteractionChanged(true)

        // Token so multiple quick selections don't resume polling too early.
        let token = UUID()
        lanOpenToken = token

        selectedLANShareId = manifest.shareId
        selectedLANDeviceName = manifest.deviceName
        lanMirrorReferenceCanvasSize = manifest.referenceCanvasSize
        recomputeLANMirrorScale()
        isInspectorVisible = false
        editingTileID = nil
        selectedTileIDs.removeAll()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
            Task {
                await openLANMirror(manifest)
                await MainActor.run {
                    // Only resume if this is still the latest selection.
                    if lanOpenToken == token {
                        onTabInteractionChanged(false)
                    }
                }
            }
        }
    }

    private func clearLANMirrorSelection() {
        onTabInteractionChanged(true)

        selectedLANShareId = nil
        selectedLANDeviceName = nil
        lanMirrorReferenceCanvasSize = nil
        recomputeLANMirrorScale()

        isInspectorVisible = false
        editingTileID = nil
        selectedTileIDs.removeAll()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            onTabInteractionChanged(false)
        }
    }

    private func requestLANImport(_ manifest: LANSharedTabManifest) {
        // Defer until after menus dismiss (prevents sheet/popover presentation being dropped).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            NotificationCenter.default.post(
                name: .lanImportRequested,
                object: nil,
                userInfo: ["shareId": manifest.shareId]
            )
        }
    }

    @ViewBuilder
    private func lanDeviceMenuPill(
        deviceName: String,
        deviceKind: LANDeviceKind?,
        count: Int,
        showsChevron: Bool = false,
        isAnySelected: Bool,
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "wifi")
                .imageScale(.small)
                .foregroundStyle(toolbarForeground.opacity(isAnySelected ? 1.0 : 0.82))

            HStack(spacing: 6) {
                Text(deviceName)
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(isAnySelected ? 1.0 : 0.88))
                    .lineLimit(1)

                Text("•")
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(0.55))

                Text("\(count)")
                    .font(barFont.weight(.semibold))
                    .foregroundStyle(toolbarForeground.opacity(isAnySelected ? 0.78 : 0.66))
            }
            .layoutPriority(1)

            Image(systemName: deviceIconName(for: deviceKind, fallbackDeviceName: deviceName))
                .imageScale(.small)
                .foregroundStyle(toolbarForeground.opacity(0.60))

            if showsChevron {
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(toolbarForeground.opacity(isAnySelected ? 0.70 : 0.55))
                    .padding(.leading, 2)
            }
        }
        .padding(.horizontal, tabHPad)
        .padding(.vertical, tabVPad)
        .frame(height: tabsStripHeight)
        .background {
            if isAnySelected {
                Capsule()
                    .fill(Color.white.opacity(0.10))
                    .overlay(
                        Capsule().stroke(Color.black.opacity(0.10), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
            }
        }
        .animation(nil, value: isAnySelected)
        .contentShape(Capsule())
    }

    @ViewBuilder
    private func lanRemoteTabsCluster(
        _ manifests: [LANSharedTabManifest],
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        let grouped = Dictionary(grouping: manifests, by: deviceKey(for:))

        // Stable ordering by device name.
        let deviceKeys = grouped.keys.sorted { a, b in
            a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }

        ForEach(deviceKeys, id: \.self) { key in
            let deviceManifests = (grouped[key] ?? []).sorted { a, b in
                a.tabName.localizedCaseInsensitiveCompare(b.tabName) == .orderedAscending
            }

            if deviceManifests.count <= lanInlineThresholdPerDevice {
                // Inline pills (1–2 tabs)
                ForEach(deviceManifests, id: \.shareId) { manifest in
                    Button {
                        selectLANManifest(manifest)
                    } label: {
                        lanRemoteTabPill(
                            manifest: manifest,
                            isSelected: selectedLANShareId == manifest.shareId,
                            iconScale: iconScale,
                            barFont: barFont,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                    .buttonStyle(.plain)
                    .animation(nil, value: selectedLANShareId)
                    .contextMenu {
                        Button {
                            requestLANImport(manifest)
                        } label: {
                            Label("Import Tab", systemImage: "square.and.arrow.down")
                        }
                    }
                }
            } else {
                // Collapsed device menu (3+ tabs)
                let isAnySelected = deviceManifests.contains(where: { $0.shareId == selectedLANShareId })

                #if os(iOS)
                if UIDevice.current.userInterfaceIdiom == .pad {
                    Menu {
                        if isAnySelected {
                            Button(role: .destructive) {
                                clearLANMirrorSelection()
                            } label: {
                                Label("Stop Mirroring", systemImage: "xmark.circle")
                            }
                            Divider()
                        }

                        ForEach(deviceManifests, id: \.shareId) { manifest in
                            let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                            Button {
                                selectLANManifest(manifest)
                            } label: {
                                if selectedLANShareId == manifest.shareId {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }

                        Divider()

                        ForEach(deviceManifests, id: \.shareId) { manifest in
                            let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                            Button {
                                requestLANImport(manifest)
                            } label: {
                                Label("Import “\(title)”", systemImage: "square.and.arrow.down")
                            }
                        }
                    } label: {
                        lanDeviceMenuPill(
                            deviceName: key.name,
                            deviceKind: key.kind,
                            count: deviceManifests.count,
                            showsChevron: true,
                            isAnySelected: isAnySelected,
                            iconScale: iconScale,
                            barFont: barFont,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                    .buttonStyle(.plain)
                    .animation(nil, value: selectedLANShareId)
                } else {
                    Menu {
                        ForEach(deviceManifests, id: \.shareId) { manifest in
                            let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                            Button {
                                selectLANManifest(manifest)
                            } label: {
                                if selectedLANShareId == manifest.shareId {
                                    Label(title, systemImage: "checkmark")
                                } else {
                                    Text(title)
                                }
                            }
                        }

                        Divider()

                        ForEach(deviceManifests, id: \.shareId) { manifest in
                            let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                            Button {
                                requestLANImport(manifest)
                            } label: {
                                Label("Import “\(title)”", systemImage: "square.and.arrow.down")
                            }
                        }
                    } label: {
                        lanDeviceMenuPill(
                            deviceName: key.name,
                            deviceKind: key.kind,
                            count: deviceManifests.count,
                            showsChevron: true,
                            isAnySelected: isAnySelected,
                            iconScale: iconScale,
                            barFont: barFont,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                    .buttonStyle(.plain)
                    .animation(nil, value: selectedLANShareId)
                }
                #else
                Menu {
                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            selectLANManifest(manifest)
                        } label: {
                            if selectedLANShareId == manifest.shareId {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }

                    Divider()

                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            requestLANImport(manifest)
                        } label: {
                            Label("Import “\(title)”", systemImage: "square.and.arrow.down")
                        }
                    }
                } label: {
                    lanDeviceMenuPill(
                        deviceName: key.name,
                        deviceKind: key.kind,
                        count: deviceManifests.count,
                        showsChevron: true,
                        isAnySelected: isAnySelected,
                        iconScale: iconScale,
                        barFont: barFont,
                        tabHPad: tabHPad,
                        tabVPad: tabVPad,
                        toolbarForeground: toolbarForeground,
                        tabsStripHeight: tabsStripHeight
                    )
                }
                .menuStyle(.borderlessButton)
                .buttonStyle(.plain)
                .animation(nil, value: selectedLANShareId)
                #endif
            }
        }
    }
        

    @ViewBuilder
    private func syncedRemoteTabsCluster(
        _ manifests: [SyncedTabManifest],
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        let byDevice = Dictionary(grouping: manifests, by: \.deviceName)
        let deviceNames = byDevice.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        ForEach(deviceNames, id: \.self) { deviceName in
            let deviceManifests = (byDevice[deviceName] ?? []).sorted {
                $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
            }

            if deviceManifests.count <= lanInlineThresholdPerDevice {
                ForEach(deviceManifests) { manifest in
                    Button {
                        joinSyncedTab(manifest)
                    } label: {
                        syncedRemoteTabPill(
                            manifest: manifest,
                            iconScale: iconScale,
                            barFont: barFont,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Join \"\(manifest.tabName)\" from \(manifest.deviceName)")
                }
            } else {
                Menu {
                    ForEach(deviceManifests) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            joinSyncedTab(manifest)
                        } label: {
                            Label("Join \"\(title)\"", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                } label: {
                    lanDeviceMenuPill(
                        deviceName: deviceName,
                        deviceKind: nil,
                        count: deviceManifests.count,
                        showsChevron: true,
                        isAnySelected: false,
                        iconScale: iconScale,
                        barFont: barFont,
                        tabHPad: tabHPad,
                        tabVPad: tabVPad,
                        toolbarForeground: toolbarForeground,
                        tabsStripHeight: tabsStripHeight
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private func syncedTabsMenuButton(
        _ manifests: [SyncedTabManifest],
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        let byDevice = Dictionary(grouping: manifests, by: \.deviceName)
        let deviceNames = byDevice.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let pillLabel = HStack(spacing: 5) {
            Image(systemName: SyncMirrorPresentation.syncIconName(isSubscriber: false))
                .imageScale(.small)
            Text("Sync")
                .font(.caption.weight(.semibold))
                .fixedSize()
        }
            .foregroundStyle(SyncMirrorPresentation.syncColor)
            .padding(.horizontal, tabHPad)
            .padding(.vertical, tabVPad)
            .frame(height: tabsStripHeight)
            .background { Capsule().strokeBorder(SyncMirrorPresentation.syncColor.opacity(0.45), lineWidth: 1) }
            .contentShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)

        #if os(iOS)
        Menu {
            ForEach(deviceNames, id: \.self) { deviceName in
                let deviceManifests = (byDevice[deviceName] ?? []).sorted {
                    $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                }
                Section(deviceName) {
                    ForEach(deviceManifests) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button { joinSyncedTab(manifest) } label: {
                            Label("Join \"\(title)\"", systemImage: "arrow.triangle.2.circlepath")
                        }
                    }
                }
            }
        } label: { pillLabel }
        .buttonStyle(.plain)
        #else
        SyncedTabsMacOSPill(
            manifests: manifests,
            tabHPad: tabHPad,
            tabVPad: tabVPad,
            toolbarForeground: toolbarForeground,
            tabsStripHeight: tabsStripHeight,
            onJoin: joinSyncedTab
        )
        #endif
    }

    @ViewBuilder
    private func lanMirrorMenuButton(
        _ manifests: [LANSharedTabManifest],
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        let grouped = Dictionary(grouping: manifests, by: deviceKey(for:))
        let deviceKeys = grouped.keys.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let isAnySelected = manifests.contains(where: { $0.shareId == selectedLANShareId })
        let pillLabel = HStack(spacing: 5) {
            Image(systemName: SyncMirrorPresentation.mirrorIconName)
                .imageScale(.small)
            Text("Mirror")
                .font(.caption.weight(.semibold))
                .fixedSize()
        }
            .foregroundStyle(isAnySelected ? SyncMirrorPresentation.mirrorColor : SyncMirrorPresentation.mirrorColor.opacity(0.75))
            .padding(.horizontal, tabHPad)
            .padding(.vertical, tabVPad)
            .frame(height: tabsStripHeight)
            .background { Capsule().strokeBorder(SyncMirrorPresentation.mirrorColor.opacity(0.45), lineWidth: 1) }
            .contentShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)

        #if os(iOS)
        Menu {
            if isAnySelected {
                Button(role: .destructive) { clearLANMirrorSelection() } label: {
                    Label("Stop Mirroring", systemImage: "xmark.circle")
                }
            }
            ForEach(deviceKeys, id: \.self) { key in
                let deviceManifests = (grouped[key] ?? []).sorted {
                    $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                }
                Section(key.name) {
                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button { selectLANManifest(manifest) } label: {
                            if selectedLANShareId == manifest.shareId {
                                Label(title, systemImage: "checkmark")
                            } else { Text(title) }
                        }
                    }
                }
            }
            Section("Import") {
                ForEach(deviceKeys, id: \.self) { key in
                    let deviceManifests = (grouped[key] ?? []).sorted {
                        $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                    }
                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button { requestLANImport(manifest) } label: {
                            Label("Import \"\(title)\" from \(manifest.deviceName)", systemImage: "square.and.arrow.down")
                        }
                    }
                }
            }
        } label: { pillLabel }
        .buttonStyle(.plain)
        .animation(nil, value: selectedLANShareId)
        #else
        LANMirrorMacOSPill(
            manifests: manifests,
            tabHPad: tabHPad,
            tabVPad: tabVPad,
            toolbarForeground: toolbarForeground,
            tabsStripHeight: tabsStripHeight,
            selectedLANShareId: selectedLANShareId,
            onSelect: selectLANManifest,
            onClearSelection: clearLANMirrorSelection,
            onImport: requestLANImport
        )
        #endif
    }

    private func syncedRemoteTabPill(
        manifest: SyncedTabManifest,
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .imageScale(.small)
                .foregroundStyle(toolbarForeground.opacity(0.82))

            HStack(spacing: 6) {
                Text(manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName)
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(0.88))
                    .lineLimit(1)

                Text("•")
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(0.55))

                Text(manifest.deviceName)
                    .font(barFont.weight(.regular))
                    .foregroundStyle(toolbarForeground.opacity(0.58))
                    .lineLimit(1)
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, tabHPad)
        .padding(.vertical, tabVPad)
        .frame(height: tabsStripHeight)
        .background {
            Capsule()
                .strokeBorder(toolbarForeground.opacity(0.22), lineWidth: 1)
        }
        .contentShape(Capsule())
    }

    @ViewBuilder
    private func localTabSyncMirrorBadge(idx: Int, isSelected: Bool, toolbarForeground: Color) -> some View {
        let isSynced = tabs[idx].syncGroupID != nil
        let isMirror = tabs[idx].lanMirrorShareId != nil

        if isSynced {
            let isSubscriber = !tabs[idx].syncIsOwner
            let isOrphaned = tabs[idx].syncGroupID.map { lanService.orphanedSyncGroupIDs.contains($0) } ?? false
            let isStale = tabs[idx].syncGroupID.map { lanService.uncomparedSyncGroupIDs.contains($0) } ?? false
            let state = SyncMirrorPresentation.syncBadgeState(
                isOwner: tabs[idx].syncIsOwner,
                isOrphaned: isOrphaned,
                isStale: isStale
            )
            HStack(spacing: 5) {
                Image(systemName: SyncMirrorPresentation.syncIconName(isSubscriber: isSubscriber))
                    .imageScale(.small)
                    .foregroundStyle(SyncMirrorPresentation.syncBadgeColor(
                        for: state,
                        toolbarForeground: toolbarForeground,
                        isSelected: isSelected
                    ))
                if state == .stale {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }
        } else if isMirror {
            Image(systemName: SyncMirrorPresentation.mirrorIconName)
                .imageScale(.small)
                .foregroundStyle(SyncMirrorPresentation.mirrorBadgeColor(isSelected: isSelected))
        }
    }

    @ViewBuilder
    private func lanRemoteTabPill(
        manifest: LANSharedTabManifest,
        isSelected: Bool,
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat
    ) -> some View {
        // Match the visual style of local tabs: Capsule + subtle selected glass.
        // LAN tabs still show a small wifi/device hint, but keep the same geometry.
        HStack(spacing: 6) {
            Image(systemName: "wifi")
                .imageScale(.small)
                .foregroundStyle(toolbarForeground.opacity(isSelected ? 1.0 : 0.82))

            HStack(spacing: 6) {
                Text(manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName)
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(isSelected ? 1.0 : 0.88))
                    .lineLimit(1)

                Text("•")
                    .font(barFont)
                    .foregroundStyle(toolbarForeground.opacity(0.55))

                Text(manifest.deviceName)
                    .font(barFont.weight(.regular))
                    .font(.caption2)
                    .foregroundStyle(toolbarForeground.opacity(isSelected ? 0.70 : 0.58))
                    .lineLimit(1)
            }
            .layoutPriority(1)

            Image(systemName: deviceIconName(for: manifest.deviceKind, fallbackDeviceName: manifest.deviceName))
                .imageScale(.small)
                .foregroundStyle(toolbarForeground.opacity(0.60))
        }
        .padding(.horizontal, tabHPad)
        .padding(.vertical, tabVPad)
        .frame(height: tabsStripHeight)
        .background {
            if isSelected {
                Capsule()
                    .fill(Color.white.opacity(0.10))
                    .overlay(
                        Capsule().stroke(Color.black.opacity(0.10), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1)
                            .allowsHitTesting(false)
                    )
            }
        }
        .animation(nil, value: isSelected)
        .contentShape(Capsule())
    }

    private struct LocalTabDropDelegate: DropDelegate {
        let targetID: UUID
        let onReorder: (UUID, UUID) -> Void
        @Binding var draggingID: UUID?

        func dropEntered(info: DropInfo) {
            guard let dragged = draggingID, dragged != targetID else { return }
            onReorder(dragged, targetID)
        }

        func performDrop(info: DropInfo) -> Bool {
            draggingID = nil
            return true
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: .move)
        }
    }

    #if os(iOS)
    /// Captures a two-finger vertical pan gesture (iPad friendly) without interfering with normal single-finger canvas interactions.
    private struct TwoFingerPanCapture: UIViewRepresentable {
        var onBegan: (() -> Void)? = nil
        var onEnded: ((_ translation: CGPoint) -> Void)? = nil

        func makeUIView(context: Context) -> UIView {
            let view = UIView(frame: .zero)
            view.backgroundColor = .clear

            let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
            pan.minimumNumberOfTouches = 2
            pan.maximumNumberOfTouches = 2
            pan.cancelsTouchesInView = false
            view.addGestureRecognizer(pan)

            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {
            context.coordinator.onBegan = onBegan
            context.coordinator.onEnded = onEnded
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        final class Coordinator: NSObject {
            var onBegan: (() -> Void)?
            var onEnded: ((_ translation: CGPoint) -> Void)?

            @objc func handlePan(_ gr: UIPanGestureRecognizer) {
                switch gr.state {
                case .began:
                    onBegan?()
                case .ended, .cancelled, .failed:
                    let t = gr.translation(in: gr.view)
                    onEnded?(t)
                default:
                    break
                }
            }
        }
    }

    /// Captures a one-finger vertical pan gesture (used only in a tiny top-edge hot zone so it won’t conflict with canvas gestures).
    private struct OneFingerTopEdgePanCapture: UIViewRepresentable {
        var onBegan: (() -> Void)? = nil
        var onEnded: ((_ translation: CGPoint) -> Void)? = nil

        func makeUIView(context: Context) -> UIView {
            let view = UIView(frame: .zero)
            view.backgroundColor = .clear

            let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handlePan(_:)))
            pan.minimumNumberOfTouches = 1
            pan.maximumNumberOfTouches = 1
            pan.cancelsTouchesInView = false
            pan.delegate = context.coordinator
            view.addGestureRecognizer(pan)

            return view
        }

        func updateUIView(_ uiView: UIView, context: Context) {
            context.coordinator.onBegan = onBegan
            context.coordinator.onEnded = onEnded
        }

        func makeCoordinator() -> Coordinator { Coordinator() }

        final class Coordinator: NSObject, UIGestureRecognizerDelegate {
            var onBegan: (() -> Void)?
            var onEnded: ((_ translation: CGPoint) -> Void)?

            @objc func handlePan(_ gr: UIPanGestureRecognizer) {
                switch gr.state {
                case .began:
                    onBegan?()
                case .ended, .cancelled, .failed:
                    let t = gr.translation(in: gr.view)
                    onEnded?(t)
                default:
                    break
                }
            }

            // Allow simultaneous recognition; we’re in a tiny hot zone, but this avoids any accidental blocking.
            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
                true
            }
        }
    }
    #endif



// --- BEGIN REPLACEMENT: Native Menu for iPad commands ---
#if os(iOS)
    @ViewBuilder
    private func commandsMenu() -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            Button {
                isCommandsPopoverPresented = true
            } label: {
                Image(systemName: "ellipsis")
                    .imageScale(.medium)
                    .foregroundStyle(.primary)
                    .frame(width: iOSToolbarIconW, height: iOSToolbarIconH)
                    .toolbarIconChrome(isActive: false)
                    .tutorialAnchor("root.mainMenu")
                    .tutorialAnchor("root.moreMenu")
            }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
            .popover(isPresented: $isCommandsPopoverPresented, arrowEdge: .top) {
                commandsPopoverContent
            }
            .onChange(of: isCommandsPopoverPresented, initial: false) { _, isPresented in
                if isPresented {
                    NotificationCenter.default.post(name: .pauseLANMirrorPolling, object: nil)
                    commandsMenuState.isLikelyOpen = true
                    onTabInteractionChanged(true)
                    showIPadToolbar()
                } else {
                    commandsMenuState.isLikelyOpen = false
                    NotificationCenter.default.post(name: .resumeLANMirrorPolling, object: nil)
                    onTabInteractionChanged(false)
                    scheduleIPadAutoHideIfNeeded(delay: 1.5)
                }
            }
        } else {
            Menu {
                commandsMenuItems
            } label: {
                Image(systemName: "ellipsis")
                    .imageScale(.medium)
                    .foregroundStyle(.primary)
                    .frame(width: iOSToolbarIconW, height: iOSToolbarIconH)
                    .toolbarIconChrome(isActive: false)
                    .tutorialAnchor("root.mainMenu")
                    .tutorialAnchor("root.moreMenu")
            }
            .buttonStyle(.plain)
            // When the user taps the menu button, pause LAN polling and keep the toolbar visible.
            .simultaneousGesture(TapGesture().onEnded {
                NotificationCenter.default.post(name: .pauseLANMirrorPolling, object: nil)
                commandsMenuState.isLikelyOpen = true
                onTabInteractionChanged(true)
                showIPadToolbar()

                // Best-effort resume: menus don’t expose an explicit “dismiss” callback.
                // We resume shortly after typical menu interaction completes.
                commandsMenuResumeTask?.cancel()
                commandsMenuResumeTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(3.0))
                    guard !Task.isCancelled else { return }
                    commandsMenuState.isLikelyOpen = false
                    NotificationCenter.default.post(name: .resumeLANMirrorPolling, object: nil)
                    onTabInteractionChanged(false)
                    scheduleIPadAutoHideIfNeeded(delay: 1.5)
                }
            })
        }
    }

    @ViewBuilder
    private var commandsMenuItems: some View {
        // Dashboard (former toolbar buttons)
        Button {
            presentAfterCommandsMenuDismisses {
                NotificationCenter.default.post(name: .dashboardShowCommandPaletteRequested, object: nil)
            }
        } label: {
            Label("Command Palette…", systemImage: "magnifyingglass")
        }

        Button {
            presentAfterCommandsMenuDismisses { showingPCOConfigForTab = true }
        } label: {
            Label("Tab Settings…", systemImage: "slider.horizontal.below.rectangle")
        }

        Button {
            presentAfterCommandsMenuDismisses { showingRosters = true }
        } label: {
            Label("Rosters…", systemImage: DashboardSystemImage.name("list.dash.badge.ellipsis"))
        }

        Button {
            presentAfterCommandsMenuDismisses {
                NotificationCenter.default.post(name: .relayShowSharedValues, object: nil)
            }
        } label: {
            Label("Variables…", systemImage: "x.squareroot")
        }

        Button {
            presentAfterCommandsMenuDismisses {
                editingTileID = nil
                showingSettings = true
            }
        } label: {
            Label("Settings…", systemImage: "gearshape")
        }

        Divider()

        // File
        Button {
            DashboardDocumentController.shared.newDocument()
            resumeAfterMenuSelection()
        } label: {
            Label("New Dashboard", systemImage: DashboardSystemImage.name("doc.badge.plus"))
        }
        .keyboardShortcut("n", modifiers: [.command])

        Button {
            NotificationCenter.default.post(name: .relayStartOnboardingWizard, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label("New from Setup Wizard…", systemImage: "wand.and.stars")
        }

        Button {
            DashboardDocumentController.shared.openDocument()
            resumeAfterMenuSelection()
        } label: {
            Label("Open…", systemImage: "folder")
        }
        .keyboardShortcut("o", modifiers: [.command])

        Divider()

        Button {
            DashboardDocumentController.shared.saveCurrentDocument()
            resumeAfterMenuSelection()
        } label: {
            Label("Save", systemImage: "square.and.arrow.down")
        }
        .keyboardShortcut("s", modifiers: [.command])
        .disabled(!saveState.canSaveCurrentDocument)

        Button {
            DashboardDocumentController.shared.saveCurrentDocumentAs()
            resumeAfterMenuSelection()
        } label: {
            Label("Save As…", systemImage: DashboardSystemImage.name("square.and.arrow.down.on.square"))
        }
        .keyboardShortcut("s", modifiers: [.command, .shift])

        Divider()

        // Edit
        Button {
            NotificationCenter.default.post(
                name: isGraphMode ? .duplicateGraphNodesRequested : .duplicateTileRequested,
                object: nil
            )
            resumeAfterMenuSelection()
        } label: {
            Label(isGraphMode ? "Duplicate Node" : "Duplicate Tile", systemImage: "square.on.square")
        }
        .keyboardShortcut("d", modifiers: [.command])
        .disabled(!isGraphMode && selectedTileIDs.isEmpty)

        // Shortcuts live in the Edit menu (RelayCommands).
        Button {
            NotificationCenter.default.post(name: .copyTileStyleRequested, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label("Copy Style", systemImage: "paintbrush")
        }
        .disabled(isGraphMode || selectedTileIDs.count != 1)

        Button {
            NotificationCenter.default.post(name: .pasteTileStyleRequested, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label(DashboardMenuTitles.pasteStyle(count: selectedTileIDs.count), systemImage: "paintbrush.pointed")
        }
        .disabled(isGraphMode || selectedTileIDs.isEmpty || !DashboardClipboard.hasTileStyle)

        Button {
            NotificationCenter.default.post(name: .resetTileStyleRequested, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label(DashboardMenuTitles.resetStyle(count: selectedTileIDs.count), systemImage: "arrow.counterclockwise")
        }
        .disabled(isGraphMode || selectedTileIDs.isEmpty)

        Button {
            NotificationCenter.default.post(name: .createTileGroupRequested, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label("Group Selected Tiles…", systemImage: DashboardSystemImage.name("rectangle.3.group"))
        }
        .keyboardShortcut("g", modifiers: [.command])
        .disabled(isGraphMode || selectedTileIDs.isEmpty)

        Button {
            NotificationCenter.default.post(name: .prodLinkToggleVisibilityRequested, object: nil)
            resumeAfterMenuSelection()
        } label: {
            Label(hideShowTitle, systemImage: "eye.slash")
        }
        .keyboardShortcut("h", modifiers: [.command, .shift])

        Divider()

        Divider()

        Toggle(isOn: $iPadAutoHideToolbarEnabled) {
            Label("Auto-hide Toolbar", systemImage: "eye.slash")
        }
        .onChange(of: iPadAutoHideToolbarEnabled, initial: false) { _, _ in
            if !iPadAutoHideToolbarEnabled {
                showIPadToolbar()
            } else {
                scheduleIPadAutoHideIfNeeded(delay: 1.5)
            }
        }

        Divider()

        // View / Mode toggles (menus render these with checkmarks)
        Toggle(isOn: $isLiveMode) {
            Label("Live Mode", systemImage: "play.rectangle")
        }
        .keyboardShortcut("l", modifiers: [.command])

        Toggle(isOn: $snapToGridEnabled) {
            Label("Snap to Grid", systemImage: "dot.square")
        }

        Toggle(isOn: $showGridEnabled) {
            Label("Show Grid", systemImage: "grid")
        }

        Toggle(isOn: $showGuidesEnabled) {
            Label("Show Guides", systemImage: "ruler")
        }
    }

    @ViewBuilder
    private var commandsPopoverContent: some View {
        let menuEnabledColor: Color = .white
        let menuDisabledColor: Color = Color(white: 0.35)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // Former toolbar buttons, gathered here so the toolbar keeps only frequent actions.
                commandsMenuSectionHeader("Dashboard", disabledColor: menuDisabledColor)
                commandsMenuRow("Command Palette…", systemImage: "magnifyingglass", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    presentAfterCommandsMenuDismisses {
                        NotificationCenter.default.post(name: .dashboardShowCommandPaletteRequested, object: nil)
                    }
                }
                commandsMenuRow("Tab Settings…", systemImage: "slider.horizontal.below.rectangle", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    presentAfterCommandsMenuDismisses { showingPCOConfigForTab = true }
                }
                commandsMenuRow("Rosters…", systemImage: "list.dash.badge.ellipsis", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    presentAfterCommandsMenuDismisses { showingRosters = true }
                }
                commandsMenuRow("Variables…", systemImage: "x.squareroot", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    presentAfterCommandsMenuDismisses {
                        NotificationCenter.default.post(name: .relayShowSharedValues, object: nil)
                    }
                }
                commandsMenuRow("Settings…", systemImage: "gearshape", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    presentAfterCommandsMenuDismisses {
                        editingTileID = nil
                        showingSettings = true
                    }
                }
                .keyboardShortcut(",", modifiers: [.command])

                commandsMenuSectionDivider()

                commandsMenuSectionHeader("File", disabledColor: menuDisabledColor)
                commandsMenuRow("New Dashboard", systemImage: "doc.badge.plus", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    DashboardDocumentController.shared.newDocument()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("n", modifiers: [.command])

                commandsMenuRow("New from Setup Wizard…", systemImage: "wand.and.stars", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    NotificationCenter.default.post(name: .relayStartOnboardingWizard, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow("Open…", systemImage: "folder", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    DashboardDocumentController.shared.openDocument()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("o", modifiers: [.command])

                commandsMenuRow(
                    "Save",
                    systemImage: "square.and.arrow.down",
                    isEnabled: saveState.canSaveCurrentDocument,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    DashboardDocumentController.shared.saveCurrentDocument()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("s", modifiers: [.command])

                commandsMenuRow("Save As…", systemImage: "square.and.arrow.down.on.square", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    DashboardDocumentController.shared.saveCurrentDocumentAs()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])

                commandsMenuSectionDivider()

                commandsMenuSectionHeader("Edit", disabledColor: menuDisabledColor)
                commandsMenuRow(
                    isGraphMode ? "Duplicate Node" : "Duplicate Tile",
                    systemImage: "square.on.square",
                    isEnabled: isGraphMode || !selectedTileIDs.isEmpty,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(
                        name: isGraphMode ? .duplicateGraphNodesRequested : .duplicateTileRequested,
                        object: nil
                    )
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("d", modifiers: [.command])

                commandsMenuRow(
                    "Copy Style",
                    systemImage: "paintbrush",
                    isEnabled: !isGraphMode && selectedTileIDs.count == 1,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .copyTileStyleRequested, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    DashboardMenuTitles.pasteStyle(count: selectedTileIDs.count),
                    systemImage: "paintbrush.pointed",
                    isEnabled: !isGraphMode && !selectedTileIDs.isEmpty && DashboardClipboard.hasTileStyle,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .pasteTileStyleRequested, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    DashboardMenuTitles.resetStyle(count: selectedTileIDs.count),
                    systemImage: "arrow.counterclockwise",
                    isEnabled: !isGraphMode && !selectedTileIDs.isEmpty,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .resetTileStyleRequested, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    "Group Selected Tiles…",
                    systemImage: "rectangle.3.group",
                    isEnabled: !isGraphMode && !selectedTileIDs.isEmpty,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .createTileGroupRequested, object: nil)
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("g", modifiers: [.command])

                commandsMenuRow("Canvas Size…", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    NotificationCenter.default.post(name: .changeDashboardSizeRequested, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow("Bring All Tiles Into Canvas", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    NotificationCenter.default.post(name: .bringAllTilesIntoCanvasRequested, object: nil)
                    resumeAfterMenuSelection()
                }

                // The root view routes this to the graph's node delete in Automation view.
                commandsMenuRow(
                    DashboardMenuTitles.deleteSelection(isAutomation: isGraphMode),
                    isEnabled: isGraphMode || !selectedTileIDs.isEmpty,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .prodLinkDeleteSelectionRequested, object: nil)
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut(.delete)

                commandsMenuRow(
                    hideShowTitle,
                    systemImage: "eye.slash",
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    NotificationCenter.default.post(name: .prodLinkToggleVisibilityRequested, object: nil)
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])

                commandsMenuSectionDivider()

                commandsMenuSectionHeader("View", disabledColor: menuDisabledColor)
                commandsMenuRow(
                    "Auto-hide Toolbar",
                    isChecked: iPadAutoHideToolbarEnabled,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    iPadAutoHideToolbarEnabled.toggle()
                    if !iPadAutoHideToolbarEnabled {
                        showIPadToolbar()
                    } else {
                        scheduleIPadAutoHideIfNeeded(delay: 1.5)
                    }
                    resumeAfterMenuSelection()
                }

                commandsMenuSectionDivider()

                commandsMenuRow(
                    "Show System Status",
                    isChecked: showSystemUsage,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    showSystemUsage.toggle()
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    "Live Mode",
                    isChecked: isLiveMode,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    isLiveMode.toggle()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("l", modifiers: [.command])

                commandsMenuRow(
                    "Hold Automations",
                    isChecked: AutomationRunnerCoordinator.shared.isHeld,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    AutomationRunnerCoordinator.shared.toggleHeld()
                    resumeAfterMenuSelection()
                }
                .keyboardShortcut("h", modifiers: [.command, .control])

                commandsMenuRow(
                    "Snap to Grid",
                    isChecked: snapToGridEnabled,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    snapToGridEnabled.toggle()
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    "Show Grid",
                    isChecked: showGridEnabled,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    showGridEnabled.toggle()
                    resumeAfterMenuSelection()
                }

                commandsMenuRow(
                    "Show Guides",
                    isChecked: showGuidesEnabled,
                    enabledColor: menuEnabledColor,
                    disabledColor: menuDisabledColor
                ) {
                    showGuidesEnabled.toggle()
                    resumeAfterMenuSelection()
                }

                commandsMenuSectionDivider()

                commandsMenuSectionHeader("Help", disabledColor: menuDisabledColor)
                commandsMenuRow("Learn Relay…", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    NotificationCenter.default.post(name: .prodlinkStartTutorial, object: nil)
                    resumeAfterMenuSelection()
                }

                commandsMenuRow("Export Logs…", enabledColor: menuEnabledColor, disabledColor: menuDisabledColor) {
                    NotificationCenter.default.post(name: .prodLinkExportLogsRequested, object: nil)
                    resumeAfterMenuSelection()
                }
            }
            .padding(12)
        }
        .frame(minWidth: 260, minHeight: 320)
        .tint(menuEnabledColor)
        .foregroundStyle(menuEnabledColor)
        // Rows are hardcoded white-on-dark by design; force dark so the popover's
        // own system chrome (background material) stays dark too. Without this,
        // Light Mode gives the popover a light background and the white text/icons
        // become unreadable.
        .preferredColorScheme(.dark)
    }

    private func commandsMenuSectionHeader(_ title: String, disabledColor: Color) -> some View {
        Text(title)
            .font(.caption)
            .foregroundStyle(disabledColor)
            .padding(.top, 6)
    }

    private func commandsMenuSectionDivider() -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.08))
            .frame(height: 1)
            .padding(.vertical, 6)
    }

    private func commandsMenuRow(
        _ title: String,
        systemImage: String? = nil,
        isChecked: Bool = false,
        isEnabled: Bool = true,
        enabledColor: Color,
        disabledColor: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            action()
        } label: {
            HStack(spacing: 8) {
                if isChecked {
                    Image(systemName: "checkmark")
                        .frame(width: 16, alignment: .center)
                } else {
                    Color.clear.frame(width: 16, height: 16)
                }

                if let systemImage {
                    DashboardSymbolImage(systemImage)
                        .frame(width: 16, alignment: .center)
                }

                Text(title)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .foregroundStyle(isEnabled ? enabledColor : disabledColor)
    }

    /// Dismisses the commands menu, then opens a sheet once the popover has gone: presenting
    /// while the popover is still dismissing can drop the sheet on iPad.
    private func presentAfterCommandsMenuDismisses(_ present: @escaping () -> Void) {
        resumeAfterMenuSelection()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            present()
        }
    }

    private func resumeAfterMenuSelection() {
        // If the user picked an item, resume immediately (better than waiting for the timer).
        commandsMenuResumeTask?.cancel()
        isCommandsPopoverPresented = false
        commandsMenuState.isLikelyOpen = false
        NotificationCenter.default.post(name: .resumeLANMirrorPolling, object: nil)
        scheduleIPadAutoHideIfNeeded(delay: 1.5)
    }

    private var hideShowTitle: String {
        if dashboardViewMode == "canvas", dashboardHasHiddenTiles {
            return "Show Hidden Tiles"
        }
        if dashboardViewMode == "automation" {
            return dashboardHasHiddenNodes ? "Show Hidden Nodes" : "Hide/Show Selected Nodes"
        }
        return "Hide/Show Selected"
    }
// --- END REPLACEMENT ---
    private func showIPadToolbar() {
        guard !isIPadToolbarVisible else { return }
        iPadHideTask?.cancel()
        iPadHideTask = nil
        withAnimation(pillShowAnimation) {
            isIPadToolbarVisible = true
        }
    }

    private func hideIPadToolbar() {
        withAnimation(pillHideAnimation) {
            isIPadToolbarVisible = false
        }
    }

    private func scheduleIPadAutoHideIfNeeded(delay: Double = 2.0) {
        guard UIDevice.current.userInterfaceIdiom == .pad else { return }
        guard iPadAutoHideToolbarEnabled else { return }
        guard !commandsMenuState.isLikelyOpen else { return }
        guard !isTutorialPresented else { return }
        iPadHideTask?.cancel()
        iPadHideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            guard !commandsMenuState.isLikelyOpen else { return }
            hideIPadToolbar()
        }
    }
    #endif

    #if os(macOS)
    // MARK: - More menu (macOS)

    /// ⋯ button holding the occasional toolbar tasks. A Button + popover rather than a Menu,
    /// which is unreliable inside the nested pill HUD.
    private func moreMenuButton(
        mirrorSelected: Bool,
        iconScale: Image.Scale,
        toolbarForeground: Color,
        iconW: CGFloat,
        iconH: CGFloat
    ) -> some View {
        Button {
            isMorePopoverPresented.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .imageScale(iconScale)
                .foregroundStyle(toolbarForeground)
                .frame(width: iconW, height: iconH)
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
                .toolbarIconChrome(isActive: isMorePopoverPresented)
                .tutorialAnchor("root.moreMenu")
        }
        .buttonStyle(ToolbarIconButtonStyle())
        .toolbarButtonAccessibility("More", help: "Tab Settings, Canvas Size, Rosters and Settings")
        .popover(isPresented: $isMorePopoverPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ToolbarPopoverMenuRow(
                    title: "Tab Settings…",
                    systemImage: "slider.horizontal.below.rectangle"
                ) {
                    runFromMorePopover { showingPCOConfigForTab = true }
                }
                ToolbarPopoverMenuRow(
                    title: "Canvas Size…",
                    systemImage: "aspectratio",
                    isEnabled: !mirrorSelected
                ) {
                    runFromMorePopover { presentCanvasSizeForTab(selectedTabIndex) }
                }
                ToolbarPopoverMenuRow(
                    title: "Rosters…",
                    systemImage: "list.dash.badge.ellipsis"
                ) {
                    runFromMorePopover { showingRosters = true }
                }
                Divider()
                    .padding(.vertical, 4)
                    .padding(.horizontal, 6)
                ToolbarPopoverMenuRow(
                    title: "Settings…",
                    systemImage: "gearshape",
                    shortcut: "⌘,"
                ) {
                    runFromMorePopover {
                        editingTileID = nil
                        showingSettings = true
                    }
                }
            }
            .padding(6)
            .frame(minWidth: 220)
        }
        .onChange(of: isMorePopoverPresented, initial: false) { _, presented in
            // Keep the pill up while its popover is open (the pointer leaves the pill to reach it).
            if presented {
                hideTask?.cancel()
                hideTask = nil
            } else if usesPillHUD && autoHideEnabled {
                scheduleAutoHidePillHUD(after: max(0.8, autoHideDelay))
            }
        }
    }

    /// Closes the More popover, then runs the action once it has dismissed, so a sheet
    /// opened by the action doesn't race the popover's dismissal.
    private func runFromMorePopover(_ action: @escaping () -> Void) {
        isMorePopoverPresented = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            action()
        }
    }
    #endif

    // MARK: - Automation tab pill

    /// In Automation the tab strip collapses to one pill naming the tab ("Sunday AM ⌄"). It
    /// opens a popover to switch tabs. The automation board is shared by every tab; a tab
    /// synced from another computer, which keeps that computer's automation, says so.
    @ViewBuilder
    private func automationTabScopePill(
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        tabsStripHeight: CGFloat,
        truncatesTabName: Bool = false
    ) -> some View {
        if tabs.indices.contains(selectedTabIndex) {
            let tab = tabs[selectedTabIndex]
            let hasOwnAutomation = tab.automationMode == .perTab
            Button {
                showAutomationScopePopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(tab.name)
                        .font(barFont)
                        .foregroundStyle(toolbarForeground)
                        .lineLimit(1)
                        // When the pill may shrink, the tab name gives way first;
                        // the scope label and chevron keep their size.
                        .layoutPriority(truncatesTabName ? -1 : 0)
                    if hasOwnAutomation {
                        Text("·")
                            .font(barFont)
                            .foregroundStyle(.secondary)
                        Label("Synced", systemImage: "lock")
                            .labelStyle(.titleAndIcon)
                            .font(barFont)
                            .foregroundStyle(Color.orange)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, tabHPad + 2)
                .padding(.vertical, tabVPad)
                .frame(height: tabsStripHeight)
                .background(
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                        .liquidGlassSelectedSegment()
                        .matchedGeometryEffect(id: "tabSelectionPill", in: tabSelectionNamespace)
                )
                .contentShape(Capsule())
                .fixedSize(horizontal: !truncatesTabName, vertical: true)
            }
            .buttonStyle(ToolbarIconButtonStyle())
            .accessibilityLabel(hasOwnAutomation ? "\(tab.name), automation synced from another computer" : tab.name)
            .accessibilityHint("Switches tab.")
            .help("Switch tab")
            .popover(isPresented: $showAutomationScopePopover, arrowEdge: .bottom) {
                AutomationScopePopover(
                    currentTabName: tab.name,
                    currentTabHasOwnAutomation: hasOwnAutomation,
                    // Mirrored LAN tabs have no Automation view of their own.
                    rows: tabs.filter { $0.lanMirrorShareId == nil }.map { row in
                        AutomationScopePopover.TabRow(
                            id: row.id,
                            name: row.name,
                            mode: row.automationMode,
                            isCurrent: row.id == tab.id
                        )
                    },
                    onSelectTab: { selectTabFromAutomationPopover($0) }
                )
            }
        }
    }

    private func selectTabFromAutomationPopover(_ id: UUID) {
        showAutomationScopePopover = false
        guard let idx = tabs.firstIndex(where: { $0.id == id }), idx != selectedTabIndex else { return }
        lastSelectedTabIndex = selectedTabIndex
        selectedLANShareId = nil
        selectedLANDeviceName = nil
        withAnimation(selectionPillAnimation) {
            selectedTabIndex = idx
        }
    }

    // MARK: - Body

    var body: some View {
        let localIsMirror = (selectedTabSafe?.lanMirrorShareId != nil)
        let mirrorSelected = (selectedLANShareId != nil) || localIsMirror

        let lanRemoteTabsForUI = isRenamingTab ? frozenLANRemoteTabs : lanService.remoteTabs
        // Only allow closing local (non-mirrored) tabs when there is more than one.
        let localNonMirrorTabCount = tabs.filter { $0.lanMirrorShareId == nil }.count

        #if os(iOS)
        let isCompact = (horizontalSizeClass == .compact)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad

        let toolbarHPad: CGFloat = (isPad && !isCompact) ? 10 : 12
        let toolbarVPad: CGFloat = 6

        let tabHPad: CGFloat = (isPad && !isCompact) ? 8 : 10
        let tabVPad: CGFloat = (isPad && !isCompact) ? 4 : 6

        let iconScale: Image.Scale = .medium
        let barFont: Font = (dynamicTypeSize.isAccessibilitySize ? .body : .subheadline)
        let secondaryFont: Font = (dynamicTypeSize.isAccessibilitySize ? .callout : .caption)

        // For the iPad pill HUD we want a lighter surface with darker content.
        // Keep the old dark/white look for the classic iOS top bar.
        let toolbarForeground: Color = isPad ? Color.primary : Color.white.opacity(0.92)

        let iconW: CGFloat = 42
        let iconH: CGFloat = 38
        let tabsStripHeight: CGFloat = max(iconH, 34)
        #else
        let toolbarHPad: CGFloat = 10
        let toolbarVPad: CGFloat = 6
        let tabHPad: CGFloat = 10
        let tabVPad: CGFloat = 6
        let iconScale: Image.Scale = .medium
        let barFont: Font = .subheadline
        let secondaryFont: Font = .caption

        let toolbarForeground: Color = Color.primary

        let iconW: CGFloat = 30
        let iconH: CGFloat = 24
        let tabsStripHeight: CGFloat = max(iconH, 28)
        #endif

        let toolbarContent = VStack(spacing: 0) {
            HStack(spacing: 10) {

            // MARK: - Left cluster
            HStack(spacing: 8) {
                #if os(iOS)
                commandsMenu()
                #endif

                // Every slot stays put in both views (disabled where it doesn't apply) so
                // switching views, or the undo stack emptying, never shifts the buttons.
                let overviewEnabled = canToggleOverview
                Button {
                    toggleTileOverview()
                } label: {
                    DashboardSymbolImage("sidebar.leading")
                        .imageScale(iconScale)
                        .foregroundStyle(isTileOverviewVisible ? Color.accentColor : toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .toolbarIconChrome(isActive: isTileOverviewVisible)
                        .tutorialAnchor("root.overviewButton")
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility(
                    DashboardMenuTitles.overviewToggle(isVisible: isTileOverviewVisible, isAutomation: isGraphMode),
                    isOn: isTileOverviewVisible
                )
                .disabled(!overviewEnabled)
                .opacity(overviewEnabled ? 1.0 : 0.35)

                DashboardViewModeSwitch(
                    isGraphMode: isGraphMode,
                    isEnabled: !mirrorSelected,
                    height: iconH + 12,
                    font: barFont,
                    onSelectCanvas: toggleGraphCanvas,
                    onSelectAutomation: toggleGraphCanvas
                )
                .tutorialAnchor("root.graphToggle")

                toolbarClusterDivider(height: iconH * 0.6)

                // Undo/Redo live in the toolbar on every platform: in full screen on a touch
                // screen the menu bar (Edit ▸ Undo) is hard to reach.
                Button {
                    onUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .imageScale(iconScale)
                        .foregroundStyle(toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .toolbarIconChrome(isActive: false)
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility("Undo", help: "Undo (⌘Z)")
                .disabled(!canUndo)
                .opacity(canUndo ? 1.0 : 0.35)

                Button {
                    onRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .imageScale(iconScale)
                        .foregroundStyle(toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .toolbarIconChrome(isActive: false)
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility("Redo", help: "Redo (⇧⌘Z)")
                .disabled(!canRedo)
                .opacity(canRedo ? 1.0 : 0.35)

            }
                #if os(iOS)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .pillHUDSurface(strokeOpacity: 0.08, disableBackgroundExtension: true)
                .frostedGlassSurface()
                #endif

                Spacer(minLength: 8)

                // MARK: - Middle cluster (tabs)
                Group {
                    if isGraphMode {
                    automationTabScopePill(
                        barFont: barFont,
                        tabHPad: tabHPad,
                        tabVPad: tabVPad,
                        toolbarForeground: toolbarForeground,
                        tabsStripHeight: tabsStripHeight
                    )
                    .tutorialAnchor("root.tabs")
                } else {
                    HStack(spacing: 10) {
                        HStack(spacing: 8) {
                            ScrollViewReader { tabsScrollProxy in
                            ZStack(alignment: .topLeading) {
                                ScrollView(.horizontal) {
                                    HStack(spacing: 8) {
                                    ForEach(Array(tabs.enumerated()), id: \.element.id) { idx, _ in
                                        let isMirror = (tabs[idx].lanMirrorShareId != nil)
                                        let isSelected = (idx == selectedTabIndex)
                                        let tabID = tabs[idx].id
                                        let isPillSelected = isSelected && selectedLANShareId == nil

                                        if renamingTabID == tabID {
                                            ZStack {
                                                TextField("Tab name", text: $renamingDraftName)
                                                    .focused($focusedRenameTabID, equals: tabID)
                                                    .textFieldStyle(.roundedBorder)
                                                    .font(barFont)
                                                    .frame(minWidth: 80, maxWidth: 160)
                                                    .onSubmit {
                                                        commitRename(at: idx, tabID: tabID)
                                                    }
                                                    #if os(macOS)
                                                    .onExitCommand {
                                                        // Escape cancels rename.
                                                        cancelRename()
                                                    }
                                                    #endif
                                            }
                                        } else {
                                            ZStack {
                                                Button {
                                                    guard renamingTabID == nil else { return }

                                                    let old = selectedTabIndex
                                                    lastSelectedTabIndex = old

                                                    focusedRenameTabID = nil
                                                    selectedLANShareId = nil
                                                    selectedLANDeviceName = nil

                                                    triggerSelectionPulse(from: old, to: idx)

                                                    withAnimation(selectionPillAnimation) {
                                                        selectedTabIndex = idx
                                                    }
                                                } label: {
                                                    ZStack {
                                                        if isPillSelected {
                                                            Capsule()
                                                                .fill(Color.white.opacity(0.10))
                                                                .liquidGlassSelectedSegment()
                                                                .matchedGeometryEffect(id: "tabSelectionPill", in: tabSelectionNamespace)
                                                                .scaleEffect(
                                                                    x: isSelectionPulsing ? 1.10 : 1.0,
                                                                    y: isSelectionPulsing ? 0.94 : 1.0,
                                                                    anchor: (selectionPulseDirection >= 0) ? .leading : .trailing
                                                                )
                                                                .animation(selectionPillAnimation, value: selectedTabID)
                                                                .animation(.spring(response: 0.26, dampingFraction: 0.78), value: isSelectionPulsing)
                                                                .allowsHitTesting(false)
                                                        }

                                                        // Keep the label height stable; render the close button as an overlay so it can't change intrinsic height.
                                                        let baseLabel = HStack(spacing: 8) {
                                                            HStack(spacing: 5) {
                                                                localTabSyncMirrorBadge(idx: idx, isSelected: isSelected, toolbarForeground: toolbarForeground)
                                                                Text(tabs[idx].name)
                                                                    .font(barFont)
                                                                    .foregroundStyle(toolbarForeground.opacity(isSelected ? 1.0 : 0.82))
                                                                    .lineLimit(1)
                                                                if isSelected && canvasSize.width > 0 {
                                                                    Text("\(Int(canvasSize.width))×\(Int(canvasSize.height))")
                                                                        .font(.system(size: 10, weight: .regular, design: .monospaced))
                                                                        .foregroundStyle(toolbarForeground.opacity(canvasSize != documentDefaultCanvasSize ? 0.65 : 0.38))
                                                                }
                                                            }
                                                            .padding(.trailing, ((!isMirror && localNonMirrorTabCount > 1) ? 18 : 0)) // reserve space for the close button so text never sits underneath it
                                                        }
                                                        .padding(.horizontal, tabHPad)
                                                        .padding(.vertical, tabVPad)
                                                        .frame(height: tabsStripHeight)

                                                        baseLabel
                                                        .overlay(alignment: .trailing) {
                                                            if !isMirror && localNonMirrorTabCount > 1 {
                                                                    #if os(macOS)
                                                                    let showClose = isSelected || (hoveringLocalTabID == tabID)
                                                                    #else
                                                                    let showClose = isSelected
                                                                    #endif

                                                                    Button {
                                                                        requestDeleteTab(at: idx)
                                                                    } label: {
                                                                        Image(systemName: "xmark")
                                                                            .font(.caption2.weight(.semibold))
                                                                            .opacity(showClose ? 0.70 : 0.0)
                                                                            .frame(width: tabCloseHitSize, height: tabCloseHitSize)
                                                                            .contentShape(Rectangle())
                                                                    }
                                                                    .buttonStyle(.plain)
                                                                    // Keep the glyph where the old 18 pt frame centred it.
                                                                    .padding(.trailing, max(2, tabHPad - 6) - (tabCloseHitSize - 18) / 2)
                                                                    .help("Delete Tab")
                                                                    .accessibilityLabel("Delete Tab")
                                                                    .allowsHitTesting(showClose)
                                                                }
                                                            }
                                                    }
                                                }
                                                .buttonStyle(.plain)
#if os(macOS)
                                                .onHover { hovering in
                                                    hoveringLocalTabID = hovering ? tabID : (hoveringLocalTabID == tabID ? nil : hoveringLocalTabID)
                                                }
#endif
                                                .allowsHitTesting(renamingTabID == nil)
                                            }
                                            .contentShape(Capsule())
                                            .background(
                                                GeometryReader { proxy in
                                                    Color.clear.preference(
                                                        key: LocalTabFramePreferenceKey.self,
                                                        value: [tabID: proxy.frame(in: .named("LocalTabsStrip"))]
                                                    )
                                                }
                                            )
                                            .contextMenu {
                                                // Disable menu entirely while renaming
                                                if renamingTabID == nil {
                                                    if !isMirror {
                                                        Button {
                                                            // Defer until after the context menu dismisses.
                                                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                                                let currentName = tabs.indices.contains(idx) ? tabs[idx].name : ""
                                                                beginRename(tabID: tabID, currentName: currentName)
                                                            }
                                                        } label: {
                                                            Label("Rename Tab…", systemImage: "pencil")
                                                        }
                                                        Button { duplicateTab(idx) } label: { Label("Duplicate Tab", systemImage: "square.on.square") }
                                                        Button {
                                                            openTabSettings(forTabAt: idx)
                                                        } label: {
                                                            Label("Tab Settings…", systemImage: "slider.horizontal.below.rectangle")
                                                        }
                                                        Button {
                                                            presentCanvasSizeForTab(idx)
                                                        } label: {
                                                            Label("Canvas Size…", systemImage: "aspectratio")
                                                        }
                                                        Divider()
                                                        if tabs.indices.contains(idx), tabs[idx].syncGroupID != nil {
                                                            // Lost its host, or still waits for a choice between two versions.
                                                            let isOrphanedSubscriber = !tabs[idx].syncIsOwner && lanService.uncomparedSyncGroupIDs.contains(tabs[idx].syncGroupID ?? "")
                                                            if isOrphanedSubscriber {
                                                                Button {
                                                                    reconnectSyncedTab(idx)
                                                                } label: {
                                                                    Label("Reconnect to Host", systemImage: "arrow.triangle.2.circlepath")
                                                                }
                                                            }
                                                            Button {
                                                                let isSubscriber = tabs.indices.contains(idx) && !tabs[idx].syncIsOwner
                                                                if isOrphanedSubscriber || !isSubscriber {
                                                                    stopSyncingTab(idx)
                                                                } else {
                                                                    requestDeleteTab(at: idx)
                                                                }
                                                            } label: {
                                                                Label(isOrphanedSubscriber ? "Keep as Local" : "Disconnect from Sync", systemImage: "link.badge.minus")
                                                            }
                                                        } else {
                                                            Button {
                                                                makeSyncedTab(idx)
                                                            } label: {
                                                                Label("Make Synced Tab", systemImage: "arrow.triangle.2.circlepath")
                                                            }
                                                        }
                                                        Divider()
                                                        Button(role: .destructive) { deleteTab(idx) } label: { Label("Delete Tab", systemImage: "trash") }
                                                    } else {
                                                        Text("LAN mirrored tab")
                                                        Divider()
                                                        Button(role: .destructive) { deleteTab(idx) } label: { Label("Delete Tab", systemImage: "trash") }
                                                    }
                                                }
                                            }
                                            .onDrag {
                                                guard renamingTabID == nil else { return NSItemProvider() }
                                                draggingLocalTabID = tabID
                                                return NSItemProvider(object: tabID.uuidString as NSString)
                                            }
                                            .onDrop(of: [UTType.text], delegate: LocalTabDropDelegate(
                                                targetID: tabID,
                                                onReorder: { dragged, target in
                                                    reorderLocalTabs(dragged, target)
                                                },
                                                draggingID: $draggingLocalTabID
                                            ))
                                        }
                                    }

                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .background(
                                        GeometryReader { proxy in
                                            Color.clear
                                                .preference(key: TabsScrollContentWidthKey.self, value: proxy.size.width)
                                                .preference(key: TabsScrollMinXKey.self, value: proxy.frame(in: .named("tabsScroll")).minX)
                                        }
                                    )
                                }
                                .coordinateSpace(.named("tabsScroll"))
                                // `axes:` defaults to `.vertical` -- must be explicit for a
                                // `ScrollView(.horizontal)`, or this hides nothing (the tab
                                // strip's scrollbar was visibly showing again after the
                                // `showsIndicators: false` -> `.scrollIndicators(.hidden)`
                                // conversion until this was added).
                                .scrollIndicators(.hidden, axes: .horizontal)
                                .background(
                                    GeometryReader { proxy in
                                        Color.clear
                                            .preference(key: TabsScrollContainerWidthKey.self, value: proxy.size.width)
                                    }
                                )
                                .modifier(ScrollGeometryObserver(
                                    contentWidth: $tabsScrollContentWidth,
                                    containerWidth: $tabsScrollContainerWidth,
                                    minX: $tabsScrollMinX
                                ))
                                .onPreferenceChange(LocalTabFramePreferenceKey.self) { localTabFrames = $0 }

                                let maxOffset = max(0, tabsScrollContentWidth - tabsScrollContainerWidth)
                                let offsetX = -tabsScrollMinX
                                let hasOverflow = maxOffset > 2
                                let showLeftFade = hasOverflow && offsetX > 2
                                let showRightFade = hasOverflow && offsetX < (maxOffset - 2)
                                if showLeftFade || showRightFade {
                                    let fadeWidth: CGFloat = 64
                                    let fadeColor = colorScheme == .dark
                                        ? Color.white.opacity(0.045)
                                        : Color.black.opacity(0.045)
                                    HStack(spacing: 0) {
                                        if showLeftFade {
                                            Rectangle()
                                                .fill(
                                                    LinearGradient(
                                                        colors: [fadeColor, Color.clear],
                                                        startPoint: .leading,
                                                        endPoint: .trailing
                                                    )
                                                )
                                                .frame(width: fadeWidth, height: tabsStripHeight)
                                        } else {
                                            Color.clear.frame(width: fadeWidth, height: tabsStripHeight)
                                        }
                                        Spacer()
                                        if showRightFade {
                                            Rectangle()
                                                .fill(
                                                    LinearGradient(
                                                        colors: [Color.clear, fadeColor],
                                                        startPoint: .leading,
                                                        endPoint: .trailing
                                                    )
                                                )
                                                .frame(width: fadeWidth, height: tabsStripHeight)
                                        } else {
                                            Color.clear.frame(width: fadeWidth, height: tabsStripHeight)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .allowsHitTesting(false)
                                    .zIndex(1)
                                }
                            }
                            .coordinateSpace(.named("LocalTabsStrip"))
                            // A plain mouse wheel doesn't scroll this horizontal strip, so
                            // keep the selected tab (including a just-added one) in view
                            // once the strip is wider than the window allows.
                            .onChange(of: selectedTabIndex) { _, newIndex in
                                guard tabs.indices.contains(newIndex) else { return }
                                let id = tabs[newIndex].id
                                withAnimation(selectionPillAnimation) {
                                    tabsScrollProxy.scrollTo(id)
                                }
                            }
                            }
                        }
                        .onPreferenceChange(TabsScrollContentWidthKey.self) { value in
                            if #available(iOS 17.0, macOS 14.0, *) {
                                return
                            }
                            tabsScrollContentWidth = value
                        }
                        .onPreferenceChange(TabsScrollContainerWidthKey.self) { value in
                            if #available(iOS 17.0, macOS 14.0, *) {
                                return
                            }
                            tabsScrollContainerWidth = value
                        }
                        .onPreferenceChange(TabsScrollMinXKey.self) { value in
                            if #available(iOS 17.0, macOS 14.0, *) {
                                return
                            }
                            tabsScrollMinX = value
                        }
                        // While renaming, avoid implicit animations that can look like flicker on glass materials.
                        .transaction { txn in
                            if isRenamingTab {
                                txn.disablesAnimations = true
                            }
                        }
                        .frame(height: tabsStripHeight)
                        .clipped()
                        .layoutPriority(1)

                        let hasSynced = !lanService.syncedRemoteManifests.isEmpty
                        let hasLAN = lanSharingEnabled && !lanRemoteTabsForUI.isEmpty
                        if hasSynced || hasLAN {
                            Rectangle()
                                .fill(toolbarForeground.opacity(0.25))
                                .frame(width: 1, height: tabsStripHeight * 0.65)
                                .allowsHitTesting(false)
                            if hasSynced {
                                syncedTabsMenuButton(
                                    lanService.syncedRemoteManifests,
                                    tabHPad: tabHPad,
                                    tabVPad: tabVPad,
                                    toolbarForeground: toolbarForeground,
                                    tabsStripHeight: tabsStripHeight
                                )
                            }
                            if hasLAN {
                                lanMirrorMenuButton(
                                    lanRemoteTabsForUI,
                                    tabHPad: tabHPad,
                                    tabVPad: tabVPad,
                                    toolbarForeground: toolbarForeground,
                                    tabsStripHeight: tabsStripHeight
                                )
                            }
                        }

                        Button {
                            addTab()
                        } label: {
                            Image(systemName: "plus.square.on.square")
                                .imageScale(iconScale)
                                .frame(width: iconW, height: iconH)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ToolbarIconButtonStyle())
                        .toolbarButtonAccessibility("New Tab", help: "New Tab (⌘T)")
                    }
                    // No `maxWidth: 720` cap here: it stopped the pill from growing
                    // past ~7 tabs even with window space to spare.
                    .frame(height: tabsStripHeight)
                    .tutorialAnchor("root.tabs")

                    saveStatusLabel
                        .animation(.easeInOut(duration: 0.2), value: saveState.isSaving)
                        .animation(.easeInOut(duration: 0.2), value: savedLabelVisible)
                }
                }

                Spacer(minLength: 8)

                // MARK: - Right cluster
                HStack(spacing: 8) {
                    ConnectionHealthPill(height: iconH + 12, font: barFont)
                    HeldActionsBadge(isLive: isLiveMode, height: iconH + 12, font: barFont) {
                        showingSettings = true
                    }
                    HoldAutomationsButton(size: iconH + 12, font: barFont)
                    LiveModePill(isLive: isLiveMode, height: iconH + 12, font: barFont) {
                        withAnimation(.easeInOut(duration: 0.25)) {
                            isLiveMode.toggle()
                        }
                    }
                    .tutorialAnchor("root.liveMode")

                    #if os(macOS)
                    // Tab Settings, Canvas Size, Rosters and Settings: occasional tasks, one menu.
                    // (On iPad these live in the leading ⋯ commands menu.)
                    moreMenuButton(
                        mirrorSelected: mirrorSelected,
                        iconScale: iconScale,
                        toolbarForeground: toolbarForeground,
                        iconW: iconW,
                        iconH: iconH
                    )
                    #endif

                    let inspectorEnabled = !isGraphMode && !mirrorSelected && canToggleInspector
                    Button {
                        toggleInspector()
                    } label: {
                        DashboardSymbolImage("sidebar.trailing")
                            .imageScale(iconScale)
                            .foregroundStyle((isInspectorVisible && !isGraphMode) ? Color.accentColor : toolbarForeground)
                            .frame(width: iconW, height: iconH)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                            .toolbarIconChrome(isActive: isInspectorVisible && !isGraphMode)
                            .tutorialAnchor("root.inspectorButton")
                    }
                    .buttonStyle(ToolbarIconButtonStyle())
                    .toolbarButtonAccessibility(
                        isInspectorVisible ? "Hide Inspector" : "Show Inspector",
                        help: isGraphMode ? "Inspector (Canvas view only)" : nil,
                        isOn: isInspectorVisible && !isGraphMode
                    )
                    .disabled(!inspectorEnabled)
                    .opacity(inspectorEnabled ? 1.0 : 0.35)
                }
                .layoutPriority(2)
            }
            .frame(minHeight: tabsStripHeight)
        #if os(iOS)
            .controlSize(.small)
            #endif
            .padding(.horizontal, toolbarHPad)
            .padding(.vertical, toolbarVPad)


            // Keyboard shortcuts (keep behavior the same)
            Button(action: { deleteSelectedTiles() }) { EmptyView() }
                .keyboardShortcut(.delete, modifiers: [])
                .buttonStyle(.plain)
                .opacity(0)
                .allowsHitTesting(false)

            Button(action: {}) { EmptyView() }
                .buttonStyle(.plain)
                .opacity(0)
                .allowsHitTesting(false)

            // (removed Spacer at the bottom for pill HUD)
        }

        #if os(macOS)
        ZStack(alignment: .top) {
            // Invisible hot zone at the very top edge to reveal the pill.
            Color.clear
                .frame(height: usesPillHUD ? hotZoneHeight : 0)
                .contentShape(Rectangle())
                .onHover { hovering in
                    guard usesPillHUD else { return }
                    guard renamingTabID == nil else { return }
                    if hovering {
                        hideTask?.cancel()
                        hideTask = nil
                        showPillHUD()
                    }
                }
                .onTapGesture {
                    guard usesPillHUD else { return }
                    guard renamingTabID == nil else { return }
                    hideTask?.cancel()
                    hideTask = nil
                    showPillHUD()
                    
                    guard autoHideEnabled else { return }
                    scheduleAutoHidePillHUD(after: max(4.0, autoHideDelay))
                }
                .gesture(
                    DragGesture(minimumDistance: 5)
                        .onChanged { value in
                            guard usesPillHUD else { return }
                            guard renamingTabID == nil else { return }
                            // Only treat downward drags as “reveal”.
                            if value.translation.height > 6 {
                                hideTask?.cancel()
                                hideTask = nil
                                showPillHUD()
                            }
                        }
                        .onEnded { value in
                            guard usesPillHUD else { return }
                            guard renamingTabID == nil else { return }
                            guard autoHideEnabled else { return }
                            
                            if value.translation.height > 6 {
                                scheduleAutoHidePillHUD(after: max(4.0, autoHideDelay))
                            }
                        }
                )

            if !usesPillHUD || isPillVisible {
                toolbarContent
                    .tutorialAnchor("root.toolbar")
                    // While renaming, avoid implicit animations that can look like flicker on glass materials.
                    .transaction { txn in
                        if isRenamingTab {
                            txn.disablesAnimations = true
                        }
                    }
                    // Avoid material flash when selection chip appears/disappears.
                    .animation(nil, value: selectedTileIDs.count)
                    .padding(.horizontal, toolbarHPad)
                    .padding(.vertical, max(4, toolbarVPad - 2))
                    .pillHUDSurface(strokeOpacity: 0.10, disableBackgroundExtension: isRenamingTab)
                    .frostedGlassSurface()
                    .accessibilityIdentifier("DashboardTopToolbarPillHUD")
                    .reportsDashboardMainToolbarFrame()
                    .padding(.top, 10)
                    .padding(.horizontal, 18)
                    // Was `.frame(maxWidth: 900)`: a hard cap that left the tab
                    // strip's ScrollView ~266pt, clipping the last tab with only
                    // three tabs even in a wide window. Grow to fit the tabs,
                    // bounded by the window (past that, the strip scrolls).
                    .modifier(DashboardToolbarPillWidthLayout.Modifier(minWidth: 900))
                    .onHover { hovering in
                        guard usesPillHUD else { return }
                        guard renamingTabID == nil else { return }

                        isHoveringPill = hovering

                        if hovering {
                            hideTask?.cancel()
                            hideTask = nil
                            showPillHUD()
                        } else {
                            guard !isFlipHoldActive else { return }
                            guard autoHideEnabled else { return }

                            scheduleAutoHidePillHUD(after: autoHideDelay)
                        }
                    }
                    .transition(pillTransition)
            }
        }
        .onAppear {
            guard usesPillHUD else { return }
            guard renamingTabID == nil else { return }

            // Show on launch so users discover there is a menu.
            isPillVisible = true

            // Optionally auto-hide after a short delay (unless hovering).
            guard autoHideEnabled else { return }
            scheduleAutoHidePillHUD(after: max(0.8, autoHideDelay))
        }
        .onChange(of: autoHideEnabled, initial: false) { _, enabled in
            guard usesPillHUD else { return }
            if !enabled {
                hideTask?.cancel()
                hideTask = nil
                showPillHUD()
                return
            }

            guard renamingTabID == nil else { return }

            // Toggling the command from the macOS menu bar can bypass the pill's hover-exit callback,
            // leaving stale hover state that would otherwise block every auto-hide path.
            isHoveringPill = false
            scheduleAutoHidePillHUD(after: max(0.8, autoHideDelay))
        }
        .onChange(of: isGraphMode, initial: false) { _, enabled in
            if usesPillHUD {
                beginFlipHold()
            }
            if !enabled {
                showAutomationScopePopover = false
            }
        }
        .onChange(of: saveState.isSaving) { _, saving in
            if saving {
                lastSavedAtWhenSaveBegan = saveState.lastSavedAt
                return
            }
            if saveState.lastSavedAt != nil, saveState.lastSavedAt != lastSavedAtWhenSaveBegan {
                savedLabelVisible = true
                savedHideTask?.cancel()
                savedHideTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(2.0))
                    guard !Task.isCancelled else { return }
                    withAnimation { savedLabelVisible = false }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Relay.GraphSendAllAvailability"))) { note in
            if let available = note.object as? Bool {
                // Avoid disturbing inline tab rename focus/caret with frequent external publishes.
                guard !isRenamingTab else { return }
                canSendAllToConsoles = available
            }
        }
        .onChange(of: lanSharingEnabled, initial: false) { _, enabled in
            guard !enabled else { return }

            // Drop any stale LAN UI immediately when sharing is turned off.
            lanService.clearDiscoveredState()

            // If we were mirroring a LAN tab, clear selection so the UI reflects disabled state.
            if selectedLANShareId != nil {
                clearLANMirrorSelection()
            }
        }
        .confirmationDialog(
            {
                let isSubscriber = pendingDeleteLocalTabIndex.map { idx in
                    tabs.indices.contains(idx) && tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
                } ?? false
                return isSubscriber ? "Disconnect from sync?" : "Delete this tab?"
            }(),
            isPresented: $showDeleteTabConfirm,
            titleVisibility: .visible
        ) {
            let isSubscriber = pendingDeleteLocalTabIndex.map { idx in
                tabs.indices.contains(idx) && tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
            } ?? false
            if isSubscriber {
                Button("Keep as Local") {
                    if let idx = pendingDeleteLocalTabIndex { stopSyncingTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
                Button("Remove Tab", role: .destructive) {
                    if let idx = pendingDeleteLocalTabIndex { deleteTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
            } else {
                Button("Delete Tab", role: .destructive) {
                    if let idx = pendingDeleteLocalTabIndex { deleteTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteLocalTabIndex = nil
            }
        } message: {
            if let idx = pendingDeleteLocalTabIndex, tabs.indices.contains(idx) {
                let isSubscriber = tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
                if isSubscriber {
                    Text("You’ll stop receiving updates from ‘\(tabs[idx].name)’. Keep a local copy or remove it.")
                } else {
                    Text("‘\(tabs[idx].name)’ and its tiles will be removed. You can undo this.")
                }
            }
        }
        .onDisappear {
            cancelAllScheduledToolbarTasks()
        }
        .background(menuCommandReceivers)
        #else
        // iOS/iPadOS:
        ZStack {
            Color.clear
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if isPad {
                ZStack(alignment: .top) {
                    // Hot zone (tiny, top edge only): tap OR one-finger swipe-down to reveal the toolbar.
                    ZStack {
                        Color.clear

                        OneFingerTopEdgePanCapture(
                            onBegan: {
                                // Reveal immediately when the swipe begins.
                                showIPadToolbar()
                            },
                            onEnded: { translation in
                                // Only treat downward drags as “reveal”.
                                // (Upward swipes do nothing.)
                                if translation.y > 6 {
                                    showIPadToolbar()
                                    // Keep it visible for ~4s, then auto-hide again (if enabled).
                                    scheduleIPadAutoHideIfNeeded(delay: 4.0)
                                } else {
                                    // If it was already visible, keep normal behavior.
                                    scheduleIPadAutoHideIfNeeded(delay: 2.0)
                                }
                            }
                        )
                    }
                    .frame(height: (iPadAutoHideToolbarEnabled && !isTutorialPresented) ? 50 : 0)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        showIPadToolbar()
                        scheduleIPadAutoHideIfNeeded(delay: 4.0)
                    }

                    if isTutorialPresented || !iPadAutoHideToolbarEnabled || isIPadToolbarVisible {
                        iPadFloatingToolbarOverlay(
                            density: DashboardIPadToolbarDensity.forAvailableWidth(iPadToolbarAvailableWidth),
                            mirrorSelected: mirrorSelected,
                            lanRemoteTabsForUI: lanRemoteTabsForUI,
                            localNonMirrorTabCount: localNonMirrorTabCount,
                            iconScale: iconScale,
                            barFont: barFont,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            iconW: iconW,
                            iconH: iconH,
                            tabsStripHeight: tabsStripHeight
                        )
                        .reportsDashboardMainToolbarFrame()
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                        .onAppear {
                            isIPadToolbarVisible = true
                            scheduleIPadAutoHideIfNeeded(delay: 4.0)
                        }
                    }
                }
                // The hot zone fills the width, so this is the space the bar has,
                // even when its content would overflow.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                    iPadToolbarAvailableWidth = width
                }
            } else {
                toolbarContent
                    .tutorialAnchor("root.toolbar")
                    .overlay(alignment: .topLeading) {
                        Text("toolbar debug")
                            .font(.caption2)
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.black.opacity(0.4))
                            .clipShape(Capsule())
                            .offset(y: -18)
                    }
                    .padding(.top, 8)
                    .padding(.horizontal, 12)
                    .frame(maxWidth: 920)
                    .pillHUDSurface(strokeOpacity: 0.08)
                    .frostedGlassSurface()
                    .shadow(radius: 8)
                    .reportsDashboardMainToolbarFrame()
                    .padding(.bottom, 8)
            }
        }
        .onChange(of: selectedTabIndex, initial: false) { oldValue, newValue in
            let clampedOld = min(max(oldValue, 0), max(0, tabs.count - 1))
            let clampedNew = min(max(newValue, 0), max(0, tabs.count - 1))

            if clampedOld != clampedNew {
                lastSelectedTabIndex = clampedOld
                triggerSelectionPulse(from: clampedOld, to: clampedNew)
            }
        }
        .onChange(of: isTutorialPresented, initial: false) { _, isPresented in
            if isPresented {
                iPadHideTask?.cancel()
                showIPadToolbar()
            } else {
                scheduleIPadAutoHideIfNeeded(delay: 2.0)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Relay.GraphSendAllAvailability"))) { note in
            if let available = note.object as? Bool {
                canSendAllToConsoles = available
            }
        }
        .onChange(of: lanSharingEnabled, initial: false) { _, enabled in
            guard !enabled else { return }

            // Drop any stale LAN UI immediately when sharing is turned off.
            lanService.clearDiscoveredState()

            // If we were mirroring a LAN tab, clear selection so the UI reflects disabled state.
            if selectedLANShareId != nil {
                clearLANMirrorSelection()
            }
        }
        .confirmationDialog(
            {
                let isSubscriber = pendingDeleteLocalTabIndex.map { idx in
                    tabs.indices.contains(idx) && tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
                } ?? false
                return isSubscriber ? "Disconnect from sync?" : "Delete this tab?"
            }(),
            isPresented: $showDeleteTabConfirm,
            titleVisibility: .visible
        ) {
            let isSubscriber = pendingDeleteLocalTabIndex.map { idx in
                tabs.indices.contains(idx) && tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
            } ?? false
            if isSubscriber {
                Button("Keep as Local") {
                    if let idx = pendingDeleteLocalTabIndex { stopSyncingTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
                Button("Remove Tab", role: .destructive) {
                    if let idx = pendingDeleteLocalTabIndex { deleteTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
            } else {
                Button("Delete Tab", role: .destructive) {
                    if let idx = pendingDeleteLocalTabIndex { deleteTab(idx) }
                    pendingDeleteLocalTabIndex = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteLocalTabIndex = nil
            }
        } message: {
            if let idx = pendingDeleteLocalTabIndex, tabs.indices.contains(idx) {
                let isSubscriber = tabs[idx].syncGroupID != nil && !tabs[idx].syncIsOwner
                if isSubscriber {
                    Text("You’ll stop receiving updates from ‘\(tabs[idx].name)’. Keep a local copy or remove it.")
                } else {
                    Text("‘\(tabs[idx].name)’ and its tiles will be removed. You can undo this.")
                }
            }
        }
        .onDisappear {
            cancelAllScheduledToolbarTasks()
        }
        .background(menuCommandReceivers)
        #endif
    }
    #if os(iOS)
    @ViewBuilder
    private func iPadFloatingToolbarOverlay(
        density: DashboardIPadToolbarDensity,
        mirrorSelected: Bool,
        lanRemoteTabsForUI: [LANSharedTabManifest],
        localNonMirrorTabCount: Int,
        iconScale: Image.Scale,
        barFont: Font,
        tabHPad: CGFloat,
        tabVPad: CGFloat,
        toolbarForeground: Color,
        iconW: CGFloat,
        iconH: CGFloat,
        tabsStripHeight: CGFloat
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {

            // Leading cluster (no background)
            HStack(spacing: 8) {
                commandsMenu()

                // The command palette without a hardware keyboard (⌘K). Posted directly, not
                // after a menu closes, so a field being typed in keeps focus and a variable
                // picked in the palette goes into it. In a tight bar it gives way: the More
                // menu lists Command Palette first.
                if density.showsCommandPaletteButton {
                    Button {
                        NotificationCenter.default.post(name: .dashboardShowCommandPaletteRequested, object: nil)
                    } label: {
                        DashboardSymbolImage("magnifyingglass")
                            .imageScale(iconScale)
                            .foregroundStyle(toolbarForeground)
                            .frame(width: iconW, height: iconH)
                            .toolbarIconChrome(isActive: false)
                    }
                    .buttonStyle(ToolbarIconButtonStyle())
                    .toolbarButtonAccessibility("Command Palette", help: "Search commands, tabs, tiles and variables (⌘K)")
                }

                // Every slot stays put in both views (disabled where it doesn't apply).
                let overviewEnabled = canToggleOverview
                Button {
                    toggleTileOverview()
                } label: {
                    DashboardSymbolImage("sidebar.leading")
                        .imageScale(iconScale)
                        .foregroundStyle(isTileOverviewVisible ? Color.accentColor : toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .toolbarIconChrome(isActive: isTileOverviewVisible)
                        .tutorialAnchor("root.overviewButton")
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility(
                    DashboardMenuTitles.overviewToggle(isVisible: isTileOverviewVisible, isAutomation: isGraphMode),
                    isOn: isTileOverviewVisible
                )
                .disabled(!overviewEnabled)
                .opacity(overviewEnabled ? 1.0 : 0.35)

                DashboardViewModeSwitch(
                    isGraphMode: isGraphMode,
                    isEnabled: !mirrorSelected,
                    height: iconH,
                    font: barFont,
                    showsIcons: density.showsViewSwitchIcons,
                    onSelectCanvas: toggleGraphCanvas,
                    onSelectAutomation: toggleGraphCanvas
                )
                .tutorialAnchor("root.graphToggle")

                toolbarClusterDivider(height: iconH * 0.6)

                Button {
                    onUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .imageScale(iconScale)
                        .foregroundStyle(toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .toolbarIconChrome(isActive: false)
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility("Undo")
                .disabled(!canUndo)
                .opacity(canUndo ? 1.0 : 0.35)

                Button {
                    onRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .imageScale(iconScale)
                        .foregroundStyle(toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .toolbarIconChrome(isActive: false)
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility("Redo")
                .disabled(!canRedo)
                .opacity(canRedo ? 1.0 : 0.35)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .pillHUDSurface(strokeOpacity: 0.10, disableBackgroundExtension: true)
            .frostedGlassSurface()
            // The side clusters keep their size; the centre pill absorbs a narrow bar.
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 6)

            // Center cluster (tabs) in a capsule
            Group {
                if isGraphMode {
                    automationTabScopePill(
                        barFont: barFont,
                        tabHPad: tabHPad,
                        tabVPad: tabVPad,
                        toolbarForeground: toolbarForeground,
                        tabsStripHeight: tabsStripHeight,
                        truncatesTabName: true
                    )
                } else {
                    HStack(spacing: 8) {
                        ZStack {
                            ScrollView(.horizontal) {
                                HStack(spacing: 8) {
                                    ForEach(Array(tabs.enumerated()), id: \.element.id) { idx, _ in
                                        let isMirror = (tabs[idx].lanMirrorShareId != nil)
                                        let isSelected = (idx == selectedTabIndex)
                                        let tabID = tabs[idx].id
                                        let isPillSelected = (tabID == selectedTabID)

                                        Button {
                                            let old = selectedTabIndex
                                            lastSelectedTabIndex = old

                                            selectedLANShareId = nil
                                            selectedLANDeviceName = nil

                                            triggerSelectionPulse(from: old, to: idx)

                                            withAnimation(DashboardTabSelectionAnimation.standard) {
                                                selectedTabIndex = idx
                                            }
                                        } label: {
                                            // --- BEGIN PATCHED LABEL CONTENT ---
                                            ZStack {
                                                if isPillSelected && selectedLANShareId == nil {
                                                            Capsule()
                                                                .fill(Color.white.opacity(0.10))
                                                                .liquidGlassSelectedSegment()
                                                                .matchedGeometryEffect(id: "tabSelectionPill", in: tabSelectionNamespace)
                                                                .animation(selectionPillAnimation, value: selectedTabID)
                                                        .allowsHitTesting(false)
                                                }

                                                // Keep the label height stable; render the close button as an overlay so it can't change intrinsic height.
                                                let baseLabel = HStack(spacing: 8) {
                                                    HStack(spacing: 5) {
                                                        localTabSyncMirrorBadge(idx: idx, isSelected: isSelected, toolbarForeground: toolbarForeground)
                                                        Text(tabs[idx].name)
                                                            .font(barFont)
                                                            .foregroundStyle(toolbarForeground.opacity(isSelected ? 1.0 : 0.82))
                                                            .lineLimit(1)
                                                    }
                                                    .padding(.trailing, ((!isMirror && localNonMirrorTabCount > 1) ? 18 : 0)) // reserve space for the close button so text never sits underneath it
                                                }
                                                .padding(.horizontal, tabHPad)
                                                .padding(.vertical, tabVPad)
                                                .frame(height: tabsStripHeight)

                                                baseLabel
                                                    .overlay(alignment: .trailing) {
                                                        if !isMirror && localNonMirrorTabCount > 1 {
                                                            let showClose = isSelected

                                                            Button {
                                                                requestDeleteTab(at: idx)
                                                            } label: {
                                                                Image(systemName: "xmark")
                                                                    .font(.caption2.weight(.semibold))
                                                                    .opacity(showClose ? 0.70 : 0.0)
                                                                    .frame(width: tabCloseHitSize, height: tabCloseHitSize)
                                                                    .contentShape(Rectangle())
                                                            }
                                                            .buttonStyle(.plain)
                                                            // Keep the glyph where the old 18 pt frame centred it.
                                                            .padding(.trailing, max(2, tabHPad - 6) - (tabCloseHitSize - 18) / 2)
                                                            .accessibilityLabel("Delete Tab")
                                                            .allowsHitTesting(showClose)
                                                        }
                                                    }
                                            }
                                            // --- END PATCHED LABEL CONTENT ---
                                        }
                                        .buttonStyle(.plain)
                                        .contentShape(Capsule())
                                        .contextMenu {
                                            if !isMirror {
                                                // No Rename here: the iPad tab strip has no inline rename field.
                                                Button { duplicateTab(idx) } label: { Label("Duplicate Tab", systemImage: "square.on.square") }
                                                Button {
                                                    openTabSettings(forTabAt: idx)
                                                } label: {
                                                    Label("Tab Settings…", systemImage: "slider.horizontal.below.rectangle")
                                                }
                                                Button {
                                                    presentCanvasSizeForTab(idx)
                                                } label: {
                                                    Label("Canvas Size…", systemImage: "aspectratio")
                                                }
                                                Divider()
                                                if tabs.indices.contains(idx), tabs[idx].syncGroupID != nil {
                                                    Button {
                                                        if tabs[idx].syncIsOwner {
                                                            stopSyncingTab(idx)
                                                        } else {
                                                            requestDeleteTab(at: idx)
                                                        }
                                                    } label: {
                                                        Label("Stop Syncing", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                                                    }
                                                } else {
                                                    Button {
                                                        makeSyncedTab(idx)
                                                    } label: {
                                                        Label("Make Synced Tab", systemImage: "arrow.triangle.2.circlepath")
                                                    }
                                                }
                                                Divider()
                                                Button(role: .destructive) { deleteTab(idx) } label: { Label("Delete Tab", systemImage: "trash") }
                                            } else {
                                                Text("LAN mirrored tab")
                                                Divider()
                                                Button(role: .destructive) { deleteTab(idx) } label: { Label("Delete Tab", systemImage: "trash") }
                                            }
                                        }
                                    }

                                }
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(height: tabsStripHeight)
                                .padding(.horizontal, 2)
                            }
                            // See the matching comment on the other tab-strip ScrollView above:
                            // `axes:` defaults to `.vertical`, so it must be explicit here too.
                            .scrollIndicators(.hidden, axes: .horizontal)
                        }
                        .frame(maxWidth: 720 - iconW - 8)
                        .frame(height: tabsStripHeight)
                        .clipped()

                        Button { addTab() } label: {
                            Image(systemName: "plus.square.on.square")
                                .imageScale(iconScale)
                                .frame(width: iconW, height: iconH)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(ToolbarIconButtonStyle())
                        .toolbarButtonAccessibility("New Tab", help: "New Tab (⌘T)")
                    }
                    .frame(maxWidth: 720)
                    .frame(height: tabsStripHeight)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .pillHUDSurface(strokeOpacity: 0.10, disableBackgroundExtension: true)
            .tutorialAnchor("root.tabs")

            let hasSynced = !lanService.syncedRemoteManifests.isEmpty
            let hasLAN = lanSharingEnabled && !lanRemoteTabsForUI.isEmpty
            if hasSynced || hasLAN {
                HStack(spacing: 4) {
                    if hasSynced {
                        syncedTabsMenuButton(
                            lanService.syncedRemoteManifests,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                    if hasLAN {
                        lanMirrorMenuButton(
                            lanRemoteTabsForUI,
                            tabHPad: tabHPad,
                            tabVPad: tabVPad,
                            toolbarForeground: toolbarForeground,
                            tabsStripHeight: tabsStripHeight
                        )
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 8)
                .pillHUDSurface(strokeOpacity: 0.10, disableBackgroundExtension: true)
            }

            Spacer(minLength: 6)

            // Trailing cluster in a capsule
            HStack(spacing: 8) {
                ConnectionHealthPill(height: iconH, font: barFont)
                HeldActionsBadge(isLive: isLiveMode, height: iconH, font: barFont) {
                    showingSettings = true
                }
                if density.showsHoldButton {
                    HoldAutomationsButton(size: iconH, font: barFont)
                }
                LiveModePill(isLive: isLiveMode, height: iconH, font: barFont) {
                    withAnimation(.easeInOut(duration: 0.25)) {
                        isLiveMode.toggle()
                    }
                }
                .tutorialAnchor("root.liveMode")

                if isGraphMode && canSendAllToConsoles && !mirrorSelected {
                    Button {
                        sendAllToConsoles()
                    } label: {
                        Image(systemName: "paperplane")
                            .imageScale(iconScale)
                            .foregroundStyle(toolbarForeground)
                            .frame(width: iconW, height: iconH)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                            .toolbarIconChrome(isActive: false)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send All to Consoles")
                    .help("Send All to Consoles")
                }

                let inspectorEnabled = !isGraphMode && !mirrorSelected && canToggleInspector
                Button {
                    toggleInspector()
                } label: {
                    DashboardSymbolImage("sidebar.trailing")
                        .imageScale(iconScale)
                        .foregroundStyle((isInspectorVisible && !isGraphMode) ? Color.accentColor : toolbarForeground)
                        .frame(width: iconW, height: iconH)
                        .toolbarIconChrome(isActive: isInspectorVisible && !isGraphMode)
                }
                .buttonStyle(ToolbarIconButtonStyle())
                .toolbarButtonAccessibility(
                    isInspectorVisible ? "Hide Inspector" : "Show Inspector",
                    isOn: isInspectorVisible && !isGraphMode
                )
                .disabled(!inspectorEnabled)
                .opacity(inspectorEnabled ? 1.0 : 0.35)
                .tutorialAnchor("root.inspectorButton")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .pillHUDSurface(strokeOpacity: 0.10, disableBackgroundExtension: true)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 8)
    }
    #endif

    @ViewBuilder
    private var saveStatusLabel: some View {
        if saveState.isSaving {
            Label("Saving…", systemImage: "arrow.triangle.2.circlepath")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
        } else if savedLabelVisible {
            Label("Saved", systemImage: "checkmark")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .transition(.opacity)
        }
    }
}


// MARK: - Liquid Glass (iOS 26+/macOS 26+) compatibility

private extension View {
    /// Applies the new Liquid Glass surface styling on iOS 26+/macOS 26+.
    /// Falls back to the existing ultraThinMaterial capsule styling on older OS versions.
    @ViewBuilder
    func pillHUDSurface(strokeOpacity: Double = 0.10, disableBackgroundExtension: Bool = false) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            #if os(macOS)
            // macOS: keep a stable material; avoid glass + background extension to prevent flashing.
            self
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(.regularMaterial)
                        .opacity(0.85)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
            #else
            self
                // More “Apple pill” geometry
                .glassEffect(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(.regularMaterial)
                        .opacity(1.0)
                )
                // Brightening wash to increase perceived blur contrast on dark canvases
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.white.opacity(0.26))
                        .allowsHitTesting(false)
                )
                // Rim highlight (top glow → bottom fade)
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.44),
                                    Color.white.opacity(0.22),
                                    Color.white.opacity(0.08)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                )
                // Outer edge definition
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.black.opacity(0.03), lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .liquidGlassBackgroundExtensionIfAvailable(disable: disableBackgroundExtension)
            #endif
        } else {
            // your existing pre-26 branch unchanged
            self
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.12))
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.black.opacity(0.04), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        }
    }

    @ViewBuilder
    func frostedGlassSurface() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            self
                .background(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(.regularMaterial)
                        .opacity(0.70)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                )
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.6)
                )
        }
    }
    @ViewBuilder
    func liquidGlassSelectedSegment() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            #if os(macOS)
            self
                .background(Capsule().fill(.regularMaterial).opacity(0.85))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.6))
            #else
            self
                .background(Capsule().fill(.regularMaterial))
                .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                .overlay(Capsule().stroke(Color.black.opacity(0.08), lineWidth: 1))
                .glassEffect(in: Capsule())
            #endif
        } else {
            self
        }
    }

    /// Applies the new background extension effect on 26+ (macOS only).
    /// This duplicates the view into mirrored copies around its edges to extend the background visually.
    @ViewBuilder
    func liquidGlassBackgroundExtensionIfAvailable(disable: Bool = false) -> some View {
        #if os(macOS)
        if #available(macOS 26.0, *) {
            // Only macOS gets the background extension; on iOS/iPadOS this can look like a reflection.
            if disable {
                self
            } else {
                self.backgroundExtensionEffect()
            }
        } else {
            self
        }
        #else
        // iOS/iPadOS: avoid the background extension effect (it can produce a mirrored “reflection” band).
        self
        #endif
    }
}

// MARK: - Small helpers

private struct LiquidGlassHandleIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            content
                .glassEffect(in: Capsule())
                .liquidGlassBackgroundExtensionIfAvailable()
        } else {
            content
        }
    }
}

// MARK: - Toolbar Icon Chrome Modifier

private struct TabsScrollContentWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

/// Sizes the macOS toolbar pill: at least `minWidth`, wider when its content
/// (mostly the tab strip) ideally needs more, and never wider than offered.
/// The ideal width doesn't depend on the offered width, so there's no
/// measure-then-resize feedback loop.
struct DashboardToolbarPillWidthLayout: Layout {
    var minWidth: CGFloat

    struct Modifier: ViewModifier {
        var minWidth: CGFloat

        func body(content: Content) -> some View {
            DashboardToolbarPillWidthLayout(minWidth: minWidth) { content }
        }
    }

    static func resolvedWidth(available: CGFloat?, idealContentWidth: CGFloat, minWidth: CGFloat) -> CGFloat {
        let wanted = max(minWidth, idealContentWidth)
        guard let available else { return wanted }
        return min(available, wanted)
    }

    private func proposal(for proposal: ProposedViewSize, subview: LayoutSubview) -> ProposedViewSize {
        let ideal = subview.sizeThatFits(.unspecified).width
        let width = Self.resolvedWidth(available: proposal.width, idealContentWidth: ideal, minWidth: minWidth)
        return ProposedViewSize(width: width, height: proposal.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let childProposal = self.proposal(for: proposal, subview: subview)
        let size = subview.sizeThatFits(childProposal)
        return CGSize(width: childProposal.width ?? size.width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        let childProposal = self.proposal(for: proposal, subview: subview)
        subview.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: childProposal)
    }
}

private struct ScrollGeometryObserver: ViewModifier {
    @Binding var contentWidth: CGFloat
    @Binding var containerWidth: CGFloat
    @Binding var minX: CGFloat

    func body(content: Content) -> some View {
        if #available(iOS 17.0, macOS 14.0, *) {
            content.onScrollGeometryChange(for: ScrollGeometry.self, of: { $0 }) { _, newValue in
                contentWidth = newValue.contentSize.width
                containerWidth = newValue.containerSize.width
                minX = -newValue.contentOffset.x
            }
        } else {
            content
        }
    }
}

private struct TabsScrollContainerWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct TabsScrollMinXKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

private struct ToolbarIconChrome: ViewModifier {
    var isActive: Bool
    #if os(macOS)
    @State private var isHovering = false
    #endif

    /// "On" is shown by a filled disc and a heavier ring, not by tint alone.
    @ViewBuilder
    private var activeIndicator: some View {
        if isActive {
            Circle()
                .fill(Color.accentColor.opacity(0.22))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1.5))
                .allowsHitTesting(false)
        }
    }

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            #if os(macOS)
            content
                .background(
                    ZStack {
                        Circle()
                            .fill(.regularMaterial)
                            // Hover brightens the disc (pressed feedback comes from ToolbarIconButtonStyle).
                            .opacity(isHovering ? 1.0 : 0.85)
                        activeIndicator
                    }
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(isHovering ? 0.30 : (isActive ? 0.18 : 0.12)), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
                .onHover { isHovering = $0 }
            #else
            content
                .background(
                    ZStack {
                        Circle()
                            .fill(.ultraThinMaterial)
                        activeIndicator
                    }
                )
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isActive ? 0.26 : 0.18),
                                    Color.white.opacity(isActive ? 0.16 : 0.10),
                                    Color.white.opacity(isActive ? 0.06 : 0.04)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                        .allowsHitTesting(false)
                )
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(0.10), lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .glassEffect(in: Circle())
                .liquidGlassBackgroundExtensionIfAvailable()
            #endif
        } else {
            content
                .background(
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(isActive ? 0.12 : 0.08))
                        activeIndicator
                    }
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(isActive ? 0.16 : 0.10), lineWidth: 1)
                        .allowsHitTesting(false)
                )
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(0.10), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        }
    }
}

private extension View {
    func toolbarIconChrome(isActive: Bool = false) -> some View {
        self.modifier(ToolbarIconChrome(isActive: isActive))
    }

    /// VoiceOver label, hover help (with the shortcut where one exists) and, for toggles,
    /// the Selected trait so on/off isn't conveyed by colour alone.
    func toolbarButtonAccessibility(_ label: String, help: String? = nil, isOn: Bool? = nil) -> some View {
        self
            .accessibilityLabel(label)
            .help(help ?? label)
            .accessibilityAddTraits(isOn == true ? .isSelected : [])
    }
}

/// Plain-looking toolbar button with visible pressed feedback (dim, plus a slight shrink
/// unless Reduce Motion is on).
private struct ToolbarIconButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1.0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .animation(.spring(duration: 0.3, bounce: 0), value: configuration.isPressed)
    }
}



// MARK: - macOS pill popover buttons (Button+popover instead of Menu, which is unreliable in nested pill HUD)

#if os(macOS)
private struct SyncedTabsMacOSPill: View {
    let manifests: [SyncedTabManifest]
    let tabHPad: CGFloat
    let tabVPad: CGFloat
    let toolbarForeground: Color
    let tabsStripHeight: CGFloat
    let onJoin: (SyncedTabManifest) -> Void

    @State private var isPresented = false

    var body: some View {
        let byDevice = Dictionary(grouping: manifests, by: \.deviceName)
        let deviceNames = byDevice.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }

        Button { isPresented.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: SyncMirrorPresentation.syncIconName(isSubscriber: false))
                    .imageScale(.small)
                Text("Sync")
                    .font(.caption.weight(.semibold))
                    .fixedSize()
            }
                .foregroundStyle(SyncMirrorPresentation.syncColor)
                .padding(.horizontal, tabHPad)
                .padding(.vertical, tabVPad)
                .frame(height: tabsStripHeight)
                .background { Capsule().strokeBorder(SyncMirrorPresentation.syncColor.opacity(0.45), lineWidth: 1) }
                .contentShape(Capsule())
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(deviceNames, id: \.self) { deviceName in
                    let deviceManifests = (byDevice[deviceName] ?? []).sorted {
                        $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                    }
                    Text(deviceName)
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                    ForEach(deviceManifests) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            onJoin(manifest)
                            isPresented = false
                        } label: {
                            Label("Join \"\(title)\"", systemImage: "arrow.triangle.2.circlepath")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(.bottom, 8)
            .frame(minWidth: 200)
        }
    }
}

private struct LANMirrorMacOSPill: View {
    let manifests: [LANSharedTabManifest]
    let tabHPad: CGFloat
    let tabVPad: CGFloat
    let toolbarForeground: Color
    let tabsStripHeight: CGFloat
    let selectedLANShareId: String?
    let onSelect: (LANSharedTabManifest) -> Void
    let onClearSelection: () -> Void
    let onImport: (LANSharedTabManifest) -> Void

    @State private var isPresented = false

    var body: some View {
        let byDevice = Dictionary(grouping: manifests, by: \.deviceName)
        let deviceNames = byDevice.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        let isAnySelected = manifests.contains(where: { $0.shareId == selectedLANShareId })

        Button { isPresented.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: SyncMirrorPresentation.mirrorIconName)
                    .imageScale(.small)
                Text("Mirror")
                    .font(.caption.weight(.semibold))
                    .fixedSize()
            }
                .foregroundStyle(isAnySelected ? SyncMirrorPresentation.mirrorColor : SyncMirrorPresentation.mirrorColor.opacity(0.75))
                .padding(.horizontal, tabHPad)
                .padding(.vertical, tabVPad)
                .frame(height: tabsStripHeight)
                .background { Capsule().strokeBorder(SyncMirrorPresentation.mirrorColor.opacity(0.45), lineWidth: 1) }
                .contentShape(Capsule())
                .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                if isAnySelected {
                    Button(role: .destructive) {
                        onClearSelection()
                        isPresented = false
                    } label: {
                        Label("Stop Mirroring", systemImage: "xmark.circle")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    Divider().padding(.horizontal, 12)
                }
                ForEach(deviceNames, id: \.self) { deviceName in
                    let deviceManifests = (byDevice[deviceName] ?? []).sorted {
                        $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                    }
                    Text(deviceName)
                        .font(.caption).fontWeight(.semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                        .padding(.bottom, 2)
                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            onSelect(manifest)
                            isPresented = false
                        } label: {
                            HStack {
                                if selectedLANShareId == manifest.shareId {
                                    Image(systemName: "checkmark").frame(width: 14)
                                } else {
                                    Color.clear.frame(width: 14)
                                }
                                Text(title)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                    }
                }
                Divider().padding(.horizontal, 12).padding(.top, 6)
                Text("Import")
                    .font(.caption).fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
                ForEach(deviceNames, id: \.self) { deviceName in
                    let deviceManifests = (byDevice[deviceName] ?? []).sorted {
                        $0.tabName.localizedCaseInsensitiveCompare($1.tabName) == .orderedAscending
                    }
                    ForEach(deviceManifests, id: \.shareId) { manifest in
                        let title = manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName
                        Button {
                            onImport(manifest)
                            isPresented = false
                        } label: {
                            Label("Import \"\(title)\" from \(manifest.deviceName)", systemImage: "square.and.arrow.down")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 3)
                    }
                }
            }
            .padding(.bottom, 8)
            .frame(minWidth: 240)
        }
        .animation(nil, value: selectedLANShareId)
    }
}
#endif

#if os(iOS)
extension Notification.Name {
    static let pauseLANMirrorPolling = Notification.Name("Relay.pauseLANMirrorPolling")
    static let resumeLANMirrorPolling = Notification.Name("Relay.resumeLANMirrorPolling")
}
#endif
extension Notification.Name {
    static let lanImportRequested = Notification.Name("Relay.lanImportRequested")
}
