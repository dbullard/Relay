//
//  DashboardRootView.swift
//  Relay
//
//  Created by David Bullard on 11/16/25.
//


import SwiftUI
import UniformTypeIdentifiers
import OSLog
import Combine
import CryptoKit
import ImageIO
import Network

#if os(macOS)
import AppKit
#endif

#if os(iOS)
import UIKit
#endif

// Breaks deep @ViewBuilder call chains on iOS (512KB stack limit).
private struct LazyView<Content: View>: View {
    let build: () -> Content
    var body: some View { build() }
}

enum LiveModeChromeAutoHidePolicy {
    static func shouldHide(isHovering: Bool, isInteracting: Bool, respectsHover: Bool) -> Bool {
        guard !isInteracting else { return false }
        guard !respectsHover || !isHovering else { return false }
        return true
    }

    static func shouldPauseScheduledHideForHover(respectsHover: Bool) -> Bool {
        respectsHover
    }
}

/// Sizes and gaps of the Live Mode bar, which runs on touch monitors and iPads.
enum LiveModeChromeLayout {
    /// Every control is at least this wide and tall: one finger (UI rule U2).
    static let controlSize: CGFloat = 44
    /// Gap between the tab controls and ⋯.
    static let controlSpacing: CGFloat = 8
    /// Wider clear gap between ⋯ and the Live pill, so a finger that lands a little off ⋯
    /// can't exit Live Mode. SwiftUI matches touches by area, not by a single point.
    static let moreToLiveGap: CGFloat = 20

    /// Hit areas of ⋯ and the Live pill, laid out left to right from `originX`.
    static func trailingHitRects(originX: CGFloat = 0, liveWidth: CGFloat) -> (more: CGRect, live: CGRect) {
        let more = CGRect(x: originX, y: 0, width: controlSize, height: controlSize)
        let live = CGRect(
            x: more.maxX + moreToLiveGap,
            y: 0,
            width: max(liveWidth, controlSize),
            height: controlSize
        )
        return (more, live)
    }
}

// MARK: - Root Dashboard View

struct DashboardRootView: View {
#if os(macOS)
    @Environment(\.openWindow) private var openWindow
#endif
    private static let log = Logger(subsystem: "Relay", category: "PCO")
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    @AppStorage("Relay.iPadAutoHideToolbarEnabled") private var iPadAutoHideToolbarEnabled: Bool = false

    
#endif

   

    // MARK: - iPad sizing helpers
#if os(iOS)
    private var isIPadRegularWidth: Bool { isIPad && (horizontalSizeClass != .compact) }

    /// Slightly tighter on iPad so it feels closer to macOS density.
    private var iPadUIScale: CGFloat { isIPadRegularWidth ? 0.9 : 1.0 }

    /// Panel widths tuned for iPad.
    private var overviewPanelWidth: CGFloat { isIPadRegularWidth ? 220 : 240 }
    private var inspectorPanelWidth: CGFloat { isIPadRegularWidth ? 380 : 420 }

    /// Default tile size tuned for iPad.
    private var defaultTileSize: CGSize {
        let base = CGSize(width: 260, height: 200)
        return CGSize(width: base.width * iPadUIScale, height: base.height * iPadUIScale)
    }
#else
    private let overviewPanelWidth: CGFloat = 240
    private let inspectorPanelWidth: CGFloat = 380
    private let defaultTileSize: CGSize = CGSize(width: 260, height: 200)
#endif
    
    private var selectedTabGuides: [CanvasGuide] {
        guard tabs.indices.contains(selectedTabIndex) else { return [] }
        return tabs[selectedTabIndex].guides
    }

    private var selectedTabGuidesBindingSafe: Binding<[CanvasGuide]>? {
        guard tabs.indices.contains(selectedTabIndex) else { return nil }
        return $tabs[selectedTabIndex].guides
    }

    private func mutateSelectedTabGuides(_ mutation: (inout [CanvasGuide]) -> Void) {
        guard tabs.indices.contains(selectedTabIndex) else { return }
        mutation(&tabs[selectedTabIndex].guides)
    }
    @State private var draggingGuideID: UUID? = nil
    @StateObject private var canvasBoundsStore = DashboardCanvasBoundsStore()
    /// Carries the Automation view's node list to the overview panel.
    @StateObject private var graphOverviewStore = GraphOverviewStore()
    @StateObject private var tutorialController = DashboardTutorialController()
    @StateObject private var onboardingWizardController = OnboardingWizardController()
    @StateObject private var pcoAutoAdvanceCoordinator = PCOAutoAdvanceCoordinator()
    /// Owns tile drag/resize interaction state so both `DashboardTileCanvas` and
    /// the selection action toolbar can read it (the toolbar needs live drag
    /// deltas to track a tile in real time instead of only after it commits).
    ///
    /// `@State`, not `@StateObject`: `DashboardTileInteractionSession` is
    /// `@Observable`, not `ObservableObject`. `@State` is still the correct
    /// wrapper for the true owner of an `@Observable` reference type (it's
    /// what keeps the instance alive across this view's re-renders); it's
    /// only the *injection* sites downstream (`DashboardTileCanvas`,
    /// `DashboardTileContainer`, `DashboardSelectionActionToolbarHost`, ...)
    /// that take it as a plain `let`. This root body deliberately does not
    /// read any of the session's per-frame gesture properties directly --
    /// that read is isolated in `DashboardSelectionActionToolbarHost` below,
    /// so a drag frame does not invalidate this ~10k-line body.
    @State private var interactionSession = DashboardTileInteractionSession()
    /// Which collapsing tiles are open. Above the canvas, which is rebuilt on every tab change.
    @State private var tileFoldState = TileFoldState()
    /// Stable, reference-identity home for `DashboardTileCanvas`/`DashboardTileContainer`'s
    /// action closures. Plain `@State` (not `@StateObject`) because
    /// `DashboardCanvasActionCoordinator` isn't `ObservableObject` -- it only needs a
    /// stable reference across re-renders, which `@State` already guarantees for a
    /// reference type. Its closures are reassigned every render via `configureCanvasActions`.
    @State private var canvasActions = DashboardCanvasActionCoordinator()
    // These keys predate Learn Relay (they marked the old guided tours as seen). Keeping them
    // means people who already took a tour aren't offered the hint cards again.
    @AppStorage("dashboard_tutorial_seen") private var learnWelcomeHintSeen: Bool = false
    @AppStorage("dashboard_automation_tutorial_seen") private var learnAutomationHintSeen: Bool = false
    @State private var learnProgress = LearnRelayProgress()
    @State private var showingLearnRelay = false
    @State private var learnInitialLessonID: String? = nil
    /// Set by a lesson's Show Me button; acted on once the Learn Relay sheet has gone.
    @State private var pendingLearnShowMe: PendingLearnShowMe? = nil
    @State private var learnHint: LearnRelayHint? = nil
    @EnvironmentObject var saveState: DashboardSaveState
    @ObservedObject private var viewModes = SyncedTabViewModes.shared
    @State private var tabs: [DashboardTab]
    @State private var universalGraph: DashboardGraph? = nil
    /// The look new tiles start with (Edit ▸ Set as Default Style); nil is a plain new
    /// tile's look. Saved in the dashboard file, like `universalGraph`.
    @State private var defaultTileStyle: TileStyle? = nil
    /// The automations that run here, and their shape, as said on the network
    /// (`refreshRunnerFingerprint`).
    @State private var runnerFingerprintParts: [AutomationDashboardIdentity.Part] = []
    @State private var runnerFingerprint: String? = nil
    @State private var runnerFingerprintGeneration = 0
    @State private var sharedRosters: [DashboardRoster]
    @State private var selectedTabIndex: Int = 0
    @State private var needsInitialTileCentering: Bool
    @State private var draggingLocalTabID: UUID? = nil
    @State private var isDraggingTilesOnCanvas: Bool = false
    @State private var isPostTileDragViewportOverrideActive: Bool = false
    @State private var isWebpageViewportBypassActive: Bool = false
    @State private var webpageViewportBypassModuleID: UUID? = nil
    @State private var postTileDragViewportOverrideWorkItem: DispatchWorkItem? = nil
    @State private var didPushUndoForCurrentTileNudge: Bool = false
    @State private var tileNudgeResetTask: Task<Void, Never>? = nil
    @State private var pendingImportReferenceCanvasSize: CGSize? = nil
    @State private var didApplyImportDeviceFitScale: Bool = false
    @State private var isReplacingDocumentState: Bool = false
    @State private var isLoadingDashboardFile: Bool = false
    @State private var suppressUnsavedChangesUntil: Date = .distantPast
    @AppStorage("dashboard_live_mode_enabled")
    private var isLiveMode: Bool = false
    @AppStorage("dashboard_live_mode_canvas_behavior")
    private var liveModeCanvasBehaviorRaw: String = LiveModeCanvasBehavior.fitToScreen.rawValue
    @AppStorage("dashboard_live_mode_window_behavior")
    private var liveModeWindowBehaviorRaw: String = LiveModeWindowBehavior.keepCurrentSize.rawValue
    private var liveModeCanvasBehavior: LiveModeCanvasBehavior {
        LiveModeCanvasBehavior(rawValue: liveModeCanvasBehaviorRaw) ?? .fitToScreen
    }
    private var liveModeWindowBehavior: LiveModeWindowBehavior {
        LiveModeWindowBehavior(rawValue: liveModeWindowBehaviorRaw) ?? .keepCurrentSize
    }
    @State private var didEnterFullScreenForLiveMode: Bool = false
#if os(macOS)
    /// Hides the system menu bar during full-screen Live Mode so the top edge reaches
    /// Relay's live menu (touch monitors) instead of revealing the macOS menu bar.
    @State private var liveModeMenuBarController = LiveModeMenuBarController()
#endif
    @State private var liveModeReloadToken: UUID = UUID()
    /// Runs Live Transcription, dB Reader and ProPresenter tiles on tabs that aren't showing.
    @State private var offTabTileKeeper = OffTabTileKeeper()
    @Environment(\.scenePhase) private var scenePhase
    @State private var isLiveModeChromeVisible: Bool = false
    @State private var isHoveringLiveModeChrome: Bool = false
    @State private var isLiveModeChromeInteracting: Bool = false
    @State private var liveModeChromeDragProgress: CGFloat = 1
    @State private var liveModeChromeRevealWorkItem: DispatchWorkItem? = nil
    @State private var liveModeChromeHideWorkItem: DispatchWorkItem? = nil
    @State private var liveModeChromeHideRespectsHover: Bool = true
    @AppStorage("dashboard_show_guides_enabled")
    private var showGuidesEnabled: Bool = true
    @AppStorage("dashboard_view_mode")
    private var dashboardViewMode: String = "canvas"
    @AppStorage("dashboard_show_system_usage")
    private var showSystemUsage: Bool = false
    @AppStorage("relay.graph.forceDetailedNodeRendering")
    private var forceDetailedNodeRendering: Bool = false
    @State private var showGraphPerformanceNoticeDetails: Bool = false
    @AppStorage("dashboard_file_autosave_enabled")
    private var fileAutosaveEnabled: Bool = true
    @State private var isTextInputActive: Bool = false
    @State private var modeBannerText: String? = nil
    @State private var modeBannerSubtitle: String? = nil
    @State private var modeBannerVisible: Bool = false
    @State private var activeNotificationBanner: DashboardNotificationBanner? = nil

    private var shouldBlockDelete: Bool {
        if isLiveMode || isSelectedTabViewOnly { return true }
        if !isTextInputActive { return false }
        #if os(macOS)
        if let responder = NSApp.keyWindow?.firstResponder {
            if responder is NSTextView { return true }
            if responder is NSTextField { return true }
        }
        return false
        #else
        return true
        #endif
    }
    /// The Delete key and Edit ▸ Delete. After a click on the tile inspector's module list,
    /// the list deletes its selected modules; otherwise the selected tiles go.
    private func deleteSelectionFromKeyboard() {
        guard !shouldBlockDelete else { return }
        if InspectorDeleteRouting.shared.performDelete() { return }
        deleteSelectedTiles()
    }
    private var liveModeChromeHotZoneWidth: CGFloat {
        #if os(iOS)
        isIPad ? 260 : 0
        #else
        260
        #endif
    }
    private let liveModeChromeRevealDelay: Double = 0.12
    private let liveModeChromeAutoHideDelay: Double = 2.8
    private let liveModeChromeDragRevealDistance: CGFloat = 50
    @State private var notificationDismissWorkItem: DispatchWorkItem? = nil
    @State private var isPCORefreshing: Bool = false
    @State private var isShowingNewDashboardAlert = false
    @State private var isShowingNewDashboardSizePrompt: Bool = false
    @State private var dashboardCanvasSizePromptPurpose: DashboardCanvasBoundsStore.Purpose = .newDashboard
    @State private var pendingCanvasSizeTabIndex: Int? = nil
    @State private var isShowingCanvasResizeScaleAlert: Bool = false
    @State private var pendingCanvasResize: PendingCanvasResize? = nil
#if os(macOS)
    @State private var escapeKeyMonitor: Any? = nil
#endif
    /// Debounced work item for saving tabs to persistent storage.
    @State private var pendingTabsSaveWorkItem: DispatchWorkItem?
    @State private var automationResultSaveThrottle = AutomationResultSaveThrottle()
    @State private var autosaveEditGeneration: Int = 0
    /// Set when a save was scheduled for a tile/module composition change; the Button
    /// trigger-node reconcile then runs once, right before the save, not on every edit.
    @State private var pendingButtonTriggerReconcile: Bool = false
    /// Everything derived from `tabs` (sync revisions and snapshots, LAN, linked variables,
    /// diagnostics, device presence) runs here once per editing pause, not on every edit.
    @State private var tabsDerivedStateWork = CoalescedMainActorWork(delay: 0.15, maximumDelay: 0.5)
    /// The tabs the last derived-state pass saw: lets a pass skip when nothing changed
    /// and tells it which SPL meter modules were removed.
    @State private var lastDerivedStateTabs: [DashboardTab] = []
    /// Last tab whose sync hash was taken, per group: an unchanged tab isn't re-hashed.
    @State private var lastHashedSyncTabByGroupID: [String: DashboardTab] = [:]
    /// Document thumbnails render at most this often from autosave; explicit saves,
    /// switching documents, opening Home and leaving the app render any that are pending.
    private static let autosaveThumbnailInterval: TimeInterval = 120
    @State private var lastThumbnailRenderedAt: Date = .distantPast
    @State private var pendingThumbnailURL: URL?
    private enum DashboardLayoutMode: String {
        case canvas
        case graph
    }

    private enum TileGroupSheetMode {
        case create
        case edit
    }

    private struct PendingCanvasResize: Equatable {
        let oldSize: CGSize
        let newSize: CGSize
        let purpose: DashboardCanvasBoundsStore.Purpose
    }

    private enum PendingDocumentContinuation: Equatable {
        case openPicker
        case openSpecific(URL)
        case newDashboard
        /// New Dashboard chosen on Home, with the canvas size picked there.
        case newBlankDashboard(CGSize)
        case closeWindow
        case quitApplication
    }

    @State private var showExternalDevicesSettingsSheet = false
    @State private var externalDevicesInitialSelection: ExternalDeviceConfig.ID? = nil
    @State private var externalDevicesEntryMode: ExternalDevicesSettingsView.EntryMode = .full
    @State private var layoutMode: DashboardLayoutMode = .canvas
    @State private var canvasViewportPan: CGSize = .zero
    @State private var canvasViewportZoom: CGFloat = 1.0
    /// The main toolbar's frame and the canvas's top edge, in window space: the
    /// toolbar floats over the canvas, and the selection toolbar keeps clear of it.
    @State private var mainToolbarFrame: CGRect = .null
    @State private var canvasStackMinY: CGFloat = 0
    @State private var canvasPointer = CanvasPointerTracker()
    #if os(iOS)
    /// iPad with a hardware keyboard: the canvas holds focus so ⌘A / ⌘C / ⌘X / ⌘V reach it.
    @FocusState private var canvasKeyboardFocused: Bool
    #endif
    @State private var isViewportGestureActive: Bool = false
    @State private var canvasViewportPanBeforeLive: CGSize = .zero
    @State private var canvasViewportZoomBeforeLive: CGFloat = 1.0
    @State private var isTabInteractionActive: Bool = false
    @State private var canvasViewportSize: CGSize = .zero
    @State private var needsInitialViewportFit: Bool = true
    @State private var lastObservedScheduleActivationKey: String? = nil
    
    init(
        initialTabs: [DashboardTab]? = nil,
        initialSelectedTabIndex: Int? = nil
    ) {
        // Start with an untitled dashboard unless the app was launched with
        // an explicit file open request.
        var loadedTabs: [DashboardTab]
        var loadedRosters: [DashboardRoster] = []
        var usedBuiltinDefault = false

        if initialTabs == nil {
            Self.clearLegacyDashboardRestorationState()
        }
        
        if let explicit = initialTabs {
            loadedTabs = explicit
        } else {
            usedBuiltinDefault = true
            loadedTabs = [
                DashboardTab(
                    name: "Tab 1",
                    tiles: [],
                    planID: nil,
                    planTitle: nil,
                    serviceTimeName: nil
                )
            ]
        }
        
        for i in loadedTabs.indices {
            loadedTabs[i].reconcileButtonTriggerNodes()
        }

        let migrationResult = Self.migrateLegacyRosters(tabs: loadedTabs, rosters: loadedRosters)
        loadedTabs = Self.migrateTranscriptionInputs(tabs: migrationResult.tabs)
        loadedRosters = migrationResult.rosters

        _tabs = State(initialValue: loadedTabs)
        _sharedRosters = State(initialValue: loadedRosters)
        _needsInitialTileCentering = State(initialValue: usedBuiltinDefault)
        _lastSavedURL = State(initialValue: nil)
        _restoredCanvasSizeFromDocument = State(initialValue: nil)
        _restoredWorkingDocumentCandidate = State(initialValue: nil)
        _dashboardFileErrorMessage = State(initialValue: nil)
        
        let restoredSelectedTabIndex: Int? = nil
        let initialIndex = initialSelectedTabIndex ?? restoredSelectedTabIndex ?? 0
        let clampedIndex = loadedTabs.isEmpty
        ? 0
        : min(max(initialIndex, 0), loadedTabs.count - 1)
        
        _selectedTabIndex = State(initialValue: clampedIndex)
    }
    /// True when graph layout is active (and not LAN mirroring).
    private var isGraphLayoutActive: Bool {
        layoutMode == .graph && selectedLANShareId == nil
    }
    /// Single source of truth for document size (Photoshop-style artboard).
    private var canvasSize: CGSize {
        guard tabs.indices.contains(selectedTabIndex) else { return canvasBoundsStore.size }
        return tabs[selectedTabIndex].canvasSize ?? canvasBoundsStore.size
    }


    private static let graphModeChangedNotification = Notification.Name("Relay.GraphModeChanged")
    @State private var showingSettings = false
    @State private var showingRosters = false
    /// The Variables window, as a sheet on iPad (a floating window on the Mac).
    @State private var showingSharedValues = false
    @State private var showingKeyboardShortcuts = false
    @State private var showingCommandPalette = false
    @State private var commandPaletteRecentIDs: [String] = []
    /// The Automation View's nodes and Add Node entries, collected as the palette opens.
    @State private var commandPaletteGraphItems: [CommandPaletteItem] = []
    /// The variables (name and current value) as the palette opened. Copied then rather
    /// than read while it shows, so values updating every second don't redraw the view.
    @State private var commandPaletteVariables: [(name: String, value: String, keywords: [String])] = []
    /// Whether choosing a variable inserts it (a text field had focus as the palette
    /// opened) rather than copying it.
    @State private var commandPaletteInsertsVariables = false
    @State private var showingPCOConfigForTab = false
    @State private var settingsInitialSelection: DashboardSettingsInitialSelection = .general
    @State private var renamingTabIndex: Int? = nil

    @State private var isAddMenuOpen: Bool = false
    
#if os(iOS)
@State private var isCanvasMenuPresented: Bool = false
@State private var canvasMenuLocation: CGPoint = .zero
#endif
    
    @AppStorage("dashboard_snap_to_grid_enabled")
    private var snapToGridEnabled: Bool = false
    @AppStorage("dashboard_show_grid_enabled")
    private var showGridEnabled: Bool = true
    @AppStorage("dashboard_gridSize") private var gridSizeSetting: Double = 20.0
    @AppStorage("dashboard_allowTileOverlap") private var allowTileOverlap: Bool = true
    @AppStorage("dashboard_personImageFolder") private var personImageFolder: String = ""
    @State private var editingTileID: UUID? = nil
    @State private var lastEditedTileID: UUID?
    @State private var isInspectorVisible: Bool = false
    @State private var pendingModuleCatalogTileID: UUID? = nil
    /// The tile Add Tile just placed, where, and the spot it was aimed at; cleared once
    /// the inspector moves to another tile or the tab changes.
    @State private var freshTilePlacement: FreshTilePlacement? = nil
    @State private var pendingFirstModuleSelectTileID: UUID? = nil
    /// A module the inspector should select once it shows the tile holding it.
    @State private var pendingModuleSelectID: UUID? = nil
    @State private var isTileOverviewVisible: Bool = false
    
    // Multi-selection support
    @State private var selectedTileIDs: Set<UUID> = []
    @State private var selectedGraphNodeCount: Int = 0
    @State private var overviewSelectionAnchorID: UUID?
    @State private var selectionStartPoint: CGPoint? = nil
    @State private var selectionCurrentPoint: CGPoint? = nil
    @State private var selectionSource: TileSelectionSource = .canvas
    @State private var groupSelectionColor: Color? = nil
    @State private var showingTileGroupSheet: Bool = false
    @State private var tileGroupSheetMode: TileGroupSheetMode = .create
    @State private var editingTileGroupID: UUID? = nil
    @State private var editingTileGroupTileIDs: Set<UUID> = []
    @State private var tileGroupName: String = ""
    @State private var tileGroupColor: Color = .blue
    
    @State private var isExportingDashboard = false
    @State private var isImportingDashboard = false
    @State private var isExportingLogs = false
    @State private var isPreparingLogExport = false
    @State private var logArchiveDocument = RelayLogArchiveDocument(data: Data())
    @State private var dashboardDocument = DashboardDocument(tabs: [], rosters: [], selectedTabIndex: 0)
    @State private var dashboardFileErrorMessage: String?
    @State private var logExportErrorMessage: String?
    @StateObject private var documentController = DashboardDocumentController.shared
    
    // Tracks the last URL this dashboard was saved to or loaded from
    @State private var lastSavedURL: URL? = nil
    @State private var restoredCanvasSizeFromDocument: CGSize? = nil
    @State private var restoredWorkingDocumentCandidate: RestoredWorkingDocument? = nil
    @State private var didApplyRestoredDocumentState: Bool = false
    @State private var isDocumentWriteInProgress: Bool = false
    
    @AppStorage("autosave_announcement_shown_v1") private var autosaveAnnouncementShown: Bool = false
    @State private var showingAutosaveAnnouncement: Bool = false
    @State private var showingOpenUnsavedAlert: Bool = false
    @State private var showingBookmarkRestoreFailedBanner: Bool = false
    @State private var showingCloseUnsavedAlert: Bool = false
    @State private var showingQuitUnsavedAlert: Bool = false
    @State private var pendingDocumentContinuation: PendingDocumentContinuation? = nil
    @StateObject private var windowCloseCoordinator = DashboardWindowCloseCoordinator()
    
    @Environment(\.undoManager) private var systemUndoManager
    @State private var undoBridge = DashboardCanvasUndoBridge()
    /// Bumped whenever the undo stack changes so the toolbar's Undo/Redo buttons refresh.
    /// `UndoManager` isn't observable, and graph edits or a menu-bar Undo don't always
    /// re-render this view on their own.
    @State private var undoStackRevision: Int = 0
    
    // MARK: - LAN Shared Tabs
    @StateObject private var lanService = LANSharedTabsService()
    // Debounced work for advertising shared tabs over LAN
    @State private var lanShareUpdateTask: Task<Void, Never>? = nil
    @State private var syncedTabPushTask: Task<Void, Never>? = nil
    @State private var syncedTabPushIsActive: Bool = false  // true while a push is in-flight
    @State private var lastSyncedContentHashByGroupID: [String: String] = [:]
    /// The same without what Planning Center refreshes on its own (`syncEditHash`).
    @State private var lastSyncedEditHashByGroupID: [String: String] = [:]
    @State private var localEditCountsByGroupID: [String: Int] = [:]
    /// Synced tabs that lost their host and still wait for someone's choice.
    @State private var hostLostNotices = SyncHostLostNotices()
    @State private var syncRevisionLedger = SyncRevisionLedger()
    /// Recent versions of each synced tab, to combine two people's changes made at once.
    @State private var syncTabHistory = SyncedTabHistory()
    /// Another computer's change to the same tile won: say so, with Undo.
    /// Copies that change the tile whose settings are open wait here, newest per tab (E6).
    @State private var heldSyncedSnapshots: [String: SyncedTabSnapshot] = [:]
    @State private var replacedSyncWork: ReplacedSyncWork? = nil
    /// Synced tabs edited both here and on their host while apart, waiting for someone's choice.
    @State private var syncConflicts: [SyncConflict] = []
    /// The ones answered with Decide Later. Not asked again until the host is lost once more, or
    /// Reconnect to Host is chosen.
    @State private var postponedSyncConflicts: Set<String> = []
    /// Synced tabs whose host's version is being fetched to compare.
    @State private var comparingSyncGroupIDs: Set<String> = []
    @State private var pendingApprovalRequestId: String? = nil
    /// In Live Mode an incoming pairing request waits behind a non-blocking banner; this
    /// is set when the operator taps its "Review" button. Reset whenever the request
    /// being reviewed changes, so each later request waits for its own Review.
    @State private var isPairingReviewRequested: Bool = false
    // Tracks a pairing request the user locally dismissed (Cancel, or swipe-to-dismiss
    // on iOS) while it's still in flight on the service side. activePairingRequest is
    // owned entirely by LANSharedTabsService and only cleared when the handshake
    // resolves (approved/denied/30s timeout), so dismissing the overlay needs its own
    // local flag rather than mutating service state.
    @State private var dismissedActivePairingRequest: LANSharedTabsService.OutgoingPairingRequest? = nil
    // MARK: Pairing sheet (unified)
    // A single device is routinely both a host (needs the approval sheet for an
    // incoming request) and a joiner (needs the waiting overlay for its own outgoing
    // request) at once — e.g. hosting a Synced Tab while importing someone else's
    // Mirror. Two independent .sheet(isPresented:) modifiers can't safely coexist
    // (SwiftUI only presents one at a time from a given chain, so the second one to
    // become "presented" would silently fail to show). This enum + one .sheet(item:)
    // makes presentation single-sourced: only one pairing sheet can ever be requested
    // at a time, and approval (needs a decision) takes priority over waiting (passive
    // status) when both are pending.
    private enum PairingSheetKind: Identifiable {
        case approval(PendingPairingRequest)
        case waiting(LANSharedTabsService.OutgoingPairingRequest)

        var id: String {
            switch self {
            case .approval(let request): return "approval-\(request.id)"
            case .waiting(let request): return "waiting-\(request.peerDeviceName)-\(request.reason)"
            }
        }
    }
    @State private var lastSyncedEditingTileID: UUID? = nil
    @State private var lastSyncedEditingGroupID: String? = nil
    @State private var presencePushTask: Task<Void, Never>? = nil
    @State private var lanMirrorRefreshTask: Task<Void, Never>? = nil
    @State private var lanRenderUpdateTask: Task<Void, Never>? = nil
    @State private var lanRenderCursor: Int = 0
    @Environment(\.colorScheme) private var colorScheme
    /// This window's appearance, for pictures of its tabs. Kept in state because the render
    /// loop outlives the view value it started from, whose environment never changes.
    @State private var pictureColorScheme: ColorScheme = .dark
    @State private var selectedLANShareId: String? = nil
    @State private var selectedLANDeviceName: String? = nil
    @State private var selectedLANPeerEndpointKey: String? = nil
    @State private var lanMirrorTab: DashboardTab = DashboardTab(name: "LAN", tiles: [])
    @State private var lanMirrorReferenceCanvasSize: CGSize? = nil
    @State private var lanMirrorScale: CGFloat = 1.0
    @State private var lanRenderImage: CGImage? = nil
    @State private var lanImportErrorMessage: String? = nil
    @State private var showLostLANAlert: Bool = false
    @State private var lostLANDeviceName: String = "the other computer"
    @State private var pendingImportScaleTabIDs: Set<UUID>? = nil
    // MARK: - LAN Import (Replace / Merge)

    private enum LANImportMode {
        case addNewTab
    }

    @State private var showingLANImportDialog: Bool = false
    @State private var pendingLANImportManifest: LANSharedTabManifest? = nil

    /// What an opened file or an imported tab could change here, waiting for the person's choice.
    @State private var missingSetup: MissingSetup? = nil
    /// What came with the open dashboard that it uses and this Mac doesn't have yet. Saving keeps
    /// it in the file.
    @State private var setupKeptInFile: [ImportedSetup] = []

    // MARK: - Graph Snapshots
    @State private var graphTilesSnapshot: [DashboardTileModel] = []
    /// The other tabs sharing the automation board, frozen with `graphTilesSnapshot`.
    @State private var graphOtherBoardTabs: [GraphBoardTab] = []
    @State private var rundownTitlesSnapshot: [String] = []
    
    // MARK: - Persistence Storage Key
    private static let storageKey = "dashboard_tabs_v1"
    private static let workingDocumentBookmarkKey = "dashboard_working_document_bookmark_v1"

    private struct RestoredWorkingDocument {
        let url: URL
        let payload: DashboardDocument.Payload
    }

    private static func clearLegacyDashboardRestorationState() {
        let defaults = UserDefaults.standard
        defaults.removeIfPresent(forKey: storageKey)
        defaults.removeIfPresent(forKey: workingDocumentBookmarkKey)
    }

    private struct RosterMigrationResult {
        var tabs: [DashboardTab]
        var rosters: [DashboardRoster]
    }

    private static func syncLegacyRosterFields(
        tabs: [DashboardTab],
        rosters: [DashboardRoster]
    ) -> [DashboardTab] {
        tabs.map { tab in
            var copy = tab
            guard let rosterID = copy.defaultGeneralRosterID,
                  let roster = rosters.first(where: { $0.id == rosterID }) else {
                return copy
            }

            copy.rosterColumns = roster.columns
            copy.rosterRows = roster.rows
            return copy
        }
    }

    private static func uniqueMigratedRosterName(for tabName: String, existingNames: Set<String>) -> String {
        let trimmed = tabName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.isEmpty ? "Roster" : "\(trimmed) Roster"
        guard existingNames.contains(base) else { return base }

        var suffix = 2
        while existingNames.contains("\(base) \(suffix)") {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private static func migrateLegacyRosters(
        tabs: [DashboardTab],
        rosters: [DashboardRoster]
    ) -> RosterMigrationResult {
        var updatedTabs = tabs
        var updatedRosters = rosters

        for index in updatedTabs.indices {
            var tab = updatedTabs[index]
            var attachedIDs = Set(tab.attachedRosterIDs)

            if tab.defaultGeneralRosterID == nil, tab.hasRosterData {
                let migrated = DashboardRoster(
                    name: uniqueMigratedRosterName(
                        for: tab.name,
                        existingNames: Set(updatedRosters.map(\.name))
                    ),
                    kind: .general,
                    columns: tab.rosterColumns,
                    rows: tab.rosterRows
                )
                updatedRosters.append(migrated)
                tab.defaultGeneralRosterID = migrated.id
                attachedIDs.insert(migrated.id)
            }

            if let id = tab.defaultGeneralRosterID, updatedRosters.contains(where: { $0.id == id }) {
                attachedIDs.insert(id)
            }
            if let id = tab.defaultEquipmentRosterID, updatedRosters.contains(where: { $0.id == id }) {
                attachedIDs.insert(id)
            }
            if let id = tab.defaultPeopleRosterID, updatedRosters.contains(where: { $0.id == id }) {
                attachedIDs.insert(id)
            }

            tab.attachedRosterIDs = Array(attachedIDs)
            updatedTabs[index] = tab
        }

        updatedTabs = syncLegacyRosterFields(tabs: updatedTabs, rosters: updatedRosters)
        return RosterMigrationResult(tabs: updatedTabs, rosters: updatedRosters)
    }

    // MARK: - Transcription Inputs Migration

    private static let transcriptionMigrationFlagKey = "relay_transcription_inputs_migrated_v2"

    /// Links Live Transcription sources to transcription inputs, where their profanity and
    /// word filters live.
    ///
    /// The first time on a computer, it also creates one input per device and channel the
    /// dashboard's sources use. After that it only links: every dashboard loaded later (opened
    /// from a file, or carried over from another computer) gets its unlinked sources linked to
    /// the input on the same device and channel. Before, the whole step ran once, so those
    /// sources stayed unlinked and their transcript went unfiltered.
    static func migrateTranscriptionInputs(tabs: [DashboardTab]) -> [DashboardTab] {
        let store = TranscriptionInputsConfigStore.shared
        if !UserDefaults.standard.bool(forKey: transcriptionMigrationFlagKey) {
            UserDefaults.standard.set(true, forKey: transcriptionMigrationFlagKey)
            createTranscriptionInputs(forSourcesIn: tabs, in: store)
        }
        return store.linkingUnlinkedSources(in: tabs)
    }

    /// One input per device and channel used by an unlinked source that no input covers yet.
    /// Each new input keeps the profanity setting of the first tile that uses it: profanity used
    /// to be set per tile, and dropping it here left migrated transcripts unfiltered.
    private static func createTranscriptionInputs(forSourcesIn tabs: [DashboardTab], in store: TranscriptionInputsConfigStore) {
        var created: [TranscriptionInputConfig] = []
        for tab in tabs {
            for tile in tab.tiles {
                for module in tile.modules ?? [] {
                    guard case .liveTranscription(let model) = module.kind else { continue }
                    for source in model.sources where source.transInputID == nil {
                        let covered = store.inputMatchingDevice(of: source) != nil
                            || created.contains { $0.deviceUID == source.deviceUID && $0.channelIndex == source.channelIndex }
                        guard !covered else { continue }
                        created.append(TranscriptionInputConfig(
                            name: source.displayName.isEmpty ? "Input \(store.inputs.count + created.count + 1)" : source.displayName,
                            deviceUID: source.deviceUID,
                            channelIndex: source.channelIndex,
                            color: source.color,
                            profanitySettings: model.profanity
                        ))
                    }
                }
            }
        }
        guard !created.isEmpty else { return }
        store.inputs.append(contentsOf: created)
        store.forcePersist()
    }


var body: some View {
    GeometryReader { proxy in
        let base = rootBaseView(proxy: proxy)
        withRootHandlers(base, proxy: proxy)
            .environment(\.dashboardIsPCOConfigOpen, showingPCOConfigForTab)
            .environment(\.dashboardIsWebpageViewportBypassActive, isWebpageViewportBypassActive)
            .environment(\.dashboardSetWebpageViewportBypass, { moduleID, isActive in
                isWebpageViewportBypassActive = isActive
                webpageViewportBypassModuleID = isActive ? moduleID : nil
            })
            .environment(\.joinSyncedTabAction, { manifest in joinSyncedTab(manifest) })
            .environment(\.leaveSyncedTabAction, { groupID in
                guard let index = tabs.firstIndex(where: { $0.syncGroupID == groupID }) else { return }
                stopSyncingTab(at: index)
            })
            .environment(\.tutorialAnchorsEnabled, tutorialController.isPresented || isTutorialCaptureActive)
            .coordinateSpace(.named("tutorialRoot"))
            .overlay(alignment: .bottomLeading) { learnHintOverlay }
            .allowsHitTesting(!tutorialController.isPresented)
            .overlayPreferenceValue(TutorialAnchorPreferenceKey.self) { anchors in
                DashboardTutorialOverlay(
                    controller: tutorialController,
                    anchors: anchors,
                    onBackToLesson: { lessonID in openLearnRelay(lessonID: lessonID) }
                )
#if os(macOS) && DEBUG
                .overlay {
                    if isTutorialCaptureActive {
                        TutorialCaptureRootReader()
                            .onChange(of: anchors, initial: true) { _, latest in
                                TutorialCaptureStage.shared.anchors = latest
                            }
                    }
                }
#endif
            }
            .alert("Connection Lost", isPresented: $showLostLANAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("Lost connection to \(lostLANDeviceName)")
            }
    }
#if os(macOS)
    .background(
        HostingWindowReader { window in
#if DEBUG
            if let window { TutorialCaptureSession.shared.attach(window: window) }
#endif
            liveModeMenuBarController.setWindow(window)
            // Also covers launching straight into Live Mode with a restored full-screen window.
            liveModeMenuBarController.update(isLiveMode: isLiveMode)
        }
    )
#endif
    .onAppear {
        applyRestoredDocumentStateIfNeeded()
        reconcileJoinedSyncGroupIDs()
        centerInitialTileIfNeeded()
        updateOffTabTiles()
    }
    .onDisappear {
        tileNudgeResetTask?.cancel()
        offTabTileKeeper.shutDown()
#if os(macOS)
        liveModeMenuBarController.reset()
#endif
    }
#if os(iOS)
    .onChange(of: scenePhase) { _, _ in
        updateOffTabTiles()
    }
#endif
    .onReceive(documentController.$pendingRequest.compactMap { $0 }) { request in
        handleDocumentControllerRequest(request)
    }
    .onReceive(NotificationCenter.default.publisher(for: .prodlinkStartTutorial)) { _ in
        // From Automation, open on the Automation lesson; elsewhere, where they left off.
        openLearnRelay(lessonID: layoutMode == .graph ? "automation-basics" : nil)
    }
#if os(macOS) && DEBUG
.onReceive(NotificationCenter.default.publisher(for: .tutorialCaptureCommand)) { note in
    guard let command = note.object as? TutorialCaptureCommand else { return }
    handleTutorialCaptureCommand(command)
}
#endif
#if os(macOS)
.onExitCommand {
    if tutorialController.isPresented {
        tutorialController.stop()
    }
}
.onChange(of: tutorialController.isPresented, initial: false) { _, isPresented in
    updateEscapeKeyMonitor(isActive: isPresented)
}
.background(
    DeleteKeyCatcher(
        isTutorialPresented: tutorialController.isPresented,
        onTutorialArrow: { direction in
            switch direction {
            case .left:
                tutorialController.back()
            case .right:
                tutorialController.next()
            default:
                break
            }
        },
        onTutorialEscape: {
            tutorialController.stop()
        },
        onEscape: {
            foldLastOpenTile()
        },
        onDelete: {
            deleteSelectionFromKeyboard()
        },
        onSelectAll: {
            guard layoutMode == .canvas else { return }
            guard selectedLANShareId == nil, !isSelectedTabViewOnly else { return }
            selectAllTiles()
        },
        onArrowKey: { direction, modifiers in
            if tutorialController.isPresented {
                switch direction {
                case .left:
                    tutorialController.back()
                case .right:
                    tutorialController.next()
                default:
                    break
                }
                return
            }
            guard !isTextInputActive else { return }
            guard !isLiveMode else { return }
            guard !selectedTileIDs.isEmpty else { return }

            let step: CGFloat
            if modifiers.contains(.option) {
                let grid = CGFloat(gridSizeSetting)
                step = grid > 0 ? grid : 1
            } else if modifiers.contains(.shift) {
                step = 10
            } else {
                step = 1
            }

            let translation: CGSize
            switch direction {
            case .left:
                translation = CGSize(width: -step, height: 0)
            case .right:
                translation = CGSize(width: step, height: 0)
            case .up:
                translation = CGSize(width: 0, height: -step)
            case .down:
                translation = CGSize(width: 0, height: step)
            }

            let didMove = nudgeSelectedTiles(translation: translation) {
                if !didPushUndoForCurrentTileNudge {
                    pushUndoSnapshot("Nudge Tiles")
                    didPushUndoForCurrentTileNudge = true
                }
            }

            guard didMove else { return }

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()

            tileNudgeResetTask?.cancel()
            tileNudgeResetTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                didPushUndoForCurrentTileNudge = false
            }
        },
        isTextInputActive: isTextInputActive || showingCommandPalette,
        editActions: keyCatcherEditActions
    )
    .frame(width: 0, height: 0)
)
.background(
    WindowCloseInterceptor(
        coordinator: windowCloseCoordinator,
        shouldInterceptClose: { saveState.hasUnsavedChanges && !isDefaultBlankDocument },
        onAttemptClose: { window in
            windowCloseCoordinator.markPendingClose(window: window)
            requestCloseWindow()
        }
    )
    .frame(width: 0, height: 0)
)
.background(
    WindowCloseButtonRetargeter(onCloseButtonClicked: { window in
        windowCloseCoordinator.markPendingClose(window: window)
        requestCloseWindow()
    })
    .frame(width: 0, height: 0)
)
#endif
}

    // MARK: - Root Body Extraction (compile-time type-check helper)

    @ViewBuilder
    private func rootBaseView(proxy: GeometryProxy) -> some View {
        let base = ZStack(alignment: .topLeading) {
            // Ensure any uncovered areas (e.g. behind rounded sidebar corners) are black,
            // not the default window background gray.
            Color.black
                .ignoresSafeArea()
            if isLoadingDashboardFile {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !isReplacingDocumentState {
                // Base layout: left overview + main canvas
                HStack(spacing: 0) {
                    // Left-side overview: tiles in Canvas view, nodes in Automation view.
                    if isTileOverviewVisible,
                       let overviewTab = selectedTabSafe {
                        let overviewTabID = overviewTab.id
                        // Switching views swaps the panel's content in place (a cross-fade);
                        // opening and closing slide the whole panel.
                        ZStack {
                            if isGraphLayoutActive {
                                nodeOverviewSidebar(tabID: overviewTabID)
                                    .transition(.opacity)
                            } else {
                                DashboardTileOverviewSidebar(
                                    tab: overviewTab,
                                    sharedRosters: sharedRosters,
                                    selectedTileIDs: $selectedTileIDs,
                                    onSelectionChanged: { newSelection in
                                        overviewSelectionAnchorID = newSelection.first
                                        if newSelection.isEmpty {
                                            selectionSource = .canvas
                                            groupSelectionColor = nil
                                        } else if selectionSource != .overviewGroup {
                                            selectionSource = .overviewTiles
                                            groupSelectionColor = nil
                                        }

                                        if isInspectorVisible {
                                            if newSelection.isEmpty {
                                                editingTileID = nil
                                                isInspectorVisible = false
                                            } else if let first = newSelection.first {
                                                editingTileID = first
                                            }
                                        }
                                    },
                                    onRenameTile: { tileID, newName in
                                        renameTile(tileID, inTab: overviewTabID, to: newName)
                                    },
                                    onUpdateTileSize: { tileID, newSize in
                                        pushUndoSnapshot("Resize Tile")
                                        guard let tabIndex = DashboardTabIdentityMutation.index(of: overviewTabID, in: tabs),
                                              var tile = tabs[tabIndex].tiles.first(where: { $0.id == tileID }) else {
                                            RelayDiagnosticsStore.shared.incrementCounter("ui.overview.resizeTile.rejected")
                                            return
                                        }

                                        tile.size = newSize
                                        DashboardTabIdentityMutation.replaceTile(tile, tabID: overviewTabID, tileID: tileID, in: &tabs)
                                        saveState.hasUnsavedChanges = true
                                        scheduleTabsSaveDebounced()
                                    },
                                    onToggleTileVisibility: { tileID, isHidden in
                                        guard let tabIndex = DashboardTabIdentityMutation.index(of: overviewTabID, in: tabs),
                                              var tile = tabs[tabIndex].tiles.first(where: { $0.id == tileID }) else {
                                            RelayDiagnosticsStore.shared.incrementCounter("ui.overview.toggleTileVisibility.rejected")
                                            return
                                        }

                                        tile.isHidden = isHidden
                                        DashboardTabIdentityMutation.replaceTile(tile, tabID: overviewTabID, tileID: tileID, in: &tabs)

                                        if isHidden {
                                            selectedTileIDs.remove(tileID)
                                            if editingTileID == tileID {
                                                editingTileID = nil
                                                isInspectorVisible = false
                                            }
                                        }

                                        saveState.hasUnsavedChanges = true
                                        scheduleTabsSaveDebounced()
                                        updateHiddenTilesFlag()
                                    },
                                    onReorderTiles: { indices, newOffset in
                                        guard let tabIndex = DashboardTabIdentityMutation.index(of: overviewTabID, in: tabs) else {
                                            RelayDiagnosticsStore.shared.incrementCounter("ui.overview.reorderTiles.rejected")
                                            return
                                        }
                                        tabs[tabIndex].tiles.move(fromOffsets: indices, toOffset: newOffset)
                                        scheduleTabsSaveDebounced()
                                    },
                                    // Same paths as the tile context menu's Edit and Delete.
                                    onEditTile: { tileID in
                                        canvasActions.editRequested(tileID: tileID, selectFirstModule: false)
                                    },
                                    onDeleteTile: { tileID in
                                        guard !isLiveMode else { return }
                                        canvasActions.delete(tileID: tileID)
                                    },
                                    // Edits that tile alone, with the module chosen in the inspector.
                                    onEditModule: { tileID, moduleID in
                                        guard !isLiveMode else { return }
                                        if selectedTileIDs != [tileID] {
                                            selectedTileIDs = [tileID]
                                            selectionSource = .overviewTiles
                                            groupSelectionColor = nil
                                        }
                                        pendingModuleSelectID = moduleID
                                        canvasActions.editRequested(tileID: tileID, selectFirstModule: false)
                                    },
                                    onEditGroup: { group in
                                        beginEditTileGroup(group)
                                    },
                                    onDeleteGroup: { group in
                                        deleteTileGroup(id: group.id)
                                    },
                                    onGroupSelected: { group in
                                        selectionSource = .overviewGroup
                                        groupSelectionColor = group.color.swiftUIColor
                                    },
                                    onCollapseSidebar: {
                                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                            isTileOverviewVisible = false
                                        }
                                    }
                                )
                                .disabled(isSelectedTabViewOnly)
                                .transition(.opacity)
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: isGraphLayoutActive)
                        .frame(width: overviewPanelWidth)
                        .background(Color.black)
                        // Reduce Motion: fade instead of sliding in from the edge.
                        .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                    }

                    LazyView { self.mainCenterAndInspector(proxy: proxy) }
                }

                if !isLiveMode,
                   isInspectorVisible,
                   let tileBinding = bindingForEditingTile(),
                   tabs.indices.contains(selectedTabIndex) {

                    let inspectorTopInset: CGFloat = {
    #if os(iOS)
                        if isIPad {
                            return proxy.safeAreaInsets.top + 48
                        }
                        return 10
    #else
                        return 10
    #endif
                    }()

                    let inspectorBottomInset: CGFloat = {
    #if os(iOS)
                        return isIPad ? 6 : 10
    #else
                        return 10
    #endif
                    }()
                    let inspectorTrailingInset: CGFloat = {
    #if os(iOS)
                        return isIPad ? 2 : 14
    #else
                        return 14
    #endif
                    }()

                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            inspectorView(for: tileBinding)
                                .frame(
                                    maxHeight: max(0, proxy.size.height - inspectorTopInset - inspectorBottomInset),
                                    alignment: .top
                                )
                                .padding(.trailing, inspectorTrailingInset)
                                .contentShape(Rectangle())
                                .allowsHitTesting(true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, inspectorTopInset)
                    .padding(.bottom, inspectorBottomInset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
                    #if os(iOS)
                    // The inspector's own appearance, not a request to the window (see
                    // DashboardInspectorPanelView).
                    .environment(\.colorScheme, .dark)
                    #endif
                }
            }

        }
        .contentShape(Rectangle())

        base
    }

    private func withRootHandlers<Content: View>(_ content: Content, proxy: GeometryProxy) -> some View {
        let a = withLANHandlers(content)
        let b = withModeAndCanvasHandlers(a)
        let c = withSheets(b)
        let d = withPCOHandlers(c)
        let e = withLayoutModeHandlers(d)
        let f = withGraphSnapshotHandlers(e)
        let g = withViewOnlyHandlers(withMenuCommandHandlers(f))
        return g
            .autoHideCursorInLiveMode(isLiveMode)
            .animation(.easeInOut(duration: 0.25), value: isInspectorVisible)
            .onAppear {
                let hasUnsavedBinding = Binding<Bool>(
                    get: { saveState.hasUnsavedChanges },
                    set: { saveState.hasUnsavedChanges = $0 }
                )
                undoBridge.bind(
                    tabs: $tabs,
                    selectedTabIndex: $selectedTabIndex,
                    universalGraph: $universalGraph,
                    defaultTileStyle: $defaultTileStyle,
                    hasUnsavedChanges: hasUnsavedBinding
                )
                undoBridge.leavesAlone = { viewModes.isViewOnly($0) }

                logDashboardSummary(tabs, context: "App launch")
                updateShureModulePresence()
                refreshOSCListeningConfiguration()
            }
            .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.notify)) { note in
                let ui = note.userInfo ?? [:]
                let title = (ui[ActionNodeUserInfoKeys.title] as? String) ?? "Automation"
                let message = (ui[ActionNodeUserInfoKeys.message] as? String) ?? ""
                let duration = (ui[ActionNodeUserInfoKeys.durationSeconds] as? Double)
                    ?? (ui[ActionNodeUserInfoKeys.durationSeconds] as? NSNumber)?.doubleValue
                    ?? 3.0

                presentNotification(title: title, message: message, durationSeconds: duration)
            }
            .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.lanNotify)) { note in
                let ui = note.userInfo ?? [:]
                let title = (ui[ActionNodeUserInfoKeys.title] as? String) ?? "Automation"
                let message = (ui[ActionNodeUserInfoKeys.message] as? String) ?? ""
                let duration = (ui[ActionNodeUserInfoKeys.durationSeconds] as? Double)
                    ?? (ui[ActionNodeUserInfoKeys.durationSeconds] as? NSNumber)?.doubleValue
                    ?? 3.0
                let targetMode = (ui[ActionNodeUserInfoKeys.targetMode] as? String)
                    .flatMap(DashboardGraph.LANNotifyActionConfig.TargetMode.init(rawValue:))
                    ?? .allPeers
                let peerDeviceId = (ui[ActionNodeUserInfoKeys.peerDeviceId] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                let peers: [LANSharedTabsService.Peer]
                switch targetMode {
                case .allPeers:
                    peers = lanService.peers.filter { lanService.isPeerEnabled($0) }
                case .specificPeer:
                    peers = lanService.peers.filter {
                        lanService.isPeerEnabled($0) && $0.matchesSavedTarget(peerDeviceId)
                    }
                case .allHTTPViewers:
                    peers = []
                case .allPeersAndHTTPViewers:
                    peers = lanService.peers.filter { lanService.isPeerEnabled($0) }
                }

                #if os(macOS)
                let sourceDeviceName = Host.current().localizedName ?? "Relay"
                #else
                let sourceDeviceName = UIDevice.current.name
                #endif

                let payload = LANPeerNotificationRequest(
                    title: title,
                    message: message,
                    durationSeconds: duration,
                    sourceDeviceId: UserDefaults.standard.string(forKey: "prodlink.deviceId") ?? "",
                    sourceDeviceName: sourceDeviceName
                )

                Task {
                    if targetMode == .allHTTPViewers || targetMode == .allPeersAndHTTPViewers {
                        await MainActor.run {
                            lanService.postBrowserViewerNotification(
                                title: title,
                                message: message,
                                durationSeconds: duration
                            )
                        }
                    }

                    for peer in peers {
                        do {
                            try await lanService.sendPeerNotification(payload, to: peer)
                        } catch {
                            #if DEBUG
                            print("❌ LAN notification failed for \(peer.endpointKey): \(error.localizedDescription)")
                            #endif
                        }
                    }
                }
            }
    }

    // MARK: - Root Handler Extraction (compile-time type-check helper)

    private func withLANHandlers<Content: View>(_ content: Content) -> some View {
        content
            .task {
                lanService.setHostingAllowed(lanHostingAllowed)
                updateLANBrowserViewSelection()
                lanService.start()
                attachScreens()
                updateLANPollingState()
                updateLANSharedTabs()
                updateSyncedTabs()
                startLANRenderUpdateLoop()
                if layoutMode != .graph {
                    startLANMirrorRefreshLoop()
                }
            }
            .onChange(of: lanHostingAllowed, initial: false) { _, enabled in
                lanService.setHostingAllowed(enabled)
                lanService.start()
                updateLANPollingState()
                updateLANSharedTabs()
                updateSyncedTabs()
                startLANRenderUpdateLoop()
            }
            .onChange(of: lanBrowserServingAllowed, initial: false) { _, _ in
                updateLANBrowserViewSelection()
                lanService.start()
                updateLANSharedTabs()
                startLANRenderUpdateLoop()
            }
            .onChange(of: tabs, initial: false) { _, _ in
                saveState.hasUnsavedChanges = true
                scheduleTabsDerivedStateUpdate()
                updateScreens()
            }
            .onChange(of: colorScheme, initial: true) { _, newValue in
                pictureColorScheme = newValue
            }
            .onChange(of: sharedRosters, initial: false) { _, _ in
                updateScreens()
            }
            .onChange(of: selectedTabIndex, initial: false) { _, _ in
                updateLANBrowserViewSelection()
            }
            .onDisappear {
                lanShareUpdateTask?.cancel()
                lanShareUpdateTask = nil
                lanRenderUpdateTask?.cancel()
                lanRenderUpdateTask = nil
                AutomationRunnerCoordinator.shared.disconnect(from: lanService)
                lanService.stop()
                lanMirrorRefreshTask?.cancel()
                lanMirrorRefreshTask = nil
                draggingLocalTabID = nil
            }
            .onChange(of: canvasBoundsStore.size, initial: false) { _, newValue in
                recomputeLANMirrorScale()
            }
            .onChange(of: lanMirrorReferenceCanvasSize, initial: false) { _, newValue in
                recomputeLANMirrorScale()
            }
            .onChange(of: selectedLANShareId, initial: false) { _, newId in
                guard let newId else {
                    lanMirrorReferenceCanvasSize = nil
                    lanMirrorScale = 1.0
                    lanRenderImage = nil
                    // The drawing loop keeps running: it makes the pictures other computers
                    // see when they mirror this one.
                    updateLANPollingState()
                    return
                }
                if let manifest = lanService.remoteTabs.first(where: { $0.shareId == newId }) {
                    lanMirrorReferenceCanvasSize = manifest.referenceCanvasSize
                } else {
                    lanMirrorReferenceCanvasSize = nil
                }
                recomputeLANMirrorScale()
                startLANRenderUpdateLoop()
                updateLANPollingState()
                if isLANMirrorTabActive {
                    Task { await refreshLANRenderOnce() }
                }
            }
            .onChange(of: lanService.pendingSyncedSnapshots.count, initial: false) { _, count in
                guard count > 0 else { return }
                applyIncomingSyncedSnapshots()
            }
            .onChange(of: lanService.hostStoppedGroupIDs, initial: false) { old, stopped in
                // Host explicitly stopped syncing — always say so, even if this computer
                // hasn't made any local edits.
                reportLostHost(of: stopped.subtracting(old), title: "Sharing Stopped")
            }
            // Queueing relies on approvePairingRequest/denyPairingRequest removing their entry
            // from pendingPairingRequests — that mutation re-fires this onChange, and since
            // pendingApprovalRequestId is cleared in the same button action, the guard below
            // then passes and surfaces the next queued device's request automatically.
            //
            // A request can ALSO be resolved by a completely different path — the Settings
            // Devices-table toggle (setDeviceEnabled) — which removes it from
            // pendingPairingRequests without going through the sheet's own onApprove/onDeny.
            // If pendingApprovalRequestId still points at that now-vanished request, it must
            // be cleared here too, or it permanently blocks the guard below from ever
            // surfacing a future request.
            .onChange(of: lanService.pendingPairingRequests, initial: false) { _, newRequests in
                if let currentId = pendingApprovalRequestId, !newRequests.contains(where: { $0.id == currentId }) {
                    pendingApprovalRequestId = nil
                }
                guard pendingApprovalRequestId == nil, let first = newRequests.first else { return }
                pendingApprovalRequestId = first.id
            }
            .onChange(of: pendingApprovalRequestId, initial: false) { _, _ in
                isPairingReviewRequested = false
            }
            .onChange(of: lanService.activePairingRequest, initial: false) { _, newValue in
                // Clear the local dismissal once the outstanding request resolves, so a
                // future request — even one that happens to equal the dismissed one
                // (same peer/reason) — isn't mistakenly hidden as already-dismissed.
                if newValue == nil {
                    dismissedActivePairingRequest = nil
                }
            }
            .onChange(of: lanService.orphanedSyncGroupIDs, initial: false) { old, newOrphaned in
                LinkedComputerPersonVariableStore.shared.update(
                    tabs: tabs,
                    disconnectedGroupIDs: newOrphaned.union(lanService.hostStoppedGroupIDs),
                    computerNamesByDeviceID: linkedComputerNamesByDeviceID
                )
                // Without the host there's nothing to choose between. It's asked again if needed
                // when the host is back.
                syncConflicts.removeAll { newOrphaned.contains($0.id) }
                postponedSyncConflicts.subtract(newOrphaned)
                // Newly orphaned groups, less those the hostStopped observer handles.
                reportLostHost(
                    of: newOrphaned.subtracting(old).subtracting(lanService.hostStoppedGroupIDs),
                    title: "Connection Lost"
                )
            }
            .onChange(of: lanService.hostStoppedGroupIDs, initial: false) { _, stoppedGroups in
                LinkedComputerPersonVariableStore.shared.update(
                    tabs: tabs,
                    disconnectedGroupIDs: lanService.orphanedSyncGroupIDs.union(stoppedGroups),
                    computerNamesByDeviceID: linkedComputerNamesByDeviceID
                )
            }
            .onChange(of: lanService.peers, initial: false) { _, _ in
                LinkedComputerPersonVariableStore.shared.update(
                    tabs: tabs,
                    disconnectedGroupIDs: lanService.orphanedSyncGroupIDs.union(lanService.hostStoppedGroupIDs),
                    computerNamesByDeviceID: linkedComputerNamesByDeviceID
                )
            }
            // Missed-push recovery: if the host is advertising an older version than we have locally,
            // our last push didn't reach them (network blip). Re-schedule the push.
            .onChange(of: lanService.peerVersionsForJoinedGroups, initial: false) { _, hostVersions in
                var needsPush = false
                for (groupID, hostVersion) in hostVersions {
                    syncRevisionLedger.note(hostVersion.revision, for: groupID)
                    // Not compared yet: which version wins is decided there.
                    guard !lanService.uncomparedSyncGroupIDs.contains(groupID) else { continue }
                    guard let tabIndex = tabs.firstIndex(where: { $0.syncGroupID == groupID && !$0.syncIsOwner }) else { continue }
                    let tab = tabs[tabIndex]
                    let localVersion = SyncedTabVersion(
                        revision: tab.syncRevision,
                        editedAt: tab.syncLastEditedAt,
                        editedByDeviceID: tab.syncLastEditedByDeviceID
                    )
                    if localVersion > hostVersion, viewModes.sends(tab, thisDeviceID: lanService.localDeviceID) {
                        needsPush = true
                    }
                }
                if needsPush {
                    // Bypass the 0.6s debounce for retries — the poll already waited ~1s
                    // and we don't want to add another delay on top.
                    syncedTabPushTask?.cancel()
                    let tabsSnapshot = tabs
                    syncedTabPushTask = Task {
                        await pushSyncedTabs(tabsSnapshot)
                    }
                }
            }
            .onChange(of: lanService.reconnectedSyncGroupIDs, initial: false) { old, reconnected in
                for groupID in reconnected.subtracting(old) {
                    guard tabs.contains(where: { $0.syncGroupID == groupID && !$0.syncIsOwner }) else { continue }
                    // The host is here: no need to wait for it any more.
                    hostLostNotices.remove(groupID)
                    Task { @MainActor in await compareWithHost(groupID: groupID) }
                }
            }
            .onChange(of: lanService.remoteTabs.map(\.shareId), initial: false) { _, newIds in
                if let selected = selectedLANShareId, !newIds.contains(selected) {
                    reportLostLANConnection(deviceName: selectedLANDeviceName ?? "the other computer")
                    selectedLANShareId = nil
                    selectedLANDeviceName = nil
                }
                if tabs.indices.contains(selectedTabIndex),
                   let shareId = tabs[selectedTabIndex].lanMirrorShareId,
                   !newIds.contains(shareId) {
                    reportLostLANConnection(
                        deviceName: tabs[selectedTabIndex].lanMirrorDeviceName
                            ?? selectedLANDeviceName
                            ?? "the other computer"
                    )
                    jumpToNearestLocalTab(from: selectedTabIndex)
                }
            }
        
    }

    /// "Connection Lost" is an alert in Edit Mode, but a non-blocking banner in Live Mode
    /// so nothing pops over a running show.
    /// Tells the person that synced tabs lost their host. Outside Live Mode the window with the
    /// choices opens (see `hostLostNotice`); in Live Mode a banner shows and the window waits.
    private func reportLostHost(of groupIDs: Set<String>, title: String) {
        let affected = tabs.compactMap(\.syncGroupID).filter(groupIDs.contains)
        guard !hostLostNotices.add(affected).isEmpty,
              LiveModeInterruptionPolicy.hostLostPresentation(isLiveMode: isLiveMode) == .banner else { return }
        let names = tabs.filter { $0.syncGroupID.map(hostLostNotices.groupIDs.contains) == true }.map(\.name)
        presentNotification(
            title: title,
            message: LiveModeInterruptionPolicy.hostLostBannerMessage(tabNames: names),
            durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
        )
    }

    private struct HostLostNotice: Identifiable {
        /// The tab's sync group.
        let id: String
        let tabName: String
        let hostName: String
    }

    /// The tab to ask about next. One at a time, and never in Live Mode.
    private var hostLostNotice: HostLostNotice? {
        guard LiveModeInterruptionPolicy.hostLostPresentation(isLiveMode: isLiveMode) == .modal else { return nil }
        for groupID in hostLostNotices.groupIDs {
            guard let tab = tabs.first(where: { $0.syncGroupID == groupID }) else { continue }
            return HostLostNotice(id: groupID, tabName: tab.name, hostName: tab.syncOwnerDeviceName)
        }
        return nil
    }

    private struct SyncConflict: Identifiable, Equatable {
        /// The tab's sync group.
        let id: String
        let tabName: String
        let hostName: String
        let hostEditedAt: Date
        let editedHereAt: Date
    }

    /// The question to show next: one at a time, after any lost host, and never in Live Mode.
    private var syncConflictToAsk: SyncConflict? {
        guard LiveModeInterruptionPolicy.syncConflictPresentation(isLiveMode: isLiveMode) == .modal,
              hostLostNotice == nil else { return nil }
        return syncConflicts.first { conflict in tabs.contains { $0.syncGroupID == conflict.id } }
    }

    private func reportLostLANConnection(deviceName: String) {
        switch LiveModeInterruptionPolicy.connectionLostPresentation(isLiveMode: isLiveMode) {
        case .modal:
            lostLANDeviceName = deviceName
            showLostLANAlert = true
        case .banner:
            presentNotification(
                title: "Connection Lost",
                message: "Lost connection to \(deviceName)",
                durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
            )
        }
    }

    private func withModeAndCanvasHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: isLiveMode, initial: false) { _, newValue in
                NotificationCenter.default.post(
                    name: .relayLiveModeDidChange,
                    object: nil,
                    userInfo: ["isLiveMode": newValue]
                )
                foldAllTiles()
                if newValue {
                    armDbReadersForLiveMode()
                }
                updateOffTabTiles()
                #if os(macOS)
                ScreensController.shared.update(mainIsLive: newValue)
                #endif
#if os(macOS)
                // Takes effect immediately when already full screen, otherwise once the
                // (animated) full-screen transition for Live Mode finishes. The controller
                // tracks the dashboard's own window (see HostingWindowReader below).
                liveModeMenuBarController.update(isLiveMode: newValue)
#endif
                liveModeChromeRevealWorkItem?.cancel()
                liveModeChromeRevealWorkItem = nil
                liveModeChromeHideWorkItem?.cancel()
                liveModeChromeHideWorkItem = nil
                isHoveringLiveModeChrome = false
                isLiveModeChromeInteracting = false
                isLiveModeChromeVisible = false
                liveModeReloadToken = UUID()
                lastObservedScheduleActivationKey = nil
                if newValue {
                    disableWebpageViewportBypass()
                }
                withAnimation(.easeInOut(duration: 0.25)) {
                    if newValue {
                        isInspectorVisible = false
                        isTileOverviewVisible = false
                        editingTileID = nil
                        overviewSelectionAnchorID = nil
                    }

                    let caption = newValue ? "Live Mode" : "Edit Mode"
                    modeBannerText = caption
                    modeBannerSubtitle = nil
                    modeBannerVisible = true

                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        if modeBannerText == caption {
                            modeBannerVisible = false
                        }
                    }
                }
                if newValue {
                    evaluateTabSchedule()
                }
            }
            .onChange(of: canvasBoundsStore.size, initial: false) { _, _ in
                clampGuidesToCanvasBounds()
            }
            .onChange(of: isInspectorVisible, initial: false) { _, newIsVisible in
                updateLANPollingState()
                // When inspector closes, push presence immediately so peers see the ring
                // even if tabs haven't changed since the last push (e.g. no module data).
                if !newIsVisible {
                    applyHeldSyncedSnapshots()
                    scheduleSyncedTabPushDebounced()
                    endTypingIfTextBoxWentAway()
                }
            }
            .onChange(of: freshTileFootprint, initial: false) { _, _ in
                refitFreshTileIfNeeded()
            }
            .onChange(of: editingTileID, initial: false) { _, newID in
                if freshTilePlacement?.tileID != newID {
                    freshTilePlacement = nil
                }
                applyHeldSyncedSnapshots()
                syncWebpageViewportBypassSelectionState()
                let groupID = tabs.indices.contains(selectedTabIndex)
                    ? tabs[selectedTabIndex].syncGroupID : nil
                lanService.setLocalPresence(tileID: newID, groupID: groupID, selectedTileIDs: Array(selectedTileIDs))
                schedulePresencePushDebounced()
                if let tileID = newID, let gid = groupID {
                    lastSyncedEditingTileID = tileID
                    lastSyncedEditingGroupID = gid
                }
            }
            .onChange(of: isDraggingTilesOnCanvas, initial: false) { _, dragging in
                updateLANPollingState()
                if !dragging {
                    scheduleLANShareUpdateDebounced()
                    scheduleSyncedTabPushDebounced()
                }
            }
            .onChange(of: selectedTileIDs, initial: false) { _, newIDs in
                syncWebpageViewportBypassSelectionState()
                let groupID = tabs.indices.contains(selectedTabIndex)
                    ? tabs[selectedTabIndex].syncGroupID : nil
                if groupID != nil {
                    lanService.setLocalPresence(tileID: editingTileID, groupID: groupID, selectedTileIDs: Array(newIDs))
                    schedulePresencePushDebounced()
                }
            }
            .onChange(of: selectedTabIndex, initial: false) { _, _ in
                selectedTileIDs.removeAll()
                selectedGraphNodeCount = 0
                overviewSelectionAnchorID = nil
                editingTileID = nil
                selectionSource = .canvas
                groupSelectionColor = nil
                isInspectorVisible = false
                disableWebpageViewportBypass()
                updateLANPollingState()
                presentLiveModeTabChangeNotification()
                lanService.setLocalPresence(tileID: nil, groupID: nil, selectedTileIDs: [])
                schedulePresencePushDebounced()
                lastSyncedEditingTileID = nil
                lastSyncedEditingGroupID = nil
                if isLANMirrorTabActive {
                    Task { await refreshLANRenderOnce() }
                }
            }
            .onChange(of: sharedRosters, initial: false) { _, newValue in
                let syncedTabs = refreshingSharedRosterCopies(
                    Self.syncLegacyRosterFields(tabs: tabs, rosters: newValue), previous: tabs, rosters: newValue)
                if syncedTabs != tabs {
                    tabs = syncedTabs
                }
            }
            .onAppear {
                // The other tab-change handlers only run on change: do the first pass now.
                runTabsDerivedStateUpdate(force: true)
            }
            .onChange(of: showingPCOConfigForTab, initial: false) { _, isPresented in
                configurePCOAutoAdvanceCoordinator()
                guard !isPresented else { return }
                lastObservedScheduleActivationKey = nil
                evaluateTabSchedule()
            }
            .onChange(of: universalGraph, initial: false) { _, newGraph in
                graphAutomationRuntime.setUniversalGraph(newGraph)
                SharedValueSourceCoordinator.shared.updateUniversalGraph(newGraph)
                refreshRunnerFingerprint(universalGraph: newGraph)
                syncAutomationRunner(graph: newGraph)
            }
            .onReceive(lanService.$peers) { peers in
                syncAutomationRunner(peers: peers)
            }
            .onReceive(lanService.$lastBrowseUpdateAt) { browsedAt in
                // A just-opened dashboard holds until the network first answers.
                syncAutomationRunner(browsedAt: browsedAt)
            }
            .onReceive(lanService.$silentAutomationPeerIDs.dropFirst()) { _ in
                // A computer stopped answering (or answers again): decide again.
                DispatchQueue.main.async { syncAutomationRunner() }
            }
            .onReceive(lanService.$automationPeerHealth.dropFirst()) { _ in
                // A computer said whether it trusts this one, or which Relay it runs.
                DispatchQueue.main.async { syncAutomationRunner() }
            }
            .onReceive(lanService.$pairedDevices.dropFirst()) { _ in
                // Linked or unlinked here: only linked computers hold this one.
                DispatchQueue.main.async { syncAutomationRunner() }
            }
            .onChange(of: lanSharingEnabled, initial: false) { _, _ in
                // Off: tells the computers with a tab of this one open. On: offers it again.
                updateSyncedTabs()
                syncAutomationRunner()
            }
            .onReceive(SharedSecondTicker.shared.publisher) { _ in
                SharedValueSourceCoordinator.shared.updateTabs(
                    tabs,
                    disconnectedGroupIDs: lanService.orphanedSyncGroupIDs.union(lanService.hostStoppedGroupIDs)
                )
                evaluateTabSchedule()
            }
            .onAppear {
                SharedValueSourceCoordinator.shared.updateUniversalGraph(universalGraph)
                syncAutomationRunner()
                configurePCOAutoAdvanceCoordinator()
                evaluateTabSchedule()
            }
            .onChange(of: isTextInputActive, initial: false) { _, active in
                // Changes are held while typing: send them, and the Mirror list, once it ends.
                if !active {
                    scheduleLANShareUpdateDebounced()
                    scheduleSyncedTabPushDebounced()
                }
            }
    }

    private func withSheets<Content: View>(_ content: Content) -> some View {
        content
            .sheet(isPresented: $showingPCOConfigForTab) {
                if let configTabID = selectedTabSafe?.id, let configTabBinding = selectedTabBindingSafe {
                    DashboardTabSettingsView(
                        tab: configTabBinding,
                        onSetViewOnly: { viewOnly in
                            guard let index = DashboardTabIdentityMutation.index(of: configTabID, in: tabs) else { return }
                            setViewOnly(viewOnly, forTabAt: index)
                        },
                        onMakeSyncedTab: {
                            guard let index = DashboardTabIdentityMutation.index(of: configTabID, in: tabs) else {
                                RelayDiagnosticsStore.shared.incrementCounter("ui.pcoConfig.makeSyncedTab.rejected")
                                return
                            }
                            makeSyncedTab(at: index)
                        },
                        onStopSyncingTab: {
                            guard let index = DashboardTabIdentityMutation.index(of: configTabID, in: tabs) else {
                                RelayDiagnosticsStore.shared.incrementCounter("ui.pcoConfig.stopSyncingTab.rejected")
                                return
                            }
                            stopSyncingTab(at: index)
                        },
                        onResizeCanvas: { newSize in
                            pendingCanvasSizeTabIndex = nil
                            applyCanvasSizeChange(newSize, purpose: .resizeCurrent)
                        }
                    )
                        .environmentObject(lanService)
                        .onAppear {
                            lanService.setPollingOverrideDisabled(true)
                            print("[PCO] Config: sheet opened")
                            Self.log.info("Config: sheet opened")
                        }
                        .onDisappear {
                            lanService.setPollingOverrideDisabled(false)
                            print("[PCO] Config: sheet closed")
                            Self.log.info("Config: sheet closed")
                        }
                } else {
                    Text("No tab selected.")
                        .padding()
                        .onAppear {
                            lanService.setPollingOverrideDisabled(true)
                            print("[PCO] Config: sheet opened (no tab)")
                            Self.log.info("Config: sheet opened (no tab)")
                        }
                        .onDisappear {
                            lanService.setPollingOverrideDisabled(false)
                            print("[PCO] Config: sheet closed (no tab)")
                            Self.log.info("Config: sheet closed (no tab)")
                        }
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showingSharedValues) {
                SharedValuesWindow()
            }
            #endif
            .sheet(isPresented: $showingRosters) {
                DashboardRostersManagerView(
                    rosters: $sharedRosters,
                    tabs: $tabs,
                    selectedTabIndex: $selectedTabIndex
                )
            }
            .sheet(isPresented: $showingSettings, onDismiss: {
                settingsInitialSelection = .general
            }) {
                DashboardSettingsView(initialSelection: settingsInitialSelection)
                    .environmentObject(lanService)
                    .sheet(item: Binding<PairingSheetKind?>(
                        get: {
                            if let requestId = pendingApprovalRequestId,
                               let request = lanService.pendingPairingRequests.first(where: { $0.id == requestId }) {
                                return .approval(request)
                            }
                            if let outgoing = lanService.activePairingRequest,
                               outgoing != dismissedActivePairingRequest {
                                return .waiting(outgoing)
                            }
                            return nil
                        },
                        set: { newValue in
                            guard newValue == nil else { return }
                            if let requestId = pendingApprovalRequestId,
                               lanService.pendingPairingRequests.contains(where: { $0.id == requestId }) {
                                pendingApprovalRequestId = nil
                            } else {
                                dismissedActivePairingRequest = lanService.activePairingRequest
                            }
                        }
                    )) { kind in
                        pairingSheetContent(for: kind)
                    }
            }
            .sheet(isPresented: $showingKeyboardShortcuts) {
                DashboardKeyboardShortcutsView()
            }
            .sheet(isPresented: $showingLearnRelay, onDismiss: {
                learnInitialLessonID = nil
                // Show Me runs after the sheet has gone, so a Settings sheet or spotlight can
                // present cleanly.
                if let pending = pendingLearnShowMe {
                    pendingLearnShowMe = nil
                    performLearnShowMe(pending)
                }
            }) {
                LearnRelayView(
                    progress: learnProgress,
                    initialLessonID: learnInitialLessonID,
                    onShowMe: { lesson, showMe in
                        pendingLearnShowMe = PendingLearnShowMe(lessonID: lesson.id, showMe: showMe)
                        showingLearnRelay = false
                    },
                    onClose: { showingLearnRelay = false }
                )
            }
            .sheet(
                isPresented: $showExternalDevicesSettingsSheet,
                onDismiss: {
                    // Reset deep-link state so the next open behaves predictably.
                    externalDevicesInitialSelection = nil
                    externalDevicesEntryMode = .full
                }
            ) {
                ExternalDevicesSettingsView(
                    initialDeviceID: externalDevicesInitialSelection,
                    entryMode: externalDevicesEntryMode
                )
                .environmentObject(lanService)
            }
            .sheet(isPresented: $isShowingNewDashboardSizePrompt) {
                DashboardCanvasSizePromptView(
                    store: canvasBoundsStore,
                    isPresented: $isShowingNewDashboardSizePrompt,
                    purpose: dashboardCanvasSizePromptPurpose,
                    onResetToDocumentDefault: pendingCanvasSizeTabIndex.map { tabIdx in
                        {
                            if self.tabs.indices.contains(tabIdx) {
                                self.tabs[tabIdx].canvasSize = nil
                            }
                            self.pendingCanvasSizeTabIndex = nil
                            self.saveState.hasUnsavedChanges = true
                            self.scheduleTabsSaveDebounced()
                        }
                    }
                ) { newSize in
                    applyCanvasSizeChange(newSize, purpose: dashboardCanvasSizePromptPurpose)
                }
            }
            .sheet(isPresented: $onboardingWizardController.isPresented) {
                OnboardingWizardView(
                    controller: onboardingWizardController,
                    onCreateDashboard: handleOnboardingWizardCompletion
                )
                // Add by IP opens the External Devices editor, which reads LAN sharing.
                .environmentObject(lanService)
            }
            .onReceive(NotificationCenter.default.publisher(for: .relayStartOnboardingWizard)) { _ in
                onboardingWizardController.start()
            }
            .sheet(isPresented: $showingTileGroupSheet, onDismiss: {
                tileGroupName = ""
                editingTileGroupID = nil
                editingTileGroupTileIDs.removeAll()
                tileGroupSheetMode = .create
                isTextInputActive = false
            }) {
                TileGroupCreateSheet(
                    name: $tileGroupName,
                    color: $tileGroupColor,
                    selectedCount: tileGroupSheetSelectedCount,
                    isEditing: tileGroupSheetMode == .edit,
                    tab: tileGroupSheetTab,
                    availableTiles: tileGroupAvailableTiles,
                    selectedTileIDs: $editingTileGroupTileIDs,
                    onCommit: {
                        switch tileGroupSheetMode {
                        case .create:
                            createTileGroup(name: tileGroupName, color: tileGroupColor)
                        case .edit:
                            if let groupId = editingTileGroupID {
                                updateTileGroup(
                                    id: groupId,
                                    name: tileGroupName,
                                    color: tileGroupColor,
                                    tileIDs: editingTileGroupTileIDs
                                )
                            }
                        }
                        tileGroupName = ""
                        editingTileGroupID = nil
                        editingTileGroupTileIDs.removeAll()
                        tileGroupSheetMode = .create
                        showingTileGroupSheet = false
                    },
                    onCancel: {
                        tileGroupName = ""
                        editingTileGroupID = nil
                        editingTileGroupTileIDs.removeAll()
                        tileGroupSheetMode = .create
                        isTextInputActive = false
                        showingTileGroupSheet = false
                    }
                )
            }
            .onChange(of: showingPCOConfigForTab, initial: false) { _, isPresented in
                updateLANPollingState()
                // A tab renamed in Tab Settings shows its new name under Mirror once it closes.
                if !isPresented {
                    scheduleLANShareUpdateDebounced()
                    scheduleSyncedTabPushDebounced()
                }
            }
            .onChange(of: showingSettings, initial: false) { _, _ in
                updateLANPollingState()
            }
            .onChange(of: showingKeyboardShortcuts, initial: false) { _, _ in
                updateLANPollingState()
            }
            .onChange(of: showExternalDevicesSettingsSheet, initial: false) { _, _ in
                updateLANPollingState()
            }
    }

    private func withPCOHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: selectedTabSafe?.serviceTypeID, initial: false) { _, newMode in
                if hasSelectedTab { startPCORefreshAnimation() }
            }
            .onChange(of: selectedTabSafe?.planID, initial: false) { _, newMode in
                if hasSelectedTab { startPCORefreshAnimation() }
            }
            .onChange(of: selectedTabSafe?.pcoAllPositionAssignments, initial: false) { _, newMode in
                if isPCORefreshing {
                    isPCORefreshing = false
                    refreshPCOModulesForSelectedTab()
                }
            }
            .onChange(of: selectedTabSafe?.pcoPositionAssignments, initial: false) { _, newMode in
                if isPCORefreshing {
                    isPCORefreshing = false
                    refreshPCOModulesForSelectedTab()
                }
            }
    }

    private func configurePCOAutoAdvanceCoordinator() {
        pcoAutoAdvanceCoordinator.configure(
            tabs: tabs,
            isPaused: showingPCOConfigForTab,
            onAdvance: { tabID, update in
                applyPCOAutoAdvance(update, to: tabID)
            }
        )
    }

    private func applyPCOAutoAdvance(_ update: PCOAutoAdvanceUpdate, to tabID: UUID) {
        guard let tabIndex = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        guard tabs[tabIndex].planID != update.planID else { return }

        tabs[tabIndex].planID = update.planID
        tabs[tabIndex].planTitle = update.planTitle
        tabs[tabIndex].planDateLabel = update.planDateLabel
        tabs[tabIndex].pcoAllPositionAssignments = update.allPositionAssignments
        tabs[tabIndex].pcoPositionAssignmentCandidates = update.positionAssignmentCandidates
        tabs[tabIndex].pcoPositionToTeamName = update.positionToTeamName
        tabs[tabIndex].pcoTeamPositionsByTeamName = update.teamPositionsByTeamName
        tabs[tabIndex].pcoRundownSnapshotTitles = update.rundownSnapshotTitles
        tabs[tabIndex].pcoSnapshotKey = update.snapshotKey
        tabs[tabIndex].pcoCachedRundownRows = update.cachedRundownRows
        tabs[tabIndex].pcoCachedTeamAssignments = update.cachedTeamAssignments
        tabs[tabIndex].pcoServiceWindows = update.serviceWindows

        saveTabs()

        if tabIndex == selectedTabIndex {
            startPCORefreshAnimation()
        }
    }

    /// Tells `AutomationRunnerCoordinator` which dashboard is open here and what the other
    /// Relays on the network say, so only one computer runs a dashboard's automations.
    /// `peers`, `graph` and `browsedAt` come from their change handlers, which run before the new
    /// value is stored.
    private func syncAutomationRunner(
        peers: [LANSharedTabsService.Peer]? = nil,
        graph: DashboardGraph?? = nil,
        browsedAt: Date?? = nil
    ) {
        let coordinator = AutomationRunnerCoordinator.shared
        // Says this computer's claim and carries trigger hand-offs through this window's service,
        // unless another open window already does (it lets go when it closes).
        coordinator.connect(to: lanService)
        if coordinator.isConnected(to: lanService) {
            coordinator.makeSeparate = { makeDashboardSeparate() }
        }
        // The shared graph and each tab's own graph that run here (per-tab automation too).
        let parts = AutomationDashboardIdentity.parts(tabs: tabs, universalGraph: graph ?? universalGraph)
        coordinator.update(
            deviceID: lanService.localDeviceID,
            dashboardID: AutomationDashboardIdentity.dashboardID(of: parts),
            fingerprint: runnerFingerprint,
            // Empty while sharing is off, and without computers that stopped answering.
            peers: lanService.automationAnnouncements(from: peers),
            // Sharing off: no one else to wait for.
            discovering: lanSharingEnabled,
            browsedAt: browsedAt ?? lanService.lastBrowseUpdateAt
        )
    }

    /// Works out the shape of the automations that run here (`AutomationDashboardIdentity`)
    /// when they change, off the main thread and a moment later, then says it on the network.
    private func refreshRunnerFingerprint(universalGraph newGraph: DashboardGraph?? = nil) {
        let parts = AutomationDashboardIdentity.parts(tabs: tabs, universalGraph: newGraph ?? universalGraph)
        guard parts != runnerFingerprintParts else { return }
        runnerFingerprintParts = parts
        // Until it's worked out, an old one would show a version difference that isn't there.
        runnerFingerprint = nil
        runnerFingerprintGeneration &+= 1
        let generation = runnerFingerprintGeneration
        Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let fingerprint = AutomationDashboardIdentity.fingerprint(of: parts)
            await MainActor.run {
                guard generation == runnerFingerprintGeneration else { return }
                runnerFingerprint = fingerprint
                syncAutomationRunner()
            }
        }
    }

    /// "Make This a Separate Dashboard": new ids for the automations that run here, so linked
    /// computers with the original open no longer hold for this one (or this one for them).
    private func makeDashboardSeparate() {
        var newTabs = tabs
        var newGraph = universalGraph
        AutomationDashboardIdentity.separate(tabs: &newTabs, universalGraph: &newGraph)
        if newTabs != tabs { tabs = newTabs }
        if newGraph != universalGraph { universalGraph = newGraph }
        syncAutomationRunner(graph: .some(newGraph))
    }

    /// The effective automation graph for a tab: shared `universalGraph` in universal mode,
    /// the tab's own graph in per-tab mode.
    private func effectiveGraphForTab(at idx: Int) -> DashboardGraph? {
        guard tabs.indices.contains(idx) else { return nil }
        return AutomationScopeResolver.effectiveGraph(tab: tabs[idx], universalGraph: universalGraph)
    }

    /// Read-modify-write the effective automation graph for a tab, writing back to the correct
    /// store (universalGraph in universal mode, tab.graph in per-tab mode). Mirrors resolvedGraphTabBinding
    /// so direct graph edits don't bypass universalGraph.
    private func mutateEffectiveGraph(forTabAt idx: Int, _ body: (inout DashboardGraph) -> Void) {
        guard tabs.indices.contains(idx) else { return }
        if tabs[idx].automationMode == .universal {
            guard var g = universalGraph else { return }
            body(&g)
            universalGraph = g
        } else {
            guard var g = tabs[idx].graph else { return }
            body(&g)
            tabs[idx].graph = g
        }
    }


    private func withLayoutModeHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: layoutMode, initial: false) { _, newMode in
                let isGraph = (newMode == .graph)

                lanService.setPollingEnabled(!isGraph)

                if isGraph {
                    lanMirrorRefreshTask?.cancel()
                    lanMirrorRefreshTask = nil
                } else {
                    if selectedLANShareId != nil {
                        startLANMirrorRefreshLoop()
                    }
                }

                isAddMenuOpen = false
                if isGraph {
                    syncGraphSnapshotsForSelectedTab()
                } else {
                    graphTilesSnapshot = []
                    graphOtherBoardTabs = []
                    rundownTitlesSnapshot = []
                }

                NotificationCenter.default.post(
                    name: DashboardRootView.graphModeChangedNotification,
                    object: nil,
                    userInfo: ["isGraph": isGraph]
                )
            }
    }

    // MARK: - Edit / View

    /// A tab nobody can change here: a mirror, or a shared tab this computer only views.
    private func isReadOnly(_ tab: DashboardTab) -> Bool {
        tab.lanMirrorShareId != nil || viewModes.isViewOnly(tab)
    }

    private var isSelectedTabReadOnly: Bool {
        selectedTabSafe.map(isReadOnly) ?? false
    }

    private var isSelectedTabViewOnly: Bool {
        selectedLANShareId == nil && (selectedTabSafe.map(viewModes.isViewOnly) ?? false)
    }

    /// Automation of a tab that's only viewed. A host's is on the board its other tabs use too,
    /// so that stays open.
    private var isAutomationViewOnly: Bool {
        isSelectedTabViewOnly && !(selectedTabSafe.map(GraphBoardTabs.isOnSharedBoard) ?? false)
    }

    private func setViewOnly(_ viewOnly: Bool, forTabAt index: Int) {
        guard tabs.indices.contains(index), let groupID = tabs[index].syncGroupID else { return }
        if viewOnly, index == selectedTabIndex { clearSelectionForViewSwitch() }
        // After a text field that was being edited has handed over what was typed.
        DispatchQueue.main.async {
            // What was changed up to now counts as edits, and is sent.
            flushTabsDerivedStateUpdate()
            viewModes.setViewOnly(viewOnly, groupID: groupID)
            // Anything that drifted here while viewing gives way to the host's version.
            if !viewOnly, joinedTabIndex(groupID: groupID) != nil {
                Task { @MainActor in await compareWithHost(groupID: groupID) }
            }
        }
    }

    /// Nothing stays selected or open for editing on a tab that's only viewed, however it got
    /// selected.
    private func withViewOnlyHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: isSelectedTabViewOnly, initial: true) { _, viewOnly in
                if viewOnly { clearSelectionForViewSwitch() }
            }
            .onChange(of: selectedTileIDs) { _, ids in
                if isSelectedTabViewOnly, !ids.isEmpty { selectedTileIDs.removeAll() }
            }
            .onChange(of: editingTileID) { _, id in
                if isSelectedTabViewOnly, id != nil { editingTileID = nil }
            }
            .onChange(of: isInspectorVisible) { _, isVisible in
                if isSelectedTabViewOnly, isVisible { isInspectorVisible = false }
            }
    }

    private func clearSelectionForViewSwitch() {
        #if os(macOS)
        NSApp.keyWindow?.makeFirstResponder(nil)
        #elseif os(iOS)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
        selectedTileIDs.removeAll()
        overviewSelectionAnchorID = nil
        editingTileID = nil
        isInspectorVisible = false
    }

    private func withGraphSnapshotHandlers<Content: View>(_ content: Content) -> some View {
        content
            .onChange(of: selectedTabIndex, initial: false) { _, _ in
                syncActiveCanvasDiagnostics()
                if layoutMode == .graph {
                    syncGraphSnapshotsForSelectedTab()
                }
                updateHiddenTilesFlag()
            }
            .onChange(of: selectedTabSafe?.tiles.map(\.id) ?? [], initial: false) { _, _ in
                syncActiveCanvasDiagnostics()
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.serviceTypeID, initial: false) { _, _ in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.planID, initial: false) { _, _ in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.serviceTimeName, initial: false) { _, _ in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.teamName, initial: false) { _, _ in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.pcoSnapshotKey, initial: false) { _, _ in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
            }
            .onChange(of: selectedTabSafe?.pcoRundownSnapshotTitles ?? [], initial: false) { _, newValue in
                guard layoutMode == .graph else { return }
                syncGraphSnapshotsForSelectedTab()
                NotificationCenter.default.post(
                    name: .relayPCOItemDidChange,
                    object: nil,
                    userInfo: ["titles": newValue]
                )
            }
            .onAppear {
                updateHiddenTilesFlag()
                syncActiveCanvasDiagnostics()
            }
    }

    private func syncGraphSnapshotsForSelectedTab() {
        guard tabs.indices.contains(selectedTabIndex) else {
            graphTilesSnapshot = []
            graphOtherBoardTabs = []
            rundownTitlesSnapshot = []
            return
        }

        graphTilesSnapshot = tabs[selectedTabIndex].tiles
        graphOtherBoardTabs = GraphBoardTabs.others(in: tabs, selectedTabId: tabs[selectedTabIndex].id)
        rundownTitlesSnapshot = snapshotRundownTitles(for: tabs[selectedTabIndex])
    }
    
    // MARK: - Persisted Settings

    @AppStorage("gridBackgroundOpacity") private var gridBackgroundOpacity: Double = 0.35
    @AppStorage("lan_sharing_enabled") private var lanSharingEnabled: Bool = true
    @AppStorage("lan_browser_view_only_enabled") private var lanBrowserViewOnlyEnabled: Bool = false
    private var lanHostingAllowed: Bool { lanSharingEnabled }
    private var lanBrowserServingAllowed: Bool { lanBrowserViewOnlyEnabled || lanHostingAllowed }
    // MARK: - Center Canvas Layers

    /// Full-screen background with context menu, selection gestures, and drag-to-select.
    /// When the empty canvas last saw a double-tap. The single-tap handlers run
    /// simultaneously with the double-tap, and SwiftUI doesn't order the two on the
    /// second tap, so the single tap skips itself just after a double-tap rather
    /// than undoing it (deselecting the new tile, or re-hiding the live menu).
    @State private var lastCanvasDoubleTapAt: Date = .distantPast

    private var canvasDoubleTapJustHappened: Bool {
        Date().timeIntervalSince(lastCanvasDoubleTapAt) < 0.4
    }

    @ViewBuilder
    private func canvasBackgroundView() -> some View {
        if isLiveMode {
            // A double-tap never exits Live Mode (a stray touch mid-show must not drop the
            // operator out of it); leaving goes only through the explicit control or Cmd+L.
            // Single taps act immediately rather than waiting out a double-tap window.
            Color.black
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture {
                    guard isLiveModeChromeVisible, !canvasDoubleTapJustHappened else { return }
                    hideLiveModeChromeImmediately()
                }
                #if os(iOS)
                // iPad: a double-tap on empty canvas brings back the hidden live menu
                // (the visible top handle does the same). As a simultaneous gesture it
                // doesn't delay the single tap above.
                .simultaneousGesture(
                    TapGesture(count: 2).onEnded {
                        guard isIPad, !isLiveModeChromeVisible else { return }
                        lastCanvasDoubleTapAt = Date()
                        showLiveModeChrome()
                        scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
                    }
                )
                #endif
        } else {
            Color.black
                .ignoresSafeArea()
                .contentShape(Rectangle()) // ensure the whole canvas is clickable

                // Double-tap: clear selection/inspector and add a tile where you tapped.
                .onTapGesture(count: 2) { location in
                    guard !isSelectedTabReadOnly else { return }
                    lastCanvasDoubleTapAt = Date()
                    selectedTileIDs.removeAll()
                    editingTileID = nil
                    isInspectorVisible = false

                    addEmptyTile(atViewportPoint: location, openModuleCatalog: true)
                }
                #if os(macOS)
                // Remembered for the right-click menu's Add Tile (and Paste), which SwiftUI
                // doesn't hand a location.
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        canvasPointer.viewportLocation = location
                        canvasPointer.isOverEmptyCanvas = true
                    case .ended:
                        // Keep the spot: a right-click menu ends the hover before its
                        // Add Tile runs.
                        canvasPointer.isOverEmptyCanvas = false
                    }
                }
                #endif
                // Single click: clear selection and close the inspector immediately. A
                // simultaneous gesture fires on the first tap instead of waiting for the
                // double-tap above to fail (which lagged every deselect).
                .simultaneousGesture(
                    TapGesture().onEnded {
                        guard !canvasDoubleTapJustHappened else { return }
                        editingTileID = nil
                        isInspectorVisible = false
                        selectedTileIDs.removeAll()
                    }
                )
                #if os(iOS)
                .modifier(canvasHardwareKeyboardCommands)
                #endif
                .simultaneousGesture(
                    DragGesture()
                        .onChanged { value in
                            guard !isViewportGestureActive else { return }
                            if selectionStartPoint == nil {
                                // Check for a guide FIRST, before the resize-halo check below.
                                // Guides are commonly placed right at a tile's edge (that's the
                                // point of a guide) — exactly where a resize halo also sits — so
                                // checking the halo first was silently suppressing this hint any
                                // time a guide happened to coincide with a selected tile's resize
                                // zone. Either check already prevents a marquee from starting, so
                                // reordering doesn't change that behavior, only which early-return
                                // gets hit first.
                                if let guide = guideAtPoint(viewportPoint: value.startLocation) {
                                    if !ModifierTracker.shared.isModifierPressed {
                                        NotificationCenter.default.post(name: NSNotification.Name("ShowGuideModifierClue"), object: guide.id)
                                        return
                                    }
                                }

                                // Don't start a marquee if the click lands inside a selected tile's
                                // resize-handle halo. The cursor already shows the resize affordance
                                // for ~14pt outside the tile edge, and starting a marquee there
                                // contradicts that hint.
                                if isPointInResizeHaloOfSelectedTile(viewportPoint: value.startLocation) {
                                    return
                                }

                                selectionStartPoint = value.startLocation
                            }
                            selectionCurrentPoint = value.location
                        }
                        .onEnded { value in
                            guard !isViewportGestureActive else { return }
                            selectionCurrentPoint = value.location
                            if let rect = selectionRectCanvas {
                                updateSelection(with: rect)
                            }
                            selectionStartPoint = nil
                            selectionCurrentPoint = nil
                        }
                )
                // Right-click (long-press on iPad) on empty canvas. Tiles and guides sit above
                // this background with their own context menus, so they keep theirs.
                .contextMenu {
                    canvasBackgroundContextMenu()
                }
        }
    }

    /// Empty-canvas context menu (edit mode only; Live Mode uses the other branch above).
    @ViewBuilder
    private func canvasBackgroundContextMenu() -> some View {
        let isMirrorTab = selectedLANShareId != nil || isSelectedTabReadOnly

        Button {
            // Same as double-clicking the canvas, at the spot that was right-clicked.
            selectedTileIDs.removeAll()
            editingTileID = nil
            isInspectorVisible = false
            addEmptyTile(atViewportPoint: canvasPointer.viewportLocation, openModuleCatalog: true)
        } label: {
            Label("Add Tile", systemImage: "plus")
        }
        .disabled(isMirrorTab)

        // At the spot that was right-clicked (pointer), or a free spot (touch).
        DashboardPasteMenuItem(isAvailable: { !isMirrorTab && DashboardClipboard.hasTiles }) {
            pasteTiles()
        }

        Button {
            selectAllTiles()
        } label: {
            Label("Select All", systemImage: "checkmark.circle")
        }
        .disabled(isMirrorTab || (selectedTabSafe?.tiles.isEmpty ?? true))

        Divider()

        Toggle(isOn: $showGridEnabled) {
            Label("Show Grid", systemImage: "grid")
        }
        Toggle(isOn: $snapToGridEnabled) {
            Label("Snap to Grid", systemImage: "dot.square")
        }
        Toggle(isOn: $showGuidesEnabled) {
            Label("Show Guides", systemImage: "ruler")
        }

        Divider()

        Button {
            presentCanvasSizeForTab(at: selectedTabIndex)
        } label: {
            Label("Canvas Size…", systemImage: "aspectratio")
        }
        .disabled(isMirrorTab)
    }

    /// True when `viewportPoint` lands inside a resize handle's hit area on any
    /// currently-selected tile. Uses the same layout, zoom-scaled radius and
    /// group-mode filter as `DashboardResizeInteractionSurface`, so the marquee
    /// gesture defers to resizes exactly where the resize cursor is shown.
    private func isPointInResizeHaloOfSelectedTile(viewportPoint: CGPoint) -> Bool {
        guard !isLiveMode, !selectedTileIDs.isEmpty,
              let selectedTab = selectedTabSafe else { return false }

        let zoom = max(0.0001, canvasViewportZoom)
        let canvasPoint = CGPoint(
            x: (viewportPoint.x - canvasViewportPan.width) / zoom,
            y: (viewportPoint.y - canvasViewportPan.height) / zoom
        )
        // A multi-selection resizes as a group with only the top/bottom handles.
        let allowedOrientations: Set<ResizeHandleOrientation>? =
            selectedTileIDs.count > 1 ? [.vertical, .verticalTop] : nil

        // A folded tile shows no resize handles.
        for tile in selectedTab.tiles where selectedTileIDs.contains(tile.id)
            && !TileFoldLayout.isFolded(tile, openTileIDs: tileFoldState.openTileIDs) {
            let size = effectiveSize(for: tile)
            let localPoint = CGPoint(
                x: canvasPoint.x - tile.offset.width,
                y: canvasPoint.y - tile.offset.height
            )
            let hitRadius = DashboardTileResizeHitTarget.hitRadius(viewportZoom: zoom, tileSize: size)
            if DashboardTileResizeHandleLayout(size: size).closestHandle(
                to: localPoint,
                within: hitRadius,
                allowedOrientations: allowedOrientations
            ) != nil {
                return true
            }
        }
        return false
    }

    /// Returns the guide underneath the viewport point if one exists.
    private func guideAtPoint(viewportPoint: CGPoint) -> CanvasGuide? {
        guard showGuidesEnabled, !isLiveMode, let guides = selectedTabGuidesBindingSafe?.wrappedValue else { return nil }
        
        let zoom = max(0.0001, canvasViewportZoom)
        let canvasPoint = CGPoint(
            x: (viewportPoint.x - canvasViewportPan.width) / zoom,
            y: (viewportPoint.y - canvasViewportPan.height) / zoom
        )
        
        // Hit tolerance is 20px visually, so 20 / zoom in canvas points
        let hitTolerance = 20 / zoom
        
        for guide in guides {
            switch guide.orientation {
            case .vertical:
                print("[guideAtPoint] vertical guide at \(guide.position), diff: \(abs(guide.position - canvasPoint.x))")
                if abs(guide.position - canvasPoint.x) <= hitTolerance {
                    return guide
                }
            case .horizontal:
                print("[guideAtPoint] horizontal guide at \(guide.position), diff: \(abs(guide.position - canvasPoint.y))")
                if abs(guide.position - canvasPoint.y) <= hitTolerance {
                    return guide
                }
            }
        }
        return nil
    }

    /// Optional grid-only layer (no guides). Grid should sit behind tiles.
    @ViewBuilder
    private func gridLayer() -> some View {
        // If the user ever saved 0.0 by accident, keep the grid visible by clamping.
        let effectiveOpacity = max(gridBackgroundOpacity, 0.05)

        if showGridEnabled && !isLiveMode {
            GeometryReader { geo in
                GridBackground(
                    gridSize: CGFloat(gridSizeSetting),
                    lineOpacity: effectiveOpacity
                )
                // Match the user-defined canvas bounds; fall back to the viewport size
                // during the first layout pass when canvasSize may be zero.
                .frame(
                    width: canvasSize.width > 0 ? canvasSize.width : geo.size.width,
                    height: canvasSize.height > 0 ? canvasSize.height : geo.size.height,
                    alignment: .topLeading
                )
                .clipped()
                .allowsHitTesting(false)
            }
            .zIndex(-1)
        }
    }
    /// Guides layer, in canvas points, drawn above the tiles inside the canvas viewport host.
    ///
    /// It must sit inside `DashboardCanvasViewportHost`'s content, next to the tiles, so both
    /// get the host's one pan/zoom. It used to be a separate layer moved by
    /// `canvasViewportPan`/`canvasViewportZoom`, which the host only updates about 8 times a
    /// second while the canvas pans or zooms (see `DashboardCanvasCommitScheduler`) and ignores
    /// while a gesture runs: the guides trailed the tiles by up to the last 0.12 s of movement.
    @ViewBuilder
    private func guidesLayer() -> some View {
        if showGuidesEnabled && !isLiveMode && !(isInspectorVisible && editingTileID != nil) {
            CanvasGuidesLayer(
                guides: selectedTabGuidesBindingSafe ?? .constant([]),
                canvasSize: canvasSize,
                gridSize: CGFloat(gridSizeSetting),
                snapToGrid: snapToGridEnabled,
                viewportZoom: canvasViewportZoom,
                viewportPan: canvasViewportPan
            )
            .allowsHitTesting(!isSelectedTabViewOnly)
            .zIndex(10_000) // ensure guides render above all tiles, even selected ones
        }
    }

    /// Floating toolbar above the current selection: canvas-fraction sizing for a
    /// single tile, or even-distribution for 2+ tiles. Hidden when neither applies.
    ///
    /// The actual bounding-rect computation (which needs the *live* drag delta
    /// from `interactionSession`, updated every gesture frame) is delegated to
    /// `DashboardSelectionActionToolbarHost` below -- this function only computes
    /// the *committed* per-tile rects, which change only when `tabs`/`selectedTileIDs`
    /// change (i.e. not at gesture frequency), so this root body itself never reads
    /// `interactionSession`'s per-frame properties.
    @ViewBuilder
    private func selectionActionToolbarLayer() -> some View {
        if !isLiveMode, tabs.indices.contains(selectedTabIndex), !selectedTileIDs.isEmpty {
            // Hidden tiles are left out: Distribute doesn't move them, and a hidden
            // tile shouldn't stretch the toolbar's selection box or its tile count.
            let committedSelectedRects: [UUID: SelectedTileRects] = Dictionary(
                uniqueKeysWithValues: tabs[selectedTabIndex].tiles
                    .filter { selectedTileIDs.contains($0.id) && !$0.isHidden }
                    .map { tile in
                        (tile.id, SelectedTileRects(tile: tile, size: effectiveSize(for: tile)))
                    }
            )

            DashboardSelectionActionToolbarHost(
                session: interactionSession,
                foldState: tileFoldState,
                committedSelectedRects: committedSelectedRects,
                selectedTileIDs: selectedTileIDs,
                canvasViewportZoom: canvasViewportZoom,
                canvasViewportPan: canvasViewportPan,
                mainToolbarInset: SelectionToolbarPlacement.topInset(
                    mainToolbarFrame: mainToolbarFrame,
                    canvasMinY: canvasStackMinY
                ),
                onApplyFractionRegion: { region in
                    if let tileID = selectedTileIDs.first {
                        applyFractionRegion(region, toTileID: tileID)
                    }
                },
                onFill: { axis in
                    fillSelectedTiles(axis: axis)
                }
            )
        }
    }

    /// Tiles for the currently selected tab, positioned on the canvas.
    @ViewBuilder
    private func tilesLayer() -> some View {
        if selectedLANShareId != nil {
            if let image = lanRenderImage {
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
                    .frame(width: canvasViewportSize.width, height: canvasViewportSize.height, alignment: .center)
                    .clipped()
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Waiting for LAN snapshot…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: canvasViewportSize.width, height: canvasViewportSize.height, alignment: .center)
            }
        } else if let tabBinding = selectedTabBindingSafe {
            if layoutMode == .canvas {
                // Wraps the whole canvas ZStack directly (rather than via
                // `.modifier(DashboardCanvasViewportHostModifier(...))`) so the
                // visible-rect parameter this host publishes (for viewport
                // culling, `DashboardFeatureFlags.canvasViewportCulling`) can
                // reach `DashboardTileCanvas` below. The modifier form can't
                // do this: its `content` is an already-built, opaque view by
                // the time the modifier runs, so it can't be re-parameterized
                // by the rect.
                DashboardCanvasViewportHost(
                    pan: $canvasViewportPan,
                    zoom: $canvasViewportZoom,
                    isInteracting: $isViewportGestureActive,
                    contentSize: canvasViewportSize,
                    isEnabled: !isLiveMode && !tutorialController.isPresented,
                    blocksOverScrollableViews: !isPostTileDragViewportOverrideActive,
                    blocksOverWebViews: isWebpageViewportBypassActive
                ) { visibleCanvasRect in
                ZStack(alignment: .topLeading) {
                    // Photoshop-style "artboard" outline showing the canvas bounds.
                    // Hidden only when the viewport transform is effectively at identity.
                    let shouldShowScreenBounds = !isLiveMode && (
                        (abs(canvasViewportZoom - 1.0) > 0.001)
                            || (abs(canvasViewportPan.width) > 0.5)
                            || (abs(canvasViewportPan.height) > 0.5)
                    )
                    if shouldShowScreenBounds {
                        ZStack(alignment: .top) {
                            // Dashed screen bounds
                            Rectangle()
                                .stroke(
                                    Color.white.opacity(0.22),
                                    style: StrokeStyle(
                                        lineWidth: max(1, 2 / max(1, canvasViewportZoom)),
                                        dash: [6 / max(1, canvasViewportZoom), 4 / max(1, canvasViewportZoom)]
                                    )
                                )

                            // Screen size label
                            Text("Canvas Size : \(Int(canvasSize.width)) x \(Int(canvasSize.height))")
                                .font(.system(size: 12, weight: .semibold, design: .rounded))
                                .foregroundStyle(Color.white.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
//                                .background(
//                                    Capsule()
//                                        .fill(Color.black.opacity(0.55))
//                                )
                                // Offset slightly downward so it sits just inside the top edge
                                .offset(y: -25 / max(1, canvasViewportZoom))
                        }
                        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .top)
                        .allowsHitTesting(false)
                    }

                    let syncGroupID = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].syncGroupID : nil
                    let tileRemoteEditors: [UUID: [(name: String, color: Color)]] = {
                        guard let groupID = syncGroupID else { return [:] }
                        var result: [UUID: [(name: String, color: Color)]] = [:]
                        // Merge poll-based and push-based presence, deduplicating by deviceID
                        // (pushedPresence wins for the same device — it's more real-time).
                        var seenDeviceIDs: Set<String> = []
                        let allPresence = Array(lanService.pushedPresence.values) + Array(lanService.peerPresence.values)
                        for presence in allPresence {
                            guard seenDeviceIDs.insert(presence.deviceID).inserted else { continue }
                            let color = syncedPresenceColor(for: presence.deviceID)
                            // Inspector-editing tiles (higher priority — shown first)
                            if let tileIDs = presence.editingByGroup[groupID] {
                                for idStr in tileIDs {
                                    guard let tileID = UUID(uuidString: idStr) else { continue }
                                    result[tileID, default: []].append((presence.deviceName, color))
                                }
                            }
                            // Selected / moving tiles
                            if let tileIDs = presence.selectedByGroup?[groupID] {
                                for idStr in tileIDs {
                                    guard let tileID = UUID(uuidString: idStr) else { continue }
                                    if result[tileID]?.contains(where: { $0.name == presence.deviceName }) != true {
                                        result[tileID, default: []].append((presence.deviceName, color))
                                    }
                                }
                            }
                        }
                        return result
                    }()

                    let _ = configureCanvasActions(tabBinding: tabBinding)

                    DashboardTileCanvas(
                        interactionSession: interactionSession,
                        tab: tabBinding.wrappedValue,
                        selectedTileIDs: $selectedTileIDs,
                        editingTileID: $editingTileID,
                        isInspectorVisible: $isInspectorVisible,
                        pendingFirstModuleSelectTileID: $pendingFirstModuleSelectTileID,
                        isDraggingTilesOnCanvas: $isDraggingTilesOnCanvas,
                        selectionSource: $selectionSource,
                        groupSelectionColor: $groupSelectionColor,
                        sharedRosters: sharedRosters,
                        isLiveMode: isLiveMode,
                        liveModeReloadToken: liveModeReloadToken,
                        allowTileOverlap: allowTileOverlap,
                        snapToGridEnabled: snapToGridEnabled,
                        canvasSize: canvasSize,
                        canvasGuides: selectedTabGuides,
                        showGuidesEnabled: showGuidesEnabled,
                        gridSizeSetting: gridSizeSetting,
                        showGridEnabled: showGridEnabled,
                        gridLineOpacity: gridBackgroundOpacity,
                        isPCORefreshing: isPCORefreshing,
                        viewportZoom: canvasViewportZoom,
                        visibleCanvasRect: visibleCanvasRect,
                        defaultTileSize: defaultTileSize,
                        disableDragging: (isLiveMode || isSelectedTabReadOnly || isViewportGestureActive || isWebpageViewportBypassActive),
                        actions: canvasActions,
                        foldState: tileFoldState,
                        tileRemoteEditors: tileRemoteEditors
                    )
                    .environmentObject(lanService)
                    .coordinateSpace(.named("dashboardCanvas"))

                    guidesLayer()
                } // end ZStack
                } // end DashboardCanvasViewportHost's { visibleCanvasRect in ... } trailing closure
                .overlay {
                    if isSelectedTabViewOnly {
                        // It lies over the background too, which hides and shows the live menu.
                        ViewOnlyShield(
                            onTap: {
                                guard isLiveMode, isLiveModeChromeVisible, !canvasDoubleTapJustHappened else { return }
                                hideLiveModeChromeImmediately()
                            },
                            onDoubleTap: {
                                #if os(iOS)
                                guard isLiveMode, isIPad, !isLiveModeChromeVisible else { return }
                                lastCanvasDoubleTapAt = Date()
                                showLiveModeChrome()
                                scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
                                #endif
                            }
                        )
                    }
                }
                .overlay(alignment: .bottom) {
                    if !isLiveMode && !tutorialController.isPresented {
                        ViewportPanZoomControls(
                            pan: $canvasViewportPan,
                            zoom: $canvasViewportZoom,
                            contentSize: canvasSize,
                            viewportSize: canvasViewportSize
                        )
                        .padding(.bottom, 12)
                    }
                }
                .onChange(of: isViewportGestureActive, initial: false) { _, active in
                    if active {
                        selectionStartPoint = nil
                        selectionCurrentPoint = nil
                    }
                }
                // IMPORTANT: Constrain the transformed (pan/zoom) canvas to its viewport.
                // Without clipping, a zoomed/panned layer can render outside its parent and
                // visually overlap the left overview sidebar.
                .frame(width: canvasViewportSize.width, height: canvasViewportSize.height, alignment: .topLeading)
                .clipped()
                .onChange(of: canvasViewportSize, initial: false) { _, _ in
                    refitCanvasForLiveModeIfNeeded()
                }
                .onChange(of: canvasSize, initial: false) { _, _ in
                    refitCanvasForLiveModeIfNeeded()
                }
                .onChange(of: isLiveMode, initial: false) { _, newValue in
                    if newValue {
                        if liveModeCanvasBehavior == .fitToScreen {
                            // Entering Live Mode: remember current viewport, then fit the canvas to the viewport.
                            // The window may still be growing (full screen, chrome hiding); the
                            // canvasViewportSize onChange below re-fits once the final size lands.
                            canvasViewportZoomBeforeLive = canvasViewportZoom
                            canvasViewportPanBeforeLive = canvasViewportPan
                            withAnimation(.easeInOut(duration: 0.25)) {
                                fitCanvasToViewport()
                            }
                        }
#if os(macOS)
                        if liveModeWindowBehavior == .fullScreen,
                           let window = liveModeMenuBarController.window ?? NSApp.keyWindow {
                            let alreadyFullScreen = window.styleMask.contains(.fullScreen)
                            didEnterFullScreenForLiveMode = !alreadyFullScreen
                            if !alreadyFullScreen {
                                window.toggleFullScreen(nil)
                            }
                        }
#endif
                    } else {
                        if liveModeCanvasBehavior == .fitToScreen {
                            // Exiting Live Mode: restore the previous viewport.
                            withAnimation(.easeInOut(duration: 0.25)) {
                                canvasViewportZoom = canvasViewportZoomBeforeLive
                                canvasViewportPan = canvasViewportPanBeforeLive
                            }
                        }
#if os(macOS)
                        if didEnterFullScreenForLiveMode,
                           let window = liveModeMenuBarController.window ?? NSApp.keyWindow {
                            didEnterFullScreenForLiveMode = false
                            if window.styleMask.contains(.fullScreen) {
                                window.toggleFullScreen(nil)
                            }
                        }
#endif
                    }
                }
            } else {
                // Graph layout is rendered by mainCenterAndInspector() when active.
                EmptyView()
            }
        }
    }


    /// Drag-selection rectangle overlay.
    @ViewBuilder
    private func selectionOverlay() -> some View {
        if let rect = selectionRectViewport, !isViewportGestureActive {
            Rectangle()
                .stroke(Color.accentColor.opacity(0.8), lineWidth: 1)
                .background(
                    Rectangle()
                        .fill(Color.accentColor.opacity(0.15))
                )
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
                .zIndex(9_000)
        }
    }
    private func selectAllTiles() {
        guard tabs.indices.contains(selectedTabIndex) else { return }

        let ids = Set(tabs[selectedTabIndex].tiles.filter { !$0.isHidden }.map(\.id))
        selectedTileIDs = ids
        overviewSelectionAnchorID = ids.first

        if isInspectorVisible {
            if let first = ids.first {
                editingTileID = first
            } else {
                editingTileID = nil
                isInspectorVisible = false
            }
        }
    }
    /// After Duplicate, Paste or a search reveal replaces the selection, points an open
    /// inspector at the new tiles. Without this it kept editing the old tile: duplicating
    /// selected the copy, but its formatting changes went to the original.
    private func followSelectionInInspector(ordered: [UUID], copyOf: [UUID: UUID] = [:]) {
        guard isInspectorVisible else { return }
        if let id = InspectorTileFollow.editingTile(selection: ordered, previous: editingTileID, copyOf: copyOf) {
            editingTileID = id
        } else {
            editingTileID = nil
            isInspectorVisible = false
        }
    }
    private var shouldForceToolbarVisible: Bool {
        isTabInteractionActive || isTextInputActive
    }
/// Another computer's change replaced one made here (finding E3).
    private struct ReplacedSyncWork: Identifiable {
        let id = UUID()
        let groupID: String
        let byName: String
        /// This computer's version just before.
        let mine: DashboardTab
        let replaced: SyncedTabMerge.Replaced
    }

    private func presentReplacedSyncWork(_ work: ReplacedSyncWork) {
        withAnimation(.easeInOut(duration: 0.2)) { replacedSyncWork = work }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            if replacedSyncWork?.id == work.id {
                withAnimation(.easeInOut(duration: 0.2)) { replacedSyncWork = nil }
            }
        }
    }

    /// Puts back this computer's version of what was replaced, as a new edit: the others get it.
    private func undoReplacedSyncWork(_ work: ReplacedSyncWork) {
        withAnimation(.easeInOut(duration: 0.2)) { replacedSyncWork = nil }
        guard let index = tabs.firstIndex(where: { $0.syncGroupID == work.groupID }),
              !viewModes.isViewOnly(tabs[index]) else { return }
        tabs[index] = SyncedTabMerge.restoring(work.replaced, from: work.mine, into: tabs[index])
    }

private struct DashboardNotificationBanner: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
        let durationSeconds: Double
    }

    private func presentLiveModeTabChangeNotification() {
        guard isLiveMode,
              tabs.indices.contains(selectedTabIndex) else { return }

        let rawName = tabs[selectedTabIndex].name.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawName.isEmpty ? "Tab \(selectedTabIndex + 1)" : rawName
        presentNotification(title: title, message: "", durationSeconds: 1.4)
    }

    private func presentNotification(title: String, message: String, durationSeconds: Double) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedMessage = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeDuration = max(0.5, min(30, durationSeconds))

        let banner = DashboardNotificationBanner(
            title: trimmedTitle.isEmpty ? "Notification" : trimmedTitle,
            message: trimmedMessage,
            durationSeconds: safeDuration
        )

        withAnimation(.easeInOut(duration: 0.2)) {
            activeNotificationBanner = banner
        }

        notificationDismissWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            if activeNotificationBanner?.id == banner.id {
                withAnimation(.easeInOut(duration: 0.2)) {
                    activeNotificationBanner = nil
                }
            }
        }
        notificationDismissWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + safeDuration, execute: workItem)
    }

    private func canvasViewportSize(for rootSize: CGSize) -> CGSize {
        let overviewWidth: CGFloat = isTileOverviewVisible ? overviewPanelWidth : 0
        return CGSize(
            width: max(rootSize.width - overviewWidth, 0),
            height: max(rootSize.height, 0)
        )
    }

    private func updateCanvasViewportSize(for rootSize: CGSize) {
        let nextSize = canvasViewportSize(for: rootSize)
        guard abs(canvasViewportSize.width - nextSize.width) > 0.5
            || abs(canvasViewportSize.height - nextSize.height) > 0.5
        else {
            return
        }
        canvasViewportSize = nextSize
    }

    /// Scales/centers the canvas viewport so the whole canvas is visible, matching
    /// what the "Fit to Window" toolbar button does. Used to avoid opening a
    /// freshly loaded (or newly created) dashboard at a 1:1 zoom that clips it.
    private func fitCanvasToViewport() {
        guard let fit = ViewportZoomMath.fitToViewport(
            contentSize: canvasSize,
            viewportSize: canvasViewportSize,
            range: 0.25...3.00
        ) else { return }

        canvasViewportZoom = fit.zoom
        canvasViewportPan = fit.pan
    }

    /// Live Mode with "Fit to Screen" keeps the canvas fitted while the viewport changes
    /// size: the full-screen transition and hidden chrome resize the window only after
    /// `isLiveMode` flips, and a tab switch can change the canvas size.
    private func refitCanvasForLiveModeIfNeeded() {
        guard isLiveMode, liveModeCanvasBehavior == .fitToScreen else { return }
        fitCanvasToViewport()
    }

    private var hiddenGraphNodeCountForAddMenu: Int {
        guard layoutMode == .graph else { return 0 }
        return effectiveGraphForTab(at: selectedTabIndex)?.hiddenNodeIds.count ?? 0
    }

    private var hiddenTileCountForAddMenu: Int {
        guard layoutMode == .canvas,
              let tab = selectedTabSafe
        else { return 0 }

        var count = 0
        for tile in tab.tiles where tile.isHidden {
            count += 1
        }
        return count
    }

    private var shouldShowGraphPerformanceNotice: Bool {
        guard layoutMode == .graph,
              !isLiveMode,
              graphNodeCountForPerformanceMode >= 18
        else { return false }

        return true
    }

    private var graphNodeCountForPerformanceMode: Int {
        guard layoutMode == .graph,
              let tab = selectedTabSafe
        else { return 0 }

        let graphCount = effectiveGraphForTab(at: selectedTabIndex)?.moduleGroupNodeInstances.count ?? 0
        let canvasPersonCount = tab.tiles.contains(where: containsPersonContent) ? 1 : 0
        return canvasPersonCount + graphCount
    }

    private func containsPersonContent(_ tile: DashboardTileModel) -> Bool {
        if case .person = tile.kind {
            return true
        }

        guard let modules = tile.modules else { return false }
        return modules.contains { module in
            if case .person = module.kind {
                return true
            }
            return false
        }
    }

    /// The incoming pairing request currently waiting for the operator's decision, if any.
    private var queuedPairingApprovalRequest: PendingPairingRequest? {
        guard let requestId = pendingApprovalRequestId else { return nil }
        return lanService.pendingPairingRequests.first(where: { $0.id == requestId })
    }

    /// Toolbar + mode banner overlays.
    @ViewBuilder
    private func chromeOverlays() -> some View {
        #if os(iOS)
        DashboardModeBannerOverlay(
            isVisible: modeBannerVisible,
            text: modeBannerText,
            subtitle: modeBannerSubtitle ?? ((modeBannerVisible && modeBannerText == "Live Mode" && isIPad) ? "Tap the handle at the top for the live menu" : nil),
            bottomPadding: 70
        )
        #else
        DashboardModeBannerOverlay(
            isVisible: modeBannerVisible,
            text: modeBannerText,
            subtitle: modeBannerSubtitle,
            bottomPadding: 70
        )
        #endif

        if let banner = activeNotificationBanner {
            let subtitle = banner.message.trimmingCharacters(in: .whitespacesAndNewlines)
            DashboardModeBannerOverlay(
                isVisible: true,
                text: banner.title,
                subtitle: subtitle.isEmpty ? nil : subtitle,
                bottomPadding: 70
            )
        }

        if let work = replacedSyncWork {
            DashboardModeBannerOverlay(
                isVisible: true,
                text: SharedTabWording.replacedTitle(by: work.byName),
                subtitle: SharedTabWording.replacedDetail(work.replaced, in: work.mine),
                bottomPadding: 190,
                actionTitle: "Undo",
                action: { undoReplacedSyncWork(work) }
            )
        }

        if let request = queuedPairingApprovalRequest,
           LiveModeInterruptionPolicy.showsPairingReviewBanner(
               isLiveMode: isLiveMode,
               hasQueuedRequest: true,
               reviewRequested: isPairingReviewRequested
           ) {
            DashboardModeBannerOverlay(
                isVisible: true,
                text: LiveModeInterruptionPolicy.pairingBannerTitle(
                    queuedCount: lanService.pendingPairingRequests.count
                ),
                subtitle: LiveModeInterruptionPolicy.pairingBannerSubtitle(
                    deviceName: request.payload.deviceName
                ),
                bottomPadding: 130,
                actionTitle: "Review",
                action: { isPairingReviewRequested = true }
            )
        }

        AutomationHoldBanner(isLiveMode: isLiveMode, buttonHeight: isLiveMode ? LiveModeChromeLayout.controlSize : 28)

        if isLiveMode {
            liveModeTopChrome()
        }

        // Simple overlay toolbar for adding tiles + tab bar (hidden in Live Mode).
        // Keep it visually stable during tile drags; disable hit-testing instead of
        // hiding chrome on the first drag frame.
        if !isLiveMode {
            topToolbar()
                .allowsHitTesting(!isDraggingTilesOnCanvas || shouldForceToolbarVisible)
        }
    }

    fileprivate enum NavigableDashboardTabTarget: Hashable {
        case local(Int)
        case lan(LANSharedTabManifest)
    }

    fileprivate struct NavigableDashboardTabItem: Identifiable, Hashable {
        let id: String
        let title: String
        let target: NavigableDashboardTabTarget
    }

    private func localTabDisplayTitle(at index: Int) -> String {
        guard tabs.indices.contains(index) else { return "Tab" }
        let name = tabs[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Tab \(index + 1)" : name
    }

    private func lanTabDisplayTitle(_ manifest: LANSharedTabManifest) -> String {
        let tabName = manifest.tabName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTabName = tabName.isEmpty ? "Untitled Tab" : tabName
        let deviceName = manifest.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedDeviceName = deviceName.isEmpty ? "LAN Device" : deviceName
        return "\(resolvedTabName) - \(resolvedDeviceName)"
    }

    private var navigableDashboardTabs: [NavigableDashboardTabItem] {
        let localItems = tabs.enumerated().map { index, _ in
            NavigableDashboardTabItem(
                id: "local-\(index)",
                title: localTabDisplayTitle(at: index),
                target: .local(index)
            )
        }

        guard lanHostingAllowed else { return localItems }

        let lanItems = lanService.remoteTabs.map { manifest in
            NavigableDashboardTabItem(
                id: "lan-\(manifest.shareId)",
                title: lanTabDisplayTitle(manifest),
                target: .lan(manifest)
            )
        }

        return localItems + lanItems
    }

    private var currentNavigableDashboardTabIndex: Int? {
        if let selectedLANShareId {
            return navigableDashboardTabs.firstIndex {
                if case .lan(let manifest) = $0.target {
                    return manifest.shareId == selectedLANShareId
                }
                return false
            }
        }

        return navigableDashboardTabs.firstIndex {
            if case .local(let index) = $0.target {
                return index == selectedTabIndex
            }
            return false
        }
    }

    private var liveModeSelectedTabTitle: String {
        guard let currentNavigableDashboardTabIndex,
              navigableDashboardTabs.indices.contains(currentNavigableDashboardTabIndex) else {
            return "Tab"
        }

        return navigableDashboardTabs[currentNavigableDashboardTabIndex].title
    }

    private var liveModeSelectedTabID: String? {
        guard let currentNavigableDashboardTabIndex,
              navigableDashboardTabs.indices.contains(currentNavigableDashboardTabIndex) else {
            return nil
        }

        return navigableDashboardTabs[currentNavigableDashboardTabIndex].id
    }

    private var canSelectPreviousLiveModeTab: Bool {
        guard let currentNavigableDashboardTabIndex else { return false }
        return currentNavigableDashboardTabIndex > 0
    }

    private var canSelectNextLiveModeTab: Bool {
        guard let currentNavigableDashboardTabIndex else { return false }
        return currentNavigableDashboardTabIndex < (navigableDashboardTabs.count - 1)
    }

    private func showLiveModeChrome() {
        liveModeChromeRevealWorkItem?.cancel()
        liveModeChromeRevealWorkItem = nil
        liveModeChromeHideWorkItem?.cancel()
        liveModeChromeHideWorkItem = nil
        liveModeChromeHideRespectsHover = true

        liveModeChromeDragProgress = 1
        withAnimation(.spring(response: 0.18, dampingFraction: 0.86, blendDuration: 0.1)) {
            isLiveModeChromeVisible = true
        }
    }

    /// Real-time drag tracking for revealing the live mode toolbar: the chrome's
    /// offset/opacity follow the gesture 1:1 as the user drags down from the
    /// top-center hot zone, like macOS Control Center or iOS Notification Center.
    private func handleLiveModeChromeDragChanged(_ value: DragGesture.Value) {
        guard isLiveMode else { return }
        let translation = value.translation.height
        guard translation > 0 else { return }

        if !isLiveModeChromeVisible {
            liveModeChromeRevealWorkItem?.cancel()
            liveModeChromeRevealWorkItem = nil
            liveModeChromeHideWorkItem?.cancel()
            liveModeChromeHideWorkItem = nil
            liveModeChromeDragProgress = 0
            isLiveModeChromeVisible = true
        }
        isLiveModeChromeInteracting = true
        liveModeChromeDragProgress = min(1, translation / liveModeChromeDragRevealDistance)
    }

    private func handleLiveModeChromeDragEnded(_ value: DragGesture.Value) {
        guard isLiveMode, isLiveModeChromeVisible else { return }
        isLiveModeChromeInteracting = false

        let translation = value.translation.height
        let shouldCommit = translation > liveModeChromeDragRevealDistance / 2
            || value.predictedEndTranslation.height > liveModeChromeDragRevealDistance

        if shouldCommit {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.86, blendDuration: 0.1)) {
                liveModeChromeDragProgress = 1
            }
            scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
        } else {
            withAnimation(.spring(response: 0.18, dampingFraction: 0.86, blendDuration: 0.1)) {
                liveModeChromeDragProgress = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                isLiveModeChromeVisible = false
                liveModeChromeDragProgress = 1
            }
        }
    }

    private func hideLiveModeChromeImmediately() {
        liveModeChromeRevealWorkItem?.cancel()
        liveModeChromeRevealWorkItem = nil
        liveModeChromeHideWorkItem?.cancel()
        liveModeChromeHideWorkItem = nil
        liveModeChromeHideRespectsHover = true
        isHoveringLiveModeChrome = false
        isLiveModeChromeInteracting = false

        withAnimation(.easeInOut(duration: 0.18)) {
            isLiveModeChromeVisible = false
        }
    }

    private func scheduleLiveModeChromeHide(delay: Double? = nil, respectsHover: Bool = true) {
        liveModeChromeHideWorkItem?.cancel()
        liveModeChromeHideRespectsHover = respectsHover
        guard isLiveMode else { return }

        let workItem = DispatchWorkItem {
            guard isLiveMode else { return }
            guard LiveModeChromeAutoHidePolicy.shouldHide(
                isHovering: isHoveringLiveModeChrome,
                isInteracting: isLiveModeChromeInteracting,
                respectsHover: respectsHover
            ) else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                isLiveModeChromeVisible = false
            }
            liveModeChromeHideRespectsHover = true
        }

        liveModeChromeHideWorkItem = workItem
        DispatchQueue.main.asyncAfter(
            deadline: .now() + (delay ?? liveModeChromeAutoHideDelay),
            execute: workItem
        )
    }

    private func beginLiveModeChromeHoverDwell() {
        liveModeChromeRevealWorkItem?.cancel()
        liveModeChromeHideWorkItem?.cancel()
        liveModeChromeHideWorkItem = nil

        let workItem = DispatchWorkItem {
            guard isLiveMode else { return }
            showLiveModeChrome()
            scheduleLiveModeChromeHide()
        }

        liveModeChromeRevealWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + liveModeChromeRevealDelay, execute: workItem)
    }

    private func selectLANManifestFromUnifiedNavigation(_ manifest: LANSharedTabManifest) {
        selectedLANShareId = manifest.shareId
        selectedLANDeviceName = manifest.deviceName
        selectedLANPeerEndpointKey = nil
        recomputeLANMirrorScale()

        Task {
            await openLANMirror(manifest)
        }
    }

    private func selectNavigableDashboardTab(_ item: NavigableDashboardTabItem, animated: Bool = true) {
        switch item.target {
        case .local(let index):
            selectLocalTab(at: index, animated: animated)
        case .lan(let manifest):
            selectLANManifestFromUnifiedNavigation(manifest)
        }
    }

    /// Shows one of this dashboard's own tabs, leaving a LAN mirror if one is showing.
    private func selectLocalTab(at index: Int, animated: Bool) {
        if selectedLANShareId != nil {
            selectedLANShareId = nil
            selectedLANDeviceName = nil
            selectedLANPeerEndpointKey = nil
            lanMirrorReferenceCanvasSize = nil
            recomputeLANMirrorScale()
        }
        selectTab(at: index, animated: animated)
    }

    private func selectNavigableDashboardTab(at index: Int, animated: Bool = true) {
        guard navigableDashboardTabs.indices.contains(index) else { return }
        selectNavigableDashboardTab(navigableDashboardTabs[index], animated: animated)
    }

    private func selectPreviousNavigableDashboardTab(animated: Bool = true) {
        guard let currentNavigableDashboardTabIndex else { return }
        selectNavigableDashboardTab(at: max(0, currentNavigableDashboardTabIndex - 1), animated: animated)
    }

    private func selectNextNavigableDashboardTab(animated: Bool = true) {
        guard let currentNavigableDashboardTabIndex else { return }
        selectNavigableDashboardTab(
            at: min(navigableDashboardTabs.count - 1, currentNavigableDashboardTabIndex + 1),
            animated: animated
        )
    }

    private func selectFirstNavigableDashboardTab(animated: Bool = true) {
        selectNavigableDashboardTab(at: 0, animated: animated)
    }

    private func selectLastNavigableDashboardTab(animated: Bool = true) {
        guard !navigableDashboardTabs.isEmpty else { return }
        selectNavigableDashboardTab(at: navigableDashboardTabs.count - 1, animated: animated)
    }

    private func selectLiveModeTab(_ item: NavigableDashboardTabItem) {
        selectNavigableDashboardTab(item)
        showLiveModeChrome()
        scheduleLiveModeChromeHide(respectsHover: false)
    }

    @ViewBuilder
    private func liveModeTopChrome() -> some View {
        #if os(iOS)
        if isIPad {
            ZStack(alignment: .top) {
                VStack(spacing: 0) {
                    Color.clear
                        .frame(width: liveModeChromeHotZoneWidth, height: iPadAutoHideToolbarEnabled ? 46 : 54)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            showLiveModeChrome()
                            scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
                        }
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .local)
                                .onChanged(handleLiveModeChromeDragChanged)
                                .onEnded(handleLiveModeChromeDragEnded)
                        )
                        // Visible grabber so the hidden live menu is discoverable on iPad
                        // (the strip above is invisible). Same handle as macOS: 44 pt target,
                        // tap or drag down, VoiceOver action, Reduce Motion aware.
                        .overlay(alignment: .top) {
                            if isLiveMode {
                                LiveModeRevealHandle(
                                    isChromeVisible: isLiveModeChromeVisible,
                                    onTap: {
                                        showLiveModeChrome()
                                        scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
                                    },
                                    onDragChanged: handleLiveModeChromeDragChanged,
                                    onDragEnded: handleLiveModeChromeDragEnded,
                                    onHoverChanged: { _ in }
                                )
                            }
                        }

                    if isLiveModeChromeVisible {
                        DashboardLiveModeChromeView(
                            tabItems: navigableDashboardTabs,
                            selectedTabID: liveModeSelectedTabID,
                            selectedTitle: liveModeSelectedTabTitle,
                            canSelectPreviousTab: canSelectPreviousLiveModeTab,
                            canSelectNextTab: canSelectNextLiveModeTab,
                            onSelectTab: selectLiveModeTab,
                            onSelectPreviousTab: {
                                guard let currentNavigableDashboardTabIndex else { return }
                                selectLiveModeTab(navigableDashboardTabs[max(0, currentNavigableDashboardTabIndex - 1)])
                            },
                            onSelectNextTab: {
                                guard let currentNavigableDashboardTabIndex else { return }
                                selectLiveModeTab(
                                    navigableDashboardTabs[
                                        min(navigableDashboardTabs.count - 1, currentNavigableDashboardTabIndex + 1)
                                    ]
                                )
                            },
                            onToggleLiveMode: {
                                showLiveModeChrome()
                                isLiveMode = false
                            },
                            onShowTabSettings: {
                                showLiveModeChrome()
                                showingPCOConfigForTab = true
                            },
                            onShowRosters: {
                                showLiveModeChrome()
                                showingRosters = true
                            },
                            onShowSettings: {
                                showLiveModeChrome()
                                showingSettings = true
                            },
                            onInteractionBegan: {
                                liveModeChromeHideWorkItem?.cancel()
                                isLiveModeChromeInteracting = true
                                showLiveModeChrome()
                            },
                            onInteractionEnded: {
                                isLiveModeChromeInteracting = false
                                scheduleLiveModeChromeHide(respectsHover: false)
                            },
                            isGraphMode: layoutMode == .graph,
                            onToggleGraphCanvas: {
                                showLiveModeChrome()
                                handleToggleGraphCanvas()
                            }
                        )
                        .padding(.top, 8)
                        .offset(y: (liveModeChromeDragProgress - 1) * liveModeChromeDragRevealDistance)
                        .opacity(liveModeChromeDragProgress)
                        .transition(
                            .move(edge: .top)
                                .combined(with: .opacity)
                                .combined(with: .scale(scale: 0.985, anchor: .top))
                        )
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
        #else
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Color.clear
                    .frame(width: liveModeChromeHotZoneWidth, height: LiveModeRevealHandlePolicy.hotZoneHeight)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            beginLiveModeChromeHoverDwell()
                        } else {
                            liveModeChromeRevealWorkItem?.cancel()
                            liveModeChromeRevealWorkItem = nil
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .local)
                            .onChanged(handleLiveModeChromeDragChanged)
                            .onEnded(handleLiveModeChromeDragEnded)
                    )
                    // Touch-friendly grabber: touch monitors have no hover, and the macOS
                    // menu bar is hidden in full-screen Live Mode, so tap/drag it instead.
                    .overlay(alignment: .top) {
                        // Mounted for all of Live Mode; it hides itself while the chrome is
                        // showing (but never mid-drag, which would cancel the reveal gesture).
                        if isLiveMode {
                            LiveModeRevealHandle(
                                isChromeVisible: isLiveModeChromeVisible,
                                onTap: {
                                    showLiveModeChrome()
                                    scheduleLiveModeChromeHide(delay: 4.0, respectsHover: false)
                                },
                                onDragChanged: handleLiveModeChromeDragChanged,
                                onDragEnded: handleLiveModeChromeDragEnded,
                                onHoverChanged: { hovering in
                                    if hovering {
                                        beginLiveModeChromeHoverDwell()
                                    } else {
                                        liveModeChromeRevealWorkItem?.cancel()
                                        liveModeChromeRevealWorkItem = nil
                                    }
                                }
                            )
                        }
                    }

                if isLiveModeChromeVisible {
                    DashboardLiveModeChromeView(
                        tabItems: navigableDashboardTabs,
                        selectedTabID: liveModeSelectedTabID,
                        selectedTitle: liveModeSelectedTabTitle,
                        canSelectPreviousTab: canSelectPreviousLiveModeTab,
                        canSelectNextTab: canSelectNextLiveModeTab,
                        onSelectTab: selectLiveModeTab,
                        onSelectPreviousTab: {
                            guard let currentNavigableDashboardTabIndex else { return }
                            selectLiveModeTab(navigableDashboardTabs[max(0, currentNavigableDashboardTabIndex - 1)])
                        },
                        onSelectNextTab: {
                            guard let currentNavigableDashboardTabIndex else { return }
                            selectLiveModeTab(
                                navigableDashboardTabs[
                                    min(navigableDashboardTabs.count - 1, currentNavigableDashboardTabIndex + 1)
                                ]
                            )
                        },
                        onToggleLiveMode: {
                            showLiveModeChrome()
                            isLiveMode = false
                        },
                        onShowTabSettings: {
                            showLiveModeChrome()
                            showingPCOConfigForTab = true
                        },
                        onShowRosters: {
                            showLiveModeChrome()
                            showingRosters = true
                        },
                        onShowSettings: {
                            showLiveModeChrome()
                            showingSettings = true
                        },
                        onInteractionBegan: {
                            liveModeChromeHideWorkItem?.cancel()
                            isLiveModeChromeInteracting = true
                            showLiveModeChrome()
                        },
                        onInteractionEnded: {
                            isLiveModeChromeInteracting = false
                            scheduleLiveModeChromeHide(respectsHover: false)
                        },
                        isGraphMode: layoutMode == .graph,
                        onToggleGraphCanvas: {
                            showLiveModeChrome()
                            handleToggleGraphCanvas()
                        }
                    )
                    .padding(.top, 8)
                    .offset(y: (liveModeChromeDragProgress - 1) * liveModeChromeDragRevealDistance)
                    .opacity(liveModeChromeDragProgress)
                    .onHover { hovering in
                        isHoveringLiveModeChrome = hovering
                        if hovering {
                            guard LiveModeChromeAutoHidePolicy.shouldPauseScheduledHideForHover(
                                respectsHover: liveModeChromeHideRespectsHover
                            ) else { return }
                            liveModeChromeHideWorkItem?.cancel()
                            liveModeChromeHideWorkItem = nil
                            showLiveModeChrome()
                        } else {
                            scheduleLiveModeChromeHide()
                        }
                    }
                    .transition(
                        .move(edge: .top)
                            .combined(with: .scale(scale: 0.985, anchor: .top))
                    )
                }
            }
            .frame(maxWidth: .infinity)
        }
        #endif
    }

    @ViewBuilder
    private func logExportProgressOverlay() -> some View {
        if isPreparingLogExport {
            ZStack {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()

                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.regular)
                    Text("Preparing Log Export")
                        .font(.headline)
                    Text("Compiling diagnostics and archived logs...")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 20)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.24), radius: 20, y: 10)
                .padding(24)
            }
            .transition(.opacity)
        }
    }

    /// The overview panel's Automation-view content.
    private func nodeOverviewSidebar(tabID: UUID) -> some View {
        GraphNodeOverviewSidebar(
            tabID: tabID,
            store: graphOverviewStore,
            isLiveMode: isLiveMode || isAutomationViewOnly,
            onCollapseSidebar: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isTileOverviewVisible = false
                }
            }
        )
    }

    @ViewBuilder
    private func mainCenterAndInspector(proxy: GeometryProxy) -> some View {
        let overviewWidth: CGFloat = isTileOverviewVisible ? overviewPanelWidth : 0
        // Reserve space for the left overview sidebar in layout.
        // The inspector floats above the right side as an overlay and does not change canvas width.
        let reservedWidth = overviewWidth
        let effectiveWidth = max(proxy.size.width - reservedWidth, 0)

        let canvasStack = ZStack(alignment: .topLeading) {
            canvasBackgroundView()
            gridLayer()
            tilesLayer() // the guides are drawn in here, with the tiles
            selectionActionToolbarLayer()
            selectionOverlay()
        }
        // Switching tabs swaps the canvas at once: only the tab strip animates. Letting
        // the selection's spring reach here faded every tile of both tabs at once, which
        // cost ~275 ms of frames and a transient ~1 GB of layers on a full canvas.
        .transaction(value: selectedTabIndex) { $0.animation = nil }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { minY in
            canvasStackMinY = minY
        }
        .tutorialAnchor("root.canvas")

        let graphStack = ZStack(alignment: .topLeading) {
            Color.black
                .ignoresSafeArea()

            if let tabBinding = resolvedGraphTabBinding {
                GraphDashboardView(
                    tab: tabBinding,
                    isLiveMode: isLiveMode || isAutomationViewOnly,
                    lanPeers: lanService.peers.filter { lanService.isPeerEnabled($0) },
                    lanNotificationsEnabled: true,
                    externalDevicesSnapshot: ExternalDevicesStore.shared.currentSnapshot().devices,
                    tilesSnapshot: graphTilesSnapshot,
                    otherBoardTabs: graphOtherBoardTabs,
                    wordTriggerConfigTabId: GraphBoardTabs.wordTriggerConfigTabId(
                        in: tabs,
                        selectedTabId: tabBinding.wrappedValue.id,
                        universalGraph: universalGraph
                    ),
                    pcoRundownSnapshotTitles: rundownTitlesSnapshot,
                    onGraphChanged: {
                        saveState.hasUnsavedChanges = true
                        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
                    },
                    onAutomationResultChanged: {
                        noteAutomationResultChanged()
                    },
                    overviewStore: graphOverviewStore
                )
                // Force recreation per tab so stale @State (positions, selections)
                // doesn't carry over, and onAppear fires fresh on every tab switch.
                .id(tabBinding.wrappedValue.id)
                .overlay {
                    if isAutomationViewOnly { ViewOnlyShield() }
                }
                .onAppear {
                    selectedTileIDs.removeAll()
                    editingTileID = nil
                    isInspectorVisible = false
                }
            }
        }
        .transaction(value: selectedTabIndex) { $0.animation = nil }
        .tutorialAnchor("root.graph")
        let base = FlipContainer(
            isFlipped: isGraphLayoutActive,
            onFlipBegan: { _ in
                modeBannerVisible = false
            },
            onFlipCompleted: { flipped in
                // Show AFTER the flip settles.
                modeBannerText = flipped ? "Automation View" : "Canvas View"
                modeBannerSubtitle = flipped ? "Preview" : nil
                withAnimation(.easeInOut(duration: 0.18)) {
                    modeBannerVisible = true
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        modeBannerVisible = false
                    }
                }
            }
        ) {
            canvasStack
                .allowsHitTesting(!isGraphLayoutActive)
        } back: {
            graphStack
                .allowsHitTesting(isGraphLayoutActive)
        }
        .frame(width: effectiveWidth, height: proxy.size.height, alignment: .topLeading)
        .clipped()
        .overlay(alignment: .bottomLeading) {
            if showSystemUsage {
                SystemUsageOverlayView(
                    showsLANConnections: lanHostingAllowed,
                    lanPeerCount: lanService.peers.count
                )
                    .padding(12)
            }
        }
        .onAppear {
            updateCanvasViewportSize(for: proxy.size)
            if gridBackgroundOpacity < 0.02 {
                gridBackgroundOpacity = 0.35
            }
            applyDeviceFitScaleIfNeeded()
            if needsInitialViewportFit {
                needsInitialViewportFit = false
                fitCanvasToViewport()
            }
        }
        .onChange(of: proxy.size, initial: false) { _, newSize in
            updateCanvasViewportSize(for: newSize)
        }
        .onReceive(Self.undoStackChangePublisher) { note in
            guard let um = note.object as? UndoManager, um === systemUndoManager else { return }
            undoStackRevision &+= 1
        }
        .onChange(of: canvasBoundsStore.size, initial: false) { _, _ in
            // Canvas document-default changes no longer auto-scale tiles.
            // Tiles are already in the correct coordinate space.
        }
        .onChange(of: isInspectorVisible, initial: false) { _, _ in
            updateCanvasViewportSize(for: proxy.size)
        }
        .onChange(of: isTileOverviewVisible, initial: false) { _, _ in
            updateCanvasViewportSize(for: proxy.size)
        }
        // The graph only builds the panel's node list while the panel shows it.
        .onChange(of: isTileOverviewVisible && isGraphLayoutActive, initial: true) { _, showsNodes in
            graphOverviewStore.isNodeListVisible = showsNodes
        }
        // The empty-canvas context menu lives on `canvasBackgroundView()`.
        .overlay(alignment: .bottomTrailing) {
            let hiddenGraphNodeCount = hiddenGraphNodeCountForAddMenu
            let hiddenTileCount = hiddenTileCountForAddMenu
            let showGraphPerformanceNotice = shouldShowGraphPerformanceNotice

            ZStack(alignment: .bottomTrailing) {
                FloatingAddMenuView(
                    isLiveMode: isLiveMode || (layoutMode == .canvas ? isSelectedTabViewOnly : isAutomationViewOnly),
                    layoutMode: (layoutMode == .canvas ? .canvas : .graph),
                    isAddMenuOpen: $isAddMenuOpen,
                    selectedTileCount: selectedTileIDs.count,
                    selectedGraphNodeCount: selectedGraphNodeCount,
                    deleteSelectedTiles: {
                        self.deleteSelectedTiles()
                    },
                    deleteSelectedGraphNodes: {
                        NotificationCenter.default.post(name: .prodLinkDeleteGraphSelectionRequested, object: nil)
                    },
                    addTile: {
                        addEmptyTile(openModuleCatalog: true)
                    },
                    addVerticalGuide: {
                        if !showGuidesEnabled {
                            showGuidesEnabled = true
                        }
                        mutateSelectedTabGuides { guides in
                            guides.addGuide(
                                .vertical,
                                canvasSize: canvasSize,
                                gridSize: CGFloat(gridSizeSetting)
                            )
                        }
                    },
                    addHorizontalGuide: {
                        if !showGuidesEnabled {
                            showGuidesEnabled = true
                        }
                        mutateSelectedTabGuides { guides in
                            guides.addGuide(
                                .horizontal,
                                canvasSize: canvasSize,
                                gridSize: CGFloat(gridSizeSetting)
                            )
                        }
                    },
                    addNode: {
                        NotificationCenter.default.post(
                            name: Notification.Name("Relay.GraphAddNodeRequested"),
                            object: nil
                        )
                    },
                    hiddenNodesCount: hiddenGraphNodeCount,
                    showHiddenNodes: {
                        NotificationCenter.default.post(name: .prodLinkUnhideAllGraphNodesRequested, object: nil)
                    },
                    hiddenTilesCount: hiddenTileCount,
                    showHiddenTiles: {
                        unhideAllTilesOnCurrentTab()
                    }
                )
                .tutorialAnchor("root.addMenu")

                if showGraphPerformanceNotice {
                    Button {
                        showGraphPerformanceNoticeDetails.toggle()
                    } label: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.yellow)
                            .padding(8)
                            .background(Circle().fill(Color.black.opacity(0.64)))
                            .overlay(Circle().stroke(Color.yellow.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Automation Performance Mode")
                    .help("Automation performance mode")
                    .popover(isPresented: $showGraphPerformanceNoticeDetails, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Large automation graph")
                                .font(.headline)

                            Text("To keep editing responsive, Relay can simplify unselected node cards when many nodes are visible.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            Text(forceDetailedNodeRendering
                                 ? "Full node details are currently enabled. Responsiveness may decrease on very large graphs."
                                 : "Simplified node cards are currently enabled.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            Toggle("Show full node details", isOn: $forceDetailedNodeRendering)

                            Text("Selected or actively linked nodes still expand for editing when simplification is on.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .frame(width: 360)
                    }
                    .padding(.trailing, 100)
                    .padding(.bottom, 45)
                }
            }
            .allowsHitTesting(!isDraggingTilesOnCanvas)
        }
        .onChange(of: isDraggingTilesOnCanvas, initial: false) { _, dragging in
            postTileDragViewportOverrideWorkItem?.cancel()
            if dragging {
                isPostTileDragViewportOverrideActive = true
                isAddMenuOpen = false
            } else {
                let viewportWorkItem = DispatchWorkItem {
                    isPostTileDragViewportOverrideActive = false
                }
                postTileDragViewportOverrideWorkItem = viewportWorkItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: viewportWorkItem)
            }
        }

        // Compose chrome as a sibling overlay (not a modifier on the flipped view)
        // so it doesn't inherit the flip animation transaction.
        let composed = ZStack(alignment: .topLeading) {
            base

            chromeOverlays()
                .zIndex(900_000)
                .onPreferenceChange(DashboardMainToolbarFrameKey.self) { frame in
                    if frame != mainToolbarFrame { mainToolbarFrame = frame }
                }

            logExportProgressOverlay()
                .zIndex(910_000)
        }

        withDashboardFileIOAndDialogs(
            withDashboardPersistenceHandlers(composed)
        )
    }
    // MARK: - Legacy Import Migration (tile-level fields -> modules)

        /// Older dashboard files (pre "pluginized modules") stored content directly on the tile
        /// (e.g. `shureChannelSelection`) and often had `kind = empty` with no `modules`.
        /// This migration reconstructs modern `tile.modules` so imported dashboards render.
        private func migrateLegacyTilesToModulesIfNeeded() {
            guard !tabs.isEmpty else { return }

            var didChange = false

            for tabIndex in tabs.indices {
                for tileIndex in tabs[tabIndex].tiles.indices {
                    var tile = tabs[tabIndex].tiles[tileIndex]

                    let existingModules = tile.modules ?? []

                    // If the tile already has modules, do not modify it.
                    if !existingModules.isEmpty {
                        continue
                    }

                    // --- Legacy reconstruction path ---
                    // Build module list based on legacy tile fields.
                    var reconstructed: [DashboardModuleModel] = []

                    // 1) Legacy Shure: tile.shureChannelSelection existed on the tile.
                    if let legacySelection = tile.shureChannelSelection {
                        var cfg = ShureModuleConfig.default()
                        cfg.selectedChannel = legacySelection

                        // Legacy tiles had a single Shure module worth of content.
                        let shureModule = DashboardModuleModel(
                            kind: .shureWireless,
                            order: 0,
                            shureConfig: cfg
                        )
                        reconstructed.append(shureModule)

                    } else {
                        // 2) Legacy tile.kind fallback (best-effort).
                        switch tile.kind {
                        case .empty:
                            // Leave truly empty tiles empty.
                            break

                        case .person(let personModel):
                            reconstructed.append(DashboardModuleModel(kind: .person(personModel), order: 0))

                        case .time:
                            reconstructed.append(DashboardModuleModel(kind: .time, order: 0, timeConfig: TimeModuleConfig.default()))

                        case .pcoPlaceholder:
                            reconstructed.append(
                                DashboardModuleModel(
                                    kind: .pcoRundown,
                                    order: 0,
                                    pcoConfig: PCOModuleConfig.rundownDefault()
                                )
                            )
                        }
                    }

                    // Apply if we actually built anything meaningful.
                    if !reconstructed.isEmpty {
                        tile.modules = reconstructed
                        // When module-first, legacy kind is not meaningful.
                        tile.kind = .empty
                        tabs[tabIndex].tiles[tileIndex] = tile
                        didChange = true
                    }
                }
            }

            if didChange {
                saveState.hasUnsavedChanges = true
                scheduleTabsSaveDebounced()

                #if DEBUG
                let totalTiles = tabs.first?.tiles.count ?? 0
                let tilesWithModules = tabs.first?.tiles.filter { !($0.modules?.isEmpty ?? true) }.count ?? 0
                let moduleTotal = tabs.first?.tiles.reduce(0) { $0 + ($1.modules?.count ?? 0) } ?? 0
                print("[Import] MIGRATED tiles=\(totalTiles) tilesWithModules=\(tilesWithModules) moduleTotal=\(moduleTotal)")
                #endif
            }
        }
    // MARK: - View Composition Helpers (reduce type-check complexity)

// MARK: - Automation Runtime (runs in both Canvas + Graph modes)
@ObservedObject private var graphAutomationRuntime = GraphAutomationRuntime.shared
@State private var didStartGraphAutomationRuntime: Bool = false
@State private var didInstallSendAllListener: Bool = false

    /// Safely read UI/main-actor state from any thread.
    /// If already on the main thread, executes inline.
    /// If called from a background thread, synchronously hops to main.
    private func onMainSync<T>(_ work: () -> T) -> T {
        if Thread.isMainThread {
            return work()
        }
        var result: T! = nil
        DispatchQueue.main.sync {
            result = work()
        }
        return result
    }

    /// Best-effort: build "Position — Name" labels for the active tab.
    /// This is used by Send-All to match the keys used in `consoleChannelAssignments`.
    private func activeTabPeopleLabels() -> [String] {
        guard tabs.indices.contains(selectedTabIndex) else { return [] }
        let tab = tabs[selectedTabIndex]

        func unwrapOptional(_ any: Any) -> Any? {
            let m = Mirror(reflecting: any)
            guard m.displayStyle == .optional else { return any }
            return m.children.first?.value
        }

        func norm(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 1) If tab already has a cached array of formatted labels, use it.
        let cachedArrayKeys: Set<String> = [
            "pcoPositionAssignments",
            "pcoAllPositionAssignments",
            "peopleLabels",
            "peopleLabelsInOrder",
            "pcoPeopleLabels"
        ]

        for child in Mirror(reflecting: tab).children {
            guard let label = child.label, cachedArrayKeys.contains(label) else { continue }

            if let arr = unwrapOptional(child.value) as? [String] {
                let cleaned = arr.map(norm).filter { !$0.isEmpty }
                if !cleaned.isEmpty { return cleaned }
            }

            // Common mapping shapes: [String: String] (position -> person)
            if let dict = unwrapOptional(child.value) as? [String: String] {
                let labels = dict
                    .map { "\(norm($0.key)) — \(norm($0.value))" }
                    .map(norm)
                    .filter { !$0.isEmpty && !$0.hasPrefix("—") }
                    .sorted()
                if !labels.isEmpty { return labels }
            }
        }

        // 2) If we find a collection of structs/classes with position + name fields, pack them.
        let m = Mirror(reflecting: tab)
        for child in m.children {
            guard let label = child.label else { continue }
            guard label.lowercased().contains("position") || label.lowercased().contains("assignment") else { continue }

            guard let v = unwrapOptional(child.value) else { continue }
            let vm = Mirror(reflecting: v)
            guard vm.displayStyle == .collection else { continue }

            var packed: [String] = []
            for item in vm.children.map({ $0.value }) {
                let im = Mirror(reflecting: item)
                var pos: String? = nil
                var name: String? = nil

                for f in im.children {
                    guard let k = f.label else { continue }
                    let key = k.lowercased()
                    if pos == nil && (key.contains("position") || key == "role") {
                        if let s = unwrapOptional(f.value) as? String { pos = norm(s) }
                    }
                    if name == nil && (key.contains("person") || key.contains("name")) {
                        if let s = unwrapOptional(f.value) as? String { name = norm(s) }
                    }
                }

                let p = norm(pos ?? "")
                let n = norm(name ?? "")
                if !p.isEmpty && !n.isEmpty {
                    packed.append("\(p) — \(n)")
                }
            }

            let cleaned = packed.map(norm).filter { !$0.isEmpty }
            if !cleaned.isEmpty { return cleaned }
        }

        return []
    }

    private func withDashboardPersistenceHandlers<Content: View>(_ content: Content) -> some View {
        // Break the long modifier chain into chunks to avoid type-check timeouts.
        let a = content
            .onChange(of: tabs, initial: false) { _, _ in
                // Defer mutations to avoid "Publishing changes from within view updates" and UI snap-back.
                DispatchQueue.main.async {
                    let shouldMarkUnsavedChanges =
                        !isReplacingDocumentState && Date() >= suppressUnsavedChangesUntil

                    // Keep selection index valid to avoid out-of-bounds crashes during delete/reorder/import.
                    if tabs.isEmpty {
                        selectedTabIndex = 0
                    } else if selectedTabIndex < 0 {
                        selectedTabIndex = 0
                    } else if selectedTabIndex >= tabs.count {
                        selectedTabIndex = tabs.count - 1
                    }

                    if shouldMarkUnsavedChanges {
                        saveState.hasUnsavedChanges = true
                    }

                    // Cheap, and automation triggers read these right away: keep them per edit.
                    syncGraphAutomationRuntimeSnapshots()
                    // A tab's own automations count toward which dashboard is open.
                    refreshRunnerFingerprint()
                    syncAutomationRunner()

                    // Keep automation runtime provider up-to-date (avoid stale tab copies).
                    graphAutomationRuntime.setActiveTabProvider { [weak lanService] in
                        _ = lanService // keep capture list non-empty and explicit; avoids capturing `tabs`.
                        guard tabs.indices.contains(selectedTabIndex) else { return nil }
                        return tabs[selectedTabIndex]
                    }
                }
            }
            .onChange(of: isInspectorVisible, initial: false) { _, visible in
                // When leaving the inspector, publish one consolidated LAN update.
                if !visible {
                    scheduleLANShareUpdateDebounced()
                }
            }

        let b = a
            .onReceive(NotificationCenter.default.publisher(for: .saveDashboardRequested)) { _ in
                documentController.saveCurrentDocumentAs()
            }
            // Thumbnails an autosave skipped: Home shows them, and leaving the app may be
            // the last chance before quitting.
            .onReceive(NotificationCenter.default.publisher(for: .showHomeRequested)) { _ in
                flushPendingThumbnail()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAppTerminateRequested)) { _ in
                flushPendingThumbnail()
            }
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                flushPendingThumbnail()
            }
            #else
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                flushPendingThumbnail()
            }
            #endif
            .onReceive(NotificationCenter.default.publisher(for: .lanImportRequested)) { note in
                guard let shareId = note.userInfo?["shareId"] as? String else { return }
                guard let manifest = lanService.remoteTabs.first(where: { $0.shareId == shareId }) else { return }

                DispatchQueue.main.async {
                    pendingLANImportManifest = manifest
                    showingLANImportDialog = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .saveDashboardQuickRequested)) { _ in
                documentController.saveCurrentDocument()
            }

        let c = b
            .onReceive(NotificationCenter.default.publisher(for: .openDashboardRequested)) { _ in
                documentController.openDocument()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAppTerminateRequested)) { _ in
                documentController.quitApplication()
            }
#if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: .dashboardCloseWindowRequested)) { note in
                let window = note.object as? NSWindow
                // ⌘W in another window (Variables) closes that window, with no save prompt.
                if let window, !windowCloseCoordinator.isDashboardWindow(window) {
                    window.performClose(nil)
                    return
                }
                if let window {
                    windowCloseCoordinator.markPendingClose(window: window)
                }
                requestCloseWindow()
            }
#endif
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkShowSettings)) { _ in
                settingsInitialSelection = .general
                showingSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkShowKeyboardShortcuts)) { _ in
                showingKeyboardShortcuts = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .relayShowSharedValues)) { _ in
                #if os(macOS)
                openWindow(id: "shared-values")
                #else
                showingSharedValues = true
                #endif
            }
            .onReceive(NotificationCenter.default.publisher(for: .showAudioInputsConfigRequested)) { _ in
                settingsInitialSelection = .audio(.measurement)
                showingSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .showTranscriptionInputsConfigRequested)) { _ in
                settingsInitialSelection = .audio(.transcription)
                showingSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .transcriptionInputAdded)) { note in
                addTranscriptionInputToCurrentTab(note.userInfo?[TranscriptionInputsConfigStore.addedInputIDKey] as? UUID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkExportLogsRequested)) { _ in
                print("[Logs] Export requested")
                exportLogs()
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkDeleteSelectionRequested)) { _ in
                guard !shouldBlockDelete else { return }
                // Edit ▸ Delete acts on whatever the visible view has selected.
                if layoutMode == .graph {
                    // Like the graph's Delete key: a selected link first, else the selected nodes.
                    NotificationCenter.default.post(name: .dashboardDeleteGraphSelectionRequested, object: nil)
                } else {
                    deleteSelectedTiles()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkGraphSelectionCountChanged)) { note in
                selectedGraphNodeCount = (note.object as? Int) ?? 0
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodLinkToggleVisibilityRequested)) { _ in
                if layoutMode == .graph {
                    let hiddenGraphNodeCount: Int = {
                        guard tabs.indices.contains(selectedTabIndex) else { return 0 }
                        return effectiveGraphForTab(at: selectedTabIndex)?.hiddenNodeIds.count ?? 0
                    }()
                    if hiddenGraphNodeCount > 0 {
                        NotificationCenter.default.post(name: .prodLinkUnhideAllGraphNodesRequested, object: nil)
                    } else {
                        NotificationCenter.default.post(name: .prodLinkToggleGraphNodeVisibilityRequested, object: nil)
                    }
                } else if currentTabHasHiddenTiles() {
                    unhideAllTilesOnCurrentTab()
                } else {
                    toggleVisibilityForSelectedTiles()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .duplicateTileRequested)) { note in
                // A tile's context menu names the tiles it acts on; the menu bar and toolbar
                // duplicate the selection.
                duplicateSelectedTiles(ids: note.object as? Set<UUID>)
            }
            .onReceive(NotificationCenter.default.publisher(for: .createTileGroupRequested)) { _ in
                guard !isLiveMode else { return }
                guard !isTextInputActive else { return }
                guard selectedTileIDs.count >= 1 else { return }
                tileGroupSheetMode = .create
                editingTileGroupID = nil
                seedTileGroupDraft()
                if showingTileGroupSheet {
                    showingTileGroupSheet = false
                    DispatchQueue.main.async {
                        showingTileGroupSheet = true
                    }
                } else {
                    showingTileGroupSheet = true
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .prodlinkOpenExternalDeviceSettings)) { note in
                guard let id = note.object as? ExternalDeviceConfig.ID else { return }

                // Deep-link into the editor for this device
                externalDevicesEntryMode = .editDeviceOnly
                externalDevicesInitialSelection = id

                // Present on next runloop so the sheet reads the updated selection
                DispatchQueue.main.async {
                    showExternalDevicesSettingsSheet = true
                }
            }

        let d = c
            // View menu: Cmd+1 / Cmd+2
            .onReceive(NotificationCenter.default.publisher(for: .dashboardCanvasViewRequested)) { _ in
                guard layoutMode != .canvas else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    layoutMode = .canvas
                    dashboardViewMode = "canvas"

                    // Resume LAN mirror polling when leaving Graph/Automation view.
                    if selectedLANShareId != nil {
                        startLANMirrorRefreshLoop()
                    }

                    // Match toolbar behavior when switching modes.
                    clearSelectionForViewSwitch()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAutomationViewRequested)) { _ in
                guard layoutMode != .graph else { return }
                afterPrewarmingAutomationView {
                    guard layoutMode != .graph else { return }
                    withAnimation(.easeInOut(duration: 0.25)) {
                        layoutMode = .graph
                        dashboardViewMode = "automation"

                        // Stop LAN mirror polling while in Graph/Automation view.
                        lanMirrorRefreshTask?.cancel()
                        lanMirrorRefreshTask = nil

                        // Match toolbar behavior when switching modes.
                        clearSelectionForViewSwitch()
                    }
                }

                if !learnAutomationHintSeen && !isTutorialCaptureActive {
                    learnAutomationHintSeen = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        guard layoutMode == .graph else { return }
                        showLearnHint(.automation)
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.appControl)) { note in
                handleAppControlNotification(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardSelectFirstTabRequested)) { _ in
                performAppControlAction(.selectFirstTab)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAddTabRequested)) { _ in
                addTab()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardSelectPreviousTabRequested)) { _ in
                performAppControlAction(.selectPreviousTab)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardSelectNextTabRequested)) { _ in
                performAppControlAction(.selectNextTab)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardSelectLastTabRequested)) { _ in
                performAppControlAction(.selectLastTab)
            }

        let e = d
            // Keep View menu checkmarks in sync with the actual mode (fix stale AppStorage on launch)
            .onAppear {
                dashboardViewMode = (layoutMode == .graph) ? "automation" : "canvas"
            }
            .onAppear {
                if !didStartGraphAutomationRuntime {
                    didStartGraphAutomationRuntime = true
                    graphAutomationRuntime.start(center: .default)
                }
                syncGraphAutomationRuntimeSnapshots()
                // Install the always-on Send-All listener once so Canvas mode can execute console actions.
                if !didInstallSendAllListener {
                    didInstallSendAllListener = true

                    GraphActionExecutor.installSendAllToConsolesListener(
                        snapshotDevicesProvider: {
                            onMainSync {
                                ExternalDevicesStore.shared.currentSnapshot().devices.map { $0 as Any }
                            }
                        },
                        rundownTitlesProvider: {
                            onMainSync {
                                guard tabs.indices.contains(selectedTabIndex) else { return [] }
                                return snapshotRundownTitles(for: tabs[selectedTabIndex])
                            }
                        },
                        peopleLabelsProvider: {
                            onMainSync {
                                activeTabPeopleLabels()
                            }
                        },
                        linkedConsoleIdsProvider: {
                            onMainSync {
                                guard tabs.indices.contains(selectedTabIndex) else { return [] }
                                let tabAny: Any = tabs[selectedTabIndex]

                                func unwrapOptional(_ any: Any) -> Any? {
                                    let m = Mirror(reflecting: any)
                                    guard m.displayStyle == .optional else { return any }
                                    return m.children.first?.value
                                }

                                let mirror = Mirror(reflecting: tabAny)
                                let keys: Set<String> = ["graph", "dashboardGraph", "automationGraph"]

                                for child in mirror.children {
                                    guard let label = child.label, keys.contains(label) else { continue }
                                    if let g = unwrapOptional(child.value) as? DashboardGraph {
                                        return GraphActionExecutor.linkedConsoleExternalDeviceIds(in: g)
                                    }
                                }
                                return []
                            }
                        },
                        pcoRundownLinkedConsoleIdsProvider: {
                            onMainSync {
                                guard tabs.indices.contains(selectedTabIndex) else { return Set<UUID>() }
                                let tab = tabs[selectedTabIndex]

                                // 1) Collect node ids for PCO Rundown sender nodes in this tab.
                                // Module-first, with legacy fallback.
                                let pcoTileNodeIds: Set<UUID> = Set(tab.tiles.compactMap { tile in
                                    if let modules = tile.modules {
                                        for m in modules {
                                            // Avoid hard-typing against enum cases here; keep it resilient.
                                            if String(describing: m.kind).contains("pcoRundown") {
                                                return tile.id
                                            }
                                        }
                                    }
                                    // Legacy fallback
                                    if String(describing: tile.kind).contains("pco") {
                                        return tile.id
                                    }
                                    return nil
                                })

                                guard !pcoTileNodeIds.isEmpty else { return Set<UUID>() }

                                // 2) Extract the graph model from the tab (same reflection approach as linkedConsoleIdsProvider).
                                let tabAny: Any = tab

                                func unwrapOptional(_ any: Any) -> Any? {
                                    let m = Mirror(reflecting: any)
                                    guard m.displayStyle == .optional else { return any }
                                    return m.children.first?.value
                                }

                                let mirror = Mirror(reflecting: tabAny)
                                let keys: Set<String> = ["graph", "dashboardGraph", "automationGraph"]

                                var graph: DashboardGraph? = nil
                                for child in mirror.children {
                                    guard let label = child.label, keys.contains(label) else { continue }
                                    if let g = unwrapOptional(child.value) as? DashboardGraph {
                                        graph = g
                                        break
                                    }
                                }
                                guard let g = graph else { return Set<UUID>() }

                                // 3) Find console-node ids directly linked FROM a PCO Rundown node.
                                let linkedConsoleNodeIds: Set<UUID> = Set(
                                    g.links
                                        .filter { $0.isEnabled }
                                        .filter { pcoTileNodeIds.contains($0.fromTileId) }
                                        .map { $0.toTileId }
                                )

                                guard !linkedConsoleNodeIds.isEmpty else { return Set<UUID>() }

                                // 4) Map console node ids -> externalDeviceIds using the SAME hashing as GraphDashboardView.
                                func graphNodeId(forExternalDeviceId id: UUID) -> UUID {
                                    let data = Data(id.uuidString.utf8)
                                    let digest = SHA256.hash(data: data)
                                    let bytes = Array(digest.prefix(16))

                                    var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
                                        (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)

                                    withUnsafeMutableBytes(of: &uuidBytes) { buf in
                                        buf.copyBytes(from: bytes)
                                    }

                                    return UUID(uuid: uuidBytes)
                                }

                                let liveConsoles = ExternalDevicesStore.shared.devices
                                    .filter { $0.kind == .audioConsole }

                                var externalIds = Set<UUID>()

                                // First pass: new-style nodes stored in consoleDeviceIdByNodeId
                                // (nodes created after the multi-instance feature landed use fresh UUIDs).
                                var unresolvedNodeIds = Set<UUID>()
                                for nodeId in linkedConsoleNodeIds {
                                    if let deviceId = g.consoleDeviceIdByNodeId[nodeId.uuidString] {
                                        externalIds.insert(deviceId)
                                    } else {
                                        unresolvedNodeIds.insert(nodeId)
                                    }
                                }

                                // Second pass: backward compat — old nodes used SHA-256-derived UUIDs.
                                if !unresolvedNodeIds.isEmpty {
                                    for dev in liveConsoles {
                                        let nodeId = graphNodeId(forExternalDeviceId: dev.id)
                                        if unresolvedNodeIds.contains(nodeId) {
                                            externalIds.insert(dev.id)
                                        }
                                    }
                                }

                                return externalIds
                            }
                        },
                        log: { msg in
                            #if DEBUG
                            print(msg)
                            #endif
                        }
                    )
                }
                // The runtime is the only automation executor, in both Canvas and Automation view
                // (the Automation view no longer runs triggers itself), so it stays enabled.
                graphAutomationRuntime.setEnabled(true)
                registerAutomationRuntimeGraphUpdater()
                syncGraphAutomationRuntimeSnapshots()
                graphAutomationRuntime.setActiveTabProvider { [weak lanService] in
                    _ = lanService
                    guard tabs.indices.contains(selectedTabIndex) else { return nil }
                    return tabs[selectedTabIndex]
                }
            }
            .onChange(of: layoutMode, initial: false) { _, isEnabled in
                dashboardViewMode = (layoutMode == .graph) ? "automation" : "canvas"
                if layoutMode == .canvas {
                    // The Automation view registers its own updater while it's showing.
                    registerAutomationRuntimeGraphUpdater()
                }
                syncGraphAutomationRuntimeSnapshots()
                graphAutomationRuntime.setActiveTabProvider { [weak lanService] in
                    _ = lanService
                    guard tabs.indices.contains(selectedTabIndex) else { return nil }
                    return tabs[selectedTabIndex]
                }
                updateLANPollingState()
            }
            .onChange(of: selectedTabIndex, initial: false) { _, newValue in
                syncGraphAutomationRuntimeSnapshots()
                graphAutomationRuntime.setActiveTabProvider { [weak lanService] in
                    _ = lanService
                    guard tabs.indices.contains(selectedTabIndex) else { return nil }
                    return tabs[selectedTabIndex]
                }
                if tabs.indices.contains(newValue) {
                    NotificationCenter.default.post(
                        name: .relayTabDidChange,
                        object: nil,
                        userInfo: ["tabId": tabs[newValue].id, "tabIndex": newValue]
                    )
                }
            }

        let f = e
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: NSText.didBeginEditingNotification)) { _ in
                // During tab interactions (rename/drag/reorder), the toolbar manages focus.
                guard !isTabInteractionActive else { return }
                isTextInputActive = true
                updateLANPollingState()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSText.didEndEditingNotification)) { _ in
                // During tab interactions (rename/drag/reorder), the toolbar manages focus.
                guard !isTabInteractionActive else { return }
                DispatchQueue.main.async {
                    isTextInputActive = false
                    updateLANPollingState()
                }
            }
            #elseif os(iOS)
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { _ in
                isTextInputActive = true
                updateLANPollingState()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { _ in
                isTextInputActive = true
                updateLANPollingState()
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) { _ in
                DispatchQueue.main.async {
                    isTextInputActive = false
                    updateLANPollingState()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) { _ in
                DispatchQueue.main.async {
                    isTextInputActive = false
                    updateLANPollingState()
                }
            }
            #endif
            .onReceive(
                NotificationCenter.default.publisher(
                    for: Notification.Name("Relay.ToggleLiveModeRequested")
                )
            ) { _ in
                withAnimation(.easeInOut(duration: 0.25)) {
                    isLiveMode.toggle()

                    if isLiveMode {
                        // When entering live mode, hide the inspector and clear the editing tile.
                        isInspectorVisible = false
                        editingTileID = nil
                    }

                    let caption = isLiveMode ? "Live Mode" : "Edit Mode"
                    modeBannerText = caption
                    modeBannerSubtitle = nil
                    modeBannerVisible = true

                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        // Only hide if we're still showing the same caption (prevents race conditions).
                        if modeBannerText == caption {
                            modeBannerVisible = false
                        }
                    }
                }
            }
            #if os(macOS)
            .onDeleteCommand {
                deleteSelectionFromKeyboard()
            }
            #endif

        return f
    }

    // MARK: - Menu bar commands (Edit ▸ Arrange, View zoom, Window, Tabs)

    /// What the menu bar shows and enables; pushed into `DashboardMenuState`.
    private var menuSnapshot: DashboardMenuSnapshot {
        let tab = selectedTabSafe
        let isLocalTabShowing = selectedLANShareId == nil && tab != nil
        return DashboardMenuSnapshot(
            selectedTileCount: selectedTileIDs.count,
            selectedGraphNodeCount: selectedGraphNodeCount,
            isInspectorVisible: isInspectorVisible,
            isTileOverviewVisible: isTileOverviewVisible,
            hasTilesInTab: !(tab?.tiles.isEmpty ?? true),
            isEditableTabSelected: isLocalTabShowing && !isSelectedTabReadOnly,
            canDeleteSelectedTab: isLocalTabShowing && tabs.count > 1,
            hasDefaultTileStyle: defaultTileStyle != nil
        )
    }

    /// Menu-bar canvas edits apply only to a local tab's canvas, outside Live Mode.
    private var canApplyCanvasMenuEdit: Bool {
        layoutMode == .canvas && !isLiveMode && selectedLANShareId == nil
            && tabs.indices.contains(selectedTabIndex)
            && !isSelectedTabReadOnly
    }

    private func withMenuCommandHandlers<Content: View>(_ content: Content) -> some View {
        let a = content
            .onChange(of: menuSnapshot, initial: true) { _, snapshot in
                DashboardMenuState.shared.update(snapshot)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardViewportZoomRequested)) { note in
                guard !isLiveMode, let command = note.object as? ViewportZoomCommand else { return }
                if layoutMode == .graph {
                    // Only the showing graph zooms: on iPad the canvas side's graph stays built.
                    NotificationCenter.default.post(name: .dashboardGraphZoomRequested, object: command)
                } else {
                    applyCanvasZoomCommand(command)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardShowRostersRequested)) { _ in
                showingRosters = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardShowTabSettingsRequested)) { _ in
                showingPCOConfigForTab = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardDuplicateSelectedTabRequested)) { _ in
                guard !isLiveMode, selectedLANShareId == nil,
                      tabs.indices.contains(selectedTabIndex),
                      tabs[selectedTabIndex].lanMirrorShareId == nil else { return }
                duplicateTab(at: selectedTabIndex)
            }

        let b = a
            .onReceive(NotificationCenter.default.publisher(for: .dashboardDistributeSelectedTilesRequested)) { note in
                guard let axis = note.object as? DistributeAxis else { return }
                if layoutMode == .graph {
                    forwardGraphArrangeCommand(.distribute(axis))
                } else if canApplyCanvasMenuEdit {
                    distributeSelectedTiles(axis: axis)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardFillSelectedTilesRequested)) { note in
                guard let axis = note.object as? DistributeAxis,
                      layoutMode != .graph, canApplyCanvasMenuEdit else { return }
                fillSelectedTiles(axis: axis)
            }
            // A tile's context menu names the tiles it acts on; the menu bar uses the selection.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAlignSelectedTilesToGridRequested)) { note in
                guard canApplyCanvasMenuEdit else { return }
                alignTilesToGrid(ids: (note.object as? Set<UUID>) ?? selectedTileIDs)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardResolveTileOverlapsRequested)) { note in
                guard canApplyCanvasMenuEdit else { return }
                resolveTileOverlaps(ids: (note.object as? Set<UUID>) ?? selectedTileIDs)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardHideTilesRequested)) { note in
                guard canApplyCanvasMenuEdit,
                      let ids = note.object as? Set<UUID>, !ids.isEmpty else { return }
                toggleVisibility(forTileIDs: ids)
            }
            .background(zoomInAlternateShortcut)
            .background(tabSwitchAlternateShortcuts)

        let c = b
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAlignSelectionRequested)) { note in
                guard let alignment = note.object as? ArrangeAlignment else { return }
                if layoutMode == .graph {
                    forwardGraphArrangeCommand(.align(alignment))
                } else if canApplyCanvasMenuEdit {
                    alignSelectedTiles(to: alignment)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardMatchTileSizeRequested)) { note in
                guard canApplyCanvasMenuEdit, let dimension = note.object as? ArrangeMatchDimension else { return }
                matchSelectedTileSize(dimension)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardTidyUpNodesRequested)) { _ in
                guard layoutMode == .graph else { return }
                forwardGraphArrangeCommand(.tidyUp)
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardTileClipboardRequested)) { note in
                guard let request = note.object as? DashboardTileClipboardRequest else { return }
                handleTileClipboardRequest(request)
            }
            .onReceive(NotificationCenter.default.publisher(for: .copyTileStyleRequested)) { note in
                copyTileStyle(from: note.object as? UUID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .renameTileRequested)) { note in
                beginRenameTile(note.object as? UUID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .pasteTileStyleRequested)) { note in
                pasteTileStyle(onto: note.object as? Set<UUID>)
            }
            .onReceive(NotificationCenter.default.publisher(for: .resetTileStyleRequested)) { note in
                applyTileStyle(resetTileStyle, to: note.object as? Set<UUID>, undoName: "Reset Style")
            }
            .onReceive(NotificationCenter.default.publisher(for: .setDefaultTileStyleRequested)) { note in
                setDefaultTileStyle(from: note.object as? UUID)
            }
            .onReceive(NotificationCenter.default.publisher(for: .clearDefaultTileStyleRequested)) { _ in
                clearDefaultTileStyle()
            }
            .onReceive(NotificationCenter.default.publisher(for: .dashboardAddItemRequested)) { _ in
                guard !isLiveMode, selectedLANShareId == nil,
                      tabs.indices.contains(selectedTabIndex),
                      !isSelectedTabReadOnly else { return }
                if layoutMode == .graph {
                    NotificationCenter.default.post(name: Notification.Name("Relay.GraphAddNodeRequested"), object: nil)
                } else {
                    addEmptyTile(
                        atViewportPoint: canvasPointer.isOverEmptyCanvas ? canvasPointer.viewportLocation : nil,
                        openModuleCatalog: true
                    )
                }
            }

        let d = c
            .onReceive(NotificationCenter.default.publisher(for: .dashboardShowCommandPaletteRequested)) { _ in
                if showingCommandPalette {
                    showingCommandPalette = false
                } else if !hasBlockingModalPresented {
                    commandPaletteRecentIDs = CommandPaletteRecents.load()
                    commandPaletteGraphItems = []
                    // Before the palette's search field takes focus from the editor.
                    SharedValuePickerCoordinator.shared.capturePaletteTarget()
                    commandPaletteInsertsVariables = SharedValuePickerCoordinator.shared.paletteTarget != nil
                    commandPaletteVariables = SharedValueStore.shared.snapshot.values
                        .map { (name: $0.name, value: $0.displayValue, keywords: SharedValueSearchTerms.keywords(for: $0.binding)) }
                        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    if layoutMode == .graph {
                        post(.dashboardCommandPaletteCollectGraphItems, CommandPaletteGraphRequest { items in
                            commandPaletteGraphItems = items
                        })
                    }
                    showingCommandPalette = true
                }
            }
            .onChange(of: showingCommandPalette) { _, isOpen in
                CommandPalettePresence.isOpen = isOpen
                if !isOpen {
                    commandPaletteGraphItems = []
                    commandPaletteVariables = []
                }
            }
            .overlay {
                if showingCommandPalette {
                    commandPaletteOverlay
                }
            }

        return d
    }

    /// Hands an Edit ▸ Arrange command to the showing graph (a local tab, outside Live Mode).
    private func forwardGraphArrangeCommand(_ command: GraphArrangeCommand) {
        guard !isLiveMode, selectedLANShareId == nil,
              tabs.indices.contains(selectedTabIndex),
              !isSelectedTabReadOnly else { return }
        NotificationCenter.default.post(name: .dashboardGraphArrangeRequested, object: command)
    }

    // MARK: - Command palette (View ▸ Command Palette, ⌘K)

    private var commandPaletteOverlay: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.2)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { showingCommandPalette = false }
                .accessibilityHidden(true)
            CommandPaletteView(
                items: commandPaletteItems(),
                recentIDs: commandPaletteRecentIDs,
                onRun: { item in
                    CommandPaletteRecents.record(item.id)
                    showingCommandPalette = false
                    // After the panel goes, so a sheet the command opens can present and
                    // keyboard focus is back where the command expects it.
                    DispatchQueue.main.async { item.perform() }
                },
                onDismiss: { showingCommandPalette = false }
            )
            .padding(.top, 72)
            .padding(.horizontal, 20)
        }
    }

    private func post(_ name: Notification.Name, _ object: Any? = nil) {
        NotificationCenter.default.post(name: name, object: object)
    }

    /// What the palette can do right now: the menu commands that are enabled (with their
    /// shortcuts), modules to add (nodes in Automation View), then every tab, tile and
    /// module to jump to, and the Automation View's nodes.
    private func commandPaletteItems() -> [CommandPaletteItem] {
        let graphAdds = commandPaletteGraphItems.filter { $0.section == .add }
        let graphNodes = commandPaletteGraphItems.filter { $0.section != .add }
        return commandPaletteEditItems()
            + commandPaletteArrangeItems()
            + commandPaletteViewItems()
            + commandPaletteDocumentItems()
            + commandPaletteAddModuleItems()
            + graphAdds
            + commandPaletteNavigationItems()
            + graphNodes
            + commandPaletteVariableItems()
    }

    /// Every variable, found by name or current value. Choosing one inserts `#{name}`
    /// where the user was typing as the palette opened, or copies it.
    private func commandPaletteVariableItems() -> [CommandPaletteItem] {
        let inserts = commandPaletteInsertsVariables
        return commandPaletteVariables.map { variable in
            CommandPaletteItem(
                id: "variable:\(variable.name)",
                title: variable.name,
                section: .variables,
                systemImage: "number.square",
                // Where it comes from too: "pco" finds planning_center_…, "shure" a receiver's.
                keywords: ["variable"] + variable.keywords,
                subtitle: variable.value.isEmpty ? nil : String(variable.value.prefix(80)),
                trailingNote: inserts ? "Insert" : "Copy"
            ) {
                _ = SharedValuePickerCoordinator.shared.insertFromPalette(name: variable.name)
            }
        }
    }

    private var commandPaletteEditableTab: Bool {
        selectedLANShareId == nil && tabs.indices.contains(selectedTabIndex) && !isSelectedTabReadOnly
    }

    private func commandPaletteEditItems() -> [CommandPaletteItem] {
        let isGraph = layoutMode == .graph
        let canEdit = !isLiveMode && commandPaletteEditableTab
        let selectionCount = isGraph ? selectedGraphNodeCount : selectedTileIDs.count
        var items: [CommandPaletteItem] = []

        if canEdit {
            items.append(.init(id: "edit.add", title: isGraph ? "Add Node…" : "Add Tile…", section: .commands,
                               systemImage: "plus", shortcut: "⇧⌘N", keywords: ["new", "insert", "module"]) {
                post(.dashboardAddItemRequested)
            })
        }
        if canEdit && selectionCount > 0 {
            items.append(.init(id: "edit.cut", title: "Cut", section: .commands, systemImage: "scissors", shortcut: "⌘X") {
                clipboardCommand(.cut)
            })
        }
        if selectionCount > 0 {
            items.append(.init(id: "edit.copy", title: "Copy", section: .commands, systemImage: "doc.on.doc", shortcut: "⌘C") {
                clipboardCommand(.copy)
            })
        }
        if canEdit && (isGraph ? DashboardClipboard.hasGraphNodes : DashboardClipboard.hasTiles) {
            items.append(.init(id: "edit.paste", title: "Paste", section: .commands, systemImage: "doc.on.clipboard", shortcut: "⌘V") {
                clipboardCommand(.paste)
            })
        }
        if canEdit && !isGraph && selectionCount == 1 {
            items.append(.init(id: "edit.renameTile", title: "Rename Tile…", section: .commands,
                               systemImage: "pencil", keywords: ["name", "title"]) {
                beginRenameTile(nil)
            })
        }
        if !isGraph && selectionCount == 1 {
            items.append(.init(id: "edit.copyStyle", title: "Copy Style", section: .commands,
                               systemImage: "paintbrush", shortcut: "⌥⌘C", keywords: ["format", "look"]) {
                copyTileStyle(from: nil)
            })
        }
        if canEdit && !isGraph && selectionCount > 0 && DashboardClipboard.hasTileStyle {
            items.append(.init(id: "edit.pasteStyle", title: DashboardMenuTitles.pasteStyle(count: selectionCount),
                               section: .commands, systemImage: "paintbrush.pointed", shortcut: "⌥⌘V",
                               keywords: ["format", "look"]) {
                pasteTileStyle(onto: nil)
            })
        }
        if canEdit && !isGraph && selectionCount > 0 {
            items.append(.init(id: "edit.resetStyle", title: DashboardMenuTitles.resetStyle(count: selectionCount),
                               section: .commands, systemImage: "arrow.counterclockwise",
                               keywords: ["format", "look", "default", "clear"]) {
                applyTileStyle(resetTileStyle, to: nil, undoName: "Reset Style")
            })
        }
        if canEdit && !isGraph && selectionCount == 1 {
            items.append(.init(id: "edit.setDefaultStyle", title: "Set as Default Style", section: .commands,
                               systemImage: "star", keywords: ["format", "look", "new tiles"]) {
                setDefaultTileStyle(from: nil)
            })
        }
        if canEdit && defaultTileStyle != nil {
            items.append(.init(id: "edit.clearDefaultStyle", title: "Clear Default Style", section: .commands,
                               systemImage: "star.slash", keywords: ["format", "look", "new tiles"]) {
                clearDefaultTileStyle()
            })
        }
        if canEdit && selectionCount > 0 {
            items.append(.init(id: "edit.duplicate", title: isGraph ? "Duplicate Node" : "Duplicate Tile", section: .commands,
                               systemImage: "square.on.square", shortcut: "⌘D", keywords: ["copy"]) {
                post(isGraph ? .duplicateGraphNodesRequested : .duplicateTileRequested)
            })
            items.append(.init(id: "edit.delete", title: DashboardMenuTitles.deleteSelection(isAutomation: isGraph), section: .commands,
                               systemImage: "trash", shortcut: "⌫", keywords: ["remove"]) {
                post(.prodLinkDeleteSelectionRequested)
            })
        }
        if commandPaletteEditableTab && (isGraph || !(selectedTabSafe?.tiles.isEmpty ?? true)) {
            items.append(.init(id: "edit.selectAll", title: "Select All", section: .commands,
                               systemImage: "checkmark.circle", shortcut: "⌘A") {
                if layoutMode == .graph {
                    post(.dashboardGraphSelectAllRequested)
                } else {
                    selectAllTiles()
                }
            })
        }
        if canEdit && !isGraph && selectionCount > 0 {
            items.append(.init(id: "edit.editTile", title: DashboardMenuTitles.editTiles(count: selectionCount), section: .commands,
                               systemImage: "slider.horizontal.3", keywords: ["inspector", "settings"]) {
                post(.dashboardEditSelectedTilesRequested)
            })
            items.append(.init(id: "edit.group", title: "Group Selected Tiles…", section: .commands,
                               systemImage: "square.grid.2x2", shortcut: "⌘G") {
                post(.createTileGroupRequested)
            })
        }
        let hasHiddenItems = isGraph ? UserDefaults.standard.bool(forKey: "dashboard_has_hidden_nodes") : currentTabHasHiddenTiles()
        if canEdit && (selectionCount > 0 || hasHiddenItems) {
            items.append(.init(id: "edit.hideShow", title: isGraph ? "Hide/Show Selected Nodes" : "Hide/Show Selected Tiles",
                               section: .commands, systemImage: "eye.slash", shortcut: "⇧⌘H", keywords: ["hidden", "unhide"]) {
                post(.prodLinkToggleVisibilityRequested)
            })
        }
        return items
    }

    private func commandPaletteArrangeItems() -> [CommandPaletteItem] {
        let isGraph = layoutMode == .graph
        guard !isLiveMode, commandPaletteEditableTab else { return [] }
        let canArrange = (isGraph ? selectedGraphNodeCount : selectedTileIDs.count) >= 2
        var items: [CommandPaletteItem] = []

        if canArrange {
            for alignment in ArrangeAlignment.allCases {
                items.append(.init(id: "arrange.align.\(alignment.rawValue)", title: "Align \(alignment.title)", section: .commands,
                                   systemImage: "align.horizontal.left", keywords: ["arrange", "line up"]) {
                    post(.dashboardAlignSelectionRequested, alignment)
                })
            }
            if !isGraph {
                for dimension in ArrangeMatchDimension.allCases {
                    items.append(.init(id: "arrange.match.\(dimension.rawValue)", title: "Match \(dimension.title)", section: .commands,
                                       systemImage: "rectangle.expand.vertical", keywords: ["arrange", "same size"]) {
                        post(.dashboardMatchTileSizeRequested, dimension)
                    })
                }
            }
            items.append(.init(id: "arrange.distribute.h", title: "Distribute Horizontally", section: .commands,
                               systemImage: "distribute.horizontal.center", keywords: ["arrange", "space evenly"]) {
                post(.dashboardDistributeSelectedTilesRequested, DistributeAxis.horizontal)
            })
            items.append(.init(id: "arrange.distribute.v", title: "Distribute Vertically", section: .commands,
                               systemImage: "distribute.vertical.center", keywords: ["arrange", "space evenly"]) {
                post(.dashboardDistributeSelectedTilesRequested, DistributeAxis.vertical)
            })
            if !isGraph {
                items.append(.init(id: "arrange.fill.h", title: "Fill Horizontally", section: .commands,
                                   systemImage: "rectangle.split.3x1", keywords: ["arrange", "grid", "resize", "distribute"]) {
                    post(.dashboardFillSelectedTilesRequested, DistributeAxis.horizontal)
                })
                items.append(.init(id: "arrange.fill.v", title: "Fill Vertically", section: .commands,
                                   systemImage: "rectangle.split.1x2", keywords: ["arrange", "grid", "resize", "distribute"]) {
                    post(.dashboardFillSelectedTilesRequested, DistributeAxis.vertical)
                })
            }
        }
        if isGraph {
            items.append(.init(id: "arrange.tidyUp", title: "Tidy Up", section: .commands,
                               systemImage: "wand.and.stars", keywords: ["arrange", "layout", "clean"]) {
                post(.dashboardTidyUpNodesRequested)
            })
        } else if gridSizeSetting > 0 {
            if !selectedTileIDs.isEmpty {
                items.append(.init(id: "arrange.alignToGrid", title: "Align to Grid", section: .commands,
                                   systemImage: "square.grid.3x3", keywords: ["arrange", "snap"]) {
                    post(.dashboardAlignSelectedTilesToGridRequested)
                })
            }
            if !(selectedTabSafe?.tiles.isEmpty ?? true) {
                items.append(.init(id: "arrange.resolveOverlaps", title: "Resolve Overlaps", section: .commands,
                                   systemImage: "rectangle.on.rectangle.slash", keywords: ["arrange", "overlapping"]) {
                    post(.dashboardResolveTileOverlapsRequested)
                })
            }
        }
        if !isGraph {
            items.append(.init(id: "canvas.size", title: "Canvas Size…", section: .commands, systemImage: "aspectratio") {
                post(.changeDashboardSizeRequested)
            })
            items.append(.init(id: "canvas.bringIn", title: "Bring All Tiles Into Canvas", section: .commands,
                               systemImage: "arrow.down.right.and.arrow.up.left") {
                post(.bringAllTilesIntoCanvasRequested)
            })
        }
        return items
    }

    private func commandPaletteViewItems() -> [CommandPaletteItem] {
        let isGraph = layoutMode == .graph
        var items: [CommandPaletteItem] = []

        if isGraph {
            items.append(.init(id: "view.canvas", title: "Canvas View", section: .commands,
                               systemImage: "square.grid.2x2", shortcut: "⌘1", keywords: ["switch", "tiles"]) {
                post(.dashboardCanvasViewRequested)
            })
        } else {
            items.append(.init(id: "view.automation", title: "Automation View", section: .commands,
                               systemImage: "point.3.connected.trianglepath.dotted", shortcut: "⌘2", keywords: ["switch", "graph", "nodes"]) {
                post(.dashboardAutomationViewRequested)
            })
        }
        if !isLiveMode {
            if isGraph || !(selectedTabSafe?.tiles.isEmpty ?? true) || isTileOverviewVisible {
                items.append(.init(id: "view.tileOverview", title: DashboardMenuTitles.overviewToggle(isVisible: isTileOverviewVisible, isAutomation: isGraph),
                                   section: .commands, systemImage: "sidebar.left", shortcut: "⌃⌘S", keywords: ["sidebar", "list"]) {
                    post(.dashboardToggleTileOverviewRequested)
                })
            }
            if !isGraph, isInspectorVisible || (commandPaletteEditableTab && !selectedTileIDs.isEmpty) {
                items.append(.init(id: "view.inspector", title: DashboardMenuTitles.inspectorToggle(isVisible: isInspectorVisible),
                                   section: .commands, systemImage: "sidebar.right", shortcut: "⌥⌘I") {
                    post(.dashboardToggleInspectorRequested)
                })
            }
        }
        if !isLiveMode {
            items.append(.init(id: "view.zoomIn", title: "Zoom In", section: .commands, systemImage: "plus.magnifyingglass", shortcut: "⌘+") {
                post(.dashboardViewportZoomRequested, ViewportZoomCommand.zoomIn)
            })
            items.append(.init(id: "view.zoomOut", title: "Zoom Out", section: .commands, systemImage: "minus.magnifyingglass", shortcut: "⌘−") {
                post(.dashboardViewportZoomRequested, ViewportZoomCommand.zoomOut)
            })
            items.append(.init(id: "view.actualSize", title: "Actual Size", section: .commands, systemImage: "1.magnifyingglass", shortcut: "⌘0", keywords: ["zoom", "100%"]) {
                post(.dashboardViewportZoomRequested, ViewportZoomCommand.actualSize)
            })
            items.append(.init(id: "view.grid", title: showGridEnabled ? "Hide Grid" : "Show Grid", section: .commands, systemImage: "grid", shortcut: "⌘'") {
                showGridEnabled.toggle()
            })
            items.append(.init(id: "view.snap", title: snapToGridEnabled ? "Turn Off Snap to Grid" : "Turn On Snap to Grid",
                               section: .commands, systemImage: "dot.square", shortcut: "⇧⌘'") {
                snapToGridEnabled.toggle()
            })
            items.append(.init(id: "view.guides", title: showGuidesEnabled ? "Hide Guides" : "Show Guides",
                               section: .commands, systemImage: "ruler", shortcut: "⌘;") {
                showGuidesEnabled.toggle()
            })
        }
        items.append(.init(id: "view.liveMode", title: isLiveMode ? "Exit Live Mode" : "Enter Live Mode", section: .commands,
                           systemImage: "play.rectangle", shortcut: "⌘L", keywords: ["present", "show"]) {
            isLiveMode.toggle()
        })
        let isHeld = AutomationRunnerCoordinator.shared.isHeld
        items.append(.init(id: "automation.hold", title: isHeld ? "Resume Automations" : "Hold Automations", section: .commands,
                           systemImage: isHeld ? "play.fill" : "pause.fill", shortcut: "⌃⌘H",
                           keywords: ["stop", "pause", "panic", "cancel"]) {
            AutomationRunnerCoordinator.shared.toggleHeld()
        })
        let isSandboxed = AutomationSandbox.shared.isOn
        items.append(.init(id: "automation.sandbox", title: isSandboxed ? "Turn Off Sandbox Mode" : "Turn On Sandbox Mode",
                           section: .commands, systemImage: "testtube.2",
                           keywords: ["rehearse", "rehearsal", "dry run", "test", "log", "simulate"]) {
            AutomationSandbox.shared.setOn(!isSandboxed)
        })
        items.append(.init(id: "view.systemStatus", title: showSystemUsage ? "Hide System Status" : "Show System Status",
                           section: .commands, systemImage: "gauge.with.dots.needle.33percent", keywords: ["cpu", "memory"]) {
            showSystemUsage.toggle()
        })
        #if os(macOS)
        let variablesShortcut: String? = "⌃⌘V"
        #else
        let variablesShortcut: String? = nil
        #endif
        items.append(.init(id: "window.variables", title: "Variables", section: .commands, systemImage: "x.squareroot", shortcut: variablesShortcut, keywords: ["shared values"]) {
            post(.relayShowSharedValues)
        })
        #if os(macOS)
        items.append(.init(id: "window.rosters", title: "Rosters", section: .commands, systemImage: "person.3", shortcut: "⌃⌘R", keywords: ["people", "team"]) {
            post(.dashboardShowRostersRequested)
        })
        #endif
        return items
    }

    private func commandPaletteDocumentItems() -> [CommandPaletteItem] {
        var items: [CommandPaletteItem] = [
            .init(id: "tab.new", title: "New Tab", section: .commands, systemImage: "plus.rectangle.on.rectangle", shortcut: "⌘T") {
                post(.dashboardAddTabRequested)
            },
        ]
        if !isLiveMode && commandPaletteEditableTab {
            items.append(.init(id: "tab.duplicate", title: "Duplicate Tab", section: .commands, systemImage: "rectangle.on.rectangle") {
                post(.dashboardDuplicateSelectedTabRequested)
            })
        }
        items.append(.init(id: "tab.settings", title: "Tab Settings…", section: .commands, systemImage: "gearshape", keywords: ["planning center", "pco"]) {
            post(.dashboardShowTabSettingsRequested)
        })
        if tabs.count > 1 {
            items.append(.init(id: "tab.previous", title: "Select Previous Tab", section: .commands, systemImage: "chevron.left", shortcut: "⌘[") {
                post(.dashboardSelectPreviousTabRequested)
            })
            items.append(.init(id: "tab.next", title: "Select Next Tab", section: .commands, systemImage: "chevron.right", shortcut: "⌘]") {
                post(.dashboardSelectNextTabRequested)
            })
            if !isLiveMode && commandPaletteEditableTab {
                items.append(.init(id: "tab.delete", title: "Delete Tab…", section: .commands, systemImage: "trash", keywords: ["remove", "close"]) {
                    post(.dashboardDeleteSelectedTabRequested)
                })
            }
        }
        items.append(.init(id: "file.new", title: "New Dashboard", section: .commands, systemImage: "doc.badge.plus", shortcut: "⌘N") {
            DashboardDocumentController.shared.newDocument()
        })
        items.append(.init(id: "file.open", title: "Open…", section: .commands, systemImage: "folder", shortcut: "⌘O") {
            DashboardDocumentController.shared.openDocument()
        })
        if saveState.canSaveCurrentDocument {
            items.append(.init(id: "file.save", title: "Save", section: .commands, systemImage: "square.and.arrow.down", shortcut: "⌘S") {
                DashboardDocumentController.shared.saveCurrentDocument()
            })
        }
        items.append(.init(id: "file.home", title: "Home", section: .commands, systemImage: "house", shortcut: "⇧⌘0", keywords: ["recent", "dashboards"]) {
            post(.showHomeRequested)
        })
        items.append(.init(id: "app.settings", title: "Settings…", section: .commands, systemImage: "gearshape.2", shortcut: "⌘,", keywords: ["preferences"]) {
            post(.prodLinkShowSettings)
        })
        items.append(.init(id: "help.shortcuts", title: "Keyboard Shortcuts…", section: .commands, systemImage: "keyboard") {
            post(.prodLinkShowKeyboardShortcuts)
        })
        items.append(.init(id: "help.learnRelay", title: "Learn Relay…", section: .commands, systemImage: "graduationcap", keywords: ["help", "learn", "tutorial", "lessons"]) {
            post(.prodlinkStartTutorial)
        })
        return items
    }

    /// The other tabs, then every visible tile on every tab (found by its name, its modules
    /// or its tab's name).
    private func commandPaletteNavigationItems() -> [CommandPaletteItem] {
        var items: [CommandPaletteItem] = []
        for (index, tab) in tabs.enumerated() where !(selectedLANShareId == nil && index == selectedTabIndex) {
            items.append(.init(id: "goto.tab.\(tab.id.uuidString)", title: commandPaletteTabName(tab, index: index),
                               section: .tabs, systemImage: "rectangle.stack", keywords: ["tab", "go to"]) {
                selectLocalTab(at: index, animated: true)
            })
        }
        for (index, tab) in tabs.enumerated() {
            items += commandPaletteTileItems(in: tab, tabIndex: index)
        }
        return items
    }

    private func commandPaletteTabName(_ tab: DashboardTab, index: Int) -> String {
        let name = tab.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "Tab \(index + 1)" : name
    }

    private func commandPaletteTileItems(in tab: DashboardTab, tabIndex: Int) -> [CommandPaletteItem] {
        let tabName = commandPaletteTabName(tab, index: tabIndex)
        return tab.tiles.filter { !$0.isHidden }.map { tile in
            let tileID = tile.id
            let summary = tileSummary(for: tile, in: tab)
            let name = tile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return CommandPaletteItem(
                id: "goto.tile.\(tileID.uuidString)",
                title: name.isEmpty ? summary : name,
                section: .tiles,
                systemImage: "square.dashed",
                keywords: ["tile", "module", "go to", summary],
                subtitle: name.isEmpty ? tabName : "\(summary) · \(tabName)"
            ) {
                goToTile(id: tileID, tabIndex: tabIndex)
            }
        }
    }

    /// Opens the tile's tab on the canvas (leaving Automation View or a LAN mirror if need
    /// be), then selects it and centres it.
    private func goToTile(id: UUID, tabIndex: Int) {
        if layoutMode != .canvas {
            post(.dashboardCanvasViewRequested)
        }
        selectLocalTab(at: tabIndex, animated: false)
        // After the tab's canvas is showing, so the pan uses its viewport.
        DispatchQueue.main.async { revealTile(id: id) }
    }

    /// Edit mode on the canvas: a new tile holding each module the module catalog offers.
    private func commandPaletteAddModuleItems() -> [CommandPaletteItem] {
        guard layoutMode == .canvas, !isLiveMode, commandPaletteEditableTab, let tab = selectedTabSafe else { return [] }
        let ndiCount = NDIStreamRegistry.shared.ndiModuleCount(forTab: tab.id)
        #if os(iOS)
        // One Live Transcription per tab on iPad.
        let tabHasTranscription = tab.tiles.contains { tile in
            (tile.modules ?? []).contains { if case .liveTranscription = $0.kind { return true } else { return false } }
        }
        #else
        let tabHasTranscription = false
        #endif
        return DashboardModuleCatalog.all(initialPerson: nil, tileID: UUID(), ndiModuleCount: ndiCount)
            .filter { entry in
                guard !entry.isAtCapacity, entry.kind.isAvailableInCurrentBuild else { return false }
                if case .liveTranscription = entry.kind { return !tabHasTranscription }
                return true
            }
            .map { entry in
                CommandPaletteItem(
                    id: "add.module.\(entry.id)",
                    title: "Add \(entry.title)",
                    section: .add,
                    systemImage: entry.systemImage,
                    keywords: ["module", "tile", "new", "insert", entry.category.rawValue],
                    subtitle: "New tile"
                ) {
                    addEmptyTile(module: entry.kind, actionName: "Add \(entry.title)")
                }
            }
    }

    /// Selects a tile and centres the canvas on it at the current zoom.
    private func revealTile(id: UUID) {
        guard let tile = selectedTabSafe?.tiles.first(where: { $0.id == id }) else { return }
        if !isLiveMode {
            selectedTileIDs = [id]
            followSelectionInInspector(ordered: [id])
        }
        let size = effectiveTileSize(for: tile)
        let center = CGPoint(x: tile.offset.width + size.width / 2, y: tile.offset.height + size.height / 2)
        let zoom = max(0.0001, canvasViewportZoom)
        canvasViewportPan = CGSize(
            width: canvasViewportSize.width / 2 - center.x * zoom,
            height: canvasViewportSize.height / 2 - center.y * zoom
        )
    }

    // MARK: - Copy and paste (tiles here; nodes in the graph view)

    #if os(macOS)
    /// Edit ▸ Copy / Cut / Paste / Select All for the canvas key catcher. In Automation View
    /// they go to the graph, which also takes ⌘C / ⌘X / ⌘V / ⌘A straight from its key monitor.
    private var keyCatcherEditActions: DeleteKeyCatcher.EditActions {
        DeleteKeyCatcher.EditActions(
            canCopy: {
                layoutMode == .graph ? selectedGraphNodeCount > 0 : layoutMode == .canvas && !selectedTileIDs.isEmpty
            },
            canCut: {
                layoutMode == .graph
                    ? selectedGraphNodeCount > 0 && !isLiveMode
                    : canApplyCanvasMenuEdit && !selectedTileIDs.isEmpty
            },
            canPaste: {
                layoutMode == .graph
                    ? !isLiveMode && DashboardClipboard.hasGraphNodes
                    : canApplyCanvasMenuEdit && DashboardClipboard.hasTiles
            },
            canSelectAll: {
                if layoutMode == .graph { return true }
                guard layoutMode == .canvas, selectedLANShareId == nil,
                      tabs.indices.contains(selectedTabIndex) else { return false }
                return tabs[selectedTabIndex].tiles.contains { !$0.isHidden }
            },
            copy: { clipboardCommand(.copy) },
            cut: { clipboardCommand(.cut) },
            paste: { clipboardCommand(.paste) },
            selectAll: {
                if layoutMode == .graph {
                    NotificationCenter.default.post(name: .dashboardGraphSelectAllRequested, object: nil)
                } else {
                    selectAllTiles()
                }
            }
        )
    }
    #endif

    #if os(iOS)
    /// iPad with a hardware keyboard: ⌘A / ⌘C / ⌘X / ⌘V on the canvas, the same as the
    /// Mac's Edit menu. Text fields take focus (and these keys) while they're being edited.
    private var canvasHardwareKeyboardCommands: CanvasHardwareKeyboardCommands {
        CanvasHardwareKeyboardCommands(
            isFocused: $canvasKeyboardFocused,
            isEnabled: layoutMode == .canvas && !isLiveMode && !isTextInputActive && !showingCommandPalette,
            selectionCount: selectedTileIDs.count,
            onCommand: { key in
                switch key {
                case "a":
                    guard selectedLANShareId == nil else { return false }
                    selectAllTiles()
                    return true
                case "c":
                    guard !selectedTileIDs.isEmpty else { return false }
                    clipboardCommand(.copy)
                    return true
                case "x":
                    guard canApplyCanvasMenuEdit, !selectedTileIDs.isEmpty else { return false }
                    clipboardCommand(.cut)
                    return true
                default:
                    guard canApplyCanvasMenuEdit, DashboardClipboard.hasTiles else { return false }
                    clipboardCommand(.paste)
                    return true
                }
            }
        )
    }
    #endif

    private func clipboardCommand(_ command: DashboardClipboardCommand) {
        if layoutMode == .graph {
            NotificationCenter.default.post(name: .dashboardGraphClipboardRequested, object: command)
            return
        }
        switch command {
        case .copy:
            copySelectedTiles()
        case .cut:
            guard canApplyCanvasMenuEdit, !shouldBlockDelete else { return }
            copySelectedTiles()
            deleteSelectedTiles()
        case .paste:
            pasteTiles()
        }
    }

    /// Cut / Copy from a tile's context menu, for the tiles it acts on.
    private func handleTileClipboardRequest(_ request: DashboardTileClipboardRequest) {
        guard layoutMode == .canvas else { return }
        switch request.command {
        case .copy:
            copyTiles(ids: request.tileIDs)
        case .cut:
            guard canApplyCanvasMenuEdit, !shouldBlockDelete else { return }
            copyTiles(ids: request.tileIDs)
            deleteTiles(with: request.tileIDs)
        case .paste:
            pasteTiles()
        }
    }

    private func copySelectedTiles() {
        copyTiles(ids: selectedTileIDs)
    }

    private func copyTiles(ids: Set<UUID>) {
        guard tabs.indices.contains(selectedTabIndex), !ids.isEmpty else { return }
        DashboardClipboard.copyTiles(tabs[selectedTabIndex].tiles.filter { ids.contains($0.id) })
    }

    /// Edit ▸ Copy Style: the look of `tileID`, or of the one selected tile.
    private func copyTileStyle(from tileID: UUID?) {
        guard layoutMode == .canvas, let tab = selectedTabSafe else { return }
        let id = tileID ?? (selectedTileIDs.count == 1 ? selectedTileIDs.first : nil)
        guard let id, let tile = tab.tiles.first(where: { $0.id == id }) else { return }
        DashboardClipboard.copyTileStyle(TileStyle(tile: tile))
    }

    /// What Reset Style gives tiles: the dashboard's default style, or a new tile's look.
    private var resetTileStyle: TileStyle { defaultTileStyle ?? .standard }

    /// Edit ▸ Set as Default Style: new tiles in this dashboard start with the look of
    /// `tileID` (or the one selected tile), and Reset Style returns tiles to it. One undo step.
    private func setDefaultTileStyle(from tileID: UUID?) {
        guard canApplyCanvasMenuEdit, let tab = selectedTabSafe else { return }
        let id = tileID ?? (selectedTileIDs.count == 1 ? selectedTileIDs.first : nil)
        guard let id, let tile = tab.tiles.first(where: { $0.id == id }) else { return }
        let style = TileStyle(tile: tile)
        // A plain new tile's look needs no default.
        let newDefault: TileStyle? = style == .standard ? nil : style
        guard newDefault != defaultTileStyle else { return }
        pushUndoSnapshot("Set as Default Style")
        defaultTileStyle = newDefault
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    /// Edit ▸ Clear Default Style: new tiles go back to a plain look. One undo step.
    private func clearDefaultTileStyle() {
        guard canApplyCanvasMenuEdit, defaultTileStyle != nil else { return }
        pushUndoSnapshot("Clear Default Style")
        defaultTileStyle = nil
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    /// Edit ▸ Paste Style: gives `ids` (or the selection) the copied look.
    private func pasteTileStyle(onto ids: Set<UUID>?) {
        guard let style = DashboardClipboard.pastedTileStyle() else { return }
        applyTileStyle(style, to: ids, undoName: "Paste Style")
    }

    /// Gives `ids` (or the selection) `style`, as one undo step: Paste Style, and Reset Style
    /// with a new tile's look. Their content, place, size and module layout stay.
    private func applyTileStyle(_ style: TileStyle, to ids: Set<UUID>?, undoName: String) {
        guard canApplyCanvasMenuEdit else { return }
        let targets = ids ?? selectedTileIDs
        guard !targets.isEmpty else { return }
        var tab = tabs[selectedTabIndex]
        for idx in tab.tiles.indices where targets.contains(tab.tiles[idx].id) {
            style.apply(to: &tab.tiles[idx])
        }
        guard tab != tabs[selectedTabIndex] else { return }
        pushUndoSnapshot(undoName)
        // Before the change lands, so an open inspector knows to re-seed when it does.
        NotificationCenter.default.post(name: .tileStylePasted, object: targets)
        tabs[selectedTabIndex] = tab
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced()
    }

    /// Pastes copied tiles (from any tab or dashboard) as new tiles: centred on the pointer
    /// when it's over the empty canvas, otherwise where they were copied from, stepping
    /// down and right while that spot is taken. Selects them; one undo step.
    private func pasteTiles() {
        guard canApplyCanvasMenuEdit, let copied = DashboardClipboard.pastedTiles() else { return }
        let existing = tabs[selectedTabIndex].tiles
        let rects = copied.map { tile -> CGRect in
            let size = DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
            return CGRect(x: tile.offset.width, y: tile.offset.height, width: size.width, height: size.height)
        }
        let anchor: CGPoint? = canvasPointer.isOverEmptyCanvas
            ? canvasPointer.viewportLocation.map {
                DashboardTilePlacement.canvasPoint(fromViewport: $0, pan: canvasViewportPan, zoom: canvasViewportZoom)
            }
            : nil
        // Without the pointer: where they were copied from when that's free (another tab),
        // else the nearest free spot beside it, else a step down and right.
        let freeDelta = anchor == nil
            ? DashboardTilePlacement.freeGroupDelta(
                for: rects,
                existingRects: existing.filter { !$0.isHidden }.map { tile in
                    let size = DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
                    return CGRect(x: tile.offset.width, y: tile.offset.height, width: size.width, height: size.height)
                },
                canvasSize: canvasSize
            )
            : nil
        var delta = freeDelta ?? DashboardClipboard.pasteDelta(
            for: rects,
            existingOrigins: Set(existing.map { DashboardClipboard.CGPointKey(CGPoint(x: $0.offset.width, y: $0.offset.height)) }),
            anchor: anchor,
            step: 30
        )

        // Keep the pasted group inside the canvas.
        if let first = rects.first, canvasSize.width > 0, canvasSize.height > 0 {
            var bounds = rects.dropFirst().reduce(first) { $0.union($1) }
                .offsetBy(dx: delta.width, dy: delta.height)
            if bounds.maxX > canvasSize.width {
                let overflow = bounds.maxX - canvasSize.width
                delta.width -= overflow
                bounds.origin.x -= overflow
            }
            if bounds.minX < 0 { delta.width -= bounds.minX }
            if bounds.maxY > canvasSize.height {
                let overflow = bounds.maxY - canvasSize.height
                delta.height -= overflow
                bounds.origin.y -= overflow
            }
            if bounds.minY < 0 { delta.height -= bounds.minY }
        }

        let pasted = copied.map { tile -> DashboardTileModel in
            var copy = duplicatedTile(
                from: tile,
                offset: CGSize(width: tile.offset.width + delta.width, height: tile.offset.height + delta.height)
            )
            copy.isHidden = false
            return copy
        }

        pushUndoSnapshot(pasted.count == 1 ? "Paste Tile" : "Paste Tiles")
        tabs[selectedTabIndex].tiles.append(contentsOf: pasted)
        selectedTileIDs = Set(pasted.map(\.id))
        followSelectionInInspector(
            ordered: pasted.map(\.id),
            copyOf: Dictionary(zip(copied.map(\.id), pasted.map(\.id)), uniquingKeysWith: { first, _ in first })
        )
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced()
    }

    /// Edit ▸ Arrange ▸ Align, with undo.
    private func alignSelectedTiles(to alignment: ArrangeAlignment) {
        guard tabs.indices.contains(selectedTabIndex),
              let aligned = DashboardTileArrangeOperations.aligned(
                tabs[selectedTabIndex].tiles,
                selectedIDs: selectedTileIDs,
                to: alignment,
                defaultTileSize: defaultTileSize
              ) else { return }

        pushUndoSnapshot("Align Tiles")
        tabs[selectedTabIndex].tiles = aligned
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    /// Edit ▸ Arrange ▸ Match Size, with undo.
    private func matchSelectedTileSize(_ dimension: ArrangeMatchDimension) {
        guard tabs.indices.contains(selectedTabIndex),
              let matched = DashboardTileArrangeOperations.matchedSize(
                tabs[selectedTabIndex].tiles,
                selectedIDs: selectedTileIDs,
                dimension: dimension,
                defaultTileSize: defaultTileSize,
                canvasSize: canvasSize
              ) else { return }

        pushUndoSnapshot("Match Tile Size")
        tabs[selectedTabIndex].tiles = matched
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    /// ⌘= and ⇧⌘= for Zoom In alongside the menu item's ⌘+ (a menu item takes only one
    /// shortcut). ⌘= zooms without Shift on layouts where + is shifted; ⇧⌘= is how ⌘+ is
    /// typed there, and the menu's ⌘+ never matches it (tested with real keys).
    private var zoomInAlternateShortcut: some View {
        ZStack {
            zoomInShortcut([.command])
            zoomInShortcut([.command, .shift])
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func zoomInShortcut(_ modifiers: EventModifiers) -> some View {
        Button("Zoom In") {
            guard !isLiveMode else { return }
            NotificationCenter.default.post(name: .dashboardViewportZoomRequested, object: ViewportZoomCommand.zoomIn)
        }
        .keyboardShortcut("=", modifiers: modifiers)
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    /// The tab-switching keys of Safari, Finder and Xcode (⇧⌘[ ⇧⌘] and ⌃⇧Tab ⌃Tab), alongside
    /// the Tabs menu's ⌘[ and ⌘] (a menu item takes only one shortcut). Like those, they work in
    /// Live Mode.
    private var tabSwitchAlternateShortcuts: some View {
        ZStack {
            tabSwitchShortcut("Select Previous Tab", .dashboardSelectPreviousTabRequested, "[", [.command, .shift])
            tabSwitchShortcut("Select Next Tab", .dashboardSelectNextTabRequested, "]", [.command, .shift])
            tabSwitchShortcut("Select Previous Tab", .dashboardSelectPreviousTabRequested, .tab, [.control, .shift])
            tabSwitchShortcut("Select Next Tab", .dashboardSelectNextTabRequested, .tab, [.control])
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    private func tabSwitchShortcut(
        _ title: String,
        _ request: Notification.Name,
        _ key: KeyEquivalent,
        _ modifiers: EventModifiers
    ) -> some View {
        Button(title) {
            NotificationCenter.default.post(name: request, object: nil)
        }
        .keyboardShortcut(key, modifiers: modifiers)
        .buttonStyle(.plain)
        .opacity(0)
        .frame(width: 0, height: 0)
    }

    /// View ▸ Zoom In / Zoom Out / Actual Size on the canvas viewport, with the same limits
    /// and step as the zoom controls.
    private func applyCanvasZoomCommand(_ command: ViewportZoomCommand) {
        guard let target = command.applied(
            zoom: canvasViewportZoom,
            pan: canvasViewportPan,
            contentSize: canvasSize,
            viewportSize: canvasViewportSize,
            range: 0.25...3.00
        ) else { return }
        canvasViewportZoom = target.zoom
        canvasViewportPan = target.pan
    }

    /// Arrange ▸ Align to Grid (Edit menu and tile context menu), with undo.
    private func alignTilesToGrid(ids: Set<UUID>) {
        guard tabs.indices.contains(selectedTabIndex), !ids.isEmpty else { return }
        let current = tabs[selectedTabIndex].tiles
        guard let aligned = DashboardTileArrangeOperations.alignedToGrid(
            current, selectedIDs: ids, gridSize: CGFloat(gridSizeSetting)
        ), aligned != current else { return }

        pushUndoSnapshot("Align to Grid")
        tabs[selectedTabIndex].tiles = aligned
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    /// Arrange ▸ Resolve Overlaps (Edit menu and tile context menu), with undo. Acts on
    /// `ids`, or on every visible tile when that is empty.
    private func resolveTileOverlaps(ids: Set<UUID>) {
        guard tabs.indices.contains(selectedTabIndex) else { return }
        guard let resolved = DashboardTileArrangeOperations.overlapsResolved(
            tabs[selectedTabIndex].tiles,
            selectedIDs: ids,
            gridSize: CGFloat(gridSizeSetting),
            canvasSize: canvasSize,
            defaultTileSize: defaultTileSize
        ), resolved.didChange else { return }

        pushUndoSnapshot("Resolve Tile Overlaps")
        tabs[selectedTabIndex].tiles = resolved.tiles
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced(reconcileGraphNodes: false)
    }

    // MARK: - Debug Logging for Imported External Devices

#if DEBUG
    /// Logs a readable summary of imported external devices for debugging import issues.
    private func logImportedExternalDevices(_ snapshot: ExternalDevicesStore.Snapshot?, context: String) {
        guard let snapshot else {
            print("[ExternalDevices][Import] \(context): snapshot = nil")
            return
        }

        print("[ExternalDevices][Import] \(context): devices=\(snapshot.devices.count) shureSelectedChannel=\(snapshot.shureSelectedChannel != nil ? "yes" : "no")")

        // Dump a readable summary of each device
        for (idx, dev) in snapshot.devices.enumerated() {
            // Best-effort fields (keep resilient across model changes)
            let kind = String(describing: dev.kind)
            let name = (Mirror(reflecting: dev).children.first { $0.label == "name" }?.value as? String) ??
                       (Mirror(reflecting: dev).children.first { $0.label == "deviceName" }?.value as? String) ??
                       (Mirror(reflecting: dev).children.first { $0.label == "label" }?.value as? String) ??
                       "(unnamed)"

            let ip = (Mirror(reflecting: dev).children.first { $0.label == "ip" }?.value as? String) ??
                     (Mirror(reflecting: dev).children.first { $0.label == "host" }?.value as? String) ??
                     (Mirror(reflecting: dev).children.first { $0.label == "address" }?.value as? String) ??
                     "(no ip)"

            // Ports can be Int or String depending on older models
            func intFromAny(_ any: Any?) -> Int? {
                guard let any else { return nil }
                if let i = any as? Int { return i }
                if let s = any as? String { return Int(s) }
                let m = Mirror(reflecting: any)
                if m.displayStyle == .optional, let v = m.children.first?.value {
                    if let i = v as? Int { return i }
                    if let s = v as? String { return Int(s) }
                }
                return nil
            }

            let portAny = Mirror(reflecting: dev).children.first { $0.label == "port" }?.value
            let oscPortAny = Mirror(reflecting: dev).children.first { $0.label == "oscPort" }?.value
            let apiPortAny = Mirror(reflecting: dev).children.first { $0.label == "apiPort" }?.value
            let port = intFromAny(portAny)
            let oscPort = intFromAny(oscPortAny)
            let apiPort = intFromAny(apiPortAny)

            print("  [\(idx)] kind=\(kind) name=\(name) ip=\(ip) port=\(port.map(String.init) ?? "-") osc=\(oscPort.map(String.init) ?? "-") api=\(apiPort.map(String.init) ?? "-")")
        }
    }
#endif

    /// Asks only when `tabs` use something this Mac doesn't have, or has at another address.
    private func offerMissingSetup(
        _ source: MissingSetup.Source, incoming: ImportedSetup, mine: RelaySetup,
        tabs: [DashboardTab], universalGraph: DashboardGraph?
    ) {
        let missing = MissingSetup(
            source: source, incoming: incoming, mine: mine,
            usedBy: DashboardSetupUse(tabs: tabs, universalGraph: universalGraph), deletedHere: DeletedDevices.ids())
        if !missing.isEmpty { setupKeptInFile.append(incoming) }
        if !missing.isEmpty || !missing.moves.isEmpty { missingSetup = missing }
    }

    private func finish(_ missing: MissingSetup, switching: Set<UUID>?) {
        missingSetup = nil
        if let switching {
            missing.added(to: RelaySetup.current(), switching: switching).apply()
            // Only what's still missing stays in the file, so a device added now and deleted later
            // doesn't come back with it.
            let use = DashboardSetupUse(tabs: tabs, universalGraph: universalGraph)
            let mine = RelaySetup.current()
            setupKeptInFile.removeAll {
                MissingSetup(source: missing.source, incoming: $0, mine: mine, usedBy: use).isEmpty
            }
        }
        // The file still has the addresses that weren't taken. Saving it with this Mac's means
        // Relay doesn't ask about them again.
        let keptAddress = missing.moves.contains { switching?.contains($0.id) != true }
        guard keptAddress, saveState.hasAssociatedFile else { return }
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced()
    }

    /// This Mac's setup, plus what the dashboard uses that only its file has: opening it here
    /// doesn't lose a device another Mac needs.
    private func setupForFile() -> RelaySetup {
        let mine = RelaySetup.current()
        guard !setupKeptInFile.isEmpty else { return mine }
        // Added by hand since: the tiles find it by this Mac's ID from now on.
        for index in setupKeptInFile.indices {
            let (aligned, ids) = setupKeptInFile[index].aligned(to: mine)
            guard !ids.isEmpty else { continue }
            setupKeptInFile[index] = aligned
            tabs = tabs.map { $0.syncGroupID == nil ? ids.rewritten($0) : $0 }
            universalGraph = universalGraph.map(ids.rewritten)
        }
        let use = DashboardSetupUse(tabs: tabs, universalGraph: universalGraph)
        let deleted = DeletedDevices.ids()
        return setupKeptInFile.reduce(mine) { setup, kept in
            MissingSetup(source: .file(name: ""), incoming: kept, mine: setup, usedBy: use, deletedHere: deleted)
                .added(to: setup)
        }
    }


    private func exportLogs() {
        guard !isPreparingLogExport else { return }
        let start = Date()
        isPreparingLogExport = true
        logExportErrorMessage = nil
        print("[Logs] Export requested.")
        RelayDiagnosticsStore.shared.update(tabs: tabs)
        syncActiveCanvasDiagnostics()
        print("[Logs] Snapshot refreshed before export tabs=\(tabs.count)")
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let data = try RelayLogManager.shared.makeCombinedLogData()
                DispatchQueue.main.async {
                    isPreparingLogExport = false
                    #if os(macOS)
                    presentLogSavePanel(data: data, startedAt: start)
                    #else
                    logArchiveDocument = RelayLogArchiveDocument(data: data)
                    isExportingLogs = true
                    let elapsed = Date().timeIntervalSince(start)
                    print("[Logs] Export prepared (\(data.count) bytes, \(String(format: "%.2f", elapsed))s). Presenting save sheet.")
                    #endif
                }
            } catch {
                DispatchQueue.main.async {
                    isPreparingLogExport = false
                    logExportErrorMessage = error.localizedDescription
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Log Export")
                    print("❌ Failed to prepare logs: \(error)")
                }
            }
        }
    }

    @MainActor
    /// Saves graph changes made by the automation runtime (variable values, Toggle/Counter/
    /// Sequence/Latch state) into the document. The Automation view registers its own updater
    /// while it's showing; without this one, runtime results in Canvas mode were never saved
    /// until the Automation view had been opened.
    private func registerAutomationRuntimeGraphUpdater() {
        graphAutomationRuntime.setActiveTabGraphUpdater { tabId, graph in
            guard let index = DashboardTabIdentityMutation.index(of: tabId, in: tabs) else { return }
            if tabs[index].automationMode == .universal {
                guard graph != universalGraph else { return }
                universalGraph = graph
            } else {
                guard tabs[index].graph != graph else { return }
                tabs[index].graph = graph
            }
            noteAutomationResultChanged()
        }
    }

    /// A running automation changed a result on the dashboard (a Counter, Toggle, Latch,
    /// Sequence or variable value). Marks the document edited and saves it within a few
    /// seconds (`AutomationResultSaveThrottle`); before, results on the shared automation board
    /// weren't marked at all and others waited for the next edit, so a quit lost them.
    private func noteAutomationResultChanged() {
        guard !isReplacingDocumentState, Date() >= suppressUnsavedChangesUntil else { return }
        saveState.hasUnsavedChanges = true
        // A save already under way doesn't include this result, so it mustn't mark the
        // document saved when it finishes.
        autosaveEditGeneration &+= 1
        guard let delay = automationResultSaveThrottle.resultChanged() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            automationResultSaveThrottle.saveRan()
            saveTabs()
        }
    }

    private func syncGraphAutomationRuntimeSnapshots() {
        let selectedTabId = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].id : nil
        graphAutomationRuntime.setActiveTabsSnapshot(tabs, selectedTabId: selectedTabId)
        graphAutomationRuntime.setUniversalGraph(universalGraph)
        graphAutomationRuntime.setLiveMode(isLiveMode)
    }

    @MainActor
    private func syncActiveCanvasDiagnostics() {
        let selectedTab = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex] : nil
        RelayDiagnosticsStore.shared.updateActiveCanvasComposition(tab: selectedTab)
    }

    private func logDashboardSummary(_ tabs: [DashboardTab], context: String) {
        RelayDiagnosticsStore.shared.update(tabs: tabs)
        let snapshot = RelayDiagnosticsStore.shared.snapshot
        print("🧩 [Dashboard] \(context): tabs=\(snapshot.tabCount) tiles=\(snapshot.tileCount) modules=\(snapshot.moduleCount) largestTab=\(snapshot.largestTabTileCount)")
    }

    private func refreshOSCListeningConfiguration() {
        let defaults = UserDefaults.standard
        let oscEnabled = defaults.bool(forKey: "osc.global.enabled")
        let configuredPort = defaults.integer(forKey: "osc.global.port")
        let globalPort = UInt16(max(1, min(65535, configuredPort == 0 ? 8000 : configuredPort)))

        OSCManager.shared.setGlobalListening(enabled: oscEnabled, port: globalPort)
        OSCManager.shared.setCustomListeningPorts(customOSCPorts(in: tabs))
    }

    private func customOSCPorts(in tabs: [DashboardTab]) -> Set<UInt16> {
        var ports: Set<UInt16> = []
        for tab in tabs {
            guard let graph = tab.graph else { continue }
            for cfg in graph.oscReceiveConfigByNodeId.values where cfg.useCustomPort && cfg.customListenPort != 0 {
                ports.insert(cfg.customListenPort)
            }
        }
        return ports
    }

    #if os(macOS)
    private func presentLogSavePanel(data: Data, startedAt: Date) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Relay Logs.txt"
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                print("[Logs] Export cancelled.")
                return
            }
            do {
                try data.write(to: url, options: .atomic)
                let elapsed = Date().timeIntervalSince(startedAt)
                print("[Logs] Exported to \(url.path) (\(data.count) bytes, \(String(format: "%.2f", elapsed))s)")
            } catch {
                logExportErrorMessage = error.localizedDescription
                RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Log Export")
                print("❌ Failed to export logs: \(error)")
            }
        }
    }

    private func presentSavePanel(payload: DashboardDocument.Payload) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.prodlinkDashboard]
        panel.nameFieldStringValue = saveState.currentFileName.isEmpty ? "Relay Dashboard" : saveState.currentFileName
        panel.canCreateDirectories = true
        panel.begin { response in
            guard response == .OK, let url = panel.url else {
                handleDocumentSaveCompletion(success: false, savedURL: nil)
                return
            }
            writeDashboardPayload(payload, to: url) { success in
                if success {
                    handleDocumentSaveCompletion(success: true, savedURL: url)
                } else {
                    handleDocumentSaveCompletion(success: false, savedURL: nil)
                    presentSaveFailedNotification(fileName: url.lastPathComponent)
                    print("❌ Failed to export dashboard to \(url.path)")
                }
            }
        }
    }
    #endif

    private func withDashboardFileIOAndDialogs<Content: View>(_ content: Content) -> some View {
        let a = content.fileExporter(
                isPresented: $isExportingDashboard,
                document: dashboardDocument,
                contentType: .prodlinkDashboard,
                defaultFilename: "Relay Dashboard"
            ) { result in
                switch result {
                case .success(let url):
                    handleDocumentSaveCompletion(success: true, savedURL: url)
                    print("✅ Dashboard exported successfully")
                case .failure(let error):
                    handleDocumentSaveCompletion(success: false, savedURL: nil)
                    presentSaveFailedNotification(fileName: nil)
                    print("❌ Failed to export dashboard: \(error)")
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Dashboard Export")
                }
            }
        #if os(macOS)
        let b = a
        #else
        let b = a.fileExporter(
                isPresented: $isExportingLogs,
                document: logArchiveDocument,
                contentType: .plainText,
                defaultFilename: "Relay Logs"
            ) { result in
                switch result {
                case .success(let url):
                    print("[Logs] Exported to \(url.path)")
                case .failure(let error):
                    logExportErrorMessage = error.localizedDescription
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Log Export")
                    print("❌ Failed to export logs: \(error)")
                }
            }
        #endif
        let c = b.fileImporter(
                isPresented: $isImportingDashboard,
                allowedContentTypes: [.prodlinkDashboard, .legacyProdlinkDashboard],
                allowsMultipleSelection: false
            ) { result in
                DashboardHomeScreenState.shared.openPickerLaunchedFromHome = false
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    importDashboard(from: url)
                case .failure(let error):
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Dashboard Import")
                    print("❌ Failed to open dashboard file: \(error)")
                }
            } onCancellation: {
                // `onCompletion` is never called when the user cancels the picker (isPresented
                // just flips back to false silently) — `onCancellation` is the only hook for it.
                // The home screen dismisses itself before the picker appears (see
                // RelayDashboardApp.onOpenFile); if the user then cancels, bring it back
                // instead of leaving the blank dashboard exposed underneath.
                if DashboardHomeScreenState.shared.openPickerLaunchedFromHome {
                    DashboardHomeScreenState.shared.openPickerLaunchedFromHome = false
                    NotificationCenter.default.post(name: .showHomeRequested, object: nil)
                }
            }
        let d = c.alert("Unsaved Dashboard", isPresented: $showingOpenUnsavedAlert) {
                Button("Cancel", role: .cancel) {
                    pendingDocumentContinuation = nil
                    // Opened from Home: go back there rather than leaving it dismissed.
                    if DashboardHomeScreenState.shared.openPickerLaunchedFromHome {
                        DashboardHomeScreenState.shared.openPickerLaunchedFromHome = false
                        NotificationCenter.default.post(name: .showHomeRequested, object: nil)
                    }
                }
                Button("Don’t Save") {
                    continuePendingDocumentContinuationAfterDiscard()
                }
                Button("Save…") {
                    saveCurrentDocument()
                }
            } message: {
                Text("You have unsaved changes. Do you want to save your current dashboard before opening another one?")
            }
        let e = d.alert("Save Changes Before Closing?", isPresented: $showingCloseUnsavedAlert) {
                Button("Cancel", role: .cancel) {
                    pendingDocumentContinuation = nil
                    windowCloseCoordinator.clearPendingClose()
                }
                Button("Don’t Save", role: .destructive) {
                    continuePendingDocumentContinuationAfterDiscard()
                }
                Button("Save…") {
                    saveCurrentDocument()
                }
            } message: {
                Text("You have unsaved changes. Do you want to save your current dashboard before closing this window?")
            }
        let f = e.alert("Save Changes Before Quitting?", isPresented: $showingQuitUnsavedAlert) {
                Button("Cancel", role: .cancel) {
                    pendingDocumentContinuation = nil
                    AppTerminationCoordinator.shared.cancelTermination()
                }
                Button("Don’t Save", role: .destructive) {
                    continuePendingDocumentContinuationAfterDiscard()
                }
                Button("Save…") {
                    saveCurrentDocument()
                }
            } message: {
                Text("You have unsaved changes. Do you want to save your current dashboard before quitting Relay?")
            }
        let g = f.alert("Dashboard Import Error", isPresented: Binding(
                get: { dashboardFileErrorMessage != nil },
                set: { newValue in
                    if !newValue { dashboardFileErrorMessage = nil }
                }
            )) {
                Button("OK", role: .cancel) {
                    dashboardFileErrorMessage = nil
                }
            } message: {
                Text(dashboardFileErrorMessage ?? "Unknown error")
            }
        let h = g.alert("Log Export Failed", isPresented: Binding(
                get: { logExportErrorMessage != nil },
                set: { newValue in
                    if !newValue { logExportErrorMessage = nil }
                }
            )) {
                Button("OK", role: .cancel) {
                    logExportErrorMessage = nil
                }
            } message: {
                Text(logExportErrorMessage ?? "Unknown error")
            }
        let i = h
        let j = i.confirmationDialog(
                "Import LAN Tab",
                isPresented: $showingLANImportDialog,
                titleVisibility: Visibility.visible
            ) {
                Button("Import Tab") {
                    Task { await performLANImport(mode: .addNewTab, adjustCanvasToImport: false) }
                }
                Button("Cancel", role: .cancel) {
                    pendingLANImportManifest = nil
                }
            } message: {
                if let m = pendingLANImportManifest {
                    Text("Add \"\(m.tabName)\" as a new tab from \(m.deviceDisplayLabel)?")
                } else {
                    Text("No LAN tab selected.")
                }
            }
            .alert("LAN Import Failed", isPresented: Binding(
                get: { lanImportErrorMessage != nil },
                set: { if !$0 { lanImportErrorMessage = nil } }
            )) {
                Button("OK", role: .cancel) { lanImportErrorMessage = nil }
            } message: {
                Text(lanImportErrorMessage ?? "Unknown error")
            }
            .alert("Could Not Connect", isPresented: Binding(
                get: { !showingSettings && lanService.lastPairingFailureMessage != nil },
                set: { if !$0 { lanService.clearPairingFailure() } }
            )) {
                Button("OK", role: .cancel) { lanService.clearPairingFailure() }
            } message: {
                Text(lanService.lastPairingFailureMessage ?? "")
            }
            .sheet(item: $missingSetup) { missing in
                MissingSetupSheet(missing: missing) { switching in
                    finish(missing, switching: switching)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .newDashboardRequested)) { _ in
                documentController.newDocument()
            }
            .onReceive(NotificationCenter.default.publisher(for: .changeDashboardSizeRequested)) { _ in
                presentCanvasSizePrompt(.resizeCurrent)
            }
            .onReceive(NotificationCenter.default.publisher(for: .bringAllTilesIntoCanvasRequested)) { _ in
                bringAllTilesIntoCanvas()
            }
            .onReceive(NotificationCenter.default.publisher(for: .openSettingsRequested)) { note in
                if let page = DashboardSettingsInitialSelection(
                    notificationPageValue: note.userInfo?[DashboardSettingsInitialSelection.notificationPageKey] as? String
                ) {
                    settingsInitialSelection = page
                }
                showingSettings = true
            }
            .onReceive(NotificationCenter.default.publisher(for: .createBlankDashboardRequested)) { note in
                var size: CGSize?
                if let w = note.userInfo?["width"] as? CGFloat,
                   let h = note.userInfo?["height"] as? CGFloat {
                    size = CGSize(width: w, height: h)
                }
                // Home can be opened mid-session, so ask before replacing unsaved edits.
                if saveState.hasUnsavedChanges && !isDefaultBlankDocument {
                    pendingDocumentContinuation = .newBlankDashboard(size ?? canvasBoundsStore.size)
                    isShowingNewDashboardAlert = true
                } else {
                    createBlankDashboard(size: size)
                }
            }
            .onChange(of: showingSettings, initial: false) { _, showing in
                if !showing {
                    NotificationCenter.default.post(name: .settingsDidDismiss, object: nil)
                }
            }
            .alert(
                "Scale Tile Positions?",
                isPresented: $isShowingCanvasResizeScaleAlert
            ) {
                Button("Scale Tile Positions") {
                    resolvePendingCanvasResize(scaleTiles: true)
                }
                Button("Keep Positions") {
                    resolvePendingCanvasResize(scaleTiles: false)
                }
                Button("Cancel", role: .cancel) {
                    pendingCanvasResize = nil
                }
            } message: {
                Text("Some tiles extend beyond the new canvas size. Scale their positions to fit? Tile sizes will not change.")
            }
            .alert(
                "Do you want to save changes to this dashboard?",
                isPresented: $isShowingNewDashboardAlert
            ) {
                Button("Save") {
                    saveCurrentDocument()
                }
                Button("Don’t Save", role: .destructive) {
                    continuePendingDocumentContinuationAfterDiscard()
                }
                Button("Cancel", role: .cancel) {
                    let cameFromHome: Bool
                    if case .newBlankDashboard = pendingDocumentContinuation { cameFromHome = true } else { cameFromHome = false }
                    pendingDocumentContinuation = nil
                    if cameFromHome {
                        NotificationCenter.default.post(name: .showHomeRequested, object: nil)
                    }
                }
            } message: {
                Text("Your changes will be lost if you don’t save them.")
            }
        let k = j.overlay(alignment: .top) {
            if showingBookmarkRestoreFailedBanner {
                HStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Text("Could not reopen last dashboard — choose a file to continue.")
                        .font(.subheadline)
                    Spacer()
                    Button("Dismiss") {
                        withAnimation { showingBookmarkRestoreFailedBanner = false }
                    }
                    .font(.subheadline)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .animation(.easeInOut(duration: 0.25), value: showingBookmarkRestoreFailedBanner)
            }
        }
        // Approval (needs a human decision) takes priority over the passive waiting
        // overlay when a device is simultaneously host and joiner — see PairingSheetKind.
        let currentPairingSheetKind: PairingSheetKind? = {
            // The settings sheet presents its own pairing sheet so approval remains
            // visible while the settings sheet is open (SwiftUI only supports one sheet
            // presentation at a time from the same presenter).
            guard !showingSettings else { return nil }
            // During a live show the request stays queued behind the Review banner (see
            // chromeOverlays) until the operator taps Review or leaves Live Mode.
            if let request = queuedPairingApprovalRequest,
               LiveModeInterruptionPolicy.mayPresentPairingApproval(
                   isLiveMode: isLiveMode,
                   reviewRequested: isPairingReviewRequested
               ) {
                return .approval(request)
            }
            if let outgoing = lanService.activePairingRequest, outgoing != dismissedActivePairingRequest {
                return .waiting(outgoing)
            }
            return nil
        }()
        let l = k.sheet(item: Binding<PairingSheetKind?>(
            get: { currentPairingSheetKind },
            set: { newValue in
                // Only clear state for whichever kind was actually on screen — not both —
                // so an approval dismissal can never mark an unrelated, unseen waiting
                // request as locally dismissed (self-contained regardless of what dismiss
                // policy, e.g. .interactiveDismissDisabled(), a child view happens to set).
                guard newValue == nil else { return }
                switch currentPairingSheetKind {
                case .approval:
                    pendingApprovalRequestId = nil
                case .waiting:
                    dismissedActivePairingRequest = lanService.activePairingRequest
                case nil:
                    break
                }
            }
        )) { kind in
            pairingSheetContent(for: kind)
        }
        let l2 = l.sheet(item: Binding(get: { syncConflictToAsk }, set: { _ in })) { conflict in
            SyncConflictView(
                tabName: conflict.tabName,
                hostName: conflict.hostName,
                hostEditedAt: conflict.hostEditedAt,
                editedHereAt: conflict.editedHereAt,
                onUseHost: { settleConflict(conflict, keepingThisComputers: false) },
                onKeepMine: { settleConflict(conflict, keepingThisComputers: true) },
                onLater: {
                    syncConflicts.removeAll { $0.id == conflict.id }
                    postponedSyncConflicts.insert(conflict.id)
                }
            )
            .interactiveDismissDisabled()
            .presentationSizing(.fitted)
        }
        // Entering Live Mode closes this window too, so closing alone never counts as a choice:
        // only the buttons take a tab off the list.
        let m = l2.sheet(item: Binding(get: { hostLostNotice }, set: { _ in })) { notice in
            let gid = notice.id
            SyncOrphanBanner(
                tabName: notice.tabName,
                hostName: notice.hostName,
                hostStopped: lanService.hostStoppedGroupIDs.contains(gid),
                canReconnect: lanService.peerVersionsForJoinedGroups[gid] != nil,
                onReconnect: {
                    hostLostNotices.remove(gid)
                    reconnectSyncedTab(groupID: gid)
                },
                onWait: {
                    hostLostNotices.remove(gid)
                },
                onKeep: {
                    hostLostNotices.remove(gid)
                    keepOrphanedTabAsLocal(groupID: gid)
                },
                onRemove: {
                    hostLostNotices.remove(gid)
                    autoRemoveOrphanedTab(groupID: gid)
                }
            )
            .interactiveDismissDisabled()
            .presentationSizing(.fitted)
        }
        let o = m.sheet(isPresented: $showingAutosaveAnnouncement) {
            AutosaveAnnouncementView(
                fileAutosaveEnabled: $fileAutosaveEnabled,
                onDismiss: { showingAutosaveAnnouncement = false }
            )
        }
        return o
    }

    @ViewBuilder
    private func pairingSheetContent(for kind: PairingSheetKind) -> some View {
        switch kind {
        case .approval(let request):
            PairingApprovalSheet(
                request: request,
                shortAuthString: lanService.shortAuthString(for: request),
                onApprove: {
                    lanService.approvePairingRequest(request)
                    pendingApprovalRequestId = nil
                },
                onDeny: {
                    lanService.denyPairingRequest(request)
                    pendingApprovalRequestId = nil
                }
            )
        case .waiting(let request):
            PairingWaitingOverlay(request: request, onCancel: {
                // The pairing timeout resolves the handshake; Cancel dismisses only this overlay.
                dismissedActivePairingRequest = request
            })
        }
    }

/// Best-effort: fetch a per-tab reference canvas size that was saved with the tab (authoring coordinate space).
/// Uses reflection so this remains compatible even if the stored property name changes.
private func referenceCanvasSize(for tab: DashboardTab) -> CGSize? {
    let mirror = Mirror(reflecting: tab)
    let candidateKeys: [String] = [
        "referenceCanvasSize",
        "savedReferenceCanvasSize",
        "tabReferenceCanvasSize",
        "authoringCanvasSize",
        "canvasReferenceSize"
    ]

    for child in mirror.children {
        guard let label = child.label, candidateKeys.contains(label) else { continue }

        // Direct CGSize
        if let s = child.value as? CGSize { return s }

        // Optional<CGSize>
        let vm = Mirror(reflecting: child.value)
        if vm.displayStyle == .optional, let first = vm.children.first?.value as? CGSize {
            return first
        }
    }

    return nil
}

/// Best-effort: extract cached PCO rundown snapshot titles from the tab using reflection.
private func snapshotRundownTitles(for tab: DashboardTab) -> [String] {
    // Graph mode is intentionally static, so we capture these titles once when entering graph mode.

    // Fast path: If the tab has a property for pcoRundownSnapshotTitles, use it (with default for back-compat).
    if let arr = (Mirror(reflecting: tab).children.first { $0.label == "pcoRundownSnapshotTitles" }?.value as? [String]) {
        return arr
    }

    func unwrapOptional(_ any: Any) -> Any? {
        let m = Mirror(reflecting: any)
        guard m.displayStyle == .optional else { return any }
        return m.children.first?.value
    }

    func normalize(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func pack(title: String, key: String?) -> String {
        let t = normalize(title)
        guard !t.isEmpty else { return "" }
        let k = normalize(key ?? "")
        return k.isEmpty ? t : (t + "\n__KEY__:" + k)
    }

    func unpackTitle(_ s: String) -> String {
        let trimmed = normalize(s)
        if let r = trimmed.range(of: "\n__KEY__:") {
            return normalize(String(trimmed[..<r.lowerBound]))
        }
        return trimmed
    }

    // Prefer explicit cached arrays if present (fast path, alternate names).
    do {
        let mirror = Mirror(reflecting: tab)
        let candidateKeys: [String] = [
            "pcoRundownSnapshotTitles",
            "rundownSnapshotTitles",
            "pcoRundownTitles",
            "pcoSnapshotTitles",
            "snapshotTitles",
            // common alternates we may have used
            "pcoRundownItemTitles",
            "pcoRundownItems",
            "pcoRundown",
            "rundownItems",
            "rundown"
        ]

        for child in mirror.children {
            guard let label = child.label, candidateKeys.contains(label) else { continue }

            if let arr = unwrapOptional(child.value) as? [String] {
                let cleaned = arr.map(normalize).filter { !$0.isEmpty }
                if !cleaned.isEmpty { return cleaned }
            }

            if let joined = unwrapOptional(child.value) as? String {
                let cleaned = joined
                    .components(separatedBy: "||")
                    .map(normalize)
                    .filter { !$0.isEmpty }
                if !cleaned.isEmpty { return cleaned }
            }
        }
    }

    let titleKeys: Set<String> = [
        "title",
        "name",
        "label",
        "itemTitle",
        "itemName",
        "rundownTitle",
        "rundownItemTitle"
    ]

    let keyKeys: Set<String> = [
        "key",
        "songKey",
        "song_key",
        "keyName",
        "key_name"
    ]

    func extractPackedTitles(from any: Any, depth: Int) -> [String] {
        guard depth > 0 else { return [] }
        guard let value = unwrapOptional(any) else { return [] }

        // Direct string (already packed or plain)
        if let s = value as? String {
            let n = normalize(s)
            return n.isEmpty ? [] : [n]
        }

        // Array of strings
        if let arr = value as? [String] {
            return arr.map(normalize).filter { !$0.isEmpty }
        }

        // Collections (Array/Set/Dictionary/etc)
        let m = Mirror(reflecting: value)
        if m.displayStyle == .collection {
            return m.children.flatMap { extractPackedTitles(from: $0.value, depth: depth - 1) }
        }
        if m.displayStyle == .dictionary {
            return m.children.flatMap { child -> [String] in
                // Dictionary children are key/value tuples
                let tupleMirror = Mirror(reflecting: child.value)
                let parts = tupleMirror.children.map { $0.value }
                return parts.flatMap { extractPackedTitles(from: $0, depth: depth - 1) }
            }
        }

        // Struct/class: try to extract title + key from the same object.
        var foundTitle: String? = nil
        var foundKey: String? = nil

        for child in m.children {
            guard let label = child.label else { continue }

            if titleKeys.contains(label) {
                if let s = unwrapOptional(child.value) as? String {
                    let n = normalize(s)
                    if !n.isEmpty { foundTitle = n }
                }
            }

            if keyKeys.contains(label) {
                if let s = unwrapOptional(child.value) as? String {
                    let n = normalize(s)
                    if !n.isEmpty { foundKey = n }
                }
            }
        }

        if let t = foundTitle, !t.isEmpty {
            let packed = pack(title: t, key: foundKey)
            return packed.isEmpty ? [] : [packed]
        }

        // Otherwise recurse into children.
        return m.children.flatMap { extractPackedTitles(from: $0.value, depth: depth - 1) }
    }

    // Search order:
    // 1) tab (in case it caches rundown data)
    // 2) tiles and modules (most likely)
    var titles: [String] = []

    titles.append(contentsOf: extractPackedTitles(from: tab, depth: 6))

    // Also explicitly walk tiles (this tends to be much more productive than the broad tab walk).
    for tile in tab.tiles {
        titles.append(contentsOf: extractPackedTitles(from: tile, depth: 6))
        if let modules = tile.modules {
            for m in modules {
                titles.append(contentsOf: extractPackedTitles(from: m, depth: 6))
            }
        }
    }

    // Cleanup: de-dupe by base title, preserving first packed key encountered.
    var seenBase = Set<String>()
    var ordered: [String] = []
    for t in titles {
        let n = normalize(t)
        guard !n.isEmpty else { continue }
        let base = unpackTitle(n)
        guard !base.isEmpty else { continue }
        if !seenBase.contains(base) {
            seenBase.insert(base)
            ordered.append(n)
        }
    }

    return ordered
}

private func recomputeLANMirrorScale() {
    guard let ref = lanMirrorReferenceCanvasSize, ref.width > 0, ref.height > 0 else {
        lanMirrorScale = 1.0
        return
    }
    let viewport = canvasViewportSize
    guard viewport.width > 0, viewport.height > 0 else {
        lanMirrorScale = 1.0
        return
    }

    let sx = viewport.width / ref.width
    let sy = viewport.height / ref.height
    // Only scale DOWN to fit; never scale up beyond 1.0 to avoid clipping.
    lanMirrorScale = min(1.0, min(sx, sy))
}
    /// How often a mirrored tab's picture is refreshed.
    private var lanPollIntervalSeconds: Double { 1.0 }

    private var lanRenderIntervalSeconds: Double { 2.0 }

    private var isLANMirrorTabActive: Bool {
        if selectedLANShareId != nil {
            return true
        }
        guard tabs.indices.contains(selectedTabIndex) else { return false }
        return tabs[selectedTabIndex].lanMirrorShareId != nil
    }

    private func jumpToNearestLocalTab(from index: Int) {
        guard !tabs.isEmpty else { return }
        if tabs.indices.contains(index), tabs[index].lanMirrorShareId == nil {
            return
        }
        let count = tabs.count
        for offset in 1..<count {
            let left = index - offset
            if tabs.indices.contains(left), tabs[left].lanMirrorShareId == nil {
                selectedTabIndex = left
                return
            }
            let right = index + offset
            if tabs.indices.contains(right), tabs[right].lanMirrorShareId == nil {
                selectedTabIndex = right
                return
            }
        }
        selectedTabIndex = 0
    }

    private func startLANRenderUpdateLoop() {
        guard lanBrowserServingAllowed else {
            lanRenderUpdateTask?.cancel()
            lanRenderUpdateTask = nil
            return
        }
        lanRenderUpdateTask?.cancel()
        lanRenderUpdateTask = Task {
            while !Task.isCancelled {
                let snapshot = await MainActor.run { () -> (tabs: [DashboardTab], size: CGSize, enabled: Bool, hasPeers: Bool, live: Bool) in
                    (
                        tabs: tabs,
                        size: canvasSize,
                        enabled: lanBrowserServingAllowed,
                        hasPeers: true,
                        live: isLiveMode
                    )
                }

                guard snapshot.enabled, snapshot.hasPeers else {
                    let interval = lanRenderIntervalSeconds
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    continue
                }

                let tabsSnapshot = snapshot.tabs
                if tabsSnapshot.isEmpty {
                    await MainActor.run {
                        lanService.setSharedTabRenders([:])
                    }
                    let interval = lanRenderIntervalSeconds
                    try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                    continue
                }

                let activeShareIds = await MainActor.run {
                    lanService.activeRenderShareIds(within: 8.0)
                }
                if !activeShareIds.isEmpty {
                    let filtered = tabsSnapshot.filter { activeShareIds.contains($0.id.uuidString) }
                    if filtered.isEmpty {
                        let interval = lanRenderIntervalSeconds
                        try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                        continue
                    }
                    let tabIndex = await MainActor.run { () -> Int in
                        let count = max(1, filtered.count)
                        let idx = lanRenderCursor % count
                        lanRenderCursor = (idx + 1) % count
                        return idx
                    }
                    let tab = filtered[tabIndex]

                    let renderScale: CGFloat = snapshot.live ? 0.5 : 1.0
                    // Render on the main thread (SwiftUI needs it); encode the JPEG off it.
                    let image = await MainActor.run {
                        renderTabCGImage(tab: tab, canvasSize: snapshot.size, scale: renderScale)
                    }
                    let data = await Self.encodeLANRender(image)
                    await MainActor.run {
                        lanService.setSharedTabRender(shareId: tab.id.uuidString, data: data)
                    }

                    let baseInterval = snapshot.live
                        ? max(1.0, lanRenderIntervalSeconds)
                        : lanRenderIntervalSeconds
                    try? await Task.sleep(nanoseconds: UInt64(baseInterval * 1_000_000_000))
                    continue
                }

                // Poll frequently when idle so a newly-connected browser gets its first
                // render within ~0.5s rather than waiting the full render interval.
                try? await Task.sleep(nanoseconds: 500_000_000)
                continue
            }
        }
    }

    /// JPEG-encodes a browser-view render off the main thread. The render loop's task
    /// runs on the main actor, so encoding inline would block the UI for every frame.
    nonisolated static func encodeLANRender(_ image: CGImage?) async -> Data? {
        guard let image else { return nil }
        return await Task.detached(priority: .utility) {
            jpegData(from: image, compressionQuality: 0.7)
        }.value
    }

    private func renderTabCGImage(tab: DashboardTab, canvasSize: CGSize, scale: CGFloat = 1.0) -> CGImage? {
        let clampedScale = max(0.25, min(1.0, scale))
        let view = ZStack(alignment: .topLeading) {
            Color.black
            // Fresh, unconfigured coordinator: this renders an arbitrary (possibly inactive)
            // tab for LAN thumbnails, so it must never share DashboardRootView's canvasActions
            // (which is bound to the currently-active tab) or a write here could silently
            // mutate the wrong tab.
            DashboardTileCanvas(
                interactionSession: DashboardTileInteractionSession(),
                tab: tab,
                selectedTileIDs: .constant([]),
                editingTileID: .constant(nil),
                isInspectorVisible: .constant(false),
                pendingFirstModuleSelectTileID: .constant(nil),
                isDraggingTilesOnCanvas: .constant(false),
                selectionSource: .constant(.canvas),
                groupSelectionColor: .constant(nil),
                // Team tiles need the rosters to show their people (finding M5).
                sharedRosters: sharedRosters,
                isLiveMode: true,
                liveModeReloadToken: UUID(),
                allowTileOverlap: allowTileOverlap,
                snapToGridEnabled: false,
                canvasSize: canvasSize,
                canvasGuides: [],
                showGuidesEnabled: false,
                gridSizeSetting: gridSizeSetting,
                showGridEnabled: false,
                gridLineOpacity: gridBackgroundOpacity,
                isPCORefreshing: false,
                viewportZoom: 1,
                disableDragging: true,
                actions: DashboardCanvasActionCoordinator(),
                // Viewers see the same tiles open or folded as this computer.
                foldState: tileFoldState
            )
        }
        .environment(\.dashboardIsLANSnapshotRendering, true)
        // A picture is drawn outside the window, so it doesn't pick up its appearance.
        .environment(\.colorScheme, pictureColorScheme)
        .environmentObject(DashboardSaveState.shared)
        .environmentObject(lanService)
        .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)

        let renderer = ImageRenderer(content: view)
        renderer.scale = clampedScale
        return renderer.cgImage
    }

    /// JPEG straight from the rendered bitmap. The old macOS path went through
    /// `tiffRepresentation`, an extra uncompressed copy of the whole image. Safe to call
    /// off the main thread.
    nonisolated static func jpegData(from image: CGImage, compressionQuality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: compressionQuality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private func decodeLANRenderImage(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func scheduleLANShareUpdateDebounced() {
        // If we aren't sharing, don't waste cycles rebuilding manifests.
        guard lanBrowserServingAllowed else { return }

        // Avoid spamming manifests while the user is actively editing in the inspector or typing.
        // We'll publish a consolidated update when editing ends.
        if isInspectorVisible || isTextInputActive || showingPCOConfigForTab || isTabInteractionActive {
            lanShareUpdateTask?.cancel()
            return
        }

        lanShareUpdateTask?.cancel()

        // Capture current tabs snapshot for encoding.
        let currentTabs = tabs
        lanShareUpdateTask = Task {
            try? await Task.sleep(nanoseconds: 600_000_000) // 0.6s

            // Re-check gating after the debounce.
            guard lanBrowserServingAllowed else { return }
            if isInspectorVisible || isTextInputActive || showingPCOConfigForTab || isTabInteractionActive {
                return
            }

            await MainActor.run {
                updateLANSharedTabs(currentTabs)
            }
        }
    }
    /// Lets screens (tabs shown on other displays) draw from this dashboard. Its taps come
    /// back through `canvasActions`.
    private func attachScreens() {
        #if os(macOS)
        let actions = canvasActions
        ScreensController.shared.attach(
            actions: actions,
            isViewOnly: { tabID in
                actions.currentTab(id: tabID).map { SyncedTabViewModes.shared.isViewOnly($0) } ?? false
            },
            lanService: lanService,
            foldState: tileFoldState)
        ScreensController.shared.sizeTabToFit = { tabID, size in
            sizeTab(tabID, toFit: size)
        }
        ScreensController.shared.update(mainIsLive: isLiveMode)
        updateScreens()
        #endif
    }

    #if os(macOS)
    /// Settings › Screens "Size Tab to Fit": the tab's canvas becomes the display's size in
    /// points, so it fills the screen. Undo reverses it.
    private func sizeTab(_ tabID: UUID, toFit size: CGSize) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }),
              !viewModes.isViewOnly(tabs[index]),
              size.width > 0, size.height > 0,
              tabs[index].canvasSize != size else { return }
        pushUndoSnapshot("Size Tab to Screen")
        tabs[index].canvasSize = size
        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced()
        if index == selectedTabIndex {
            clampGuidesToCanvasBounds()
            recomputeLANMirrorScale()
        }
    }
    #endif

    /// Gives screens the latest tabs. Each screen redraws only when its own tab changed.
    private func updateScreens() {
        #if os(macOS)
        let screens = ScreensController.shared
        screens.update(context: ScreenCanvasContext(
            sharedRosters: sharedRosters,
            allowTileOverlap: allowTileOverlap,
            gridSize: gridSizeSetting,
            defaultTileSize: defaultTileSize,
            defaultCanvasSize: canvasBoundsStore.size))
        screens.update(tabs: tabs)
        #endif
    }

    /// Starts, updates or stops the tiles that keep running while their tab isn't showing.
    private func updateOffTabTiles(tabs: [DashboardTab]? = nil) {
#if os(iOS)
        let isSceneActive = scenePhase == .active
#else
        // A Mac window that isn't key reports `.inactive`; keep running there.
        let isSceneActive = true
#endif
        offTabTileKeeper.update(tabs: tabs ?? self.tabs, isLiveMode: isLiveMode, isSceneActive: isSceneActive)
    }

    /// A dB Reader meters in Live mode once armed; its tile arms it when Live mode starts
    /// while it is on screen. Arm every tab's meters so the ones on other tabs run too.
    private func armDbReadersForLiveMode() {
        var updated = tabs
        var changed = false
        for tabIndex in updated.indices where updated[tabIndex].syncGroupID == nil || updated[tabIndex].syncIsOwner {
            for tileIndex in updated[tabIndex].tiles.indices {
                guard var modules = updated[tabIndex].tiles[tileIndex].modules else { continue }
                for moduleIndex in modules.indices {
                    guard case .dbReader(var model) = modules[moduleIndex].kind, !model.isArmedByUser else { continue }
                    model.isArmedByUser = true
                    modules[moduleIndex].kind = .dbReader(model)
                    changed = true
                }
                updated[tabIndex].tiles[tileIndex].modules = modules
            }
        }
        if changed { tabs = updated }
    }

    /// SPL meter controllers outlive their views in Live Mode, so a tile deleted while live
    /// would otherwise keep its microphone running. Only modules that were in *this*
    /// document and are now gone are evicted, so other open documents are unaffected.
    private func evictRemovedDbReaderControllers(oldTabs: [DashboardTab], newTabs: [DashboardTab]) {
        func dbReaderModuleIDs(_ tabs: [DashboardTab]) -> Set<UUID> {
            var ids = Set<UUID>()
            for tab in tabs {
                for tile in tab.tiles {
                    for module in tile.modules ?? [] {
                        if case .dbReader = module.kind { ids.insert(module.id) }
                    }
                }
            }
            return ids
        }
        let removed = dbReaderModuleIDs(oldTabs).subtracting(dbReaderModuleIDs(newTabs))
        guard !removed.isEmpty else { return }
        DbReaderControllerStore.shared.evict(moduleIds: removed)
    }

    private func updateShureModulePresence() {
        let hasShureModule = tabs.contains { tab in
            tab.tiles.contains { tile in
                if let modules = tile.modules {
                    return modules.contains { module in
                        switch module.kind {
                        case .shureWireless, .shureOverview:
                            return true
                        default:
                            return false
                        }
                    }
                }
                return false
            }
        }
        ExternalDevicesStore.shared.setShureModuleActive(hasShureModule)
    }

    private func updateLANPollingState() {
        // Pause LAN polling while the edit inspector is open so Lists/ScrollViews don't jump
        // due to background updates (LAN poll -> tabs refresh -> PCO refresh chain).
        let shouldPoll = (layoutMode != .graph)
            && !isInspectorVisible
            && !showingPCOConfigForTab
            && !showExternalDevicesSettingsSheet
            && !isTabInteractionActive
            && !isTextInputActive
            && !isDraggingTilesOnCanvas
        lanService.setPollingEnabled(shouldPoll)

        // Mirror refresh loop is only relevant when not in graph mode and a LAN share is selected.
        if shouldPoll, isLANMirrorTabActive {
            startLANMirrorRefreshLoop()
        } else {
            lanMirrorRefreshTask?.cancel()
            lanMirrorRefreshTask = nil
        }
    }

    private func updateLANBrowserViewSelection() {
        lanService.setBrowserViewShareId(currentLANBrowserViewShareId())
    }

    private func currentLANBrowserViewShareId() -> String? {
        if tabs.indices.contains(selectedTabIndex), tabs[selectedTabIndex].lanMirrorShareId == nil {
            return tabs[selectedTabIndex].id.uuidString
        }
        return tabs.first(where: { $0.lanMirrorShareId == nil })?.id.uuidString
    }
/// Encode and advertise the given tabs as shareable LAN manifests.
@MainActor
private func updateLANSharedTabs(_ currentTabs: [DashboardTab]? = nil) {
    guard lanBrowserServingAllowed else {
        lanService.setSharedTabs([], canvasSize: canvasBoundsStore.size, referenceCanvasSizes: [:])
        return
    }
    let tabsToShare = (currentTabs ?? tabs).compactMap(\.mirrorOffer)

    do {
        let encoder = JSONEncoder()

        let shared = try tabsToShare.map { tab -> (shareId: String, tabName: String, exportedTabJSON: Data, tileCount: Int, moduleTypes: [String], schemaVersion: Int) in
            let shareId = tab.id.uuidString

            // Summary metadata (optional, but nice for UI).
            let tileCount = tab.tiles.count
            var moduleTypesSet: Set<String> = []

            for tile in tab.tiles {
                if let modules = tile.modules {
                    for m in modules {
                        switch m.kind {
                        case .person: moduleTypesSet.insert("person")
                        case .pcoRundown: moduleTypesSet.insert("pco")
                        case .pcoTeamAssignments: moduleTypesSet.insert("pcoTeamAssignments")
                        case .rosterTeamAssignments: moduleTypesSet.insert("rosterTeamAssignments")
                        case .shureWireless: moduleTypesSet.insert("shure")
                        case .shureOverview: moduleTypesSet.insert("shureOverview")
                        case .sennheiserWireless: moduleTypesSet.insert("sennheiser")
                        case .proPresenter: moduleTypesSet.insert("propresenter")
                        case .resolume: moduleTypesSet.insert("resolume")
                        case .time: moduleTypesSet.insert("time")
                        case .timecode: moduleTypesSet.insert("timecode")
                        case .dawTransport: moduleTypesSet.insert("dawTransport")
                        case .rosterPicker: moduleTypesSet.insert("rosterPicker")
                        case .text: moduleTypesSet.insert("text")
                        case .image: moduleTypesSet.insert("image")
                        case .document: moduleTypesSet.insert("document")
                        case .ndi: moduleTypesSet.insert("ndi")
                        case .webpage: moduleTypesSet.insert("webpage")
                        case .youtubeStreamMonitor: moduleTypesSet.insert("youtubeStreamMonitor")
                        case .separator: moduleTypesSet.insert("separator")
                        case .dbReader: moduleTypesSet.insert("dbReader")
                        case .liveTranscription: moduleTypesSet.insert("liveTranscription")
                        case .button: moduleTypesSet.insert("button")
                        case .rta: moduleTypesSet.insert("rta")
                        case .spectrograph: moduleTypesSet.insert("spectrograph")
                        case .consoleMeters: moduleTypesSet.insert("consoleMeters")
                        case .klangCue: moduleTypesSet.insert("klangCue")
                        case .musicPlayer: moduleTypesSet.insert("musicPlayer")
                        case .pcoLive: moduleTypesSet.insert("pcoLive")
                        case .unsupported: moduleTypesSet.insert("unsupported")
                        }
                    }
                } else {
                    // Legacy tile kind support (best-effort summary)
                    switch tile.kind {
                    case .person: moduleTypesSet.insert("person")
                    case .pcoPlaceholder: moduleTypesSet.insert("pco")
                    case .time: moduleTypesSet.insert("time")
                    case .empty: break
                    }
                }
            }

            let exported = try encoder.encode(tab)
            return (
                shareId: shareId,
                tabName: tab.name,
                exportedTabJSON: exported,
                tileCount: tileCount,
                moduleTypes: Array(moduleTypesSet).sorted(),
                schemaVersion: 1
            )
        }

        // Provide per-tab reference canvas sizes so peers mirror in the correct coordinate space.
        var refMap: [String: CGSize] = [:]
        for tab in tabsToShare {
            let shareId = tab.id.uuidString
            if let ref = referenceCanvasSize(for: tab) {
                refMap[shareId] = ref
            }
        }

        lanService.setSharedTabs(shared, canvasSize: canvasSize, referenceCanvasSizes: refMap)
    } catch {
        print("❌ LAN share update failed: \(error)")
    }
}

    // MARK: - Synced Tabs

    /// Fetches the host's version of a joined tab and settles which one counts after the two
    /// computers were apart: the side that changed wins, and if both did, a person chooses.
    /// Returns what went wrong, if anything did.
    @MainActor @discardableResult
    private func compareWithHost(groupID: String) async -> SyncedTabFetchProblem? {
        guard comparingSyncGroupIDs.insert(groupID).inserted else { return nil }
        defer { comparingSyncGroupIDs.remove(groupID) }
        let snapshot: SyncedTabSnapshot
        switch await hostSnapshot(groupID: groupID) {
        case .success(let fetched): snapshot = fetched
        case .failure(let problem): return problem
        }
        // Edits still waiting to be counted belong to this side.
        flushTabsDerivedStateUpdate()
        guard let index = joinedTabIndex(groupID: groupID) else { return nil }
        guard let hostTab = hostVersion(of: snapshot, at: index) else { return .unreadable }

        switch SyncReconnect.outcome(
            local: tabs[index], host: hostTab,
            thisDeviceID: lanService.localDeviceID, hostDeviceID: tabs[index].syncOwnerDeviceID,
            isViewOnly: viewModes.isViewOnly(tabs[index])
        ) {
        case .takeHost:
            takeHostVersion(hostTab, snapshot: snapshot, at: index)
        case .keepLocal:
            keepLocalVersion(over: hostTab, at: index)
        case .ask:
            guard !postponedSyncConflicts.contains(groupID) else { return nil }
            let hostName = tabs[index].syncOwnerDeviceName
            let conflict = SyncConflict(
                id: groupID,
                tabName: tabs[index].name,
                hostName: SharedTabWording.computer(hostName),
                hostEditedAt: hostTab.syncLastEditByAPerson,
                editedHereAt: tabs[index].syncLastEditByAPerson
            )
            let isNew = !syncConflicts.contains { $0.id == groupID }
            syncConflicts.removeAll { $0.id == groupID }
            syncConflicts.append(conflict)
            if isNew, LiveModeInterruptionPolicy.syncConflictPresentation(isLiveMode: isLiveMode) == .banner {
                presentNotification(
                    title: "Edited on Both Computers",
                    message: LiveModeInterruptionPolicy.syncConflictBannerMessage(
                        tabName: conflict.tabName, hostName: conflict.hostName),
                    durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
                )
            }
        }
        return nil
    }

    /// Carries out the choice. The host may have changed the tab since the question came up, so
    /// its version is fetched again first.
    private func settleConflict(_ conflict: SyncConflict, keepingThisComputers: Bool) {
        syncConflicts.removeAll { $0.id == conflict.id }
        Task { @MainActor in
            guard let snapshot = try? await hostSnapshot(groupID: conflict.id).get() else {
                // Asked again as soon as the host answers.
                presentNotification(
                    title: "Nothing Changed",
                    message: "\(conflict.hostName) didn\u{2019}t answer. Relay asks again when it does.",
                    durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
                )
                return
            }
            flushTabsDerivedStateUpdate()
            guard let index = joinedTabIndex(groupID: conflict.id),
                  let hostTab = hostVersion(of: snapshot, at: index) else { return }
            if keepingThisComputers {
                // Counts as an edit made on top of the host's version, so it replaces that
                // version on every computer.
                syncRevisionLedger.hold(hostTab)
                stampSyncEdit(at: index)
                keepLocalVersion(over: hostTab, at: index)
            } else {
                pushUndoSnapshot("Use \(conflict.hostName)\u{2019}s Version")
                takeHostVersion(hostTab, snapshot: snapshot, at: index)
            }
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }
    }

    /// The host's current version. When it can't be had it's tried again at the next poll, unless
    /// that would send the host another link request each time.
    private func hostSnapshot(groupID: String) async -> Result<SyncedTabSnapshot, SyncedTabFetchProblem> {
        let result = await lanService.fetchSyncedTab(groupID: groupID, fromHostOnly: true)
        if case .failure = result, lanService.isLinkedWithHost(of: groupID) { lanService.clearReconnectSignal(for: groupID) }
        return result
    }

    private func joinedTabIndex(groupID: String) -> Int? {
        tabs.firstIndex { $0.syncGroupID == groupID && !$0.syncIsOwner }
    }

    /// The tab in `snapshot` as it would look here: with this computer's own gear choices, and
    /// the host's canvas size.
    private func hostVersion(of snapshot: SyncedTabSnapshot, at index: Int) -> DashboardTab? {
        guard let decoded = try? JSONDecoder().decode(DashboardTab.self, from: snapshot.exportedTabJSON) else { return nil }
        let hostTab = SyncedTabSnapshotCompatibility.applying(snapshot, to: decoded, preserving: tabs[index])
        return preservingLocalConnectionConfig(incoming: hostTab, current: tabs[index])
    }

    private func takeHostVersion(_ hostTab: DashboardTab, snapshot: SyncedTabSnapshot, at index: Int) {
        noteSyncedContent(of: hostTab)
        tabs[index] = hostTab
        syncConflicts.removeAll { $0.id == snapshot.groupID }
        lanService.finishReconnecting(snapshot.groupID, adopted: snapshot)
        // A push still waiting to go out carries the version just replaced. This one takes its
        // place, with any edits to other tabs.
        scheduleSyncedTabPushDebounced()
    }

    private func keepLocalVersion(over hostTab: DashboardTab, at index: Int) {
        guard let groupID = tabs[index].syncGroupID else { return }
        syncRevisionLedger.note(hostTab.syncRevision, for: groupID)
        // Automatic refreshes on the host can have given it the higher number.
        if tabs[index].syncRevision <= hostTab.syncRevision { stampSyncEdit(at: index, countsAsEdit: false) }
        syncConflicts.removeAll { $0.id == groupID }
        lanService.finishReconnecting(groupID, adopted: nil)
        syncedTabPushTask?.cancel()
        let tabsSnapshot = tabs
        syncedTabPushTask = Task { await pushSyncedTabs(tabsSnapshot) }
    }

    private func stampSyncEdit(at index: Int, countsAsEdit: Bool = true) {
        var tab = tabs[index]
        syncRevisionLedger.stampEdit(
            &tab, deviceID: lanService.localDeviceID, deviceName: lanService.localDeviceName, at: Date(),
            countsAsEdit: countsAsEdit)
        tabs[index] = tab
    }

    /// Remembers what a synced tab holds, so the next change to it is noticed as an edit.
    /// `received`: it came from another computer as it is.
    private func noteSyncedContent(
        of tab: DashboardTab, contentHash: String? = nil, editHash: String? = nil, received: Bool = false
    ) {
        guard let groupID = tab.syncGroupID else { return }
        syncTabHistory.record(tab, received: received)
        let hashes = contentHash == nil || editHash == nil ? tab.syncChangeHashes() : nil
        lastSyncedContentHashByGroupID[groupID] = contentHash ?? hashes?.content
        lastSyncedEditHashByGroupID[groupID] = editHash ?? hashes?.edit
        syncRevisionLedger.hold(tab)
    }

    private func forgetSyncedContent(_ groupID: String) {
        syncTabHistory.forget(groupID)
        heldSyncedSnapshots[groupID] = nil
        if replacedSyncWork?.groupID == groupID { replacedSyncWork = nil }
        lastSyncedContentHashByGroupID.removeValue(forKey: groupID)
        lastSyncedEditHashByGroupID.removeValue(forKey: groupID)
        localEditCountsByGroupID.removeValue(forKey: groupID)
        hostLostNotices.remove(groupID)
        syncConflicts.removeAll { $0.id == groupID }
        postponedSyncConflicts.remove(groupID)
    }

    /// Another dashboard was opened. Its joined tabs are compared with their hosts like after a
    /// restart: an older copy of a tab isn't an edit to it. Tabs this computer hosts keep
    /// counting, so what's opened here is what the others get.
    private func restartJoinedTabsAfterOpening() {
        syncedTabPushTask?.cancel()
        for groupID in lanService.joinedSyncGroupIDs {
            forgetSyncedContent(groupID)
            lastHashedSyncTabByGroupID.removeValue(forKey: groupID)
            syncRevisionLedger.forget(groupID)
            lanService.clearGroupJoinState(groupID)
        }
        reconcileJoinedSyncGroupIDs()
    }

    /// Applies any synced-tab snapshots received via push or poll fallback, using LWW
    /// (`incoming.version > local.version`). A newer copy that lacks an edit made here is
    /// combined with it tile by tile and sent back; where both changed the same tile, the
    /// newer copy wins and a notice offers Undo (finding E3).
    private func applyIncomingSyncedSnapshots() {
        let held = heldSyncedSnapshots.values.sorted { $0.version < $1.version }
        heldSyncedSnapshots = [:]
        let pending = held + lanService.consumePendingSyncedSnapshots()
        print("🟣 applyIncomingSyncedSnapshots: pending=\(pending.count)")
        guard !pending.isEmpty else { return }
        let editingTile = isInspectorVisible ? editingTileID : nil

        // Edits made here since the last pass are counted first, so they're compared too.
        flushTabsDerivedStateUpdate()
        var updated = tabs
        var didApply = false
        var sendBack = false

        for snapshot in pending {
            guard let index = updated.firstIndex(where: { $0.syncGroupID == snapshot.groupID }) else {
                print("🟣 applyIncomingSyncedSnapshots: NO MATCHING TAB for groupID=\(snapshot.groupID). local groupIDs=\(updated.compactMap(\.syncGroupID))")
                continue
            }

            syncRevisionLedger.note(snapshot.version.revision, for: snapshot.groupID)
            let shouldApply = SyncedTabSnapshotCompatibility.replaces(updated[index], with: snapshot)
            print("🟣 applyIncomingSyncedSnapshots: groupID=\(snapshot.groupID) incoming=rev\(snapshot.version.revision)/\(snapshot.version.editedByDeviceID) local=rev\(updated[index].syncRevision)/\(updated[index].syncLastEditedByDeviceID) isOwner=\(updated[index].syncIsOwner) shouldApply=\(shouldApply)")
            guard shouldApply else { continue }

            guard var incomingTab = try? JSONDecoder().decode(DashboardTab.self, from: snapshot.exportedTabJSON) else {
                print("🟣 applyIncomingSyncedSnapshots: DECODE FAILED for groupID=\(snapshot.groupID), bytes=\(snapshot.exportedTabJSON.count)")
                continue
            }

            // Preserve this device's local identity fields; everything else comes from the snapshot.
            incomingTab = SyncedTabSnapshotCompatibility.applying(
                snapshot,
                to: incomingTab,
                preserving: updated[index]
            )
            // Host preserves its canvas size so its layout doesn't jump when applying subscriber edits.
            // Subscribers adopt the host's canvas dimensions (no preservation).
            if updated[index].syncIsOwner {
                incomingTab.canvasSize = updated[index].canvasSize
            }
            // A peer's copy of a device-local connection (ProPresenter/Resolume endpoint, a
            // paired Shure/Sennheiser receiver, an NDI source, a DAW's MIDI transport, an audio
            // input) never overwrites what's already configured on this device.
            incomingTab = preservingLocalConnectionConfig(incoming: incomingTab, current: updated[index])

            let local = updated[index]
            if let editingTile, !viewModes.isViewOnly(local),
               SyncedTabMerge.waits(incomingTab, local: local, base: syncTabHistory.base(local: local, incoming: incomingTab),
                                    editingTileID: editingTile) {
                if heldSyncedSnapshots[snapshot.groupID].map({ $0.version < snapshot.version }) ?? true {
                    heldSyncedSnapshots[snapshot.groupID] = snapshot
                }
                continue
            }
            var combined = false
            if !viewModes.isViewOnly(local),
               SyncedTabMerge.hasOwnWork(local, missingFrom: incomingTab, thisDeviceID: lanService.localDeviceID) {
                var replaced = SyncedTabMerge.Replaced.wholeTab
                if let base = syncTabHistory.base(local: local, incoming: incomingTab) {
                    // What they sent is a version both have now, whatever comes of it here.
                    syncTabHistory.record(incomingTab, received: true)
                    let merged = SyncedTabMerge.merge(base: base, local: local, incoming: incomingTab)
                    incomingTab = merged.tab
                    replaced = merged.replaced
                    if merged.keptLocalWork {
                        // Sent back as a change by this computer, not as a new edit by a person.
                        syncRevisionLedger.stampEdit(
                            &incomingTab, deviceID: lanService.localDeviceID, deviceName: lanService.localDeviceName,
                            at: Date(), countsAsEdit: false)
                        combined = true
                        sendBack = true
                    }
                }
                if !replaced.isEmpty {
                    presentReplacedSyncWork(ReplacedSyncWork(
                        groupID: snapshot.groupID, byName: snapshot.lastEditedByDeviceName, mine: local, replaced: replaced))
                }
            }

            noteSyncedContent(of: incomingTab, received: !combined)
            updated[index] = incomingTab
            didApply = true
            print("🟣 applyIncomingSyncedSnapshots: APPLIED groupID=\(snapshot.groupID) at local index \(index), tileCount=\(incomingTab.tiles.count) combined=\(combined)")
        }

        if didApply {
            tabs = updated
            if sendBack { scheduleSyncedTabPushDebounced() }
            print("🟣 applyIncomingSyncedSnapshots: tabs array reassigned, didApply=true")
            // Another joined computer's answer may have settled the question here too.
            for conflict in syncConflicts where pending.contains(where: { $0.groupID == conflict.id }) {
                Task { @MainActor in await compareWithHost(groupID: conflict.id) }
            }
        }
    }

    /// Copies that waited for a tile's settings to close are combined now.
    private func applyHeldSyncedSnapshots() {
        guard !heldSyncedSnapshots.isEmpty else { return }
        applyIncomingSyncedSnapshots()
    }

    // MARK: - Derived state (coalesced per editing pause)

    /// Queues the work that follows a change to `tabs`. It used to run on every edit
    /// (every slider frame, every keystroke), encoding and hashing synced tabs each time.
    private func scheduleTabsDerivedStateUpdate() {
        tabsDerivedStateWork.schedule { runTabsDerivedStateUpdate() }
    }

    /// Runs any queued derived-state work now, so sync revisions are current before a
    /// save or a document switch.
    private func flushTabsDerivedStateUpdate() {
        // Text module typing waits for a pause before reaching `tabs`; write it first.
        // `onChange(of: tabs)` won't run until the next update, so queue its pass here.
        if TextModuleTypingBuffer.flushAll() {
            scheduleTabsDerivedStateUpdate()
        }
        tabsDerivedStateWork.flush()
    }

    private func runTabsDerivedStateUpdate(force: Bool = false) {
        applyPendingButtonTriggerReconcile()
        // A pass's own writes to `tabs` queue another pass; skip it when nothing else changed.
        // (Arrays that share storage compare equal without walking their elements.)
        guard force || tabs != lastDerivedStateTabs else { return }
        let previousTabs = lastDerivedStateTabs

        // Steps that write back to `tabs` go first, so the rest see the final value.
        // A tab with automation of its own (imported, or no longer synced from another
        // computer) joins the dashboard's shared automation, as tabs do when a file opens.
        let merged = GlobalAutomationMerge.merged(tabs: tabs, universalGraph: universalGraph)
        if merged.tabs != tabs {
            universalGraph = merged.universalGraph
            tabs = merged.tabs
        }
        // Standalone Word Trigger nodes keep the same tab's rules when tabs are reordered.
        if let pinned = GraphBoardTabs.pinningWordTriggerTab(tabs: tabs, universalGraph: universalGraph) {
            universalGraph = pinned
        }
        // Rosters before revisions, so a roster-driven change still bumps the sync revision.
        reconcileJoinedSyncGroupIDs()
        let rosterSyncedTabs = refreshingSharedRosterCopies(
            Self.syncLegacyRosterFields(tabs: tabs, rosters: sharedRosters), previous: previousTabs, rosters: sharedRosters)
        if rosterSyncedTabs != tabs {
            tabs = rosterSyncedTabs
        }
        processSyncedTabRevisions()

        let currentTabs = tabs
        lastDerivedStateTabs = currentTabs

        updateShureModulePresence()
        refreshOSCListeningConfiguration()
        evictRemovedDbReaderControllers(oldTabs: previousTabs, newTabs: currentTabs)
        updateOffTabTiles(tabs: currentTabs)

        updateSyncedTabs()
        lanService.collectFiles(of: currentTabs)
        RelayDiagnosticsStore.shared.update(tabs: currentTabs)
        updateLANBrowserViewSelection()

        lanService.setLinkedVariableSourceTabs(currentTabs)
        let disconnectedGroupIDs = lanService.orphanedSyncGroupIDs.union(lanService.hostStoppedGroupIDs)
        SharedValueSourceCoordinator.shared.updateTabs(currentTabs, disconnectedGroupIDs: disconnectedGroupIDs)
        LinkedComputerPersonVariableStore.shared.update(
            tabs: currentTabs,
            disconnectedGroupIDs: disconnectedGroupIDs,
            computerNamesByDeviceID: linkedComputerNamesByDeviceID
        )
        configurePCOAutoAdvanceCoordinator()

        // The first pass (on appear) isn't an edit: the LAN `.task` publishes the initial state.
        guard !force else { return }
        // 🚫 Do NOT push LAN updates while user is interacting with tabs (rename, drag, etc.)
        guard !isDraggingTilesOnCanvas else { return }
        guard !isTabInteractionActive else { return }

        scheduleLANShareUpdateDebounced()
        scheduleSyncedTabPushDebounced()
    }

    /// `tabs` with the rosters that travel with shared tabs brought up to date.
    private func refreshingSharedRosterCopies(
        _ tabs: [DashboardTab], previous: [DashboardTab], rosters: [DashboardRoster]
    ) -> [DashboardTab] {
        let updated = SharedRosterCopy.refreshed(
            in: tabs, previous: previous, rosters: rosters, thisDeviceID: lanService.localDeviceID)
        // A tab opened from a file isn't noted yet: note it as it was, so the copy counts as a
        // change and reaches computers that already have this version.
        for (old, new) in zip(tabs, updated) where old != new {
            if let groupID = old.syncGroupID, lastSyncedContentHashByGroupID[groupID] == nil { noteSyncedContent(of: old) }
        }
        return updated
    }

    /// Detects local content changes to synced tabs and bumps their LWW version.
    /// Runs first in each derived-state pass (and before every save) so every local edit
    /// is captured, including programmatic ones (undo/redo, tile drag, module config, etc.).
    @MainActor
    private func processSyncedTabRevisions() {
        guard tabs.contains(where: { $0.syncGroupID != nil }) else { return }

        var updated = tabs
        var changed = false

        for i in updated.indices {
            guard let groupID = updated[i].syncGroupID else { continue }
            // An unchanged tab hashes the same: skip the encode + SHA256.
            if lastSyncedContentHashByGroupID[groupID] != nil,
               lastHashedSyncTabByGroupID[groupID] == updated[i] {
                continue
            }
            // The tab keeps the ids of its photos itself, so they survive a restart here after the
            // original was moved or deleted.
            let stamped = SyncedPictureStamp.stamping(updated[i]) { lanService.files.id(forFileAt: $0, replacing: $1) }
            if stamped != updated[i] {
                updated[i] = stamped
                changed = true
            }
            let hashes = updated[i].syncChangeHashes()
            let hash = hashes.content
            var editHash: String?
            defer { lastHashedSyncTabByGroupID[groupID] = updated[i] }

            if let previousHash = lastSyncedContentHashByGroupID[groupID] {
                if previousHash == hash { continue }
                editHash = hashes.edit
                // While only viewing, what changes by itself here stays here.
                if viewModes.countsChanges(to: updated[i]) {
                    syncRevisionLedger.stampEdit(
                        &updated[i], deviceID: lanService.localDeviceID, deviceName: lanService.localDeviceName, at: Date(),
                        countsAsEdit: editHash != lastSyncedEditHashByGroupID[groupID]
                    )
                    // Track local edits for quick-visitor detection (only for joined groups).
                    if lanService.joinedSyncGroupIDs.contains(groupID) {
                        localEditCountsByGroupID[groupID, default: 0] += 1
                    }
                    changed = true
                }
            }

            noteSyncedContent(of: updated[i], contentHash: hash, editHash: editHash)
        }

        if changed {
            tabs = updated
        }
    }

    /// A tile's settings can close with the cursor still in their text. The text box goes
    /// away without AppKit saying editing ended, which left Relay acting as if someone were
    /// still typing: it held back every change to shared tabs and stopped checking for the
    /// other computer's. Ask the windows once the settings are gone, and again once they've
    /// finished animating away.
    private func endTypingIfTextBoxWentAway() {
        #if os(macOS)
        for delay in [0.0, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard isTextInputActive, !isInspectorVisible, !isTabInteractionActive else { return }
                guard !TypingFocus.isTyping(in: NSApp.windows.filter(\.isVisible)) else { return }
                isTextInputActive = false
                updateLANPollingState()
            }
        }
        #endif
    }

    /// Debounced (~600ms) push of every synced tab's current snapshot to LAN peers,
    /// mirroring `scheduleLANShareUpdateDebounced`.
    private func scheduleSyncedTabPushDebounced() {
        // A push snapshots `tabs` now: bump any pending sync revisions first, or peers
        // would see this edit at the old revision. (Called per event, not per edit.)
        flushTabsDerivedStateUpdate()
        syncedTabPushTask?.cancel()

        guard tabs.contains(where: { $0.syncGroupID != nil }) else { return }

        if isTextInputActive || showingPCOConfigForTab || isTabInteractionActive {
            return
        }

        let currentTabs = tabs
        let presenceTileID = lastSyncedEditingTileID?.uuidString
        let presenceGroupID = lastSyncedEditingGroupID
        // First edit after idle: push immediately (no debounce).
        // Rapid subsequent edits: 150ms debounce so only the final state is sent.
        let delayNs: UInt64 = syncedTabPushIsActive ? 150_000_000 : 0
        syncedTabPushIsActive = true
        syncedTabPushTask = Task {
            if delayNs > 0 {
                do { try await Task.sleep(nanoseconds: delayNs) } catch { syncedTabPushIsActive = false; return }
            }

            if isTextInputActive || showingPCOConfigForTab || isTabInteractionActive {
                syncedTabPushIsActive = false
                return
            }

            await pushSyncedTabs(currentTabs, presenceTileID: presenceTileID, presenceGroupID: presenceGroupID)
            syncedTabPushIsActive = false
            lastSyncedEditingTileID = nil
            lastSyncedEditingGroupID = nil
        }
    }

    /// Debounced (300ms) push of this device's current presence (editing + selection)
    /// to all known LAN peers. Used by joiner devices that can't be polled.
    private func schedulePresencePushDebounced() {
        presencePushTask?.cancel()
        let groupID = tabs.indices.contains(selectedTabIndex)
            ? tabs[selectedTabIndex].syncGroupID : nil
        // When groupID is nil (non-synced tab) still push so peers clear any stale rings.
        let tileIDs: Set<UUID> = groupID != nil ? selectedTileIDs : []
        let editingID: UUID? = groupID != nil ? editingTileID : nil
        let gid = groupID
        let deviceID = lanService.localDeviceID
        let deviceName = lanService.localDeviceName
        presencePushTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            // Guard prevents stale data from a cancelled task's resumed continuation firing.
            guard !Task.isCancelled else { return }
            var editingByGroup: [String: [String]] = [:]
            if let eid = editingID, let g = gid { editingByGroup[g] = [eid.uuidString] }
            var selectedByGroup: [String: [String]] = [:]
            if let g = gid, !tileIDs.isEmpty { selectedByGroup[g] = tileIDs.map { $0.uuidString } }
            let payload = SyncedPresencePayload(
                deviceID: deviceID,
                deviceName: deviceName,
                editingByGroup: editingByGroup,
                selectedByGroup: selectedByGroup
            )
            await lanService.pushPresence(payload)
        }
    }

    /// Pushes the current snapshot of every synced tab to all known LAN peers.
    /// Returns a copy of `tab` as it's sent: with the ids of its photos and documents, which
    /// are kept here so other computers can ask for them.
    private func tabWithFileProxyHashes(_ tab: DashboardTab) -> DashboardTab {
        var tabForExport = tab
        // Stamp the actual canvas size so subscribers adopt the host's coordinate space.
        // tab.canvasSize is nil when the user hasn't set a custom size (view uses canvasBoundsStore.size).
        if tabForExport.canvasSize == nil {
            tabForExport.canvasSize = canvasBoundsStore.size
        }
        return SyncedPictureStamp.stamping(tabForExport) { lanService.files.id(forFileAt: $0, replacing: $1) }
    }

    private func pushSyncedTabs(_ currentTabs: [DashboardTab], presenceTileID: String? = nil, presenceGroupID: String? = nil) async {
        let encoder = JSONEncoder()
        lanService.setPersonImageFolderPath(personImageFolder)
        for tab in currentTabs {
            guard let groupID = tab.syncGroupID,
                  viewModes.sends(tab, thisDeviceID: lanService.localDeviceID) else { continue }
            // A newer version, or the host's, took this one's place.
            guard !Task.isCancelled else { return }

            let tabForExport = tabWithFileProxyHashes(tab)
            guard let exported = try? encoder.encode(tabForExport) else { continue }

            let version = SyncedTabVersion(
                revision: tabForExport.syncRevision,
                editedAt: tabForExport.syncLastEditedAt,
                editedByDeviceID: tabForExport.syncLastEditedByDeviceID
            )

            // Only piggyback presence on the tab the user was actually editing.
            let tabPresenceTileID = (groupID == presenceGroupID) ? presenceTileID : nil
            let tabPresenceGroupID = (groupID == presenceGroupID) ? presenceGroupID : nil

            await lanService.pushSyncedSnapshot(
                groupID: groupID,
                tabName: tabForExport.name,
                exportedTabJSON: exported,
                version: version,
                lastEditedByDeviceName: tabForExport.syncLastEditedByDeviceName,
                schemaVersion: 1,
                presenceTileID: tabPresenceTileID,
                presenceGroupID: tabPresenceGroupID
            )
        }
    }

    /// Publishes the synced tabs this device holds so peers can discover and poll-fallback against them.
    @MainActor
    private var linkedComputerNamesByDeviceID: [String: String] {
        lanService.peers.reduce(into: [String: String]()) { result, peer in
            guard let name = peer.deviceName,
                  !name.isEmpty else { return }
            result[peer.deviceId] = name
        }
    }

    private func updateSyncedTabs(_ currentTabs: [DashboardTab]? = nil) {
        let tabsToSync = currentTabs ?? tabs
        let encoder = JSONEncoder()

        // Keep copies of the tab's files so GET /localFile/<id> works even before the
        // first push fires. This ensures joiners that fetch via GET /syncedTab/<groupID>
        // already have relayFileHash in the snapshot without waiting for a push.
        lanService.setPersonImageFolderPath(personImageFolder)

        var entries: [(groupID: String, tabName: String, exportedTabJSON: Data, version: SyncedTabVersion, lastEditedByDeviceName: String, tileCount: Int, moduleTypes: [String], schemaVersion: Int)] = []

        for tab in tabsToSync {
            guard let groupID = tab.syncGroupID else { continue }
            guard tab.syncIsOwner else { continue }
            let tabForExport = tabWithFileProxyHashes(tab)
            guard let exported = try? encoder.encode(tabForExport) else { continue }

            let tileCount = tab.tiles.count
            var moduleTypesSet: Set<String> = []
            for tile in tab.tiles {
                if let modules = tile.modules {
                    for m in modules {
                        switch m.kind {
                        case .person: moduleTypesSet.insert("person")
                        case .pcoRundown: moduleTypesSet.insert("pco")
                        case .pcoTeamAssignments: moduleTypesSet.insert("pcoTeamAssignments")
                        case .rosterTeamAssignments: moduleTypesSet.insert("rosterTeamAssignments")
                        case .shureWireless: moduleTypesSet.insert("shure")
                        case .shureOverview: moduleTypesSet.insert("shureOverview")
                        case .sennheiserWireless: moduleTypesSet.insert("sennheiser")
                        case .proPresenter: moduleTypesSet.insert("propresenter")
                        case .resolume: moduleTypesSet.insert("resolume")
                        case .time: moduleTypesSet.insert("time")
                        case .timecode: moduleTypesSet.insert("timecode")
                        case .dawTransport: moduleTypesSet.insert("dawTransport")
                        case .rosterPicker: moduleTypesSet.insert("rosterPicker")
                        case .text: moduleTypesSet.insert("text")
                        case .image: moduleTypesSet.insert("image")
                        case .document: moduleTypesSet.insert("document")
                        case .ndi: moduleTypesSet.insert("ndi")
                        case .webpage: moduleTypesSet.insert("webpage")
                        case .youtubeStreamMonitor: moduleTypesSet.insert("youtubeStreamMonitor")
                        case .separator: moduleTypesSet.insert("separator")
                        case .dbReader: moduleTypesSet.insert("dbReader")
                        case .liveTranscription: moduleTypesSet.insert("liveTranscription")
                        case .button: moduleTypesSet.insert("button")
                        case .rta: moduleTypesSet.insert("rta")
                        case .spectrograph: moduleTypesSet.insert("spectrograph")
                        case .consoleMeters: moduleTypesSet.insert("consoleMeters")
                        case .klangCue: moduleTypesSet.insert("klangCue")
                        case .musicPlayer: moduleTypesSet.insert("musicPlayer")
                        case .pcoLive: moduleTypesSet.insert("pcoLive")
                        case .unsupported: moduleTypesSet.insert("unsupported")
                        }
                    }
                } else {
                    switch tile.kind {
                    case .person: moduleTypesSet.insert("person")
                    case .pcoPlaceholder: moduleTypesSet.insert("pco")
                    case .time: moduleTypesSet.insert("time")
                    case .empty: break
                    }
                }
            }

            let version = SyncedTabVersion(
                revision: tab.syncRevision,
                editedAt: tab.syncLastEditedAt,
                editedByDeviceID: tab.syncLastEditedByDeviceID
            )

            entries.append((
                groupID: groupID,
                tabName: tab.name,
                exportedTabJSON: exported,
                version: version,
                lastEditedByDeviceName: tab.syncLastEditedByDeviceName,
                tileCount: tileCount,
                moduleTypes: Array(moduleTypesSet).sorted(),
                schemaVersion: 1
            ))
        }

        lanService.setSyncedTabs(entries)

        // Also publish tabs this device has joined as a subscriber, so LAN settings can
        // show them even though they're excluded from both hostedSyncedManifests (not owned)
        // and syncedRemoteManifests (already joined, no longer "available to join").
        var joinedManifests: [SyncedTabManifest] = []
        for tab in tabsToSync {
            guard let groupID = tab.syncGroupID, !tab.syncIsOwner else { continue }
            let ownerID = tab.syncOwnerDeviceID ?? tab.syncLastEditedByDeviceID
            let ownerName = lanService.peers.first(where: { $0.deviceId == ownerID })?.deviceName
                ?? (tab.syncLastEditedByDeviceName.isEmpty ? "the other computer" : tab.syncLastEditedByDeviceName)
            joinedManifests.append(SyncedTabManifest(
                groupID: groupID,
                tabName: tab.name,
                deviceID: ownerID,
                deviceName: ownerName,
                version: SyncedTabVersion(
                    revision: tab.syncRevision,
                    editedAt: tab.syncLastEditedAt,
                    editedByDeviceID: tab.syncLastEditedByDeviceID
                ),
                summary: SyncedTabManifest.Summary(tileCount: tab.tiles.count, moduleTypes: [])
            ))
        }
        lanService.setJoinedSyncedTabs(joinedManifests)
    }

    // MARK: - Toolbar Helper
    /// Reorder local tabs by dragging one local tab pill onto another.
    private func reorderLocalTabs(draggedID: UUID, onto targetID: UUID) {
        guard let fromIndex = tabs.firstIndex(where: { $0.id == draggedID }),
              let toIndex = tabs.firstIndex(where: { $0.id == targetID }),
              fromIndex != toIndex else { return }

        // Preserve selection by ID.
        let selectedID: UUID? = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].id : nil

        pushUndoSnapshot("Reorder Tabs")

        var updated = tabs
        let moved = updated.remove(at: fromIndex)

        let insertIndex = min(max(toIndex, 0), updated.count)
        updated.insert(moved, at: insertIndex)
        tabs = updated

        if let selectedID, let newIndex = tabs.firstIndex(where: { $0.id == selectedID }) {
            selectedTabIndex = newIndex
        } else if !tabs.isEmpty {
            selectedTabIndex = min(selectedTabIndex, tabs.count - 1)
        } else {
            selectedTabIndex = 0
        }

        saveState.hasUnsavedChanges = true
        scheduleTabsSaveDebounced()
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
        // MARK: - Selected Tab Access Helpers
        private var hasSelectedTab: Bool {
            tabs.indices.contains(selectedTabIndex)
        }

        private var selectedTabSafe: DashboardTab? {
            hasSelectedTab ? tabs[selectedTabIndex] : nil
        }
        private var selectedTabBindingSafe: Binding<DashboardTab>? {
            guard let selectedTab = selectedTabSafe else { return nil }
            let tabID = selectedTab.id
            return Binding(
                get: {
                    guard let index = DashboardTabIdentityMutation.index(of: tabID, in: self.tabs) else {
                        return selectedTab   // last-known snapshot; the tab was deleted
                    }
                    return self.tabs[index]
                },
                set: { newValue in
                    guard DashboardTabIdentityMutation.replaceTab(newValue, withID: tabID, in: &self.tabs) else {
                        // The tab was deleted/reordered out from under a stale binding.
                        // Dropping the write is correct, but it's still lost user input.
                        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.setTab.rejected")
                        return
                    }
                }
            )
        }

        /// A tab binding whose `.graph` resolves to the correct backing store:
        /// the document `universalGraph` in shared mode, the tab's own graph in private mode.
        /// Writes route graph edits to the right store WITHOUT persisting a universal copy
        /// into `tabs[idx].graph` (which is what previously caused the duplication + crashes).
        private var resolvedGraphTabBinding: Binding<DashboardTab>? {
            guard let selectedTab = selectedTabSafe else { return nil }
            let tabID = selectedTab.id

            return Binding(
                get: {
                    guard let index = DashboardTabIdentityMutation.index(of: tabID, in: self.tabs) else {
                        return selectedTab   // last-known snapshot; the tab was deleted
                    }
                    var value = self.tabs[index]
                    if value.automationMode == .universal { value.graph = self.universalGraph }
                    return value
                },
                set: { newValue in
                    guard let index = DashboardTabIdentityMutation.index(of: tabID, in: self.tabs) else {
                        // The tab was deleted/reordered out from under a stale binding.
                        // Dropping the write is correct, but it's still lost user input.
                        RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.setTab.rejected")
                        return
                    }
                    // Unchanged routing: universal edits go to `universalGraph`, and the
                    // tab's own `graph` is preserved so no universal copy is persisted.
                    //
                    // Skip no-op writes. The Automation view writes through this binding
                    // from node onAppear handlers and other idempotent "ensure" helpers;
                    // each write re-renders this whole view and schedules an autosave.
                    // The comparisons are cheap: unchanged arrays/dictionaries share
                    // storage with the current value, so Swift's == short-circuits.
                    if self.tabs[index].automationMode == .universal {
                        if let editedGraph = newValue.graph, editedGraph != self.universalGraph {
                            self.universalGraph = editedGraph
                        }
                        var t = newValue
                        t.graph = self.tabs[index].graph
                        if t != self.tabs[index] { self.tabs[index] = t }
                    } else if newValue != self.tabs[index] {
                        self.tabs[index] = newValue
                    }
                }
            )
        }

/// Fires when an undo group closes or an undo/redo runs, i.e. whenever canUndo/canRedo may change.
private static let undoStackChangePublisher = Publishers.MergeMany(
    NotificationCenter.default.publisher(for: .NSUndoManagerDidCloseUndoGroup),
    NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange),
    NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)
)
.receive(on: RunLoop.main)

private func topToolbar() -> some View {
    _ = undoStackRevision // re-read canUndo/canRedo when the undo stack changes
    let localIsMirror = (selectedTabSafe?.lanMirrorShareId != nil)
    let isMirrorTabSelected: Bool = (selectedLANShareId != nil) || localIsMirror
    let canUndo = (systemUndoManager?.canUndo ?? false) && !isMirrorTabSelected
    let canRedo = (systemUndoManager?.canRedo ?? false) && !isMirrorTabSelected

    #if os(iOS)
    return DashboardTopToolbarView(
        lanService: lanService,
        tabs: $tabs,
        selectedTabIndex: $selectedTabIndex,
        selectedLANShareId: $selectedLANShareId,
        selectedLANDeviceName: $selectedLANDeviceName,
        lanMirrorReferenceCanvasSize: $lanMirrorReferenceCanvasSize,
        recomputeLANMirrorScale: {
            recomputeLANMirrorScale()
        },
        lanSharingEnabled: lanHostingAllowed,
        isGraphMode: layoutMode == .graph,
        isTileOverviewVisible: $isTileOverviewVisible,
        isInspectorVisible: $isInspectorVisible,
        editingTileID: $editingTileID,
        selectedTileIDs: $selectedTileIDs,
        focusTileForInspector: { tileID in
            focusTileForInspector(tileID: tileID)
        },
        bindingForEditingTile: {
            bindingForEditingTile()
        },
        clearEditFocusOffsetsX: {
        },
        deleteTilesWithIDs: { ids in
            deleteTiles(with: ids)
        },
        deleteSelectedTiles: {
            // The toolbar's Delete key shortcut: same guard and routing as the Delete
            // command (no deletes in Live Mode or while a text field has focus).
            deleteSelectionFromKeyboard()
        },
        onTabInteractionChanged: { isActive in
            if isTabInteractionActive == isActive { return }
            isTabInteractionActive = isActive
            updateLANPollingState()
            if !isActive {
                scheduleLANShareUpdateDebounced()
                scheduleSyncedTabPushDebounced()
            }
        },
        onUndo: {
            undo()
        },
        onRedo: {
            redo()
        },
        canUndo: canUndo,
        canRedo: canRedo,
        showingPCOConfigForTab: $showingPCOConfigForTab,
        showingRosters: $showingRosters,
        showingSettings: $showingSettings,
        isLiveMode: $isLiveMode,
        snapToGridEnabled: $snapToGridEnabled,
        showGridEnabled: $showGridEnabled,
        showGuidesEnabled: $showGuidesEnabled,
        iPadAutoHideToolbarEnabled: $iPadAutoHideToolbarEnabled,
        isTutorialPresented: $tutorialController.isPresented,
        canvasSize: canvasSize,
        documentDefaultCanvasSize: canvasBoundsStore.size,
        isMirrorTabSelected: isMirrorTabSelected,
        reorderLocalTabs: { dragged, onto in
            reorderLocalTabs(draggedID: dragged, onto: onto)
        },
        duplicateTab: { idx in
            duplicateTab(at: idx)
        },
        deleteTab: { idx in
            deleteTab(at: idx)
        },
        addTab: {
            addTab()
        },
        presentCanvasSizeForTab: { index in
            presentCanvasSizeForTab(at: index)
        },
        setViewOnly: { index, viewOnly in
            setViewOnly(viewOnly, forTabAt: index)
        },
        makeSyncedTab: { index in
            makeSyncedTab(at: index)
        },
        stopSyncingTab: { index in
            stopSyncingTab(at: index)
        },
        reconnectSyncedTab: { index in
            guard tabs.indices.contains(index), let gid = tabs[index].syncGroupID else { return }
            reconnectSyncedTab(groupID: gid)
        },
        joinSyncedTab: { manifest in
            joinSyncedTab(manifest)
        },
        openLANMirror: { manifest in
            await openLANMirror(manifest)
        },
        beginLANImport: { manifest in
            pendingLANImportManifest = manifest
            showingLANImportDialog = true
        },
        toggleGraphCanvas: handleToggleGraphCanvas
    )
    #else
    return DashboardTopToolbarView(
        lanService: lanService,
        tabs: $tabs,
        selectedTabIndex: $selectedTabIndex,
        selectedLANShareId: $selectedLANShareId,
        selectedLANDeviceName: $selectedLANDeviceName,
        lanMirrorReferenceCanvasSize: $lanMirrorReferenceCanvasSize,
        recomputeLANMirrorScale: {
            recomputeLANMirrorScale()
        },
        lanSharingEnabled: lanHostingAllowed,
        isGraphMode: layoutMode == .graph,
        isTileOverviewVisible: $isTileOverviewVisible,
        isInspectorVisible: $isInspectorVisible,
        editingTileID: $editingTileID,
        selectedTileIDs: $selectedTileIDs,
        focusTileForInspector: { tileID in
            focusTileForInspector(tileID: tileID)
        },
        bindingForEditingTile: {
            bindingForEditingTile()
        },
        clearEditFocusOffsetsX: {
        },
        deleteTilesWithIDs: { ids in
            deleteTiles(with: ids)
        },
        deleteSelectedTiles: {
            // The toolbar's Delete key shortcut: same guard and routing as the Delete
            // command (no deletes in Live Mode or while a text field has focus).
            deleteSelectionFromKeyboard()
        },
        onTabInteractionChanged: { isActive in
            if isTabInteractionActive == isActive { return }
            isTabInteractionActive = isActive
            updateLANPollingState()
            if !isActive {
                scheduleLANShareUpdateDebounced()
                scheduleSyncedTabPushDebounced()
            }
        },
        onUndo: {
            undo()
        },
        onRedo: {
            redo()
        },
        canUndo: canUndo,
        canRedo: canRedo,
        showingPCOConfigForTab: $showingPCOConfigForTab,
        showingRosters: $showingRosters,
        showingSettings: $showingSettings,
        isLiveMode: $isLiveMode,
        canvasSize: canvasSize,
        documentDefaultCanvasSize: canvasBoundsStore.size,
        isMirrorTabSelected: isMirrorTabSelected,
        reorderLocalTabs: { dragged, onto in
            reorderLocalTabs(draggedID: dragged, onto: onto)
        },
        duplicateTab: { idx in
            duplicateTab(at: idx)
        },
        deleteTab: { idx in
            deleteTab(at: idx)
        },
        addTab: {
            addTab()
        },
        presentCanvasSizeForTab: { index in
            presentCanvasSizeForTab(at: index)
        },
        setViewOnly: { index, viewOnly in
            setViewOnly(viewOnly, forTabAt: index)
        },
        makeSyncedTab: { index in
            makeSyncedTab(at: index)
        },
        stopSyncingTab: { index in
            stopSyncingTab(at: index)
        },
        reconnectSyncedTab: { index in
            guard tabs.indices.contains(index), let gid = tabs[index].syncGroupID else { return }
            reconnectSyncedTab(groupID: gid)
        },
        joinSyncedTab: { manifest in
            joinSyncedTab(manifest)
        },
        openLANMirror: { manifest in
            await openLANMirror(manifest)
        },
        beginLANImport: { manifest in
            pendingLANImportManifest = manifest
            showingLANImportDialog = true
        },
        toggleGraphCanvas: handleToggleGraphCanvas

    )
    #endif

}

// MARK: - Graph: Send All to Consoles

private func syncedPresenceColor(for deviceID: String) -> Color {
    let palette: [Color] = [
        Color(red: 0.24, green: 0.52, blue: 0.89),
        Color(red: 0.13, green: 0.69, blue: 0.42),
        Color(red: 0.94, green: 0.56, blue: 0.15),
        Color(red: 0.67, green: 0.22, blue: 0.87),
        Color(red: 0.95, green: 0.26, blue: 0.39),
        Color(red: 0.07, green: 0.71, blue: 0.78),
    ]
    let hash = deviceID.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
    return palette[abs(hash) % palette.count]
}

private func handleToggleGraphCanvas() {
    let flip = {
        withAnimation(.easeInOut(duration: 0.25)) {
            layoutMode = (layoutMode == .canvas) ? .graph : .canvas
            if layoutMode == .graph {
                lanMirrorRefreshTask?.cancel()
                lanMirrorRefreshTask = nil
            } else {
                if selectedLANShareId != nil {
                    startLANMirrorRefreshLoop()
                }
            }
            clearSelectionForViewSwitch()
        }
    }
    if layoutMode == .canvas {
        afterPrewarmingAutomationView(flip)
    } else {
        flip()
    }
}

/// Builds the hidden Automation graph first, then runs `flip` once that work has been
/// committed. Building every node takes a few hundred milliseconds on the main thread; doing
/// it before the flip keeps the 3D flip animation smooth instead of freezing partway through.
private func afterPrewarmingAutomationView(_ flip: @escaping () -> Void) {
    NotificationCenter.default.post(name: .relayPrewarmAutomationView, object: nil)
    // The build runs in this run loop turn's SwiftUI update; the delay lands after it.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: flip)
}

/// Triggers GraphDashboardView to compute console order + post `.prodlinkGraphSendAllToConsoles`.
/// We keep this helper in RootView so existing buttons can keep calling it without changing
/// `DashboardTopToolbarView`’s initializer.
private func fireGraphSendAllToConsoles(staggerMs: Double = 180) {
    guard layoutMode == .graph else { return }

    NotificationCenter.default.post(
        name: Notification.Name("Relay.GraphSendAllToConsolesRequested"),
        object: nil,
        userInfo: [
            "delayMs": max(0, staggerMs),
            "includeAssignments": true,
            "includeSnapshots": true
        ]
    )
}

    private func startLANMirrorRefreshLoop() {
        // Do not poll while in Graph view or when a LAN mirror tab is not active.
        guard layoutMode != .graph, isLANMirrorTabActive else { return }

        lanMirrorRefreshTask?.cancel()
        lanMirrorRefreshTask = Task {
            while !Task.isCancelled {
                // Stop polling immediately if we enter Graph view or leave the LAN mirror tab.
                let shouldContinue = await MainActor.run {
                    layoutMode != .graph && isLANMirrorTabActive
                }
                if !shouldContinue {
                    break
                }
                let interval = lanPollIntervalSeconds
                try? await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
                await refreshLANRenderOnce()
            }
        }
    }
    @MainActor
    private func refreshLANRenderOnce() async {
        guard isLANMirrorTabActive, let shareId = selectedLANShareId else { return }
        let peer: LANSharedTabsService.Peer? = {
            if let mapped = lanService.peerForShareId(shareId) {
                return mapped
            }
            if let endpointKey = selectedLANPeerEndpointKey,
               let byEndpoint = lanService.peers.first(where: { $0.endpointKey == endpointKey }) {
                return byEndpoint
            }
            let targetName = selectedLANDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !targetName.isEmpty {
                if let exact = lanService.peers.first(where: {
                    ($0.deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == targetName
                }) {
                    return exact
                }
                if let contains = lanService.peers.first(where: {
                    ($0.deviceName ?? "").localizedCaseInsensitiveContains(targetName)
                }) {
                    return contains
                }
            }
            return lanService.peers.sorted(by: { $0.lastSeen > $1.lastSeen }).first
        }()
        guard let peer else { return }

        do {
            let data = try await lanService.fetchSharedTabRender(shareId: shareId, from: peer)
            if let image = decodeLANRenderImage(from: data) {
                lanRenderImage = image
            }
        } catch {
            // ignore transient failures
        }
    }
    @MainActor
    private func performLANImport(mode: LANImportMode, adjustCanvasToImport: Bool) async {
        guard let manifest = pendingLANImportManifest else { return }

        // Make sure we know which peer owns this shareId
        guard let peer = lanService.peerForShareId(manifest.shareId) else {
            lanImportErrorMessage = "No peer found for shareId \(manifest.shareId)."
            pendingLANImportManifest = nil
            return
        }

        do {
            // Fetch bundle (tab + settings snapshots)
            let bundle = try await lanService.fetchSharedTabImportBundle(shareId: manifest.shareId, from: peer)

            // Decode the remote tab
            let remoteTab = try JSONDecoder().decode(DashboardTab.self, from: bundle.payload.exportedTabJSON)

            // Canvas size is now per-tab; LAN import no longer changes the global canvas size.

            // LAN imports should keep the local canvas size and avoid auto-scaling tiles.
            pendingImportReferenceCanvasSize = nil
            pendingImportScaleTabIDs = nil
            didApplyImportDeviceFitScale = true

            let mine = RelaySetup.current()
            let (imported, importedIDs) = ImportedSetup(
                devices: bundle.externalDevicesJSON.flatMap {
                    try? JSONDecoder().decode(ExternalDevicesStore.Snapshot.self, from: $0)
                },
                settings: LANSharedTabsService.importedSettings(from: bundle, over: mine.settings)
            ).aligned(to: mine)
            let importedNames = ImportedNames(
                theirs: imported.devices?.devices ?? [], mine: mine.devices.devices,
                valuesHere: Set(SharedValueStore.shared.snapshot.values.map(\.name)))

            // Now import tab data
            switch mode {
            case .addNewTab:
                var newTab = importedNames.rewritten(importedIDs.rewritten(remoteTab))
                offerMissingSetup(
                    .linkedComputer(name: peer.deviceName ?? ""), incoming: imported, mine: mine,
                    tabs: [newTab], universalGraph: nil)

                // Ensure it has a name
                var baseName = newTab.name.trimmingCharacters(in: .whitespacesAndNewlines)
                if baseName.isEmpty {
                    baseName = manifest.tabName.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if baseName.isEmpty {
                    baseName = "Imported Tab"
                }

                // Make the name unique
                let existingNames = Set(tabs.map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) })
                var candidate = baseName
                var n = 2
                while existingNames.contains(candidate) {
                    candidate = "\(baseName) \(n)"
                    n += 1
                }

                newTab.name = candidate

                // Append and select
                tabs.append(newTab)
                selectedTabIndex = max(tabs.count - 1, 0)
            }

            migrateLegacyTilesToModulesIfNeeded()

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()

            // cleanup
            pendingLANImportManifest = nil

        } catch {
            lanImportErrorMessage = "\(error)"
            pendingLANImportManifest = nil
        }
    }
    @MainActor
    private func openLANMirror(_ manifest: LANSharedTabManifest) async {
        do {
            // Resolve peer using only known peers from lanService.peers, with a series of fallbacks.
            let peer: LANSharedTabsService.Peer? = {
                // Primary path: owner map
                if let p = lanService.peerForShareId(manifest.shareId) {
                    return p
                }

                // Fallback: match by device name from currently known peers
                let targetName = manifest.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !targetName.isEmpty {
                    if let exact = lanService.peers.first(where: {
                        ($0.deviceName ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == targetName
                    }) {
                        return exact
                    }

                    if let contains = lanService.peers.first(where: {
                        ($0.deviceName ?? "").localizedCaseInsensitiveContains(targetName)
                    }) {
                        return contains
                    }
                }

                // Last resort: most recently seen peer
                return lanService.peers.sorted(by: { $0.lastSeen > $1.lastSeen }).first
            }()

            guard let peer else {
                print("❌ LAN mirror: no peer found for shareId \(manifest.shareId) (no matching peers available)")
                return
            }

            let data = try await lanService.fetchSharedTabRender(shareId: manifest.shareId, from: peer, attemptPairingIfNeeded: true)
            let image = decodeLANRenderImage(from: data)

            selectedLANShareId = manifest.shareId
            selectedLANDeviceName = manifest.deviceName
            selectedLANPeerEndpointKey = peer.endpointKey
            lanRenderImage = image

            #if DEBUG
            print("✅ LAN render applied: device=\(manifest.deviceName) tab=\(manifest.tabName) shareId=\(manifest.shareId)")
            #endif

            isInspectorVisible = false
            editingTileID = nil

        } catch {
            print("❌ LAN mirror open failed: \(error)")

            if let nsError = error as NSError?, nsError.domain == "Relay.LAN", nsError.code == 404 {
                // No render yet; keep selection and let the refresh loop retry.
                return
            }

            // If the open failed (common: 401 unauthorized because this device isn't paired),
            // don't leave the user stuck on a black mirror selection.
            await MainActor.run {
                if selectedLANShareId == manifest.shareId {
                    selectedLANShareId = nil
                    selectedLANDeviceName = nil
                    selectedLANPeerEndpointKey = nil

                    // Clear any cached render so the UI doesn't keep showing stale content.
                    lanRenderImage = nil

                    // `lanMirrorTab` is non-optional in this build. Reset it to an empty tab
                    // so the UI doesn't keep rendering stale mirrored content.
                    lanMirrorTab = DashboardTab(name: "", tiles: [])

                    lanMirrorReferenceCanvasSize = nil
                    lanMirrorScale = 1.0
                }
            }
        }
    }
        // MARK: - Inspector Helper

        
@ViewBuilder
private func inspectorView(for tileBinding: Binding<DashboardTileModel>) -> some View {
    // Avoid out-of-bounds crashes if tabs are mutated (reorder/delete/import) during a render pass.
    if let tabBinding = selectedTabBindingSafe {
        let tileValue = tileBinding.wrappedValue
        DashboardInspectorPanelView(
            inspectorPanelWidth: inspectorPanelWidth,
            tabs: $tabs,
            sharedRosters: $sharedRosters,
            selectedTabIndex: $selectedTabIndex,
            selectedTileIDs: $selectedTileIDs,
            editingTileID: $editingTileID,
            isInspectorVisible: $isInspectorVisible,
            pendingModuleCatalogTileID: $pendingModuleCatalogTileID,
            pendingFirstModuleSelectTileID: $pendingFirstModuleSelectTileID,
            pendingModuleSelectID: $pendingModuleSelectID,
            clearEditFocusOffsetsX: {
            },
            pushUndoSnapshot: { actionName in
                pushUndoSnapshot(actionName)
            },
            markUnsavedAndScheduleSave: {
                saveState.hasUnsavedChanges = true
                scheduleTabsSaveDebounced()
            },
            tileBinding: tileBinding,
            tabBinding: tabBinding,
            onOpenPCOTabSettings: {
                showingPCOConfigForTab = true
            },
            tileHeightPoints: effectiveSize(for: tileValue).height,
            defaultTileSize: defaultTileSize,
            defaultTileStyle: defaultTileStyle
        )
        .id(tileValue.id)
    }
}
        
        // MARK: - Undo / Redo

        /// Call before a canvas edit to record it as one undo step (see `DashboardCanvasUndoBridge`).
        private func pushUndoSnapshot(_ actionName: String = "Edit Dashboard") {
            undoBridge.registerUndo(actionName: actionName, undoManager: systemUndoManager)
        }

        /// Every rename (inspector, Rename Tile…, the Overview) comes here:
        /// one "Rename Tile" undo step, and nothing at all when the name didn't change.
        private func renameTile(_ tileID: UUID, inTab tabID: UUID, to name: String) {
            guard let renamed = DashboardTabIdentityMutation.renamedTile(tileID, tabID: tabID, to: name, in: tabs) else { return }
            pushUndoSnapshot("Rename Tile")
            DashboardTabIdentityMutation.replaceTile(renamed, tabID: tabID, tileID: tileID, in: &tabs)
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Rename Tile…: opens the inspector on the tile (the one selected tile when nil)
        /// and puts the cursor in its name field.
        private func beginRenameTile(_ tileID: UUID?) {
            guard !isLiveMode, layoutMode != .graph, !isSelectedTabViewOnly else { return }
            guard let id = tileID ?? (selectedTileIDs.count == 1 ? selectedTileIDs.first : nil),
                  tabs.indices.contains(selectedTabIndex),
                  tabs[selectedTabIndex].tiles.contains(where: { $0.id == id }) else { return }
            canvasActions.editRequested(tileID: id, selectFirstModule: false)
            // The inspector may still be appearing; give it a moment to build its field.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                NotificationCenter.default.post(name: .focusTileNameFieldRequested, object: id)
            }
        }

        private func undo() { systemUndoManager?.undo() }
        private func redo() { systemUndoManager?.redo() }
        /// Binding for the tile currently being edited in the inspector sidebar.
        private func bindingForEditingTile() -> Binding<DashboardTileModel>? {
            guard let id = editingTileID,
                  let tabBinding = selectedTabBindingSafe,
                  let idx = tabBinding.wrappedValue.tiles.firstIndex(where: { $0.id == id }) else {
                return nil
            }

            let fallbackTile = tabBinding.wrappedValue.tiles[idx]

            // Create an explicit binding to the array element to avoid out-of-bounds crashes
            // during transient tab mutations.
            return Binding<DashboardTileModel>(
                get: {
                    tabBinding.wrappedValue.tiles.first(where: { $0.id == id }) ?? fallbackTile
                },
                set: { newValue in
                    guard let currentIndex = tabBinding.wrappedValue.tiles.firstIndex(where: { $0.id == id }) else { return }
                    tabBinding.wrappedValue.tiles[currentIndex] = newValue
                }
            )
        }
        
        /// Current selection rectangle in viewport coordinates (screen space) while dragging.
        private var selectionRectViewport: CGRect? {
            guard let start = selectionStartPoint,
                  let current = selectionCurrentPoint else {
                return nil
            }
            
            let minX = min(start.x, current.x)
            let maxX = max(start.x, current.x)
            let minY = min(start.y, current.y)
            let maxY = max(start.y, current.y)
            
            return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        }
        
        /// Current selection rectangle in canvas coordinates, accounting for pan/zoom.
        private var selectionRectCanvas: CGRect? {
            guard let viewportRect = selectionRectViewport else { return nil }
            let zoom = max(0.0001, canvasViewportZoom)
            
            let origin = CGPoint(
                x: (viewportRect.origin.x - canvasViewportPan.width) / zoom,
                y: (viewportRect.origin.y - canvasViewportPan.height) / zoom
            )
            let size = CGSize(
                width: viewportRect.size.width / zoom,
                height: viewportRect.size.height / zoom
            )
            
            return CGRect(origin: origin, size: size)
        }
        
        /// Computes the effective size for a tile, matching DashboardTileContainer.
        /// The tile container draws with `DashboardTileMetrics`; a separate copy here
        /// drifted (it left out per-module height floors), so hit-testing, selection
        /// and the size badge disagreed with the drawn tile.
        private func effectiveSize(for tile: DashboardTileModel) -> CGSize {
            DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
        }
        
        /// Returns a short human-readable summary of what a tile contains, used by
        /// the left-side tile overview.
        private func tileSummary(for tile: DashboardTileModel, in tab: DashboardTab) -> String {
            if let modules = tile.modules, !modules.isEmpty {
                let sorted = modules.sorted { $0.order < $1.order }
                let parts: [String] = sorted.prefix(3).map { module in
                    switch module.kind {
                    case .person(let model):
                        let name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        return name.isEmpty ? "Person" : "Person: \(name)"
                    case .pcoRundown:
                        return "PCO Rundown"
                    case .pcoTeamAssignments:
                        return "PCO Team Assignments"
                    case .rosterTeamAssignments:
                        return "Roster Team Assignments"
                    case .shureWireless:
                        return "Shure Wireless"
                    case .shureOverview:
                        return "Shure Overview"
                    case .sennheiserWireless:
                        return "Sennheiser Wireless"
                    case .youtubeStreamMonitor:
                        return "YouTube Stream Monitor"
                    case .image:
                        return "Image"
                    case .webpage:
                        return "Webpage"
                    case .time:
                        return "Time"
                    case .timecode:
                        return "Timecode"
                    case .dawTransport:
                        return "DAW Transport"
                    case .rosterPicker:
                        return "Picker"
                    case .text:
                        return "Text"
                    case .document:
                        return "Document"
                    case .ndi:
                        return "NDI Feed"
                    case .separator:
                        return "Separator"
                    case .proPresenter:
                        return "ProPresenter"
                    case .resolume:
                        return "Resolume"
                    case .dbReader:
                        return "SPL Meter"
                    case .liveTranscription:
                        return "Live Transcription"
                    case .button:
                        return "Button"
                    case .rta:
                        return "RTA"
                    case .spectrograph:
                        return "Spectrograph"
                    case .consoleMeters:
                        return "Console Meters"
                    case .klangCue:
                        return "KLANG Cue"
                    case .musicPlayer:
                        return "Music Player"
                    case .pcoLive:
                        return "Planning Center LIVE"
                    case .unsupported:
                        return "Unsupported module"
                    }
                }
                return parts.joined(separator: ", ")
            } else {
                switch tile.kind {
                case .empty:
                    return "Empty Tile"
                case .person(let model):
                    let name = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    return name.isEmpty ? "Person Tile" : "Person: \(name)"
                case .pcoPlaceholder:
                    return "PCO Placeholder"
                case .time:
                    return "Time Tile"
                    
                }
            }
        }
        
        /// Updates `selectedTileIDs` based on which tiles intersect the given selection rect.
        private func updateSelection(with rect: CGRect) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            
            selectedTileIDs = TileFoldLayout.tileIDs(
                touching: rect,
                in: tabs[selectedTabIndex].tiles,
                openTileIDs: tileFoldState.openTileIDs,
                size: effectiveSize(for:)
            )
            selectionSource = .canvas
            groupSelectionColor = nil

            if isInspectorVisible {
                if selectedTileIDs.isEmpty {
                    // No tiles selected: close inspector
                    editingTileID = nil
                    isInspectorVisible = false
                } else if let first = selectedTileIDs.first {
                    // One or more tiles selected: retarget inspector to the first selected tile
                    editingTileID = first
                }
            }
        }
        private func moveSelectedTiles(anchorID: UUID, translation: CGSize) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            // Only perform a group move if the anchor tile is part of the selection
            // and there is more than one tile selected.
            guard selectedTileIDs.contains(anchorID), selectedTileIDs.count > 1 else { return }

            guard abs(translation.width) > 0.001 || abs(translation.height) > 0.001 else { return }

            var didMove = false

            // Called once at gesture end with the final translation to apply the
            // group move to all other selected tiles. Per-frame visual following
            // during the drag is handled separately via DashboardTileInteractionSession.
            for index in tabs[selectedTabIndex].tiles.indices {
                if selectedTileIDs.contains(tabs[selectedTabIndex].tiles[index].id),
                   tabs[selectedTabIndex].tiles[index].id != anchorID {
                    tabs[selectedTabIndex].tiles[index].offset.width += translation.width
                    tabs[selectedTabIndex].tiles[index].offset.height += translation.height
                    didMove = true
                }
            }

            if didMove {
                saveState.hasUnsavedChanges = true
            }
        }

        /// Applies a canvas-fraction region to a single tile: resizes and repositions
        /// it to exactly fill that region. Single-tile only — ambiguous for a group.
        private func applyFractionRegion(_ region: CanvasFractionRegion, toTileID tileID: UUID) {
            guard tabs.indices.contains(selectedTabIndex),
                  let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == tileID }),
                  canvasSize.width > 0, canvasSize.height > 0
            else { return }

            pushUndoSnapshot("Resize Tile")

            let rect = region.rect(in: canvasSize)
            tabs[selectedTabIndex].tiles[idx].offset = CGSize(width: rect.origin.x, height: rect.origin.y)
            tabs[selectedTabIndex].tiles[idx].size = CGSize(width: rect.width, height: rect.height)

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Commits an option-drag-to-snap. A single dragged tile behaves
        /// exactly like `applyFractionRegion` (the Size button); a 2+ tile
        /// selection whose anchor was dragged instead fills the target
        /// region's rect with every selected tile, the new-tile gap apart --
        /// Fill, scoped to `region.rect(in: canvasSize)` instead of the
        /// selection's own box. Reuses the "Resize Tile" and "Fill Tiles"
        /// undo titles, since both paths are the same operation as their
        /// button-triggered counterparts, just reached via a drag.
        private func applySnapRegion(_ region: CanvasFractionRegion, anchorID: UUID) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            let distributable = TileDistribution.distributableTiles(
                in: tabs[selectedTabIndex].tiles,
                selectedTileIDs: selectedTileIDs,
                size: { effectiveSize(for: $0) }
            )
            guard TileDistribution.isMultiTileSelection(anchorID: anchorID, distributable: distributable) else {
                applyFractionRegion(region, toTileID: anchorID)
                return
            }
            guard canvasSize.width > 0, canvasSize.height > 0 else { return }

            guard let newFrames = TileDistribution.distribute(
                tiles: distributable,
                into: region.rect(in: canvasSize),
                gap: DashboardTilePlacement.gap
            ) else {
                return
            }

            pushUndoSnapshot("Fill Tiles")

            for idx in tabs[selectedTabIndex].tiles.indices {
                if let newFrame = newFrames[tabs[selectedTabIndex].tiles[idx].id] {
                    tabs[selectedTabIndex].tiles[idx].offset = CGSize(width: newFrame.origin.x, height: newFrame.origin.y)
                    tabs[selectedTabIndex].tiles[idx].size = CGSize(width: newFrame.width, height: newFrame.height)
                }
            }

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Distribute: spaces the selected tiles evenly along `axis`, keeping their
        /// sizes, the same as Distribute in Automation View. The first and last tiles
        /// stay put; tiles closer than the new-tile gap are pushed apart to it.
        private func distributeSelectedTiles(axis: DistributeAxis) {
            guard tabs.indices.contains(selectedTabIndex), selectedTileIDs.count >= 2 else { return }

            let distributable = TileDistribution.distributableTiles(
                in: tabs[selectedTabIndex].tiles,
                selectedTileIDs: selectedTileIDs,
                size: { effectiveSize(for: $0) }
            )
            applyArrangedFrames(TileDistribution.spaced(tiles: distributable, axis: axis), resize: false, undoTitle: "Distribute Tiles")
        }

        /// Fill: resizes the selected tiles into a grid of equal panes that fills the
        /// box they already cover, the new-tile gap apart, in reading order. Tiles
        /// outside the selection aren't covered. No-ops below 2 tiles, or when the box
        /// is too small to give every tile the minimum size.
        private func fillSelectedTiles(axis: DistributeAxis) {
            guard tabs.indices.contains(selectedTabIndex), selectedTileIDs.count >= 2 else { return }

            let distributable = TileDistribution.distributableTiles(
                in: tabs[selectedTabIndex].tiles,
                selectedTileIDs: selectedTileIDs,
                size: { effectiveSize(for: $0) }
            )
            applyArrangedFrames(TileDistribution.fill(tiles: distributable, axis: axis), resize: true, undoTitle: "Fill Tiles")
        }

        /// Moves tiles to `newFrames` (canvas points) as one undo step, and with `resize`
        /// sizes them too. Distribute only moves, so a tile that sizes itself still does.
        private func applyArrangedFrames(_ newFrames: [UUID: CGRect], resize: Bool, undoTitle: String) {
            guard tabs.indices.contains(selectedTabIndex), !newFrames.isEmpty else { return }

            pushUndoSnapshot(undoTitle)

            for idx in tabs[selectedTabIndex].tiles.indices {
                if let newFrame = newFrames[tabs[selectedTabIndex].tiles[idx].id] {
                    tabs[selectedTabIndex].tiles[idx].offset = CGSize(width: newFrame.origin.x, height: newFrame.origin.y)
                    if resize {
                        tabs[selectedTabIndex].tiles[idx].size = CGSize(width: newFrame.width, height: newFrame.height)
                    }
                }
            }

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        #if os(macOS)
        /// Nudge selected tiles by a translation in canvas coordinates.
        /// Returns true if at least one tile moved.
        private func nudgeSelectedTiles(translation: CGSize, onFirstMove: () -> Void) -> Bool {
            guard !selectedTileIDs.isEmpty else { return false }
            guard tabs.indices.contains(selectedTabIndex) else { return false }

            var didMove = false
            var didInvokeFirstMove = false
            let selected = selectedTileIDs

            for tileID in selected {
                guard let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == tileID }) else { continue }

                var tile = tabs[selectedTabIndex].tiles[idx]
                let size = effectiveTileSize(for: tile)

                let newX = tile.offset.width + translation.width
                let newY = tile.offset.height + translation.height

                // Allow nudged tiles to move outside the canvas bounds.

                // Optional overlap blocking.
                if !allowTileOverlap {
                    let proposed = TileFoldLayout.overlapRect(tile: tile, size: size, offset: CGSize(width: newX, height: newY))

                    var overlaps = false
                    for other in tabs[selectedTabIndex].tiles {
                        if other.id == tileID { continue }
                        if selected.contains(other.id) { continue }

                        let otherRect = TileFoldLayout.overlapRect(
                            tile: other, size: effectiveTileSize(for: other), offset: other.offset
                        )
                        if proposed.intersects(otherRect) {
                            overlaps = true
                            break
                        }
                    }
                    if overlaps { continue }
                }

                if abs(newX - tile.offset.width) > 0.0001 || abs(newY - tile.offset.height) > 0.0001 {
                    if !didInvokeFirstMove {
                        didInvokeFirstMove = true
                        onFirstMove()
                    }
                    tile.offset.width = newX
                    tile.offset.height = newY
                    tabs[selectedTabIndex].tiles[idx] = tile
                    didMove = true
                }
            }

            return didMove
        }
        #endif
        
        /// Duplicates all currently selected tiles on the active tab, offsetting the
        /// copies slightly so they are visible, and updates the selection to the new copies.
        private func duplicatedModule(from module: DashboardModuleModel) -> DashboardModuleModel {
            module.duplicated()
        }

        private func duplicatedTile(
            from tile: DashboardTileModel,
            id: UUID = UUID(),
            offset: CGSize? = nil
        ) -> DashboardTileModel {
            let newModules = tile.modules?.map(duplicatedModule)

            return tile.duplicated(id: id, modules: newModules, offset: offset ?? tile.offset)
        }

        private func duplicateSelectedTiles(ids: Set<UUID>? = nil) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            let originalIDs = ids ?? selectedTileIDs
            guard !originalIDs.isEmpty else { return }
            
            // Capture state before duplicating tiles
            pushUndoSnapshot(originalIDs.count == 1 ? "Duplicate Tile" : "Duplicate Tiles")
            
            var tiles = tabs[selectedTabIndex].tiles
            
            // We'll collect the IDs of the new copies to select them afterward.
            var newSelection: Set<UUID> = []
            var copies: [(original: UUID, copy: UUID)] = []
            
            // Copies go in the nearest free spot beside the originals (as a group, so their
            // arrangement holds); a slight offset when the canvas has no room for that.
            func rect(for tile: DashboardTileModel) -> CGRect {
                let size = DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
                return CGRect(x: tile.offset.width, y: tile.offset.height, width: size.width, height: size.height)
            }
            let offsetDelta = DashboardTilePlacement.freeGroupDelta(
                for: tiles.filter { originalIDs.contains($0.id) }.map(rect(for:)),
                existingRects: tiles.filter { !$0.isHidden }.map(rect(for:)),
                canvasSize: canvasSize
            ) ?? CGSize(width: 30, height: 30)
            
            // Preserve original order by iterating over the existing indices.
            for tile in tiles where originalIDs.contains(tile.id) {
                
                // Offset new tile position
                let newOffset = CGSize(
                    width: tile.offset.width + offsetDelta.width,
                    height: tile.offset.height + offsetDelta.height
                )
                
                // Build new tile with a fresh ID
                let newTile = duplicatedTile(from: tile, offset: newOffset)
                
                newSelection.insert(newTile.id)
                copies.append((tile.id, newTile.id))
                tiles.append(newTile)
            }
            
            tabs[selectedTabIndex].tiles = tiles
            selectedTileIDs = newSelection
            followSelectionInInspector(
                ordered: copies.map(\.copy),
                copyOf: Dictionary(copies, uniquingKeysWith: { first, _ in first })
            )
            
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }
        
        /// Deletes the provided tile IDs from the active tab and updates selection accordingly.
        private func deleteTiles(with ids: Set<UUID>) {
            guard tabs.indices.contains(selectedTabIndex), !isSelectedTabViewOnly else { return }
            guard !ids.isEmpty else { return }

            // Capture state before deleting tiles
            pushUndoSnapshot("Delete Tiles")

            tabs[selectedTabIndex].tiles.removeAll { tile in
                ids.contains(tile.id)
            }

            if !tabs[selectedTabIndex].tileGroups.isEmpty {
                var groups = tabs[selectedTabIndex].tileGroups
                for idx in groups.indices {
                    groups[idx].tileIds.removeAll { ids.contains($0) }
                }
                groups.removeAll { $0.tileIds.isEmpty }
                tabs[selectedTabIndex].tileGroups = groups
            }

            mutateEffectiveGraph(forTabAt: selectedTabIndex) { graph in
                graph.tileLayouts = graph.tileLayouts.filter { !ids.contains($0.key) }

                let removedIdStrings = Set(ids.map { $0.uuidString })
                graph.peopleTeamFiltersByNodeId = graph.peopleTeamFiltersByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.customPeopleByNodeId = graph.customPeopleByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.oscReceiveConfigByNodeId = graph.oscReceiveConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.dawTransportTriggerConfigByNodeId = graph.dawTransportTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.midiReceiveConfigByNodeId = graph.midiReceiveConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.timeTriggerConfigByNodeId = graph.timeTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.dbThresholdConfigByNodeId = graph.dbThresholdConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.shureTriggerConfigByNodeId = graph.shureTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.sennheiserTriggerConfigByNodeId = graph.sennheiserTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.wordTriggerConfigByNodeId = graph.wordTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.pcoItemChangedConfigByNodeId   = graph.pcoItemChangedConfigByNodeId.filter   { !removedIdStrings.contains($0.key) }
                graph.appStateTriggerConfigByNodeId  = graph.appStateTriggerConfigByNodeId.filter  { !removedIdStrings.contains($0.key) }
                graph.valueTriggerConfigByNodeId = graph.valueTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.timecodeTriggerConfigByNodeId = graph.timecodeTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.httpRequestActionConfigByNodeId = graph.httpRequestActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.setVariableActionConfigByNodeId = graph.setVariableActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.toggleNodeConfigByNodeId       = graph.toggleNodeConfigByNodeId.filter       { !removedIdStrings.contains($0.key) }
                graph.counterNodeConfigByNodeId      = graph.counterNodeConfigByNodeId.filter      { !removedIdStrings.contains($0.key) }
                graph.sequenceNodeConfigByNodeId     = graph.sequenceNodeConfigByNodeId.filter     { !removedIdStrings.contains($0.key) }
                graph.latchNodeConfigByNodeId        = graph.latchNodeConfigByNodeId.filter        { !removedIdStrings.contains($0.key) }
                graph.currentTimeSourceConfigByNodeId = graph.currentTimeSourceConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.sendAllConsolesActionConfigByNodeId = graph.sendAllConsolesActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.oscSendActionConfigByNodeId = graph.oscSendActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.notifyActionConfigByNodeId = graph.notifyActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.midiSendActionConfigByNodeId = graph.midiSendActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.klangActionConfigByNodeId = graph.klangActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.musicActionConfigByNodeId = graph.musicActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.companionActionConfigByNodeId = graph.companionActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.musicTriggerConfigByNodeId = graph.musicTriggerConfigByNodeId.filter { !removedIdStrings.contains($0.key) }
                graph.repeaterActionConfigByNodeId = graph.repeaterActionConfigByNodeId.filter { !removedIdStrings.contains($0.key) }

                let portIdsToRemove = Set(graph.nodeIdByPortId.filter { ids.contains($0.value) }.map { $0.key })
                graph.nodeIdByPortId = graph.nodeIdByPortId.filter { !ids.contains($0.value) }

                graph.links.removeAll { link in
                    if ids.contains(link.fromTileId) { return true }
                    if ids.contains(link.toTileId) { return true }
                    if portIdsToRemove.contains(link.fromPortId) { return true }
                    if portIdsToRemove.contains(link.toPortId) { return true }
                    return false
                }
            }

            // Remove only the deleted IDs from the current selection
            selectedTileIDs.subtract(ids)

            if let editing = editingTileID, ids.contains(editing) {
                editingTileID = nil
                isInspectorVisible = false
            }
            if selectedTileIDs.isEmpty {
                selectionSource = .canvas
                groupSelectionColor = nil
            }

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Deletes all currently selected tiles on the active tab and clears selection.
        private func deleteSelectedTiles() {
            let ids = selectedTileIDs
            deleteTiles(with: ids)
        }

        private func currentTabHasHiddenTiles() -> Bool {
            guard tabs.indices.contains(selectedTabIndex) else { return false }
            return tabs[selectedTabIndex].tiles.contains { $0.isHidden }
        }

        private func updateHiddenTilesFlag() {
            // Compute on main thread (reads SwiftUI state), then write UserDefaults on a
            // background queue to avoid the synchronous KVO notification chain
            // (-[NSObservableDefaults _notifyObserversOfChangeFromValuesForKeys:toValuesForKeys:])
            // that fires on the caller's thread and causes 500–1200 ms main-thread hangs.
            let hasHidden = currentTabHasHiddenTiles()
            DispatchQueue.global(qos: .utility).async {
                UserDefaults.standard.setIfChanged(hasHidden, forKey: "dashboard_has_hidden_tiles")
            }
        }

        /// A newly created transcription input goes straight onto the current tab's Live
        /// Transcription module, while the tab is under its enabled-source limit.
        private func addTranscriptionInputToCurrentTab(_ inputID: UUID?) {
            guard tabs.indices.contains(selectedTabIndex), !isSelectedTabViewOnly,
                  let inputID,
                  let input = TranscriptionInputsConfigStore.shared.input(for: inputID),
                  let updated = TranscriptionInputsConfigStore.tab(
                      tabs[selectedTabIndex],
                      addingInput: input,
                      enabledSourceLimit: TranscriptionInputsConfigStore.dashboardEnabledSourceLimit
                  ) else { return }
            tabs[selectedTabIndex] = updated
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        private func unhideAllTilesOnCurrentTab() {
            guard tabs.indices.contains(selectedTabIndex), !isSelectedTabViewOnly else { return }

            var tab = tabs[selectedTabIndex]
            var didChange = false
            for index in tab.tiles.indices {
                if tab.tiles[index].isHidden {
                    tab.tiles[index].isHidden = false
                    didChange = true
                }
            }

            guard didChange else { return }

            tabs[selectedTabIndex] = tab
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
            updateHiddenTilesFlag()
        }

        private func toggleVisibilityForSelectedTiles() {
            toggleVisibility(forTileIDs: selectedTileIDs)
        }

        /// Hides the given tiles if any of them is visible, otherwise shows them all.
        private func toggleVisibility(forTileIDs ids: Set<UUID>) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            guard !ids.isEmpty else { return }

            var tab = tabs[selectedTabIndex]
            let selectedIDs = ids
            let shouldHide = tab.tiles.contains { tile in
                selectedIDs.contains(tile.id) && !tile.isHidden
            }

            var didChange = false
            for index in tab.tiles.indices where selectedIDs.contains(tab.tiles[index].id) {
                if tab.tiles[index].isHidden != shouldHide {
                    tab.tiles[index].isHidden = shouldHide
                    didChange = true
                }
            }

            guard didChange else { return }

            if shouldHide {
                selectedTileIDs.subtract(selectedIDs)
                if let editing = editingTileID, selectedIDs.contains(editing) {
                    editingTileID = nil
                    isInspectorVisible = false
                }
                if selectedTileIDs.isEmpty {
                    selectionSource = .canvas
                    groupSelectionColor = nil
                }
            }

            tabs[selectedTabIndex] = tab
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
            updateHiddenTilesFlag()
        }
        
        // MARK: - Tile Management
        private func seedTileGroupDraft() {
            let baseName = "Group"
            let existing = Set((tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].tileGroups : []).map { $0.name })
            var candidate = baseName
            var idx = 1
            while existing.contains(candidate) {
                idx += 1
                candidate = "\(baseName) \(idx)"
            }
            tileGroupName = candidate
            tileGroupColor = .blue
        }

        private var tileGroupSheetSelectedCount: Int {
            switch tileGroupSheetMode {
            case .create:
                return selectedTileIDs.count
            case .edit:
                return editingTileGroupTileIDs.count
            }
        }

        private var tileGroupAvailableTiles: [DashboardTileModel] {
            guard tabs.indices.contains(selectedTabIndex) else { return [] }
            return tabs[selectedTabIndex].tiles
        }

        private var tileGroupSheetTab: DashboardTab {
            guard tabs.indices.contains(selectedTabIndex) else {
                return DashboardTab(name: "", tiles: [])
            }
            return tabs[selectedTabIndex]
        }

        private func createTileGroup(name: String, color: Color) {
            guard tabs.indices.contains(selectedTabIndex) else { return }

            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { return }

            let validIDs = Set(tabs[selectedTabIndex].tiles.map { $0.id })
            let selectedIDs = selectedTileIDs.intersection(validIDs)
            guard !selectedIDs.isEmpty else { return }

            pushUndoSnapshot("Create Tile Group")

            var groups = tabs[selectedTabIndex].tileGroups
            for idx in groups.indices {
                groups[idx].tileIds.removeAll { selectedIDs.contains($0) }
            }
            groups.removeAll { $0.tileIds.isEmpty }

            let newGroup = DashboardTileGroup(
                name: trimmedName,
                color: CodableColor(color),
                tileIds: Array(selectedIDs)
            )
            groups.append(newGroup)
            tabs[selectedTabIndex].tileGroups = groups

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        private func beginEditTileGroup(_ group: DashboardTileGroup) {
            tileGroupSheetMode = .edit
            editingTileGroupID = group.id
            tileGroupName = group.name
            tileGroupColor = group.color.swiftUIColor

            if tabs.indices.contains(selectedTabIndex) {
                let validIDs = Set(tabs[selectedTabIndex].tiles.map { $0.id })
                editingTileGroupTileIDs = Set(group.tileIds).intersection(validIDs)
            } else {
                editingTileGroupTileIDs.removeAll()
            }

            showingTileGroupSheet = true
        }

        private func updateTileGroup(id: UUID, name: String, color: Color, tileIDs: Set<UUID>) {
            guard tabs.indices.contains(selectedTabIndex) else { return }

            let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else { return }
            guard let idx = tabs[selectedTabIndex].tileGroups.firstIndex(where: { $0.id == id }) else { return }

            let validIDs = Set(tabs[selectedTabIndex].tiles.map { $0.id })
            let filteredIDs = tileIDs.intersection(validIDs)
            guard !filteredIDs.isEmpty else { return }

            pushUndoSnapshot("Edit Tile Group")

            tabs[selectedTabIndex].tileGroups[idx].name = trimmedName
            tabs[selectedTabIndex].tileGroups[idx].color = CodableColor(color)
            tabs[selectedTabIndex].tileGroups[idx].tileIds = Array(filteredIDs)

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        private func deleteTileGroup(id: UUID) {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            guard let idx = tabs[selectedTabIndex].tileGroups.firstIndex(where: { $0.id == id }) else { return }

            pushUndoSnapshot("Delete Tile Group")

            tabs[selectedTabIndex].tileGroups.remove(at: idx)

            if editingTileGroupID == id {
                editingTileGroupID = nil
            }

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        private func centerInitialTileIfNeeded() {
            guard needsInitialTileCentering else { return }
            needsInitialTileCentering = false

            guard tabs.count == 1, tabs[0].tiles.count == 1 else { return }
            guard tabs[0].tiles[0].offset == .zero else { return }

            let canvas = canvasSize
            let tileSize = defaultTileSize
            let centeredOffset = CGSize(
                width: (canvas.width - tileSize.width) * 0.5,
                height: (canvas.height - tileSize.height) * 0.5
            )
            let clampedOffset = CGSize(
                width: max(0, centeredOffset.width),
                height: max(0, centeredOffset.height)
            )

            tabs[0].tiles[0].offset = clampedOffset
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Adds an empty tile centred on `viewportPoint` (a double-click or right-click on the
        /// canvas), or mid-view without one, moved to the nearest free spot if that's taken.
        private func addEmptyTile(
            atViewportPoint viewportPoint: CGPoint? = nil,
            openModuleCatalog: Bool = false,
            module: DashboardModuleKind? = nil,
            actionName: String = "Add Tile"
        ) {
            guard tabs.indices.contains(selectedTabIndex), !isSelectedTabViewOnly else { return }

            // Capture state before adding a new tile
            pushUndoSnapshot(actionName)

            let canvas = CGSize(
                width: canvasSize.width > 0 ? canvasSize.width : 1200,
                height: canvasSize.height > 0 ? canvasSize.height : 800
            )
            // Each tile with the usual gap around it, so the new one never lands touching a
            // neighbour taller than an empty tile.
            let gap = DashboardTilePlacement.gap
            let existingRects: [CGRect] = tabs[selectedTabIndex].tiles.map { tile in
                CGRect(origin: CGPoint(x: tile.offset.width, y: tile.offset.height), size: effectiveSize(for: tile))
                    .insetBy(dx: -gap, dy: -gap)
            }
            // The inspector opens with the new tile, so leave its side clear too.
            let visibleRect = newTileVisibleCanvasRect(inspectorWillShow: true)
            let center: CGPoint
            if let viewportPoint {
                center = DashboardTilePlacement.canvasPoint(fromViewport: viewportPoint, pan: canvasViewportPan, zoom: canvasViewportZoom)
            } else if let visibleRect {
                center = CGPoint(x: visibleRect.midX, y: visibleRect.midY)
            } else {
                center = CGPoint(x: canvas.width * 0.5, y: canvas.height * 0.5)
            }
            var new = DashboardTileModel(
                name: TileEditorCopy.nextTileName(in: tabs[selectedTabIndex].tiles),
                kind: .empty,
                modules: module.map { [DashboardModuleModel.newModule(kind: $0, order: 0)] },
                offset: .zero,
                showsTitle: false
            )
            defaultTileStyle?.apply(to: &new)

            // Placed at the size it will show at, so a tile added with its module already
            // chosen doesn't spill into the gap left beside its neighbours.
            let foundOffset = DashboardTilePlacement.freeOffset(
                centeredOn: center,
                tileSize: effectiveSize(for: new),
                existingRects: existingRects,
                canvasSize: canvas,
                visibleRect: visibleRect
            )
            new.offset = foundOffset

            tabs[selectedTabIndex].tiles.append(new)
            freshTilePlacement = FreshTilePlacement(tileID: new.id, offset: foundOffset, center: center)
            selectedTileIDs = [new.id]
            editingTileID = new.id
            isInspectorVisible = true
            if openModuleCatalog {
                pendingModuleCatalogTileID = new.id
            }
            focusTileForInspector(tileID: new.id)
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// The part of the canvas a new tile can land in and be seen: the view less the
        /// floating toolbar, the zoom controls and (when it's showing) the inspector.
        private func newTileVisibleCanvasRect(inspectorWillShow: Bool) -> CGRect? {
    #if os(iOS)
            let top: CGFloat = 64
    #else
            let top: CGFloat = 76
    #endif
            let trailing: CGFloat = inspectorWillShow ? inspectorPanelWidth + 24 : 0
            return DashboardTilePlacement.visibleCanvasRect(
                viewportSize: canvasViewportSize,
                insets: (top: top, leading: 0, bottom: 52, trailing: trailing),
                pan: canvasViewportPan,
                zoom: canvasViewportZoom
            )
        }

        /// The size the tile just added (and not moved since) takes up now, or nil. Watched
        /// so a new tile that grows once its first module is picked doesn't spill onto the
        /// tiles around it.
        private var freshTileFootprint: CGSize? {
            guard let fresh = freshTilePlacement,
                  tabs.indices.contains(selectedTabIndex),
                  let tile = tabs[selectedTabIndex].tiles.first(where: { $0.id == fresh.tileID }),
                  tile.offset == fresh.offset
            else { return nil }
            return effectiveSize(for: tile)
        }

        /// A new tile grew (its first module needs more room than an empty tile) into a
        /// neighbour or the gap beside one: move it to the nearest free spot for its new size.
        /// Only for the tile just added, before anyone moves it; a tile the owner placed
        /// stays put.
        private func refitFreshTileIfNeeded() {
            guard let fresh = freshTilePlacement,
                  let size = freshTileFootprint,
                  tabs.indices.contains(selectedTabIndex),
                  let index = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == fresh.tileID })
            else { return }
            // Each neighbour with the usual gap around it, so the tile keeps that gap too.
            let gap = DashboardTilePlacement.gap
            let others: [CGRect] = tabs[selectedTabIndex].tiles.compactMap { tile in
                guard tile.id != fresh.tileID else { return nil }
                return CGRect(origin: CGPoint(x: tile.offset.width, y: tile.offset.height), size: effectiveSize(for: tile))
                    .insetBy(dx: -gap, dy: -gap)
            }
            let current = CGRect(origin: CGPoint(x: fresh.offset.width, y: fresh.offset.height), size: size)
            guard others.contains(where: { $0.intersects(current) }) else { return }

            let canvas = CGSize(
                width: canvasSize.width > 0 ? canvasSize.width : 1200,
                height: canvasSize.height > 0 ? canvasSize.height : 800
            )
            let moved = DashboardTilePlacement.freeOffset(
                centeredOn: fresh.center,
                tileSize: size,
                existingRects: others,
                canvasSize: canvas,
                visibleRect: newTileVisibleCanvasRect(inspectorWillShow: isInspectorVisible)
            )
            guard moved != fresh.offset else { return }
            tabs[selectedTabIndex].tiles[index].offset = moved
            freshTilePlacement?.offset = moved
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        private func addTab() {
            pushUndoSnapshot("Add Tab")
            let newIndex = tabs.count + 1
            let newTab = DashboardTab(
                name: "Tab \(newIndex)",
                tiles: [],
                attachedRosterIDs: sharedRosters.map(\.id)
            )
            tabs.append(newTab)
            withAnimation(DashboardTabSelectionAnimation.standard) {
                selectedTabIndex = tabs.count - 1
            }
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }
        
        private func deleteTab(at index: Int) {
            guard tabs.indices.contains(index) else { return }
            // Don't allow deleting the last remaining tab
            guard tabs.count > 1 else { return }

            let sharedHere = tabs[index].syncIsOwner ? tabs[index].syncGroupID : nil
            // Clear sync join state so the host's tab reappears in discovery after removal.
            if let groupID = tabs[index].syncGroupID {
                lanService.clearGroupJoinState(groupID)
                forgetSyncedContent(groupID)
            }

            pushUndoSnapshot("Delete Tab")
            #if os(macOS)
            ScreensController.shared.markTabDeleted(tabs[index].id)
            #endif

            // Adjust renaming index if needed
            if let currentRenaming = renamingTabIndex {
                if currentRenaming == index {
                    renamingTabIndex = nil
                } else if currentRenaming > index {
                    renamingTabIndex = currentRenaming - 1
                }
            }

            tabs.remove(at: index)
            if let sharedHere {
                updateSyncedTabs()
                Task { await lanService.pushSyncStop(groupID: sharedHere) }
            }
            
            // Fix up selected index if needed
            if selectedTabIndex >= tabs.count {
                selectedTabIndex = max(0, tabs.count - 1)
            }
            
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Promotes the tab at `index` to a Synced Tab: generates a new `syncGroupID` and
        /// initial LWW version. The existing tab-change pipeline (Task 9) then advertises
        /// and pushes it to LAN peers.
        private func makeSyncedTab(at index: Int) {
            guard tabs.indices.contains(index) else { return }
            guard tabs[index].syncGroupID == nil else { return }
            guard tabs[index].lanMirrorShareId == nil else { return }

            pushUndoSnapshot("Share Tab")

            var updatedTab = tabs[index]
            updatedTab.syncGroupID = UUID().uuidString
            updatedTab.syncIsOwner = true
            updatedTab.syncOwnerDeviceID = lanService.localDeviceID
            updatedTab.syncOwnerDeviceName = lanService.localDeviceName
            updatedTab.syncRevision = 1
            updatedTab.syncLastEditedAt = Date().timeIntervalSince1970
            updatedTab.syncLastEditedByDeviceID = lanService.localDeviceID
            updatedTab.syncLastEditedByDeviceName = lanService.localDeviceName
            updatedTab.syncEditStamps = [lanService.localDeviceID: Int(updatedTab.syncLastEditedAt * 1000)]
            tabs[index] = updatedTab

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }

        /// Removes this device's local copy from its sync group. Other devices' copies are
        /// unaffected — this tab becomes a normal local tab with its current content.
        private func stopSyncingTab(at index: Int) {
            guard tabs.indices.contains(index) else { return }
            guard let groupID = tabs[index].syncGroupID else { return }

            pushUndoSnapshot(tabs[index].syncIsOwner ? "Stop Sharing Tab" : "Leave Tab")

            // The host ends the group for everyone. A joined computer only leaves it.
            if tabs[index].syncIsOwner {
                Task {
                    await lanService.pushSyncStop(groupID: groupID)
                }
            }

            tabs[index] = tabs[index].leavingSyncGroup()
            forgetSyncedContent(groupID)
            lanService.clearGroupJoinState(groupID)

            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
            updateSyncedTabs()
        }


        /// Compares this tab with its host's version now, instead of at the next poll. The tab
        /// keeps saying it isn't connected until that has worked.
        private func reconnectSyncedTab(groupID: String) {
            postponedSyncConflicts.remove(groupID)
            Task { @MainActor in
                guard let problem = await compareWithHost(groupID: groupID),
                      let index = joinedTabIndex(groupID: groupID) else { return }
                presentNotification(
                    title: "Still Not Connected",
                    message: problem.message(hostName: tabs[index].syncOwnerDeviceName),
                    durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
                )
            }
        }

        /// Strips syncGroupID from the tab so it becomes a plain local tab; clears orphan state.
        private func keepOrphanedTabAsLocal(groupID: String) {
            guard let index = tabs.firstIndex(where: { $0.syncGroupID == groupID }) else { return }
            tabs[index] = tabs[index].leavingSyncGroup()
            forgetSyncedContent(groupID)
            lanService.clearGroupJoinState(groupID)
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
            updateSyncedTabs()
        }

        /// Removes the orphaned tab entirely; clears orphan state.
        private func autoRemoveOrphanedTab(groupID: String) {
            guard let index = tabs.firstIndex(where: { $0.syncGroupID == groupID }) else { return }
            lanService.clearGroupJoinState(groupID)
            forgetSyncedContent(groupID)
            #if os(macOS)
            ScreensController.shared.markTabDeleted(tabs[index].id)
            #endif
            tabs.remove(at: index)
            if selectedTabIndex >= tabs.count {
                selectedTabIndex = max(0, tabs.count - 1)
            }
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
            updateSyncedTabs()
        }

        /// Joins a discovered synced tab: fetches its current snapshot from the owning peer,
        /// adds it as a new local tab carrying the same `syncGroupID`, and switches to it.
        private func joinSyncedTab(_ manifest: SyncedTabManifest) {

            // If we already hold this group (orphaned), reconnect instead of creating a duplicate.
            if lanService.joinedSyncGroupIDs.contains(manifest.groupID) {
                reconnectSyncedTab(groupID: manifest.groupID)
                return
            }

            Task { @MainActor in
                let result = await lanService.fetchSyncedTab(groupID: manifest.groupID).flatMap { snapshot in
                    (try? JSONDecoder().decode(DashboardTab.self, from: snapshot.exportedTabJSON))
                        .map(Result.success) ?? .failure(.unreadable)
                }
                var newTab: DashboardTab
                switch result {
                case .success(let tab): newTab = tab
                case .failure(let problem):
                    presentNotification(
                        title: "Couldn\u{2019}t Open \u{201C}\(manifest.tabName)\u{201D}",
                        message: problem.message(hostName: manifest.deviceName),
                        durationSeconds: LiveModeInterruptionPolicy.connectionLostBannerDuration
                    )
                    return
                }

                pushUndoSnapshot("Open Shared Tab")

                newTab.id = UUID()
                newTab.lanMirrorShareId = nil
                newTab.syncIsOwner = false
                newTab.syncOwnerDeviceID = manifest.deviceID
                newTab.syncOwnerDeviceName = manifest.deviceName

                if let joinedGroupID = newTab.syncGroupID {
                    lanService.markGroupAsJoined(joinedGroupID, hostDeviceID: manifest.deviceID)
                }
                tabs.append(newTab)
                withAnimation(DashboardTabSelectionAnimation.standard) {
                    selectedTabIndex = tabs.count - 1
                }
                saveState.hasUnsavedChanges = true
                scheduleTabsSaveDebounced()
            }
        }

        private func duplicateTab(at index: Int) {
            guard tabs.indices.contains(index) else { return }
            
            // Capture state before duplicating a tab
            pushUndoSnapshot("Duplicate Tab")
            
            let sourceTab = tabs[index]
            
            // Deep-copy tiles so the duplicated tab does not share tile or module IDs
            var duplicatedTiles: [DashboardTileModel] = []
            var tileIdMap: [UUID: UUID] = [:]
            // Ids inside copied modules that the graph refers to (Button trigger nodes and ports).
            var moduleIdMap: [UUID: UUID] = [:]
            for tile in sourceTab.tiles {
                let newId = UUID()
                let duplicatedTile = duplicatedTile(from: tile, id: newId)
                
                tileIdMap[tile.id] = newId
                for (module, copiedModule) in zip(tile.modules ?? [], duplicatedTile.modules ?? []) {
                    moduleIdMap[module.id] = copiedModule.id
                    moduleIdMap.merge(module.kind.idsCarried(to: copiedModule.kind)) { first, _ in first }
                }
                duplicatedTiles.append(duplicatedTile)
            }
            
            // Generate a unique name for the duplicated tab
            let baseName = sourceTab.name.isEmpty ? "Dashboard" : sourceTab.name
            let existingNames = Set(tabs.map { $0.name })
            
            var candidate = baseName + " Copy"
            var copyIndex = 2
            while existingNames.contains(candidate) {
                candidate = baseName + " Copy \(copyIndex)"
                copyIndex += 1
            }
            
            // Start from the original tab to preserve any extra properties,
            // then override the name and tiles for the duplicate. The copy isn't synced: two
            // tabs in one sync group would overwrite each other.
            var newTab = sourceTab.leavingSyncGroup()
            newTab.id = UUID()
            newTab.name = candidate
            newTab.tiles = duplicatedTiles

            if let graph = newTab.graph {
                newTab.graph = graph.duplicatedForTab(
                    oldTabId: sourceTab.id,
                    newTabId: newTab.id,
                    tileIdMap: tileIdMap,
                    moduleIdMap: moduleIdMap
                )
            }
            // A tab on the shared board has no graph of its own: wire the copy's nodes in the
            // shared graph like the original's, so the copy keeps its automation.
            if newTab.graph == nil, GraphBoardTabs.isOnSharedBoard(sourceTab), let shared = universalGraph,
               let copied = GraphBoardTabs.copyingTabAutomation(
                   from: sourceTab.id,
                   to: newTab.id,
                   tileIdMap: tileIdMap,
                   moduleIdMap: moduleIdMap,
                   in: shared
               ) {
                universalGraph = copied
            }

            if !newTab.tileGroups.isEmpty {
                var remapped: [DashboardTileGroup] = []
                remapped.reserveCapacity(newTab.tileGroups.count)
                for group in newTab.tileGroups {
                    let mappedIds = group.tileIds.compactMap { tileIdMap[$0] }
                    if mappedIds.isEmpty { continue }
                    var updated = group
                    updated.tileIds = mappedIds
                    remapped.append(updated)
                }
                newTab.tileGroups = remapped
            }
            
            // Insert the duplicated tab immediately after the source tab
            tabs.insert(newTab, at: index + 1)
            selectedTabIndex = index + 1
            
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }
        
        // MARK: - Persistence Helpers
    private func applyDeviceFitScaleIfNeeded() {
        guard !didApplyImportDeviceFitScale else { return }
        guard let ref = pendingImportReferenceCanvasSize else { return }
        guard ref.width > 20, ref.height > 20 else { return }
        guard canvasSize.width > 20, canvasSize.height > 20 else { return }

        let sx = canvasSize.width / ref.width
        let sy = canvasSize.height / ref.height
        let scale = min(sx, sy)

        // If the imported reference is basically the same size, mark done and bail.
        if abs(scale - 1.0) < 0.01 {
            didApplyImportDeviceFitScale = true
            pendingImportReferenceCanvasSize = nil
            pendingImportScaleTabIDs = nil
            return
        }

        // ✅ Option B: scale only specific tab IDs (typically just the newly imported LAN tab)
        let scaleOnlyTabIDs = pendingImportScaleTabIDs

        // ✅ 1) SCALE TILES
        for tabIndex in tabs.indices {
            // If we're scoping the scale, skip any tabs not in the set
            if let ids = scaleOnlyTabIDs, !ids.contains(tabs[tabIndex].id) {
                continue
            }

            for tileIndex in tabs[tabIndex].tiles.indices {
                tabs[tabIndex].tiles[tileIndex].offset = CGSize(
                    width: tabs[tabIndex].tiles[tileIndex].offset.width * scale,
                    height: tabs[tabIndex].tiles[tileIndex].offset.height * scale
                )

                if let s = tabs[tabIndex].tiles[tileIndex].size {
                    tabs[tabIndex].tiles[tileIndex].size = CGSize(
                        width: s.width * scale,
                        height: s.height * scale
                    )
                }
            }
        }

        // ✅ 2) SCALE GUIDES
        // Only scale guides when we are scaling "everything" (file-open import).
        // For Option B (new tab only), guides should NOT move.
        if scaleOnlyTabIDs == nil {
            for tabIndex in tabs.indices {
                for i in tabs[tabIndex].guides.indices {
                    tabs[tabIndex].guides[i].position *= scale
                }

                // ✅ 3) CLAMP GUIDES TO NEW CANVAS
                for i in tabs[tabIndex].guides.indices {
                    switch tabs[tabIndex].guides[i].orientation {
                    case .vertical:
                        tabs[tabIndex].guides[i].position = min(
                            max(tabs[tabIndex].guides[i].position, 0),
                            canvasSize.width
                        )
                    case .horizontal:
                        tabs[tabIndex].guides[i].position = min(
                            max(tabs[tabIndex].guides[i].position, 0),
                            canvasSize.height
                        )
                    }
                }
            }
        }

        didApplyImportDeviceFitScale = true
        pendingImportReferenceCanvasSize = nil
        pendingImportScaleTabIDs = nil
    }
    // MARK: - Persistence Helpers

    private func currentDashboardPayload() -> DashboardDocument.Payload {
        applyPendingButtonTriggerReconcile()
        flushTabsDerivedStateUpdate()
        let setup = setupForFile()
        return DashboardDocument.Payload(
            version: 5,
            tabs: tabs,
            rosters: sharedRosters,
            selectedTabIndex: selectedTabIndex,
            externalDevices: setup.devices,
            settings: setup.settings,
            canvasGuides: selectedTabGuides,
            referenceCanvasSize: canvasSize,
            universalGraph: universalGraph,
            defaultTileStyle: defaultTileStyle
        )
    }

    private func persistWorkingDocumentURL(_ url: URL) {
        _ = url
    }

    private func clearPersistedWorkingDocumentURL() {}

    /// Ensures LANSharedTabsService.joinedSyncGroupIDs stays consistent with what `tabs` actually
    /// contains. Idempotent, safe to call on every `tabs` change (document load, import, undo/redo).
    ///
    /// A subscriber tab's "linked" icon is driven purely by the DashboardTab model
    /// (syncGroupID/syncIsOwner) — it renders correctly the instant such a tab enters `tabs`,
    /// regardless of how it got there. But polling, orphan-detection, and reconnect all key off
    /// LANSharedTabsService.joinedSyncGroupIDs, which is a separate piece of state that has to be
    /// explicitly populated. If a subscriber tab's groupID is missing from joinedSyncGroupIDs —
    /// e.g. because the working document loaded asynchronously after the one-shot restore hook
    /// already ran — the tab looks linked but is completely inert: no reconnect attempt is ever
    /// made, and it will never go stale/orphaned either, since the poll loop only evaluates
    /// groupIDs already in joinedSyncGroupIDs.
    private func reconcileJoinedSyncGroupIDs() {
        for tab in tabs where tab.syncGroupID != nil && !tab.syncIsOwner {
            guard let gid = tab.syncGroupID, !lanService.joinedSyncGroupIDs.contains(gid) else { continue }
            lanService.markGroupAsRestoredJoined(gid, hostDeviceID: tab.syncOwnerDeviceID)
        }
    }

    private func applyRestoredDocumentStateIfNeeded() {
        guard !didApplyRestoredDocumentState else { return }
        didApplyRestoredDocumentState = true
        resetLiveModeForDocumentTransition()

        // Note: joinedSyncGroupIDs re-population for subscriber tabs happens in
        // reconcileJoinedSyncGroupIDs() (called from .onChange(of: tabs)) rather than here.
        // The working document actually loads asynchronously via documentController.pendingRequest,
        // which is not guaranteed to have completed by the time this one-shot .onAppear-driven
        // function runs — doing it here raced tabs being replaced by the real document content,
        // silently leaving a subscriber tab showing the "linked" icon with no corresponding
        // LANSharedTabsService join record, so it could never reconnect, orphan, or refresh.

        if let lastSavedURL {
            saveState.currentFileName = lastSavedURL.deletingPathExtension().lastPathComponent
        }

        if let restoredCanvasSizeFromDocument {
            canvasBoundsStore.size = restoredCanvasSizeFromDocument
        }

        // Show banner if a bookmark was stored but the working document didn't restore.
        let bookmarkKey = Self.workingDocumentBookmarkKey
        let hadStoredBookmark = UserDefaults.standard.data(forKey: bookmarkKey) != nil
        if hadStoredBookmark && lastSavedURL == nil {
            showingBookmarkRestoreFailedBanner = true
        }
    }

    private func showAutosaveAnnouncementIfNeeded() {
        // Two sheets can't share the window, and the review needs an answer; this can wait.
        guard !autosaveAnnouncementShown, missingSetup == nil else { return }
        autosaveAnnouncementShown = true
        // Delay lets any dismissing sheet (home screen) finish before we present.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            showingAutosaveAnnouncement = true
        }
    }

    /// Whether this launch is recording Learn Relay clips (DEBUG builds on macOS only).
    private var isTutorialCaptureActive: Bool {
#if os(macOS) && DEBUG
        TutorialCaptureStage.shared.isActive
#else
        false
#endif
    }

#if os(macOS) && DEBUG
    private var captureSelectedTab: DashboardTab? {
        tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex] : nil
    }

    /// Applies a capture director command: see `TutorialCaptureSession`.
    private func handleTutorialCaptureCommand(_ command: TutorialCaptureCommand) {
        let stage = TutorialCaptureStage.shared
        switch command {
        case .loadDemo(let demoTabs, let pan):
            guard let first = demoTabs.first else { return }
            resetDocumentForNewDashboard(tab: first)
            tabs = demoTabs
            selectedTabIndex = 0
            canvasViewportPan = pan
            canvasViewportZoom = 1
        case .reportTileFrames:
            guard let canvas = stage.anchors["root.canvas"], let tab = captureSelectedTab else { return }
            var frames: [UUID: CGRect] = [:]
            for tile in tab.tiles {
                let size = effectiveSize(for: tile)
                frames[tile.id] = CGRect(
                    x: canvas.minX + tile.offset.width * canvasViewportZoom + canvasViewportPan.width,
                    y: canvas.minY + tile.offset.height * canvasViewportZoom + canvasViewportPan.height,
                    width: size.width * canvasViewportZoom,
                    height: size.height * canvasViewportZoom
                )
            }
            stage.tileFrames = frames
        }
    }
#endif

    /// On a person's first dashboard, offer Learn Relay (and the Setup Wizard) in a small card
    /// that leaves the canvas usable, instead of starting a tour they didn't ask for (U24).
    private func showWelcomeHintIfNeeded() {
        guard !learnWelcomeHintSeen, !isTutorialCaptureActive else { return }
        learnWelcomeHintSeen = true
        // Delay lets any dismissing sheet (Home) finish first.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            showLearnHint(.welcome)
        }
    }

    private func showLearnHint(_ hint: LearnRelayHint) {
        guard !showingLearnRelay else { return }
        withAnimation(learnHintAnimation) { learnHint = hint }
    }

    private func dismissLearnHint() {
        guard learnHint != nil else { return }
        withAnimation(reduceMotionForLearnHint ? nil : .easeOut(duration: 0.15)) { learnHint = nil }
    }

    private var learnHintAnimation: Animation? {
        reduceMotionForLearnHint ? .easeOut(duration: 0.2) : .spring(duration: 0.3, bounce: 0)
    }

    private var reduceMotionForLearnHint: Bool {
#if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
#else
        UIAccessibility.isReduceMotionEnabled
#endif
    }

    @ViewBuilder
    private var learnHintOverlay: some View {
        if let hint = learnHint, !isLiveMode, hint != .automation || layoutMode == .graph {
            learnHintCard(hint)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .transition(LearnRelayHintTransition.transition(reduceMotion: reduceMotionForLearnHint))
                .id(hint)
        }
    }

    private func learnHintCard(_ hint: LearnRelayHint) -> LearnRelayHintCard {
        switch hint {
        case .welcome:
            return LearnRelayHintCard(
                systemImage: "graduationcap",
                title: "New to Relay?",
                message: "Short lessons with clips of the app show how tiles, Live mode and automation fit together.",
                primary: .init(title: "Learn Relay") { openLearnRelay(lessonID: nil) },
                secondary: .init(title: "Set Up with Wizard") {
                    dismissLearnHint()
                    NotificationCenter.default.post(name: .relayStartOnboardingWizard, object: nil)
                },
                onDismiss: { dismissLearnHint() }
            )
        case .automation:
            return LearnRelayHintCard(
                systemImage: "point.3.connected.trianglepath.dotted",
                title: "This is Automation",
                message: "Wire triggers to actions so Relay does things for you during a service.",
                primary: .init(title: "Watch the Lesson") { openLearnRelay(lessonID: "automation-basics") },
                secondary: nil,
                onDismiss: { dismissLearnHint() }
            )
        }
    }

    /// Opens the Learn Relay window, on `lessonID` or else where the person left off.
    private func openLearnRelay(lessonID: String?) {
        dismissLearnHint()
        if tutorialController.isPresented { tutorialController.stop() }
        learnInitialLessonID = lessonID
        showingLearnRelay = true
    }

    private func performLearnShowMe(_ pending: PendingLearnShowMe) {
        switch pending.showMe {
        case let .spotlight(anchorID, view, title, message):
            let needsSwitch: Bool
            switch view {
            case .automation:
                needsSwitch = layoutMode != .graph
                if needsSwitch { NotificationCenter.default.post(name: .dashboardAutomationViewRequested, object: nil) }
            case .canvas:
                needsSwitch = layoutMode == .graph
                if needsSwitch { NotificationCenter.default.post(name: .dashboardCanvasViewRequested, object: nil) }
            }
            if isLiveMode && anchorID != "root.liveMode" {
                NotificationCenter.default.post(name: Notification.Name("Relay.ToggleLiveModeRequested"), object: nil)
            }
            // Let the view flip settle so the anchor is measured where it ends up.
            DispatchQueue.main.asyncAfter(deadline: .now() + (needsSwitch ? 0.45 : 0.1)) {
                tutorialController.show(TutorialSpotlight(
                    anchorID: anchorID, title: title, message: message, lessonID: pending.lessonID
                ))
            }
        case .settings(let page):
            switch page {
            case .general: settingsInitialSelection = .general
            case .externalDevices: settingsInitialSelection = .externalDevices
            case .lan: settingsInitialSelection = .lan
            }
            showingSettings = true
        case .variables:
            NotificationCenter.default.post(name: .relayShowSharedValues, object: nil)
        }
    }

    private func cancelPendingDashboardPersistence() {
        pendingTabsSaveWorkItem?.cancel()
        pendingTabsSaveWorkItem = nil
    }

    private func beginReplacingDocumentState() {
        // Finish work for the outgoing document while it's still on the canvas.
        flushTabsDerivedStateUpdate()
        flushPendingThumbnail()
        cancelPendingDashboardPersistence()
        isReplacingDocumentState = true
        suppressUnsavedChangesUntil = Date().addingTimeInterval(0.5)
    }

    private func endReplacingDocumentState() {
        restartJoinedTabsAfterOpening()
        DispatchQueue.main.async {
            self.isReplacingDocumentState = false
        }
    }

    /// Serial queue for document saves and autosaves. On the concurrent global queue two
    /// overlapping writes could finish out of order, leaving the older one on disk while the UI
    /// showed the document as saved.
    private static let documentWriteQueue = DispatchQueue(label: "app.relay.documentWrite", qos: .userInitiated)

    private var shouldAutoSaveWithoutPrompt: Bool {
        fileAutosaveEnabled && lastSavedURL != nil
    }

    private func autosaveWorkingDocumentIfNeeded(
        payload: DashboardDocument.Payload? = nil,
        expectedEditGeneration: Int? = nil
    ) {
        guard
            fileAutosaveEnabled,
            !isDocumentWriteInProgress,
            saveState.hasUnsavedChanges,
            let url = lastSavedURL
        else { return }

        let payloadToWrite = payload ?? currentDashboardPayload()
        let generationToComplete = expectedEditGeneration ?? autosaveEditGeneration

        Self.documentWriteQueue.async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }

            do {
                let data = try JSONEncoder().encode(payloadToWrite)
                try data.write(to: url, options: .atomic)

                DispatchQueue.main.async {
                    self.applyAutosaveCompletion(for: url, expectedEditGeneration: generationToComplete)
                }
            } catch {
                print("[Dashboard] Autosave failed for \(url.path): \(error)")
                DispatchQueue.main.async {
                    self.presentNotification(
                        title: "Autosave Failed",
                        message: "Your changes haven't been saved to disk.",
                        durationSeconds: 7
                    )
                }
            }
        }
    }

    private func applyAutosaveCompletion(for url: URL, expectedEditGeneration: Int) {
        persistWorkingDocumentURL(url)

        guard autosaveEditGeneration == expectedEditGeneration else {
            return
        }

        lastSavedURL = url
        saveState.currentFileURL = url
        saveState.currentFileName = url.deletingPathExtension().lastPathComponent
        saveState.hasAssociatedFile = true
        saveState.hasUnsavedChanges = false
        saveState.lastSavedAt = Date()
        saveState.isSaving = false
        saveThumbnailIfDue(for: url)
    }

    /// Autosave runs half a second after most edits, and rendering the whole canvas on the
    /// main thread each time made every pause in editing hitch. Render at most every
    /// `autosaveThumbnailInterval`; the rest wait for `flushPendingThumbnail()`.
    private func saveThumbnailIfDue(for url: URL, now: Date = Date()) {
        guard now.timeIntervalSince(lastThumbnailRenderedAt) >= Self.autosaveThumbnailInterval else {
            pendingThumbnailURL = url
            return
        }
        saveThumbnail(for: url)
    }

    /// Renders a thumbnail an autosave skipped. Call before the canvas changes documents,
    /// when Home opens (it shows thumbnails) and when the app goes to the background.
    private func flushPendingThumbnail() {
        guard let url = pendingThumbnailURL else { return }
        // Only while this document is still the one on the canvas.
        guard url == lastSavedURL else {
            pendingThumbnailURL = nil
            return
        }
        saveThumbnail(for: url, waitForWrite: true)
    }

    /// `waitForWrite` writes the file before returning, for callers that are about to
    /// show it (Home) or lose the canvas; otherwise the JPEG encode and write run off
    /// the main thread.
    private func saveThumbnail(for url: URL, waitForWrite: Bool = false) {
        pendingThumbnailURL = nil
        guard tabs.indices.contains(selectedTabIndex) else { return }
        let tab = tabs[selectedTabIndex]
        let size = canvasSize
        guard let thumbURL = Self.thumbnailCacheURL(for: url) else { return }
        lastThumbnailRenderedAt = Date()
        guard let image = renderTabCGImage(tab: tab, canvasSize: size, scale: 0.2) else { return }
        let write = {
            if let data = Self.jpegData(from: image, compressionQuality: 0.7) {
                try? data.write(to: thumbURL)
            }
        }
        if waitForWrite {
            write()
        } else {
            DispatchQueue.global(qos: .utility).async(execute: write)
        }
    }

    /// Returns the cache URL for a document's thumbnail, stored in ~/Library/Caches/Relay/thumbnails/.
    /// Keyed by SHA256 of the document path so thumbnails never appear next to user files.
    static func thumbnailCacheURL(for documentURL: URL) -> URL? {
        guard let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let thumbDir = cachesDir.appendingPathComponent("Relay/thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: Data(documentURL.path.utf8))
        let hashString = hash.compactMap { String(format: "%02x", $0) }.joined()
        return thumbDir.appendingPathComponent("\(hashString).jpg")
    }

    private func handleDocumentControllerRequest(_ request: DashboardDocumentController.Request) {
        defer { documentController.consumeRequest(request) }

        switch request.action {
        case .save:
            saveCurrentDocument()
        case .saveAs:
            saveCurrentDocumentAs()
        case .openPicker:
            requestOpenDocumentPicker()
        case .newDashboard:
            requestNewDashboard()
        case .quitApplication:
            requestQuitApplication()
        case .openSpecific(let url):
            requestOpenSpecificDocument(url)
        }
    }

    private func requestOpenDocumentPicker() {
        if saveState.hasUnsavedChanges && !isDefaultBlankDocument {
            pendingDocumentContinuation = .openPicker
            showingOpenUnsavedAlert = true
        } else {
            isImportingDashboard = true
        }
    }

    private func requestOpenSpecificDocument(_ url: URL) {
        if saveState.hasUnsavedChanges && !isDefaultBlankDocument {
            pendingDocumentContinuation = .openSpecific(url)
            showingOpenUnsavedAlert = true
        } else {
            importDashboard(from: url)
        }
    }

    /// True when the document is still the auto-generated blank state —
    /// one tab with no user-added tiles (or an empty canvas with no associated file).
    /// In this state, opening a file should never prompt to save.
    /// The default "Tab 1" the app creates on fresh launch, untouched: one tab of empty
    /// tiles and no automation nodes.
    private var isDefaultBlankDocument: Bool {
        DashboardBlankDocument.isBlank(
            hasAssociatedFile: saveState.hasAssociatedFile,
            tabs: tabs,
            universalGraph: universalGraph
        )
    }

    private func requestNewDashboard() {
        if saveState.hasUnsavedChanges {
            pendingDocumentContinuation = .newDashboard
            isShowingNewDashboardAlert = true
        } else {
            presentCanvasSizePrompt(.newDashboard)
        }
    }

    /// True if any modal sheet is currently on screen that would prevent a SwiftUI
    /// `.alert()` from being displayed (macOS cannot stack an alert on top of an
    /// active sheet). Must be dismissed before showing the Quit/Close-Window
    /// save-changes prompt.
    private var hasBlockingModalPresented: Bool {
        showingPCOConfigForTab ||
        showingRosters || showingSharedValues || showingSettings || showingKeyboardShortcuts ||
        showExternalDevicesSettingsSheet || isShowingNewDashboardSizePrompt ||
        showingTileGroupSheet || showingAutosaveAnnouncement || missingSetup != nil ||
        DashboardHomeScreenState.shared.isPresented ||
        DashboardHomeScreenState.shared.isLaunchSheetPresented
    }

    private func dismissBlockingModalsForTermination() {
        showingPCOConfigForTab = false
        showingRosters = false
        showingSharedValues = false
        showingSettings = false
        showingKeyboardShortcuts = false
        showExternalDevicesSettingsSheet = false
        isShowingNewDashboardSizePrompt = false
        showingTileGroupSheet = false
        showingAutosaveAnnouncement = false
        // Unanswered, it changes nothing.
        missingSetup = nil
        // The home/launch screen isn't local @State — it's owned by RelayDashboardApp —
        // so it's dismissed indirectly via notification rather than direct assignment.
        NotificationCenter.default.post(name: .dashboardDismissBlockingModalsRequested, object: nil)
    }

    private func requestCloseWindow() {
        if hasBlockingModalPresented {
            dismissBlockingModalsForTermination()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.requestCloseWindow()
            }
            return
        }
        if shouldAutoSaveWithoutPrompt {
            pendingDocumentContinuation = .closeWindow
            saveCurrentDocument()
        } else if saveState.hasUnsavedChanges && !isDefaultBlankDocument {
            pendingDocumentContinuation = .closeWindow
            showingCloseUnsavedAlert = true
        } else {
            windowCloseCoordinator.continuePendingClose()
        }
    }

    private func requestQuitApplication() {
        if hasBlockingModalPresented {
            dismissBlockingModalsForTermination()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                self.requestQuitApplication()
            }
            return
        }
        if shouldAutoSaveWithoutPrompt {
            pendingDocumentContinuation = .quitApplication
            saveCurrentDocument()
        } else if saveState.hasUnsavedChanges && !isDefaultBlankDocument {
            pendingDocumentContinuation = .quitApplication
            showingQuitUnsavedAlert = true
        } else {
#if os(macOS)
            AppTerminationCoordinator.shared.continueTermination()
#endif
        }
    }

    private func saveCurrentDocument() {
#if os(macOS)
        guard beginManualDocumentWrite() else { return }
        let payload = currentDashboardPayload()
        if let url = lastSavedURL {
            writeDashboardPayload(payload, to: url) { success in
                if success {
                    print("✅ Quick-save dashboard to \(url.path)")
                    handleDocumentSaveCompletion(success: true, savedURL: url)
                } else {
                    print("❌ Quick save failed for \(url.path). Falling back to Save As…")
                    presentNotification(
                        title: "Couldn't Save \(url.deletingPathExtension().lastPathComponent)",
                        message: "Choose another location to save this dashboard.",
                        durationSeconds: 7
                    )
                    presentSavePanel(payload: payload)
                }
            }
        } else {
            presentSavePanel(payload: payload)
        }
#else
        // iOS: if we already have a saved URL, write directly (no share sheet).
        if let url = lastSavedURL {
            guard beginManualDocumentWrite() else { return }
            let payload = currentDashboardPayload()
            writeDashboardPayload(payload, to: url) { success in
                if success {
                    self.handleDocumentSaveCompletion(success: true, savedURL: url)
                } else {
                    // Fall back to share sheet on write failure.
                    self.presentIOSDashboardExporter()
                }
            }
        } else {
            // No saved URL yet — present share sheet (same as saveAs).
            presentIOSDashboardExporter()
        }
#endif
    }

    private func saveCurrentDocumentAs() {
#if os(macOS)
        guard beginManualDocumentWrite() else { return }
        presentSavePanel(payload: currentDashboardPayload())
#else
        presentIOSDashboardExporter()
#endif
    }

#if os(iOS)
    private func makeDashboardDocumentForExport() -> DashboardDocument {
        let setup = setupForFile()
        return DashboardDocument(
            tabs: tabs,
            rosters: sharedRosters,
            selectedTabIndex: selectedTabIndex,
            externalDevices: setup.devices,
            settings: setup.settings,
            canvasGuides: selectedTabGuides,
            referenceCanvasSize: canvasSize,
            universalGraph: universalGraph,
            defaultTileStyle: defaultTileStyle
        )
    }

    private func presentIOSDashboardExporter() {
        dashboardDocument = makeDashboardDocumentForExport()

        Task { @MainActor in
            await Task.yield()
            isExportingDashboard = true
            presentNotification(
                title: "Choose Where to Save",
                message: "Select a location in Files to save this dashboard.",
                durationSeconds: 2.0
            )
        }
    }
#endif

    private func presentSaveFailedNotification(fileName: String?) {
        let target = fileName.map { "\($0) wasn't written to disk." } ?? "The dashboard wasn't written to disk."
        presentNotification(
            title: "Save Failed",
            message: "\(target) Your changes are still open; try saving again or choose another location.",
            durationSeconds: 7
        )
    }

    private func beginManualDocumentWrite() -> Bool {
        guard !isDocumentWriteInProgress else { return false }
        isDocumentWriteInProgress = true
        return true
    }

    private func endManualDocumentWrite() {
        isDocumentWriteInProgress = false
    }

    private func handleDocumentSaveCompletion(success: Bool, savedURL: URL?) {
        endManualDocumentWrite()

        if success, let savedURL {
            ExternalDevicesStore.shared.savePersistentState()
            lastSavedURL = savedURL
            persistWorkingDocumentURL(savedURL)
            DashboardRecentDocumentsStore.shared.noteDocumentURL(savedURL)
            saveState.currentFileURL = savedURL
            saveState.currentFileName = savedURL.deletingPathExtension().lastPathComponent
            saveState.hasAssociatedFile = true
            saveState.hasUnsavedChanges = false
            saveState.hasRealDocument = true
            saveState.lastSavedAt = Date()
            saveState.isSaving = false
            saveThumbnail(for: savedURL)
            continuePendingDocumentContinuationAfterSave()
        } else {
            saveState.isSaving = false
            cancelPendingContinuationAfterFailedSave()
        }
    }

    private func continuePendingDocumentContinuationAfterSave() {
        let continuation = pendingDocumentContinuation
        pendingDocumentContinuation = nil
        continuePendingDocumentContinuation(continuation)
    }

    private func continuePendingDocumentContinuationAfterDiscard() {
        let continuation = pendingDocumentContinuation
        // "Don't Save" means the user is abandoning these changes. Must clear this before
        // continuing: the close bypass paths (Cmd+W/close-button monitors) re-invoke
        // windowShouldClose fresh rather than just replying to an already-pending one, and
        // that re-check reads this flag again. Not for Quit: the DiGiCo iPad quit warning
        // can still be cancelled after this, and the changes must still count as unsaved
        // then. The quit itself doesn't read the flag again (continueTermination answers
        // .terminateNow or replies directly).
        if continuation != .quitApplication {
            saveState.hasUnsavedChanges = false
        }
        pendingDocumentContinuation = nil
        continuePendingDocumentContinuation(continuation)
    }

    private func cancelPendingContinuationAfterFailedSave() {
        switch pendingDocumentContinuation {
        case .closeWindow:
            windowCloseCoordinator.clearPendingClose()
        case .quitApplication:
#if os(macOS)
            AppTerminationCoordinator.shared.cancelTermination()
#endif
        default:
            break
        }
        pendingDocumentContinuation = nil
    }

    private func continuePendingDocumentContinuation(_ continuation: PendingDocumentContinuation?) {
        switch continuation {
        case .openPicker:
            isImportingDashboard = true
        case .openSpecific(let url):
            importDashboard(from: url)
        case .newDashboard:
            presentCanvasSizePrompt(.newDashboard)
        case .newBlankDashboard(let size):
            createBlankDashboard(size: size)
        case .closeWindow:
            windowCloseCoordinator.continuePendingClose()
        case .quitApplication:
#if os(macOS)
            AppTerminationCoordinator.shared.continueTermination()
#endif
        case nil:
            break
        }
    }

    private func writeDashboardPayload(
        _ payload: DashboardDocument.Payload,
        to url: URL,
        completion: @escaping (Bool) -> Void
    ) {
        saveState.isSaving = true
        Self.documentWriteQueue.async {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try JSONEncoder().encode(payload)
                try data.write(to: url, options: .atomic)
                DispatchQueue.main.async {
                    completion(true)
                }
            } catch {
                DispatchQueue.main.async {
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Dashboard Export")
                    completion(false)
                }
            }
        }
    }

    private func importDashboard(from url: URL) {
        isLoadingDashboardFile = true
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let payload = try DashboardDocument.Payload.read(from: url)
                DispatchQueue.main.async {
                    // A file opened from Finder doesn't come through Home, which would cover it.
                    NotificationCenter.default.post(name: .dismissHomeRequested, object: nil)
                    adoptImportedPayload(payload, from: url)
                    showAutosaveAnnouncementIfNeeded()
                    showWelcomeHintIfNeeded()
                    print("✅ Dashboard imported successfully")
                    logDashboardSummary(tabs, context: "Import success")
                    isLoadingDashboardFile = false
                }
            } catch let error as DashboardDocumentIOError {
                DispatchQueue.main.async {
                    dashboardFileErrorMessage = error.errorDescription
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Dashboard Import")
                    print("❌ Failed to import dashboard: \(error)")
                    isLoadingDashboardFile = false
                }
            } catch {
                DispatchQueue.main.async {
                    dashboardFileErrorMessage = error.localizedDescription
                    RelayDiagnosticsStore.shared.recordError(error.localizedDescription, tag: "Dashboard Import")
                    print("❌ Failed to import dashboard: \(error)")
                    isLoadingDashboardFile = false
                }
            }
        }
    }

    private func adoptImportedPayload(_ payload: DashboardDocument.Payload, from url: URL) {
        beginReplacingDocumentState()
        defer { endReplacingDocumentState() }
        resetLiveModeForDocumentTransition()
        #if DEBUG
        logImportedExternalDevices(payload.externalDevices, context: "Open File → decoded payload")
        #endif
        let importedCanvasSize = payload.canvasSize ?? payload.referenceCanvasSize
        if let importedCanvasSize {
            canvasBoundsStore.size = importedCanvasSize
        }
        restoredCanvasSizeFromDocument = importedCanvasSize
        // Canvas size now travels with the document (per-tab canvasSize field).
        // Tile scaling on import is no longer needed — tiles are already in the
        // correct coordinate space for their canvas. Mark as applied immediately
        // so the onChange(of: canvasBoundsStore.size) handler never fires it.
        pendingImportReferenceCanvasSize = nil
        didApplyImportDeviceFitScale = true
        pendingImportScaleTabIDs = nil

        let mine = RelaySetup.current()
        let (imported, importedIDs) = ImportedSetup(devices: payload.externalDevices, settings: payload.settings)
            .aligned(to: mine)
        let migratedRosters = Self.migrateLegacyRosters(
            tabs: payload.tabs,
            rosters: payload.rosters
        )
        let migratedForTranscription = Self.migrateTranscriptionInputs(tabs: migratedRosters.tabs)

        // On file import, strip sync-host state from tabs created by a different device.
        // Uses syncOwnerDeviceID (set at group creation, never changed) to reliably identify
        // foreign host tabs regardless of who last edited the content. Tabs without
        // syncOwnerDeviceID (created before this field was added) are trusted as-is.
        let localDeviceID = lanService.localDeviceID
        let tabsWithCorrectedOwnership = migratedForTranscription.map { tab -> DashboardTab in
            guard tab.syncGroupID != nil,
                  tab.syncIsOwner,
                  let ownerDeviceID = tab.syncOwnerDeviceID,
                  ownerDeviceID != localDeviceID else { return tab }
            return tab.leavingSyncGroup()
        }
        // A tab synced with another computer keeps that computer's IDs, since edits go back to it.
        let importedNames = ImportedNames(
            theirs: imported.devices?.devices ?? [], mine: mine.devices.devices,
            valuesHere: Set(SharedValueStore.shared.snapshot.values.map(\.name)))
        tabs = tabsWithCorrectedOwnership.map {
            $0.syncGroupID == nil ? importedNames.rewritten(importedIDs.rewritten($0)) : $0
        }
        universalGraph = payload.universalGraph.map { importedNames.rewritten(importedIDs.rewritten($0)) }
        defaultTileStyle = payload.defaultTileStyle
        pendingButtonTriggerReconcile = true
        sharedRosters = migratedRosters.rosters
        if !payload.canvasGuides.isEmpty,
           tabs.indices.contains(payload.selectedTabIndex),
           tabs[payload.selectedTabIndex].guides.isEmpty {
            tabs[payload.selectedTabIndex].guides = payload.canvasGuides
        }
        migrateLegacyTilesToModulesIfNeeded()

        if tabs.isEmpty {
            selectedTabIndex = 0
        } else {
            selectedTabIndex = min(
                max(payload.selectedTabIndex, 0),
                tabs.count - 1
            )
        }

        fitCanvasToViewport()

        // Opening never changes this Mac's devices or connections. It only offers to add what
        // the dashboard uses and this Mac doesn't have.
        setupKeptInFile = []
        missingSetup = nil
        offerMissingSetup(
            .file(name: url.deletingPathExtension().lastPathComponent), incoming: imported, mine: mine,
            tabs: tabs, universalGraph: universalGraph)

        lastSavedURL = url
        persistWorkingDocumentURL(url)
        DashboardRecentDocumentsStore.shared.noteDocumentURL(url)
        saveState.currentFileURL = url
        saveState.currentFileName = url.deletingPathExtension().lastPathComponent
        saveState.hasAssociatedFile = true
        saveState.hasUnsavedChanges = false
        saveState.hasRealDocument = true
        restoredWorkingDocumentCandidate = nil
        pendingDocumentContinuation = nil
    }

    private func payloadSignature(_ payload: DashboardDocument.Payload) -> String? {
        guard let data = try? JSONEncoder().encode(payload) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Adds or removes the Automation graph's mirrored Button trigger nodes to match the
    /// Button modules, if an edit since the last save changed the tile/module composition.
    private func applyPendingButtonTriggerReconcile() {
        guard pendingButtonTriggerReconcile else { return }
        pendingButtonTriggerReconcile = false
        // Reconcile on a copy and assign only if something changed: writing through
        // `tabs[i]` invalidates every view reading `tabs` (including the whole Automation
        // graph via its tab binding) even when nothing changed.
        var reconciled = tabs
        var changed = false
        for i in reconciled.indices {
            if reconciled[i].reconcileButtonTriggerNodes() { changed = true }
        }
        if changed { tabs = reconciled }
        // Buttons on tabs that share the automation are triggers in the shared graph.
        if let graph = GraphBoardTabs.reconciledButtonTriggers(tabs: tabs, universalGraph: universalGraph) {
            universalGraph = graph
        }
    }

    private func saveTabs() {
        let payload = currentDashboardPayload()
        let expectedEditGeneration = autosaveEditGeneration
        ExternalDevicesStore.shared.savePersistentState()
        autosaveWorkingDocumentIfNeeded(
            payload: payload,
            expectedEditGeneration: expectedEditGeneration
        )
    }

    /// Reassigns every `DashboardCanvasActionCoordinator` closure on each
    /// render. Cheap (a dozen property writes on an existing object) and
    /// invisible to SwiftUI's view diffing -- unlike passing these as
    /// constructor closures, which would defeat diffing for every tile again.
    private func configureCanvasActions(tabBinding: Binding<DashboardTab>) {
        canvasActions.onExitLiveMode = {
            withAnimation(.easeInOut(duration: 0.25)) {
                isLiveMode = false
            }
        }
        canvasActions.onGroupMoveCommit = { anchorID, translation in
            moveSelectedTiles(anchorID: anchorID, translation: translation)
        }
        canvasActions.onSnapCommit = { anchorID, region in
            applySnapRegion(region, anchorID: anchorID)
        }
        canvasActions.onPushUndoSnapshot = { actionName in
            pushUndoSnapshot(actionName)
        }
        canvasActions.onSaveTabs = { saveTabs() }
        canvasActions.onScheduleTabsSaveDebounced = { reconcileGraphNodes in
            scheduleTabsSaveDebounced(reconcileGraphNodes: reconcileGraphNodes)
        }
        canvasActions.onFocusTileForInspector = { tileID in
            focusTileForInspector(tileID: tileID)
        }
        canvasActions.onSetTab = { newValue in
            guard newValue.id == tabBinding.wrappedValue.id else { return }
            // Every write to `tabs` re-renders everything that reads it (including the
            // Automation graph, which stays mounted), even when the value is identical.
            guard newValue != tabBinding.wrappedValue else { return }
            tabBinding.wrappedValue = newValue
        }
        canvasActions.onReplaceTab = { newValue in
            guard let index = DashboardTabIdentityMutation.index(of: newValue.id, in: tabs),
                  tabs[index] != newValue else { return }
            _ = DashboardTabIdentityMutation.replaceTab(newValue, withID: newValue.id, in: &tabs)
        }
        canvasActions.onGetTab = { tabID in
            guard let index = DashboardTabIdentityMutation.index(of: tabID, in: tabs) else { return nil }
            return tabs[index]
        }
        canvasActions.onGetSelectedTileIDs = { selectedTileIDs }
        canvasActions.onGetViewportZoom = { canvasViewportZoom }
        canvasActions.onSetTile = { tabID, tileID, newValue in
            // Passing `&tabs` writes the @State back even when nothing changed, which
            // re-rendered every view reading `tabs` (the whole Automation graph included)
            // on each idempotent tile write from the canvas. Skip unchanged tiles.
            if let tabIndex = DashboardTabIdentityMutation.index(of: tabID, in: tabs),
               let current = tabs[tabIndex].tiles.first(where: { $0.id == tileID }),
               current == newValue {
                return
            }
            guard DashboardTabIdentityMutation.replaceTile(newValue, tabID: tabID, tileID: tileID, in: &tabs) else {
                // The target tab or tile disappeared between render and write (reorder,
                // delete, or a stale inspector binding). Dropping the write is correct,
                // but it is still lost user input -- make it visible rather than silent.
                RelayDiagnosticsStore.shared.incrementCounter("ui.canvas.setTile.rejected")
                return
            }
        }
        canvasActions.onPrimarySelect = { tileID in
            #if os(macOS)
            let isShiftDown = NSEvent.modifierFlags.contains(.shift)
            #else
            let isShiftDown = false
            #endif

            #if os(macOS)
            if isShiftDown {
                if selectedTileIDs.contains(tileID) {
                    selectedTileIDs.remove(tileID)
                } else {
                    selectedTileIDs.insert(tileID)
                }
            } else {
                selectedTileIDs = [tileID]
            }
            #else
            selectedTileIDs = [tileID]
            #endif

            selectionSource = .canvas
            groupSelectionColor = nil

            if isInspectorVisible {
                if selectedTileIDs.isEmpty {
                    editingTileID = nil
                    isInspectorVisible = false
                } else if let first = selectedTileIDs.first {
                    editingTileID = first
                }
            }
        }
        canvasActions.onContextSelect = { tileID in
            selectedTileIDs = [tileID]
            selectionSource = .canvas
            groupSelectionColor = nil
            if isInspectorVisible {
                editingTileID = tileID
            }
        }
        canvasActions.onDragBegan = { tileID in
            if !selectedTileIDs.contains(tileID) {
                selectedTileIDs = [tileID]
                selectionSource = .canvas
                groupSelectionColor = nil
                if isInspectorVisible {
                    editingTileID = tileID
                }
            }
            pushUndoSnapshot("Move Tiles")
        }
        canvasActions.onDelete = { tileID in
            pushUndoSnapshot("Delete Tile(s)")
            if selectedTileIDs.contains(tileID) {
                tabBinding.wrappedValue.tiles.removeAll { selectedTileIDs.contains($0.id) }
                selectedTileIDs.removeAll()
            } else {
                tabBinding.wrappedValue.tiles.removeAll { $0.id == tileID }
            }
            saveTabs()
        }
        canvasActions.onPersist = { reconcileGraphNodes in
            DashboardSaveState.shared.hasUnsavedChanges = true
            scheduleTabsSaveDebounced(reconcileGraphNodes: reconcileGraphNodes)
        }
        canvasActions.onUndoSnapshot = { title in
            pushUndoSnapshot(title)
        }
        canvasActions.onResizeBegan = {
            pushUndoSnapshot("Resize Tile")
        }
        canvasActions.onEditRequested = { tileID, selectFirstModule in
            guard !isLiveMode else { return }
            // Editing a tile outside the selection (right-click or sidebar row) edits that
            // tile alone: select it first, or the inspector would edit the old selection.
            if !selectedTileIDs.contains(tileID) {
                selectedTileIDs = [tileID]
                selectionSource = .canvas
                groupSelectionColor = nil
            }
            let resolvedTileID = (selectedTileIDs.count > 1 && selectedTileIDs.contains(tileID)) ? (selectedTileIDs.first ?? tileID) : tileID
            withAnimation(.easeInOut(duration: 0.25)) {
                editingTileID = resolvedTileID
                isInspectorVisible = true
                focusTileForInspector(tileID: tileID)
            }
            if selectFirstModule {
                pendingFirstModuleSelectTileID = resolvedTileID
            }
        }
        canvasActions.onDraggingTilesChanged = { isDragging in
            guard isDraggingTilesOnCanvas != isDragging else { return }
            isDraggingTilesOnCanvas = isDragging
        }
    }

    /// The size a tile is drawn at, for nudging, keeping tiles inside the canvas
    /// and rescaling them with it. A copy here left out module heights, so a tall
    /// tile could be left hanging off the bottom of the canvas.
    private func effectiveTileSize(for tile: DashboardTileModel) -> CGSize {
        DashboardTileMetrics.effectiveSize(for: tile, defaultTileSize: defaultTileSize)
    }
    /// Legacy inspector focus behavior (used to shift tiles into view).
    /// With pan/zoom available, we no longer auto-shift tiles.
    private func focusTileForInspector(tileID: UUID) {
        _ = tileID
    }
    /// Schedules a debounced save of the current tabs to persistent storage.
    /// Rapid calls within the debounce window will cancel and reschedule,
    /// so only the latest state gets written.
    private func scheduleTabsSaveDebounced(reconcileGraphNodes: Bool = true) {
        autosaveEditGeneration &+= 1

        // Reconcile auto-mirrored Button trigger nodes when tile/module composition changes,
        // once per editing pause (the derived-state pass, and again before any save) rather
        // than on every edit. Position-only edits like drag/resize don't ask for it, but
        // they mustn't cancel a reconcile an earlier edit in the same window asked for.
        if reconcileGraphNodes {
            pendingButtonTriggerReconcile = true
        }

        // Cancel any pending save so we only persist the latest state.
        pendingTabsSaveWorkItem?.cancel()

        let work = DispatchWorkItem {
            saveTabs()
        }

        pendingTabsSaveWorkItem = work

        // Debounce window: tweak if you want faster/slower persistence.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    private func clampGuidesToCanvasBounds() {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }
        mutateSelectedTabGuides { guides in
            for i in guides.indices {
                switch guides[i].orientation {
                case .vertical:
                    guides[i].position = min(max(guides[i].position, 0), canvasSize.width)
                case .horizontal:
                    guides[i].position = min(max(guides[i].position, 0), canvasSize.height)
                }
            }
        }
    }

    private func bringAllTilesIntoCanvas() {
        guard canvasSize.width > 0, canvasSize.height > 0 else { return }

        pushUndoSnapshot("Bring All Tiles Into Canvas")

        var didChange = false
        for tabIndex in tabs.indices where !viewModes.isViewOnly(tabs[tabIndex]) {
            for tileIndex in tabs[tabIndex].tiles.indices {
                var tile = tabs[tabIndex].tiles[tileIndex]
                let size = effectiveTileSize(for: tile)

                let maxX = max(0, canvasSize.width - size.width)
                let maxY = max(0, canvasSize.height - size.height)

                let clampedX = min(max(tile.offset.width, 0), maxX)
                let clampedY = min(max(tile.offset.height, 0), maxY)

                if abs(clampedX - tile.offset.width) > 0.0001 || abs(clampedY - tile.offset.height) > 0.0001 {
                    tile.offset = CGSize(width: clampedX, height: clampedY)
                    tabs[tabIndex].tiles[tileIndex] = tile
                    didChange = true
                }
            }
        }

        if didChange {
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        }
    }

#if os(macOS)
    private func updateEscapeKeyMonitor(isActive: Bool) {
        if isActive {
            if escapeKeyMonitor == nil {
                escapeKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    if event.keyCode == 53 {
                        tutorialController.stop()
                        return nil
                    }
                    return event
                }
            }
        } else {
            if let monitor = escapeKeyMonitor {
                NSEvent.removeMonitor(monitor)
                escapeKeyMonitor = nil
            }
        }
    }
#endif

    private func presentCanvasSizePrompt(_ purpose: DashboardCanvasBoundsStore.Purpose) {
        if purpose == .resizeCurrent, isSelectedTabViewOnly { return }
        dashboardCanvasSizePromptPurpose = purpose
        canvasBoundsStore.seedPromptFromCurrentCanvas(
            width: canvasSize.width,
            height: canvasSize.height,
            defaultPresetID: purpose == .newDashboard ? "builtin:p1920x1080" : "custom"
        )
        isShowingNewDashboardSizePrompt = true
    }

    private func presentCanvasSizeForTab(at index: Int) {
        guard tabs.indices.contains(index), !viewModes.isViewOnly(tabs[index]) else { return }
        pendingCanvasSizeTabIndex = index
        let currentSize = tabs[index].canvasSize ?? canvasBoundsStore.size
        canvasBoundsStore.seedPromptFromCurrentCanvas(
            width: currentSize.width,
            height: currentSize.height,
            defaultPresetID: "custom"
        )
        dashboardCanvasSizePromptPurpose = .resizeCurrent
        isShowingNewDashboardSizePrompt = true
    }

    private func applyCanvasSizeChange(_ newSize: CGSize, purpose: DashboardCanvasBoundsStore.Purpose) {
        let oldSize = canvasSize
        if oldSize == newSize, purpose != .newDashboard {
            return
        }

        if purpose == .resizeCurrent,
           shouldPromptForTileScale(newSize: newSize) {
            pendingCanvasResize = PendingCanvasResize(
                oldSize: oldSize,
                newSize: newSize,
                purpose: purpose
            )
            isShowingCanvasResizeScaleAlert = true
            return
        }

        applyCanvasSizeChangeInternal(
            newSize,
            oldSize: oldSize,
            purpose: purpose,
            scaleTiles: false
        )
    }

    private func resolvePendingCanvasResize(scaleTiles: Bool) {
        guard let pending = pendingCanvasResize else { return }
        pendingCanvasResize = nil

        applyCanvasSizeChangeInternal(
            pending.newSize,
            oldSize: pending.oldSize,
            purpose: pending.purpose,
            scaleTiles: scaleTiles
        )
    }

    private func applyCanvasSizeChangeInternal(
        _ newSize: CGSize,
        oldSize: CGSize,
        purpose: DashboardCanvasBoundsStore.Purpose,
        scaleTiles: Bool
    ) {
        if purpose == .resizeCurrent {
            registerCanvasSizeUndo(oldSize: oldSize, newSize: newSize)
        }

        if scaleTiles {
            if purpose == .resizeCurrent {
                pushUndoSnapshot("Scale Tiles for Canvas Resize")
            }
            scaleTilePositionsForCanvasResize(from: oldSize, to: newSize)
        }

        if purpose == .resizeCurrent {
            let targetIndex = pendingCanvasSizeTabIndex ?? selectedTabIndex
            pendingCanvasSizeTabIndex = nil
            if tabs.indices.contains(targetIndex) {
                tabs[targetIndex].canvasSize = newSize
            }
            saveState.hasUnsavedChanges = true
            scheduleTabsSaveDebounced()
        } else {
            // newDashboard — sets the document-level default
            pendingCanvasSizeTabIndex = nil
            canvasBoundsStore.size = newSize
        }
        clampGuidesToCanvasBounds()
        recomputeLANMirrorScale()

        switch purpose {
        case .newDashboard:
            handleNewDashboardRequested()
        case .resizeCurrent:
            break
        }
    }

    private func shouldPromptForTileScale(newSize: CGSize) -> Bool {
        guard newSize.width > 0, newSize.height > 0 else { return false }
        return tilesOutsideCanvas(for: newSize)
    }

    private func tilesOutsideCanvas(for size: CGSize) -> Bool {
        for tab in tabs {
            for tile in tab.tiles {
                let tileSize = effectiveTileSize(for: tile)
                let rect = CGRect(
                    x: tile.offset.width,
                    y: tile.offset.height,
                    width: tileSize.width,
                    height: tileSize.height
                )
                if rect.minX < 0
                    || rect.minY < 0
                    || rect.maxX > size.width
                    || rect.maxY > size.height {
                    return true
                }
            }
        }
        return false
    }

    private func scaleTilePositionsForCanvasResize(from oldSize: CGSize, to newSize: CGSize) {
        guard oldSize.width > 0, oldSize.height > 0 else { return }

        let sx = newSize.width / oldSize.width
        let sy = newSize.height / oldSize.height
        guard abs(sx - 1.0) > 0.0001 || abs(sy - 1.0) > 0.0001 else { return }

        for tabIndex in tabs.indices where !viewModes.isViewOnly(tabs[tabIndex]) {
            for tileIndex in tabs[tabIndex].tiles.indices {
                var tile = tabs[tabIndex].tiles[tileIndex]
                let tileSize = effectiveTileSize(for: tile)

                var newX = tile.offset.width * sx
                var newY = tile.offset.height * sy

                let maxX = max(0, newSize.width - tileSize.width)
                let maxY = max(0, newSize.height - tileSize.height)

                newX = min(max(newX, 0), maxX)
                newY = min(max(newY, 0), maxY)

                tile.offset = CGSize(width: newX, height: newY)
                tabs[tabIndex].tiles[tileIndex] = tile
            }
        }
    }

    private func registerCanvasSizeUndo(oldSize: CGSize, newSize _: CGSize) {
        guard let um = systemUndoManager else { return }

        um.registerUndo(withTarget: canvasBoundsStore) { _ in
            let currentSize = canvasBoundsStore.size
            canvasBoundsStore.size = oldSize
            clampGuidesToCanvasBounds()
            recomputeLANMirrorScale()
            saveState.hasUnsavedChanges = true
            registerCanvasSizeUndo(oldSize: currentSize, newSize: oldSize)
        }

        um.setActionName("Change Canvas Size")
    }

    /// Resets all tabs to a single provided tab, clearing guides, selection,
    /// and file association, and persisting the fresh document state. Shared
    /// by the File > New Dashboard command and the onboarding wizard's
    /// "create dashboard" completion.
    private func resetDocumentForNewDashboard(tab: DashboardTab) {
        beginReplacingDocumentState()
        defer { endReplacingDocumentState() }
        resetLiveModeForDocumentTransition()

        tabs = [tab]
        selectedTabIndex = 0
        // The shared ("All tabs") automation belongs to the document, like its tabs. Without
        // this, a new dashboard ran the previous one's shared graph.
        universalGraph = nil
        setupKeptInFile = []
        missingSetup = nil
        defaultTileStyle = nil
        fitCanvasToViewport()
        lastSavedURL = nil
        restoredWorkingDocumentCandidate = nil
        clearPersistedWorkingDocumentURL()
        saveState.currentFileURL = nil
        saveState.currentFileName = "Untitled"
        saveState.hasAssociatedFile = false
        saveState.hasUnsavedChanges = false
        saveState.hasRealDocument = true
        logDashboardSummary(tabs, context: "New dashboard")

        selectedTileIDs.removeAll()
        editingTileID = nil
        isInspectorVisible = false

        saveTabs()
    }

    /// Home's New Dashboard: applies the canvas size chosen there, then starts fresh.
    private func createBlankDashboard(size: CGSize?) {
        if let size {
            canvasBoundsStore.size = size
        }
        handleNewDashboardRequested()
    }

    /// Handles the File > New Dashboard command by resetting all tabs,
    /// clearing guides and selection, and persisting a fresh empty dashboard.
    private func handleNewDashboardRequested() {
        resetDocumentForNewDashboard(tab: DashboardTab(name: "Dashboard 1", tiles: []))
        showWelcomeHintIfNeeded()

        // New Dashboard deliberately leaves app-wide settings alone: the Planning Center
        // login and External Devices belong to this Mac, not to the document. People
        // disconnect them in Settings > Planning Center / External Devices.
    }

    /// Builds real dashboard tiles from the wizard's checked candidates, laid
    /// out via OnboardingReviewLayout, and commits them as a new dashboard.
    private func handleOnboardingWizardCompletion(
        candidates: [OnboardingTileCandidate],
        canvasSize: CGSize,
        name: String
    ) {
        let frames = OnboardingReviewLayout.layout(candidateIDs: candidates.map(\.id), canvasSize: canvasSize)
        let tiles: [DashboardTileModel] = candidates.map { candidate in
            let rect = frames[candidate.id] ?? CGRect(origin: .zero, size: CGSize(width: 320, height: 240))
            let (offset, size) = OnboardingReviewLayout.offsetAndSize(for: rect)
            // Named after what the wizard showed for it, so its header row isn't blank.
            return DashboardTileModel(name: candidate.title, kind: .empty, modules: [candidate.module], offset: offset, size: size, showsTitle: true)
        }

        canvasBoundsStore.size = canvasSize
        resetDocumentForNewDashboard(tab: DashboardTab(name: name, tiles: tiles, canvasSize: canvasSize))
    }

    private func resetLiveModeForDocumentTransition() {
        isLiveMode = false
        foldAllTiles()
        ButtonRuntimeStore.shared.reset()
    }

    private func foldAllTiles() {
        guard !tileFoldState.openTileIDs.isEmpty else { return }
        TileFoldKeyboard.release()
        tileFoldState.foldAll()
    }

    /// Escape in Live Mode. Returns false when no tile on this tab is open.
    private func foldLastOpenTile() -> Bool {
        guard isLiveMode, tabs.indices.contains(selectedTabIndex) else { return false }
        let collapsing = Set(tabs[selectedTabIndex].tiles.filter { $0.collapse != nil && !$0.isHidden }.map(\.id))
        return withAnimation(TileFoldState.animation(reduceMotion: reduceMotion)) {
            tileFoldState.foldLast(on: collapsing)
        }
    }

    private func startPCORefreshAnimation() {
        isPCORefreshing = true
        refreshPCOModulesForSelectedTab()
        
    }

    private func resyncConsoleAndWirelessDeviceNames(
        nodeId: UUID?,
        refreshDeviceOptions: AppControlRefreshDeviceOptions = AppControlRefreshDeviceOptions(),
        buttonConfigId: UUID? = nil
    ) {
        let allTargets = ExternalDevicesStore.shared.devices.filter(\.isNameRefreshTarget)
        let targetIDs = Set(refreshDeviceOptions.selectedDeviceIDs)
        let targets: [ExternalDeviceConfig]
        switch refreshDeviceOptions.targetScope {
        case .allDevices:
            targets = allTargets
        case .selectedDevices:
            targets = allTargets.filter { targetIDs.contains($0.id) }
        }

        let shureDevices = targets.filter { $0.kind == .shureWireless }
        // SQ has no channel-name message, so it's left out instead of being probed for nothing.
        let syncableConsoleDevices = targets.filter { $0.kind == .audioConsole && $0.audioConsoleModel != .allenHeathSq }

        guard !shureDevices.isEmpty || !syncableConsoleDevices.isEmpty else {
            let message = refreshDeviceOptions.targetScope == .selectedDevices
                ? "No selected devices to refresh"
                : "Refresh failed"
            postAppControlFailure(nodeId: nodeId, message: message, buttonConfigId: buttonConfigId)
            presentNotification(title: "Automation", message: message, durationSeconds: 2.5)
            return
        }

        postAppControlStarted(nodeId: nodeId, buttonConfigId: buttonConfigId)

        Task.detached(priority: .utility) {
            let shureResult = await refreshShureDeviceNames(for: shureDevices)
            let consoleResult = await refreshConsoleChannelNames(for: syncableConsoleDevices)
            let hadShureTargets = !shureDevices.isEmpty
            let hadConsoleTargets = !syncableConsoleDevices.isEmpty
            let succeeded = (!hadShureTargets || shureResult.succeeded) && (!hadConsoleTargets || consoleResult.succeeded)
            let failureMessage = shureResult.failureMessage ?? consoleResult.failureMessage ?? "Refresh failed"

            await MainActor.run {
                if succeeded {
                    postAppControlSuccess(nodeId: nodeId, buttonConfigId: buttonConfigId)
                } else {
                    postAppControlFailure(nodeId: nodeId, message: failureMessage, buttonConfigId: buttonConfigId)
                    presentNotification(title: "Automation", message: failureMessage, durationSeconds: 2.5)
                }
            }
        }
    }

    private struct DeviceRefreshResult {
        var succeeded: Bool
        var failureMessage: String?
    }

    private func refreshShureDeviceNames(for devices: [ExternalDeviceConfig]) async -> DeviceRefreshResult {
        guard !devices.isEmpty else { return DeviceRefreshResult(succeeded: true, failureMessage: nil) }

        var anySucceeded = false
        var firstFailureMessage: String? = nil

        for device in devices {
            let isReachable = await probeReachability(for: device)
            guard isReachable else {
                if firstFailureMessage == nil {
                    firstFailureMessage = "Cannot reach \(device.name)"
                }
                continue
            }

            let modelCode = device.shureModelIdentifier?.uppercased() ?? ""
            let upperName = device.name.uppercased()
            let isP10T = modelCode.contains("P10T") || upperName.contains("P10T")

            if isP10T {
                let didRefreshDeviceName = await ShureWirelessService.refreshDeviceIDNameSync(
                    for: device,
                    allowP10T: true,
                    forceRefresh: true,
                    timeoutSeconds: 8.0
                )
                let didRefreshChannelNames = await ShureWirelessService.refreshChannelNamesSync(
                    for: device,
                    timeoutSeconds: 3.0
                )
                let didSucceed = didRefreshDeviceName || didRefreshChannelNames
                anySucceeded = anySucceeded || didSucceed
                if !didSucceed, firstFailureMessage == nil {
                    firstFailureMessage = "\(device.name) timed out while refreshing names"
                }
            } else {
                let result = await ShureWirelessService.refreshShureAfterScan(for: device)
                ShureWirelessService.refreshDeviceIDName(for: device)
                let didSucceed = result.0 || result.1
                anySucceeded = anySucceeded || didSucceed
                if !didSucceed, firstFailureMessage == nil {
                    firstFailureMessage = "\(device.name) timed out while refreshing names"
                }
            }

            await MainActor.run {
                ExternalDevicesStore.shared.updateDevice(id: device.id) { device in
                    device.lastChannelSyncAt = Date()
                }
            }
        }

        return DeviceRefreshResult(
            succeeded: anySucceeded,
            failureMessage: anySucceeded ? nil : firstFailureMessage
        )
    }

    private func refreshConsoleChannelNames(for devices: [ExternalDeviceConfig]) async -> DeviceRefreshResult {
        guard !devices.isEmpty else { return DeviceRefreshResult(succeeded: true, failureMessage: nil) }

        var anySucceeded = false
        var firstFailureMessage: String? = nil

        for device in devices {
            let isReachable = await probeReachability(for: device)
            guard isReachable else {
                if firstFailureMessage == nil {
                    firstFailureMessage = "Cannot reach \(device.name)"
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            }

            let map: [Int: String]
            switch device.audioConsoleModel {
            case .behringerX32, .midasM32:
                map = await ConsoleConnectorRegistry.shared.syncX32ChannelNames(
                    externalDeviceId: device.id,
                    channelCount: 32,
                    timeout: 2.0
                )
            case .allenHeathDlive:
                map = await ConsoleConnectorRegistry.shared.syncAllenHeathChannelNames(
                    externalDeviceId: device.id,
                    channelCount: 128,
                    timeout: 1.0
                )
            case .allenHeathAvantis:
                map = await ConsoleConnectorRegistry.shared.syncAllenHeathChannelNames(
                    externalDeviceId: device.id,
                    channelCount: 96,
                    timeout: 1.0
                )
            default:
                // SQ has no channel-name message in its MIDI protocol (SQ MIDI Protocol Issue 5),
                // so there is nothing to refresh.
                continue
            }

            guard !map.isEmpty else {
                if firstFailureMessage == nil {
                    firstFailureMessage = "\(device.name) timed out while refreshing channel names"
                }
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            }

            anySucceeded = true

            let now = Date()
            persistConsoleNameSync(map: map, at: now, for: device)

            await MainActor.run {
                ExternalDevicesStore.shared.updateDevice(id: device.id) { device in
                    device.lastChannelSyncAt = now
                }
            }

            try? await Task.sleep(nanoseconds: 150_000_000)
        }

        return DeviceRefreshResult(
            succeeded: anySucceeded,
            failureMessage: anySucceeded ? nil : firstFailureMessage
        )
    }

    private func probeReachability(for device: ExternalDeviceConfig) async -> Bool {
        let trimmedHost = device.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty else { return false }

        if !NetUtils.resolve(host: trimmedHost).isEmpty {
            return await probeResolvedEndpoint(host: trimmedHost, port: probePort(for: device))
        }

        return await probeResolvedEndpoint(host: trimmedHost, port: probePort(for: device))
    }

    private func probePort(for device: ExternalDeviceConfig) -> UInt16 {
        if device.kind == .shureWireless {
            return device.port > 0 ? device.port : 2202
        }

        switch device.audioConsoleModel {
        case .behringerX32, .midasM32:
            return 10023
        case .allenHeathDlive, .allenHeathAvantis, .allenHeathSq:
            return device.port > 0 ? device.port : 51325
        default:
            return device.port
        }
    }

    private func probeResolvedEndpoint(host: String, port: UInt16) async -> Bool {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: max(1, port)) else { return false }

        return await withCheckedContinuation { continuation in
            let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
            let queue = DispatchQueue(label: "Relay.DeviceReachabilityProbe")
            let gate = OneShotGate()

            let finish: @Sendable (Bool) -> Void = { reachable in
                guard gate.tryFire() else { return }
                connection.stateUpdateHandler = nil
                connection.cancel()
                continuation.resume(returning: reachable)
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(true)
                case .failed(_), .cancelled:
                    finish(false)
                default:
                    break
                }
            }

            connection.start(queue: queue)

            queue.asyncAfter(deadline: .now() + 1.25) {
                finish(false)
            }
        }
    }

    private func postAppControlStarted(nodeId: UUID?, buttonConfigId: UUID? = nil) {
        guard let nodeId else { return }
        var info: [AnyHashable: Any] = [ActionNodeUserInfoKeys.nodeId: nodeId]
        if let buttonConfigId { info["buttonConfigId"] = buttonConfigId }
        NotificationCenter.default.post(name: ActionNodeNotifications.appControlStarted, object: nil, userInfo: info)
    }

    private func postAppControlFailure(nodeId: UUID?, message: String, buttonConfigId: UUID? = nil) {
        guard let nodeId else { return }
        var info: [AnyHashable: Any] = [ActionNodeUserInfoKeys.nodeId: nodeId, ActionNodeUserInfoKeys.errorMessage: message]
        if let buttonConfigId { info["buttonConfigId"] = buttonConfigId }
        NotificationCenter.default.post(name: ActionNodeNotifications.appControlFailed, object: nil, userInfo: info)
    }

    private func postAppControlSuccess(nodeId: UUID?, buttonConfigId: UUID? = nil) {
        guard let nodeId else { return }
        var info: [AnyHashable: Any] = [ActionNodeUserInfoKeys.nodeId: nodeId]
        if let buttonConfigId { info["buttonConfigId"] = buttonConfigId }
        NotificationCenter.default.post(name: ActionNodeNotifications.appControlSucceeded, object: nil, userInfo: info)
    }

    private func completeImmediateAppControl(
        nodeId: UUID?,
        success: Bool,
        failureMessage: String? = nil,
        bannerMessage: String? = nil,
        buttonConfigId: UUID? = nil
    ) {
        postAppControlStarted(nodeId: nodeId, buttonConfigId: buttonConfigId)
        if success {
            postAppControlSuccess(nodeId: nodeId, buttonConfigId: buttonConfigId)
            return
        }

        let message = failureMessage ?? "Action failed"
        postAppControlFailure(nodeId: nodeId, message: message, buttonConfigId: buttonConfigId)
        if let bannerMessage {
            presentNotification(title: "Automation", message: bannerMessage, durationSeconds: 2.5)
        }
    }

    private func clearSplMeters(nodeId: UUID?, buttonConfigId: UUID? = nil) {
        guard tabs.indices.contains(selectedTabIndex) else {
            completeImmediateAppControl(
                nodeId: nodeId,
                success: false,
                failureMessage: "No SPL meters found",
                bannerMessage: "Clear failed",
                buttonConfigId: buttonConfigId
            )
            return
        }

        let tab = tabs[selectedTabIndex]
        let targets: [(moduleId: UUID, tileId: UUID)] = tab.tiles.flatMap { tile in
            (tile.modules ?? []).compactMap { module in
                guard case .dbReader = module.kind else { return nil }
                return (module.id, tile.id)
            }
        }

        guard !targets.isEmpty else {
            completeImmediateAppControl(
                nodeId: nodeId,
                success: false,
                failureMessage: "No SPL meters found",
                bannerMessage: "Clear failed",
                buttonConfigId: buttonConfigId
            )
            return
        }

        postAppControlStarted(nodeId: nodeId, buttonConfigId: buttonConfigId)
        for target in targets {
            NotificationCenter.default.post(
                name: .dbReaderClearRequested,
                object: nil,
                userInfo: [
                    "moduleId": target.moduleId,
                    "tileId": target.tileId
                ]
            )
        }
        postAppControlSuccess(nodeId: nodeId, buttonConfigId: buttonConfigId)
    }

    private func clearLiveTranscript(nodeId: UUID?, buttonConfigId: UUID? = nil) {
        guard tabs.indices.contains(selectedTabIndex) else {
            completeImmediateAppControl(
                nodeId: nodeId,
                success: false,
                failureMessage: "No live transcript found",
                bannerMessage: "Clear failed",
                buttonConfigId: buttonConfigId
            )
            return
        }

        let tab = tabs[selectedTabIndex]
        let targetTileIDs = Set(tab.tiles.compactMap { tile in
            let hasLiveTranscription = (tile.modules ?? []).contains { module in
                if case .liveTranscription = module.kind { return true }
                return false
            }
            return hasLiveTranscription ? tile.id : nil
        })

        guard !targetTileIDs.isEmpty else {
            completeImmediateAppControl(
                nodeId: nodeId,
                success: false,
                failureMessage: "No live transcript found",
                bannerMessage: "Clear failed",
                buttonConfigId: buttonConfigId
            )
            return
        }

        postAppControlStarted(nodeId: nodeId, buttonConfigId: buttonConfigId)
        for tileId in targetTileIDs {
            NotificationCenter.default.post(
                name: .liveTranscriptionClearRequested,
                object: nil,
                userInfo: ["tileId": tileId]
            )
        }
        postAppControlSuccess(nodeId: nodeId, buttonConfigId: buttonConfigId)
    }

    private func persistConsoleNameSync(map: [Int: String], at date: Date, for device: ExternalDeviceConfig) {
        let defaults = UserDefaults.standard
        let mapKey: String
        let timestampKey: String

        switch device.audioConsoleModel {
        case .behringerX32, .midasM32:
            mapKey = "prodlink.x32sync.map.\(device.id.uuidString)"
            timestampKey = "prodlink.x32sync.ts.\(device.id.uuidString)"
        case .allenHeathDlive, .allenHeathAvantis, .allenHeathSq:
            mapKey = "prodlink.ah.sync.map.\(device.id.uuidString)"
            timestampKey = "prodlink.ah.sync.ts.\(device.id.uuidString)"
        default:
            return
        }

        do {
            let data = try JSONEncoder().encode(map)
            defaults.set(data, forKey: mapKey)
        } catch {
            defaults.removeObject(forKey: mapKey)
        }

        defaults.set(date.timeIntervalSince1970, forKey: timestampKey)

        if case .allenHeathDlive = device.audioConsoleModel {
            defaults.removeObject(forKey: "prodlink.dlive.sync.map.\(device.id.uuidString)")
            defaults.removeObject(forKey: "prodlink.dlive.sync.ts.\(device.id.uuidString)")
        }
    }

    /// Extracted from the `.onReceive(ActionNodeNotifications.appControl)` closure — inline, the
    /// guard's chained optional casts made the surrounding modifier chain too complex for the
    /// type-checker to resolve in reasonable time on some build configurations.
    private func handleAppControlNotification(_ note: Notification) {
        guard let rawValue = note.userInfo?[ActionNodeUserInfoKeys.appActionKind] as? String,
              let actionKind = DashboardGraph.AppControlActionConfig.ActionKind(rawValue: rawValue) else {
            return
        }

        let nodeId = note.userInfo?[ActionNodeUserInfoKeys.nodeId] as? UUID
        let buttonConfigId = note.userInfo?["buttonConfigId"] as? UUID
        let refreshTargetScopeRawValue = note.userInfo?[ActionNodeUserInfoKeys.refreshTargetScope] as? String
        let refreshTargetScope = AppControlRefreshDeviceOptions.TargetScope(rawValue: refreshTargetScopeRawValue ?? "")
            ?? .allDevices
        let selectedDeviceIDs = (note.userInfo?[ActionNodeUserInfoKeys.selectedDeviceIDs] as? [String] ?? [])
            .compactMap(UUID.init(uuidString:))
        let refreshDeviceOptions = AppControlRefreshDeviceOptions(
            targetScope: refreshTargetScope,
            selectedDeviceIDs: selectedDeviceIDs
        )
        performAppControlAction(
            actionKind,
            nodeId: nodeId,
            refreshDeviceOptions: refreshDeviceOptions,
            buttonConfigId: buttonConfigId
        )
    }

    private func performAppControlAction(
        _ actionKind: DashboardGraph.AppControlActionConfig.ActionKind,
        nodeId: UUID? = nil,
        refreshDeviceOptions: AppControlRefreshDeviceOptions = AppControlRefreshDeviceOptions(),
        buttonConfigId: UUID? = nil
    ) {
        switch actionKind {
        case .selectFirstTab:
            selectFirstNavigableDashboardTab()
        case .selectPreviousTab:
            selectPreviousNavigableDashboardTab()
        case .selectNextTab:
            selectNextNavigableDashboardTab()
        case .selectLastTab:
            selectLastNavigableDashboardTab()
        case .refreshPCO:
            startPCORefreshAnimation()
            if tabs.indices.contains(selectedTabIndex) {
                let tab = tabs[selectedTabIndex]
                Task {
                    _ = await pcoAutoAdvanceCoordinator.advanceIfNeeded(tab: tab, force: true)
                }
            }
        case .resyncDeviceNames:
            resyncConsoleAndWirelessDeviceNames(
                nodeId: nodeId,
                refreshDeviceOptions: refreshDeviceOptions,
                buttonConfigId: buttonConfigId
            )
        case .clearSplMeters:
            clearSplMeters(nodeId: nodeId, buttonConfigId: buttonConfigId)
        case .clearLiveTranscript:
            clearLiveTranscript(nodeId: nodeId, buttonConfigId: buttonConfigId)
        case .switchToCanvasView:
            NotificationCenter.default.post(name: .dashboardCanvasViewRequested, object: nil)
        case .switchToAutomationView:
            NotificationCenter.default.post(name: .dashboardAutomationViewRequested, object: nil)
        case .enterLiveMode:
            isLiveMode = true
        case .exitLiveMode:
            isLiveMode = false
        case .toggleLiveMode:
            isLiveMode.toggle()
        case .holdAutomations:
            AutomationRunnerCoordinator.shared.setHeld(true)
        case .resumeAutomations:
            AutomationRunnerCoordinator.shared.setHeld(false)
        case .toggleHoldAutomations:
            AutomationRunnerCoordinator.shared.toggleHeld()
        case .saveDashboard:
            NotificationCenter.default.post(name: .saveDashboardQuickRequested, object: nil)
        case .saveDashboardAs:
            NotificationCenter.default.post(name: .saveDashboardRequested, object: nil)
        case .startSplLogging:
            Task { await SPLLoggingManager.shared.startLogging() }
        case .stopSplLogging:
            Task { await SPLLoggingManager.shared.stopLogging() }
        case .toggleSplLogging:
            Task { await SPLLoggingManager.shared.toggleLogging() }
        }
    }

    private func selectTab(at requestedIndex: Int, animated: Bool = true) {
        guard !tabs.isEmpty else { return }
        let clampedIndex = min(max(0, requestedIndex), tabs.count - 1)
        guard clampedIndex != selectedTabIndex else { return }

        let tabSelectionAnimation = DashboardTabSelectionAnimation.standard
        if animated {
            withAnimation(tabSelectionAnimation) {
                selectedTabIndex = clampedIndex
            }
        } else {
            selectedTabIndex = clampedIndex
        }
    }

    private struct TabScheduleActivation {
        let tabIndex: Int
        let activationKey: String
    }

    private func evaluateTabSchedule(now: Date = .now) {
        guard isLiveMode else {
            lastObservedScheduleActivationKey = nil
            return
        }

        let activation = scheduledTabActivation(at: now)
        let activationKey = activation?.activationKey
        guard activationKey != lastObservedScheduleActivationKey else { return }

        lastObservedScheduleActivationKey = activationKey

        guard let activation else { return }
        selectTab(at: activation.tabIndex)
    }

    private func scheduledTabActivation(at now: Date) -> TabScheduleActivation? {
        for tabIndex in tabs.indices {
            let tab = tabs[tabIndex]
            guard tab.lanMirrorShareId == nil,
                  tab.tabScheduleEnabled else { continue }

            for rule in tab.tabScheduleRules {
                guard let windowStart = scheduledWindowStart(for: rule, at: now) else { continue }
                let activationKey = "\(tab.id.uuidString)|\(rule.id.uuidString)|\(Int(windowStart.timeIntervalSince1970))"
                return TabScheduleActivation(tabIndex: tabIndex, activationKey: activationKey)
            }
        }

        return nil
    }

    private func scheduledWindowStart(for rule: DashboardTabScheduleRule, at now: Date) -> Date? {
        let selectedWeekdays = Set(rule.weekdays.filter { (1...7).contains($0) })
        guard !selectedWeekdays.isEmpty else { return nil }

        let calendar = Calendar(identifier: .gregorian)
        let weekday = calendar.component(.weekday, from: now)
        let startOfToday = calendar.startOfDay(for: now)
        let minutesNow = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)

        if rule.isAllDay {
            guard selectedWeekdays.contains(weekday) else { return nil }
            return startOfToday
        }

        let clampedStart = max(0, min(rule.startMinutes, (24 * 60) - 1))
        let clampedEnd = max(0, min(rule.endMinutes, (24 * 60) - 1))

        if clampedStart == clampedEnd {
            guard selectedWeekdays.contains(weekday) else { return nil }
            return calendar.date(byAdding: .minute, value: clampedStart, to: startOfToday)
        }

        if clampedStart < clampedEnd {
            guard selectedWeekdays.contains(weekday),
                  minutesNow >= clampedStart,
                  minutesNow < clampedEnd else { return nil }
            return calendar.date(byAdding: .minute, value: clampedStart, to: startOfToday)
        }

        if minutesNow >= clampedStart, selectedWeekdays.contains(weekday) {
            return calendar.date(byAdding: .minute, value: clampedStart, to: startOfToday)
        }

        guard minutesNow < clampedEnd,
              let previousDay = calendar.date(byAdding: .day, value: -1, to: startOfToday) else {
            return nil
        }

        let previousWeekday = calendar.component(.weekday, from: previousDay)
        guard selectedWeekdays.contains(previousWeekday) else { return nil }
        return calendar.date(byAdding: .minute, value: clampedStart, to: previousDay)
    }

    private func disableWebpageViewportBypass() {
        isWebpageViewportBypassActive = false
        webpageViewportBypassModuleID = nil
    }

    private func syncWebpageViewportBypassSelectionState() {
        guard isWebpageViewportBypassActive,
              let moduleID = webpageViewportBypassModuleID else {
            return
        }

        guard selectedTileIDs.contains(where: { selectedTileID in
            tileContainsModule(selectedTileID, moduleID: moduleID)
        }) else {
            disableWebpageViewportBypass()
            return
        }
    }

    private func tileContainsModule(_ tileID: UUID, moduleID: UUID) -> Bool {
        guard tabs.indices.contains(selectedTabIndex),
              let tile = tabs[selectedTabIndex].tiles.first(where: { $0.id == tileID }),
              let modules = tile.modules else {
            return false
        }

        return modules.contains(where: { $0.id == moduleID })
    }

    private func refreshPCOModulesForSelectedTab() {
        guard tabs.indices.contains(selectedTabIndex) else { return }

        var tab = tabs[selectedTabIndex]

        for tileIndex in tab.tiles.indices {
            // Skip hidden tiles entirely so we don't waste work refreshing modules
            // for tiles that are not visible on the dashboard.
            if tab.tiles[tileIndex].isHidden {
                continue
            }

            // Next, refresh any person / PCO modules on this tile.
            if var modules = tab.tiles[tileIndex].modules {
                var changedModules = false

                for moduleIndex in modules.indices {
                    switch modules[moduleIndex].kind {
                    case .pcoRundown:
                        // Bump the kind to itself to ensure SwiftUI sees a change and re-renders,
                        // in case the view caches anything based on the module identity.
                        let kind = modules[moduleIndex].kind
                        modules[moduleIndex].kind = kind
                        changedModules = true

                    case .person(let personModel):
                        // Re-resolve the person model from the current PCO configuration
                        // so that changes to service / plan reflect in the tile.
                        let resolved = tab.resolvedPersonModel(personModel)
                        modules[moduleIndex].kind = .person(resolved)
                        changedModules = true

                    default:
                        break
                    }
                }

                if changedModules {
                    tab.tiles[tileIndex].modules = modules
                }
            }
        }

        tabs[selectedTabIndex] = tab
        saveTabs()
    }

}

// MARK: - Selection action toolbar (isolated from root body's invalidation)

/// Wraps the selection action toolbar so only this small view re-renders as
/// live drag deltas change, instead of the entire root body.
///
/// `DashboardRootView.body` used to compute the selection's live bounding
/// rect directly (via `selectedTilesBoundingRect()`/`liveDragDelta(for:)`),
/// which read `interactionSession.draggedTileID`/`draggedTileDelta`/
/// `groupDragFollowerIDs`/`groupDragDelta` -- all written every gesture
/// frame. Under `@Observable`, any body that reads those properties becomes
/// a dependent of every drag-frame write, so a single-tile drag was
/// re-running the entire ~10k-line root body every frame. Isolating the read
/// here means a drag frame only re-renders this small view; the root body
/// only supplies `committedSelectedRects`, which change at selection/layout
/// frequency, not gesture frequency.
private struct DashboardSelectionActionToolbarHost: View {
    let session: DashboardTileInteractionSession
    /// Read here and not in the root body, so opening a tile doesn't redraw that.
    let foldState: TileFoldState
    /// Committed (non-live) rects for every currently selected tile, in
    /// canvas coordinates -- i.e. `tile.offset`/effective size with no live
    /// drag delta applied. Plain values computed by the parent from
    /// `tabs`/`selectedTileIDs`, neither of which changes at gesture
    /// frequency.
    let committedSelectedRects: [UUID: SelectedTileRects]
    let selectedTileIDs: Set<UUID>
    let canvasViewportZoom: CGFloat
    let canvasViewportPan: CGSize
    /// How far the main toolbar reaches into the canvas from the top, in screen
    /// points (`SelectionToolbarPlacement.topInset`).
    let mainToolbarInset: CGFloat
    let onApplyFractionRegion: (CanvasFractionRegion) -> Void
    let onFill: (DistributeAxis) -> Void

    /// The live, uncommitted translation currently being applied to `tileID`
    /// during an active drag -- either as the tile the cursor is directly
    /// on, or as a group-drag follower -- so this toolbar can track the
    /// tile in real time instead of freezing until the drag commits.
    private func liveDragDelta(for tileID: UUID) -> CGSize {
        if session.draggedTileID == tileID {
            return session.draggedTileDelta
        }
        if session.groupDragFollowerIDs.contains(tileID) {
            return session.groupDragDelta
        }
        return .zero
    }

    /// All currently-selected tiles together, in canvas coordinates, with live
    /// drag deltas applied. `nil` when nothing is selected, which hides the
    /// toolbar entirely.
    private var selectionArea: TileSelectionArea? {
        TileSelectionArea(
            tiles: committedSelectedRects.filter { selectedTileIDs.contains($0.key) },
            openTileIDs: foldState.openTileIDs,
            movedBy: liveDragDelta
        )
    }

    var body: some View {
        if let area = selectionArea {
            let flipBelow = SelectionToolbarPlacement.shouldFlipBelow(
                selectionRect: area.shown,
                viewportZoom: canvasViewportZoom,
                viewportPanY: canvasViewportPan.height,
                topInset: mainToolbarInset
            )

            SelectionActionToolbarView(
                selectionRect: area.full,
                shownRect: area.shown,
                selectedTileCount: committedSelectedRects.count,
                viewportZoom: canvasViewportZoom,
                shouldFlipBelow: flipBelow,
                onApplyFractionRegion: onApplyFractionRegion,
                onFill: onFill
            )
            .scaleEffect(canvasViewportZoom, anchor: .topLeading)
            .offset(canvasViewportPan)
            .zIndex(10_001) // above guidesLayer (10_000)
        }
    }
}

// MARK: - Layout-aware scaling (so scaled views affect layout)

private struct MeasuredSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        // Prefer the largest non-zero measurement.
        if next.width * next.height > value.width * value.height {
            value = next
        }
    }
}

private struct DashboardLiveModeChromeView: View {
    let tabItems: [DashboardRootView.NavigableDashboardTabItem]
    let selectedTabID: String?
    let selectedTitle: String
    let canSelectPreviousTab: Bool
    let canSelectNextTab: Bool
    let onSelectTab: (DashboardRootView.NavigableDashboardTabItem) -> Void
    let onSelectPreviousTab: () -> Void
    let onSelectNextTab: () -> Void
    let onToggleLiveMode: () -> Void
    let onShowTabSettings: () -> Void
    let onShowRosters: () -> Void
    let onShowSettings: () -> Void
    let onInteractionBegan: () -> Void
    let onInteractionEnded: () -> Void
    let isGraphMode: Bool
    let onToggleGraphCanvas: () -> Void

    @State private var isMorePopoverPresented = false
    @State private var isTabPickerPresented = false

    private var iconScale: Image.Scale { .medium }

    /// Buttons are finger-sized everywhere: Live Mode runs on touch monitors and iPads (U2).
    private let buttonSize = LiveModeChromeLayout.controlSize

    private var barFont: Font {
        #if os(iOS)
        .system(size: 15, weight: .semibold, design: .rounded)
        #else
        .system(size: 13, weight: .semibold, design: .rounded)
        #endif
    }

    private func shortcutHelp(_ title: String, _ shortcut: String) -> String {
        #if os(macOS)
        "\(title) (\(shortcut))"
        #else
        title
        #endif
    }

    var body: some View {
        HStack(spacing: LiveModeChromeLayout.controlSpacing) {
            // "1 offline" in Live Mode too, where it matters most; only there while something is
            // offline or a send failed. Wireless receivers are only checked in Live Mode, so
            // this is the one place they can show.
            ConnectionHealthPill(height: buttonSize, font: barFont) { isPresented in
                if isPresented { onInteractionBegan() } else { onInteractionEnded() }
            }

            // Far from the Live pill, so reaching for one never presses the other.
            HoldAutomationsButton(size: buttonSize, font: barFont) { isPresented in
                if isPresented { onInteractionBegan() } else { onInteractionEnded() }
            }
                .padding(.trailing, LiveModeChromeLayout.controlSpacing)

            Button(action: interactionWrapped(onSelectPreviousTab)) {
                Image(systemName: "chevron.left")
                    .imageScale(iconScale)
                    .frame(width: buttonSize, height: buttonSize)
                    .liveModeToolbarIconChrome()
            }
            .buttonStyle(.plain)
            .disabled(!canSelectPreviousTab)
            .opacity(canSelectPreviousTab ? 1.0 : 0.35)
            .help(shortcutHelp("Previous Tab", "⌘["))
            .accessibilityLabel("Previous Tab")

            tabPickerButton

            Button(action: interactionWrapped(onSelectNextTab)) {
                Image(systemName: "chevron.right")
                    .imageScale(iconScale)
                    .frame(width: buttonSize, height: buttonSize)
                    .liveModeToolbarIconChrome()
            }
            .buttonStyle(.plain)
            .disabled(!canSelectNextTab)
            .opacity(canSelectNextTab ? 1.0 : 0.35)
            .help(shortcutHelp("Next Tab", "⌘]"))
            .accessibilityLabel("Next Tab")

            moreButton
                // Clear space (not hit area) so a finger that lands a little off ⋯ can't
                // exit Live Mode.
                .padding(.trailing, LiveModeChromeLayout.moreToLiveGap - LiveModeChromeLayout.controlSpacing)

            // The same Live pill that entered Live Mode, now lit: it shows you're on air
            // and pressing it exits.
            LiveModePill(
                isLive: true,
                height: buttonSize,
                minWidth: buttonSize,
                font: barFont,
                action: interactionWrapped(onToggleLiveMode)
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .liveModePillSurface()
        .frame(maxWidth: 580)
    }

    /// The current tab's name; opens a list of tabs. A Button + popover rather than a Menu,
    /// for the same touch-screen reasons as ⋯ below.
    private var tabPickerButton: some View {
        Button {
            isTabPickerPresented.toggle()
        } label: {
            HStack(spacing: 8) {
                Text(selectedTitle)
                    .font(barFont)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 170, minHeight: buttonSize)
            .background(Color.primary.opacity(0.08), in: Capsule(style: .continuous))
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tab, \(selectedTitle)")
        .accessibilityHint("Shows the list of tabs")
        .popover(isPresented: $isTabPickerPresented, arrowEdge: .top) {
            tabPickerContent
        }
        // Keeps the bar from auto-hiding while the list is open.
        .onChange(of: isTabPickerPresented) { _, isPresented in
            if isPresented {
                onInteractionBegan()
            } else {
                onInteractionEnded()
            }
        }
    }

    private var tabPickerContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(tabItems) { item in
                        LiveModeTabPickerRow(
                            title: item.title,
                            isSelected: item.id == selectedTabID,
                            minHeight: buttonSize
                        ) {
                            isTabPickerPresented = false
                            interactionWrapped { onSelectTab(item) }()
                        }
                        .id(item.id)
                    }
                }
                .padding(6)
            }
            .frame(minWidth: 240, maxHeight: 440)
            .fixedSize(horizontal: false, vertical: true)
            .onAppear {
                if let selectedTabID {
                    proxy.scrollTo(selectedTabID, anchor: .center)
                }
            }
        }
    }

    /// ⋯ with the occasional tasks. A Button + popover, not a Menu: on a touch screen the
    /// Menu (with the drag gesture it needed to keep the bar up) often didn't open, and a
    /// tap on it could land on the Live pill beside it and exit Live Mode. Both edit
    /// toolbars moved off Menu for the same reason.
    private var moreButton: some View {
        Button {
            isMorePopoverPresented.toggle()
        } label: {
            Image(systemName: "ellipsis")
                .imageScale(iconScale)
                .frame(width: buttonSize, height: buttonSize)
                .liveModeToolbarIconChrome()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More")
        .help("Tab Settings, Rosters, Settings and the view switch")
        .popover(isPresented: $isMorePopoverPresented, arrowEdge: .top) {
            morePopoverContent
        }
        // Keeps the bar from auto-hiding while the popover is open.
        .onChange(of: isMorePopoverPresented) { _, isPresented in
            if isPresented {
                onInteractionBegan()
            } else {
                onInteractionEnded()
            }
        }
    }

    /// Same items, names and icons as the edit toolbar's ⋯ menu, plus the view switch
    /// (rare during a live service, so it lives here rather than in the bar).
    private var morePopoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolbarPopoverMenuRow(
                title: isGraphMode ? "Switch to Canvas View" : "Switch to Automation View",
                systemImage: isGraphMode ? "square.grid.2x2" : "point.3.connected.trianglepath.dotted",
                minHeight: buttonSize
            ) {
                runFromMorePopover(onToggleGraphCanvas)
            }
            Divider()
                .padding(.vertical, 4)
                .padding(.horizontal, 6)
            ToolbarPopoverMenuRow(
                title: "Tab Settings…",
                systemImage: "slider.horizontal.below.rectangle",
                minHeight: buttonSize
            ) {
                runFromMorePopover(onShowTabSettings)
            }
            ToolbarPopoverMenuRow(
                title: "Rosters…",
                systemImage: DashboardSystemImage.name("list.dash.badge.ellipsis"),
                minHeight: buttonSize
            ) {
                runFromMorePopover(onShowRosters)
            }
            ToolbarPopoverMenuRow(
                title: "Settings…",
                systemImage: "gearshape",
                minHeight: buttonSize
            ) {
                runFromMorePopover(onShowSettings)
            }
        }
        .padding(6)
        .frame(minWidth: 240)
    }

    /// Closes the popover first; the actions open sheets, which can't present while it's up.
    private func runFromMorePopover(_ action: @escaping () -> Void) {
        isMorePopoverPresented = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            interactionWrapped(action)()
        }
    }

    private func interactionWrapped(_ action: @escaping () -> Void) -> () -> Void {
        {
            onInteractionBegan()
            action()
            onInteractionEnded()
        }
    }
}

/// One tab in the Live Mode tab list: a finger-tall row with a checkmark on the current
/// tab, and a hover highlight like a native menu item.
private struct LiveModeTabPickerRow: View {
    let title: String
    let isSelected: Bool
    let minHeight: CGFloat
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .opacity(isSelected ? 1 : 0)
                    .frame(width: 18, alignment: .center)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 16)
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct LiveModeToolbarIconChrome: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
            #if os(macOS)
            content
                .background(
                    Circle()
                        .fill(.regularMaterial)
                        .opacity(0.85)
                )
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.12), lineWidth: 0.6)
                        .allowsHitTesting(false)
                )
            #else
            content
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.18),
                                    Color.white.opacity(0.10),
                                    Color.white.opacity(0.04)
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
            #endif
        } else {
            content
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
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
    func liveModeToolbarIconChrome() -> some View {
        modifier(LiveModeToolbarIconChrome())
    }

    @ViewBuilder
    func liveModePillSurface() -> some View {
        if #available(iOS 26.0, macOS 26.0, *) {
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
        } else {
            self
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(.regularMaterial)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.12))
                        .allowsHitTesting(false)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(Color.black.opacity(0.04), lineWidth: 1)
                        .allowsHitTesting(false)
                )
        }
    }
}


// MARK: - Autosave Announcement

private struct AutosaveAnnouncementView: View {
    @Binding var fileAutosaveEnabled: Bool
    let onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // Icon
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.12))
                    .frame(width: 64, height: 64)
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.top, 32)
            .padding(.bottom, 16)

            Text("Auto-Save is Now On")
                .font(.title3.weight(.semibold))
                .padding(.bottom, 8)

            Text("Relay now automatically saves your dashboards as you work — as long as the file has been saved at least once.\n\nYou can turn this off below or any time in Settings.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
                .padding(.bottom, 24)

            Divider()

            // Inline toggle
            Toggle(isOn: $fileAutosaveEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Auto-Save")
                        .font(.subheadline.weight(.medium))
                    Text("Save changes automatically when a file is open")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 14)

            Divider()

            Button {
                onDismiss()
            } label: {
                Text("Got It")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Asks which version of a synced tab to keep after it was edited on both sides of a lost connection.
private struct SyncConflictView: View {
    let tabName: String
    let hostName: String
    let hostEditedAt: Date
    let editedHereAt: Date
    let onUseHost: () -> Void
    let onKeepMine: () -> Void
    let onLater: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.triangle.branch")
                .font(.system(size: 40))
                .foregroundStyle(Color.orange)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text("\u{201C}\(tabName)\u{201D} was edited on both computers")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text("They lost their connection for a while. Choose the version every computer should use. The other one is replaced.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    Text("This computer\u{2019}s version")
                    Text("edited \(editedHereAt, format: .dateTime.weekday().hour().minute())")
                }
                GridRow {
                    Text("\(hostName)\u{2019}s version")
                    Text("edited \(hostEditedAt, format: .dateTime.weekday().hour().minute())")
                }
            }
            .font(.callout)
            .monospacedDigit()

            VStack(spacing: 8) {
                Button("Use \(hostName)\u{2019}s Version") { onUseHost() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("Keep This Computer\u{2019}s Version") { onKeepMine() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("Decide Later") { onLater() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }

            Text("Until you choose, this tab stays as it is here and gets no changes from \(hostName). To choose later, open the tab\u{2019}s menu and pick Reconnect to \(hostName).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SyncOrphanBanner: View {
    let tabName: String
    let hostName: String
    let hostStopped: Bool
    let canReconnect: Bool
    let onReconnect: () -> Void
    let onWait: () -> Void
    let onKeep: () -> Void
    let onRemove: () -> Void

    private var host: String { SharedTabWording.computer(hostName) }

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: hostStopped ? "stop.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(hostStopped ? Color.red : Color.orange)
                .padding(.top, 8)

            VStack(spacing: 6) {
                Text(hostStopped
                     ? "\(host) stopped sharing \u{201C}\(tabName)\u{201D}"
                     : "\u{201C}\(tabName)\u{201D} lost its connection to \(host)")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                Text(hostStopped
                     ? "The tab won\u{2019}t get any more changes. Keep a copy or remove it."
                     : (canReconnect
                        ? "It\u{2019}s back on the network. Reconnect, or keep a copy that no longer updates."
                        : "Wait, and the tab updates again when \(host) is back."))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 8) {
                if canReconnect {
                    Button("Reconnect") { onReconnect() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                } else if !hostStopped {
                    Button("Wait for \(host)") { onWait() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                }
                Button("Keep a Copy") { onKeep() }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity)
                Button("Remove") { onRemove() }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(24)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
    }
}

#if os(iOS)
/// Keeps the iPad canvas focused for a hardware keyboard (taking it back when editing in a
/// text field ends or the selection changes) and hands it ⌘A / ⌘C / ⌘X / ⌘V.
private struct CanvasHardwareKeyboardCommands: ViewModifier {
    let isFocused: FocusState<Bool>.Binding
    let isEnabled: Bool
    let selectionCount: Int
    /// "a", "c", "x" or "v"; returns whether it acted.
    let onCommand: (String) -> Bool

    func body(content: Content) -> some View {
        content
            .focusable(isEnabled)
            .focused(isFocused)
            .onKeyPress(characters: CharacterSet(charactersIn: "aAcCxXvV"), phases: .down) { press in
                guard isEnabled, press.modifiers.contains(.command) else { return .ignored }
                return onCommand(press.characters.lowercased()) ? .handled : .ignored
            }
            .onChange(of: isEnabled, initial: true) { _, enabled in
                if enabled { isFocused.wrappedValue = true }
            }
            .onChange(of: selectionCount) { _, _ in
                if isEnabled { isFocused.wrappedValue = true }
            }
    }
}
#endif
