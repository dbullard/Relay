//
//  GraphDashboardView.swift
//  Relay
//
//  Created by David Bullard on 1/2/26.
//


#if canImport(SwiftUI)
import SwiftUI
#endif
import Foundation
import CryptoKit
import Combine
#if os(macOS)
import AppKit
#endif

/// Graph view for a Dashboard tab.
/// Nodes are module-group nodes (e.g. all Person modules) plus graph-only console nodes.

struct GraphDashboardView: View {
@Binding var tab: DashboardTab
    var isLiveMode: Bool
    var lanPeers: [LANSharedTabsService.Peer] = []
    var lanNotificationsEnabled: Bool = false
/// Frozen snapshot of external devices captured by the parent view.
/// The graph should not observe the live store directly because frequent
/// device/wireless publishes can invalidate the entire automation canvas.
var externalDevicesSnapshot: [ExternalDeviceConfig] = []

/// Frozen snapshot of the canvas tiles/modules captured when entering Graph mode.
/// Graph view must NOT read live `tab.tiles`.
var tilesSnapshot: [DashboardTileModel] = []
/// Frozen snapshot of the dashboard's other tabs that share this automation board, captured
/// with `tilesSnapshot`. Their canvas-backed nodes appear here too, labelled with their tab.
var otherBoardTabs: [GraphBoardTab] = []
/// The tab whose Word Trigger node holds the rules standalone Word Trigger nodes share
/// (`GraphBoardTabs.wordTriggerConfigTabId`). Nil: this tab.
var wordTriggerConfigTabId: UUID? = nil
/// Frozen snapshot of the Planning Center rundown (service order) captured when entering Graph mode.
/// Used for snapshot creation/rename workflows; graph view should not query live PCO.
var pcoRundownSnapshotTitles: [String] = []

/// Called whenever tab.graph changes so the parent can schedule an autosave.
var onGraphChanged: (() -> Void)? = nil

/// Called when a running automation changes a result in tab.graph (a Counter, Toggle, Latch,
/// Sequence or variable value), so the parent saves it too.
var onAutomationResultChanged: (() -> Void)? = nil

/// Hands the node list to the overview panel and takes its requests. Nil when there is no panel.
var overviewStore: GraphOverviewStore? = nil

    // Always-on automation runtime (needed for OSC triggers in Graph mode)
@StateObject private var automationRuntime = GraphAutomationRuntime.shared

// MARK: - NotificationCenter bridge (keeps SwiftUI body type-checker happy)

@StateObject private var notificationHub = GraphDashboardNotificationHub()
@StateObject private var runtimeCoordinator = GraphDashboardRuntimeCoordinator()
@StateObject private var smartLightProfilesStore = SmartLightProfilesStore.shared
@State private var isBatchDeletingNodes: Bool = false
@StateObject private var undoProxy = GraphDashboardUndoProxy()
/// Bumped when an undo/redo restores the graph, so the *live* view rebuilds its caches.
/// The undo proxy's closures hold a copy of this view from `onAppear`, whose plain
/// properties (`tilesSnapshot`, rundown titles) can be stale: the graph is prewarmed before
/// the flip to Automation, while the tiles snapshot is still empty. Rebuilding from that copy
/// dropped canvas-backed nodes (e.g. a Time tile's trigger) after Undo/Redo.
@State private var graphUndoRestoreTick: Int = 0
#if os(macOS)
@Environment(\.prodLinkIsWorkEnabled) private var isWorkEnabled
#else
private let isWorkEnabled: Bool = true
#endif
/// True when the graph was built ahead of a flip to Automation (`.relayPrewarmAutomationView`),
/// so the ~300 ms build happens before the flip animation instead of during it. Cleared when
/// the graph is hidden again, which unmounts it: a hidden mounted graph keeps re-rendering on
/// every document change.
@State private var hasMountedGraphContent: Bool = false
@Environment(\.undoManager) private var undoManager
    
// Drag state
@State private var dragStartByTileId: [UUID: CGPoint] = [:]
@State private var dragGrabOffsetByTileId: [UUID: CGPoint] = [:]
/// Start positions of the other selected nodes moving with the dragged one.
@State private var dragCompanionStartsByTileId: [UUID: CGPoint] = [:]
// Pan/zoom, live drag positions, the in-progress link line and the marquee live in this
// store instead of @State so per-event updates don't re-run this entire body.
// See GraphInteractionStore.
@State private var interaction = GraphInteractionStore()
/// Link roles and names shared by every node's "Connect to…" list in one render; see
/// `connectTargets(from:)`. Reset whenever the graph content is rebuilt.
@State private var connectTargetsMemo = GraphConnectTargetsMemo()
/// Per-node lookup tables (node kind, backing canvas group, canvas Button module), each
/// rebuilt only when the arrays it comes from change. See `instanceGroupKeys(_:)`.
@State private var nodeLookup = GraphNodeLookupIndex()

/// Cache the last non-empty module groups so brief/transitionary empty snapshots
/// (e.g. during a flip) don't visually drop nodes.
@State private var cachedModuleGroups: [ModuleGroup] = []
/// Canvas-backed groups from `otherBoardTabs`, rebuilt with `cachedModuleGroups`.
@State private var cachedOtherTabModuleGroups: [ModuleGroup] = []
// Cache: derived PCO team options (avoid recompute during SwiftUI updates)
@State private var cachedPeopleTeamOptionsFromTab: [String] = []
@State private var cachedSynthesizedPeopleMembersFromPCO: [ModuleMember] = []
// Add-node UI (graph-only module-group nodes)
@State private var showAddNodePopover: Bool = false
@State private var addNodeSearchText: String = ""
@State private var addNodeSelectedCategory: String = "All"
@State private var addNodeHelpMessage: AddNodeHelpContent? = nil
@State private var destinationPickerState: DestinationPickerState? = nil
@State private var showPeopleNameSettingsNodeId: UUID? = nil
@FocusState private var addNodeSearchIsFocused: Bool
// Link-drag state (source -> destination)
@State private var linkingFromNodeId: UUID? = nil
private var linkingFromPoint: CGPoint? {
    get { interaction.untrackedLinkingFromPoint }
    nonmutating set { interaction.setLinkingFromPoint(newValue) }
}
private var linkingCurrentPoint: CGPoint? {
    get { interaction.untrackedLinkingCurrentPoint }
    nonmutating set { interaction.setLinkingCurrentPoint(newValue) }
}
@State private var hoverReceiverNodeId: UUID? = nil
@State private var hoverInvalidReceiverNodeId: UUID? = nil
@State private var currentRepeaterOutputIndex: Int = 0
@State private var currentConditionOutputBranch: GraphAutomationTraversal.UtilityBranch = .`true`
@State private var currentToggleOutputIsOn: Bool = true
@State private var currentSequenceOutputStep: Int = 0
@State private var currentSmartLightOutputKind: String = "success"
@State private var currentWordTriggerRuleId: UUID = UUID()
@State private var currentButtonOutputConfigId: UUID? = nil
/// Where the open Add Node overlay puts its node (the double-click spot, or the end of a
/// wire dropped on empty canvas) and, for a dropped wire, the output to link it from.
/// Nil: the middle of the view.
@State private var pendingAddNodeAnchor: PendingAddNodeAnchor? = nil
/// True while `commitAddNode` links the node it just added, so the link is part of the
/// "Add Node" undo step instead of a step of its own.
@State private var isLinkingAddedNode: Bool = false
/// Row the arrow keys have moved to in the Add Node list; Return adds it.
@State private var addNodeHighlightedIndex: Int = 0
/// Nodes added most recently, newest first, comma-separated group keys.
@AppStorage("relay.graph.recentAddNodeKeys") private var recentAddNodeKeysStorage: String = ""

// MARK: - Marquee selection (Graph)

private var isMarqueeSelecting: Bool {
    get { interaction.untrackedIsMarqueeSelecting }
    nonmutating set { interaction.setMarqueeSelecting(newValue) }
}
private var marqueeStart: CGPoint? {
    get { interaction.untrackedMarqueeStart }
    nonmutating set { interaction.setMarqueeStart(newValue) }
}
private var marqueeCurrent: CGPoint? {
    get { interaction.untrackedMarqueeCurrent }
    nonmutating set { interaction.setMarqueeCurrent(newValue) }
}
@State private var isNodeDragging: Bool = false
@State private var selectedGraphNodeIds: Set<UUID> = []
@State private var suppressNextBackgroundTap: Bool = false
@State private var didInstallSendAllListenerInGraph: Bool = false
@FocusState private var graphIsFocused: Bool

@State private var measuredNodeSizes: [UUID: CGSize] = [:]
/// Nodes just added (Add Node, paste) that haven't been measured yet. They were placed
/// with a guessed size, so their first measurement re-checks them for overlaps.
@State private var unmeasuredAddedNodeIds: Set<UUID> = []
/// The node being dragged when it has no links, so dropping it on a wire can insert it there.
@State private var wireInsertDragNodeId: UUID?
/// Last pointer position over the graph (view points), for pasting at the pointer.
@State private var graphPointer = CanvasPointerTracker()
@State private var proPresenterTriggerErrors: [UUID: String] = [:]
@State private var appControlErrors: [UUID: String] = [:]
@State private var appControlRunningNodeIds: Set<UUID> = []
@State private var smartLightErrors: [UUID: String] = [:]
@State private var conditionMismatchErrors: [UUID: String] = [:]
@State private var smartLightRunningNodeIds: Set<UUID> = []
@State private var consoleActionErrors: [UUID: String] = [:]
@State private var consoleActionRunningNodeIds: Set<UUID> = []
/// Last run result per action node (OSC/HTTP/MIDI/Shure/Sennheiser), from
/// `ActionNodeNotifications.runStatusChanged`.
@State private var actionRunStatuses: [UUID: GraphActionRunStatus] = [:]
/// A Test/Run waiting for a yes because Live Mode is on.
@State private var pendingLiveConfirmation: GraphLiveConfirmation? = nil
/// Why the last link drop was refused, shown briefly at the bottom of the canvas.
@State private var linkRejectionMessage: String? = nil
/// Nodes that can't receive a link from the node being dragged from; dimmed during the drag.
@State private var linkDragIncompatibleNodeIds: Set<UUID> = []
@Environment(\.accessibilityReduceMotion) private var reduceMotion
@State private var conditionComparisonTextDraftByNodeId: [UUID: String] = [:]
@State private var editingConditionComparisonNodeIds: Set<UUID> = []
@State private var showTriggerSendMigrationAlert: Bool = false
@AppStorage("relay.didShowTriggerSendMigrationNotice") private var didShowMigrationNotice: Bool = false
@State private var pendingGraphEditUndoBefore: Data? = nil
@State private var pendingGraphEditActionName: String? = nil
@State private var pendingGraphEditWorkItem: DispatchWorkItem? = nil
@State private var nodeSizePreferenceWorkItem: DispatchWorkItem? = nil
@State private var pendingCacheRefreshWorkItem: DispatchWorkItem? = nil
@State private var stableUUIDByKey: [String: UUID] = [:]
/// Caches decoded VistaPCORundownItem per packed string — avoids a new JSONDecoder + NSMutableDictionary
/// allocation on every buildGroups call. Same pattern as stableUUIDByKey.
@State private var rundownItemCache: [String: VistaPCORundownItem?] = [:]
/// True while a rebuild of the overview panel's node list is queued for the next run loop.
@State private var isOverviewPublishScheduled: Bool = false


private struct AddNodeHelpContent: Equatable {
    let title: String
    let message: String
}

/// Where a node added from the Add Node overlay goes, and the output to link it from.
private struct PendingAddNodeAnchor {
    /// Graph-space point: the double-click spot, or the end of the dropped wire.
    var graphPoint: CGPoint
    var link: PendingAddNodeLink?
}

/// The output a wire was dropped from, copied before the drag handler resets it.
private struct PendingAddNodeLink {
    let fromNodeId: UUID
    let repeaterOutputIndex: Int
    let conditionBranch: GraphAutomationTraversal.UtilityBranch
    let toggleIsOn: Bool
    let sequenceStep: Int
    let smartLightKind: String
    let wordTriggerRuleId: UUID
    let buttonConfigId: UUID?
}

#if os(macOS)
private struct GraphDeleteKeyMonitor: NSViewRepresentable {
    /// Checked when the key is pressed, not when the view renders: a value captured at
    /// render time could still be `true` after the user clicked into a node's text field,
    /// so Backspace there deleted the selected node instead of a character.
    let isEnabled: () -> Bool
    let onDelete: () -> Void
    /// ⌘A (select all) and arrow keys (nudge the selection). Checked at key time like `isEnabled`.
    var isNavigationEnabled: () -> Bool = { false }
    var onSelectAll: () -> Void = {}
    /// Direction (-1/0/1 per axis) and whether Shift is held.
    var onNudge: (_ dx: CGFloat, _ dy: CGFloat, _ shift: Bool) -> Void = { _, _, _ in }
    /// ⌘C / ⌘X / ⌘V. Returns whether it acted, so an unhandled key still reaches the menu.
    var onClipboard: (DashboardClipboardCommand) -> Bool = { _ in false }

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onDelete: onDelete)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.installMonitor()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onDelete = onDelete
        context.coordinator.isNavigationEnabled = isNavigationEnabled
        context.coordinator.onSelectAll = onSelectAll
        context.coordinator.onNudge = onNudge
        context.coordinator.onClipboard = onClipboard
        context.coordinator.hostView = nsView
        context.coordinator.installMonitor()
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.removeMonitor()
    }

    final class Coordinator {
        var isEnabled: () -> Bool
        var onDelete: () -> Void
        var isNavigationEnabled: () -> Bool = { false }
        var onSelectAll: () -> Void = {}
        var onNudge: (CGFloat, CGFloat, Bool) -> Void = { _, _, _ in }
        var onClipboard: (DashboardClipboardCommand) -> Bool = { _ in false }
        weak var hostView: NSView?
        private var localMonitor: Any?

        init(isEnabled: @escaping () -> Bool, onDelete: @escaping () -> Void) {
            self.isEnabled = isEnabled
            self.onDelete = onDelete
        }

        func installMonitor() {
            guard localMonitor == nil else { return }
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self else { return event }
                if self.handleNavigationKey(event) { return nil }
                guard self.isEnabled() else { return event }
                if event.keyCode == 51 || event.keyCode == 117 {
                    self.onDelete()
                    return nil
                }
                return event
            }
        }

        /// ⌘A and arrows, only for key presses in the graph's own window with no sheet up.
        private func handleNavigationKey(_ event: NSEvent) -> Bool {
            guard let window = hostView?.window, event.window === window,
                  window.attachedSheet == nil, isNavigationEnabled() else { return false }
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" {
                onSelectAll()
                return true
            }
            if modifiers == .command {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": return onClipboard(.copy)
                case "x": return onClipboard(.cut)
                case "v": return onClipboard(.paste)
                default: break
                }
            }
            guard modifiers.isSubset(of: [.shift]) else { return false }
            let shift = modifiers.contains(.shift)
            switch event.keyCode {
            case 123: onNudge(-1, 0, shift)
            case 124: onNudge(1, 0, shift)
            case 125: onNudge(0, 1, shift)
            case 126: onNudge(0, -1, shift)
            default: return false
            }
            return true
        }

        func removeMonitor() {
            if let localMonitor {
                NSEvent.removeMonitor(localMonitor)
                self.localMonitor = nil
            }
        }

        deinit {
            removeMonitor()
        }
    }
}

private func isGraphTextInputActive() -> Bool {
    if addNodeSearchIsFocused || CommandPalettePresence.isOpen {
        return true
    }

    guard let responder = NSApp.keyWindow?.firstResponder else {
        return false
    }

    return responder is NSTextView
}

private func dismissGraphTextInput() {
    finalizePendingGraphEditUndo()
    addNodeSearchIsFocused = false
    if NSApp.keyWindow?.firstResponder is NSTextView {
        NSApp.keyWindow?.makeFirstResponder(nil)
    }
}

/// Whether the click being handled landed in a text input (an NSTextView-backed field or
/// a SwiftUI TextField's field editor). Uses the live mouse position rather than
/// `NSApp.currentEvent`, which isn't reliably the mouse event when a SwiftUI tap gesture
/// ends.
private func currentClickLandedInTextInput() -> Bool {
    guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return false }
    let mouseInWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)

    // AppKit makes the clicked field first responder on mouse-down, before the tap
    // gesture ends on mouse-up. If that text input is under the mouse, the click was in it.
    if let responder = window.firstResponder as? NSView, responder is NSText || responder is NSTextField {
        var candidates: [NSView] = [responder]
        if let scrollView = responder.enclosingScrollView { candidates.append(scrollView) }
        if let fieldEditor = responder as? NSTextView, let owner = fieldEditor.delegate as? NSView {
            candidates.append(owner)
        }
        for view in candidates {
            let frameInWindow = view.convert(view.bounds, to: nil).insetBy(dx: -4, dy: -4)
            if frameInWindow.contains(mouseInWindow) { return true }
        }
    }

    // Fallback: hit-test the window. hitTest(_:) takes a point in the receiver's
    // superview's coordinates.
    guard let contentView = window.contentView else { return false }
    let point = contentView.superview?.convert(mouseInWindow, from: nil) ?? mouseInWindow
    var view = contentView.hitTest(point)
    while let current = view {
        if current is NSText || current is NSTextField { return true }
        if let scrollView = current as? NSScrollView, scrollView.documentView is NSText { return true }
        if let clipView = current as? NSClipView, clipView.documentView is NSText { return true }
        view = current.superview
    }
    return false
}

private func focusGraphSurface() {
    // Node and background tap gestures call this. A click into a node's text field also
    // fires the node's tap gesture, which used to resign the field right after AppKit
    // focused it, so typing in nodes was impossible.
    if currentClickLandedInTextInput() {
        return
    }
    // The click started editing a SwiftUI-drawn field (GraphTextField and friends), which
    // has no AppKit text view under the mouse yet.
    if GraphTextEditingClaim.isRecent {
        return
    }
    dismissGraphTextInput()
    graphIsFocused = true
    DispatchQueue.main.async {
        graphIsFocused = true
    }
}
#endif

@ViewBuilder
private func nodeSizeReporter(_ nodeId: UUID) -> some View {
    // onGeometryChange fires only when the node's size changes. The GeometryReader +
    // preference it replaces re-ran for every node on every zoom step (the node's
    // geometry includes the viewport transform), which re-reduced preferences up the
    // whole view tree each frame.
    GraphNodeSizeReporter(store: interaction) { newSize in
        reportNodeSize(newSize, for: nodeId)
    }
}

/// Merges measured node sizes and resolves collisions when a node materially grows.
/// Ignores sub-point jitter.
private func applyReportedNodeSizes(_ newSizes: [UUID: CGSize]) {
    let startedAt = CFAbsoluteTimeGetCurrent()
    var changed: [UUID] = []
    var collisionCandidates: [UUID] = []

    for (id, sz) in newSizes {
        let prev = measuredNodeSizes[id]
        guard !graphCGSizeApproximatelyEqual(prev, sz) else { continue }
        changed.append(id)
        if graphNodeSizeGrowthRequiresCollisionResolution(previous: prev, current: sz) {
            collisionCandidates.append(id)
        } else if prev == nil, unmeasuredAddedNodeIds.remove(id) != nil {
            // Placed with a guessed size (tall nodes like HTTP Request beat the guess).
            collisionCandidates.append(id)
        }
        measuredNodeSizes[id] = sz
    }

    guard !changed.isEmpty else { return }

    var moved = 0
    // Only resolve collisions when a previously measured node materially grows.
    for id in collisionCandidates {
        let current = nodePosition(for: id)
        let adjusted = resolveCollisionsForMovedNode(id, startingAt: current)
        if !graphCGPointApproximatelyEqual(adjusted, current) {
            // Apply immediately so nodes can't overlap when their content grows.
            interaction.setDragPosition(adjusted, for: id)
            moved += 1

            // Persist into the graph layout model using TileGraphLayout.position.
            if var layout = tab.graph?.tileLayouts[id] {
                layout.position = CGPointCodable(adjusted)
                tab.graph?.tileLayouts[id] = layout
            } else {
                tab.graph?.tileLayouts[id] = TileGraphLayout(position: adjusted)
            }
        }
    }

    let duration = CFAbsoluteTimeGetCurrent() - startedAt
    let details = "reported=\(newSizes.count) changed=\(changed.count) candidates=\(collisionCandidates.count) moved=\(moved)"
    recordGraphPerfMetric(
        "graph.nodeSizePreference.apply",
        duration: duration,
        details: details,
        slowThreshold: 0.008
    )
    incrementGraphCounter("graph.nodeSizePreference.changedNodes", by: changed.count)
}

private func reportNodeSize(_ size: CGSize, for nodeId: UUID) {
    interaction.pendingNodeSizes[nodeId] = size
    // Coalesce bursts (e.g. many nodes measured on first layout) into one apply.
    nodeSizePreferenceWorkItem?.cancel()
    let workItem = DispatchWorkItem {
        let newSizes = interaction.pendingNodeSizes
        interaction.pendingNodeSizes.removeAll()
        applyReportedNodeSizes(newSizes)
    }
    nodeSizePreferenceWorkItem = workItem
    DispatchQueue.main.async(execute: workItem)
}

// MARK: - Graph selection + delete

private var consoleNodeIds: [UUID] {
    (tab.graph?.moduleGroupNodeInstances ?? [])
        .filter { $0.groupKey == "destination.console" }
        .map { $0.id }
}

private var consoleExternalDeviceIds: [UUID] {
    var seen = Set<UUID>()
    return consoleNodeIds.compactMap { nodeId -> UUID? in
        guard let deviceId = externalDeviceId(forConsoleNodeId: nodeId) else { return nil }
        return seen.insert(deviceId).inserted ? deviceId : nil
    }
}

private var availableVistaDestinationDevices: [ExternalDeviceConfig] {
    externalDevicesSnapshot
        .filter { $0.kind == .vistaConsole }
        .sorted { lhs, rhs in
            lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
}

private func consoleDevice(forNodeId nodeId: UUID) -> ExternalDeviceConfig? {
    guard let deviceId = externalDeviceId(forConsoleNodeId: nodeId) else { return nil }
    return externalDevicesSnapshot.first(where: { $0.id == deviceId })
}

/// Whether `nodeId` is a console node, as `consoleNodeIds.contains(nodeId)` would say. Reads the
/// cached instance lookup: building `consoleNodeIds` filters every node, and node placement and
/// collision checks asked this for every pair of nodes (O(N²) on the first Automation open).
private func isConsoleNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("destination.console")
}

private func isCanvasBackedGroupNodeId(_ nodeId: UUID) -> Bool {
    canvasGroups(forNodeId: nodeId).contains(where: \.isCanvasBacked)
}

private func removeAllLinks(forNodeId nodeId: UUID) {
    guard tab.graph != nil else { return }
    let port = "node:\(nodeId.uuidString)"
    if !isBatchDeletingNodes {
        registerGraphUndo(actionName: "Unlink", before: snapshotGraphForUndo())
    }
    tab.graph?.links.removeAll(where: { link in
        link.fromTileId == nodeId || link.toTileId == nodeId ||
        link.fromPortId == port || link.toPortId == port
    })
}

private func deleteSelectedGraphNodes() {
    guard !selectedGraphNodeIds.isEmpty else { return }
    registerGraphUndo(actionName: "Delete Node", before: snapshotGraphForUndo())
    isBatchDeletingNodes = true
    defer { isBatchDeletingNodes = false }
    
    // Canvas-backed group nodes (e.g. People/Planning Center) should never be deleted.
    let groups = allModuleGroups()
    let canvasBackedIds = Set(groups.filter { $0.isCanvasBacked }.map { boardNodeId(for: $0) })

    // Auto-mirrored canvas Button trigger nodes are also protected — they're owned by the canvas.
    let buttonTriggerIds = Set(
        (tab.graph?.moduleGroupNodeInstances ?? [])
            .filter { $0.groupKey == DashboardGraph.buttonTriggerGroupKey }
            .map(\.id)
    )

    let protectedIds = canvasBackedIds.union(buttonTriggerIds)

    // Only delete graph-only node instances (Sources/Triggers/Actions instances) that are not protected.
    let graphOnlyIds: [UUID] = selectedGraphNodeIds.filter { !protectedIds.contains($0) }

    // If nothing deletable is selected, just clear selection.
    guard !graphOnlyIds.isEmpty else {
        selectedGraphNodeIds.removeAll()
        return
    }

    for id in graphOnlyIds {
        // Remove links + layout for this node id.
        removeAllLinks(forNodeId: id)
        tab.graph?.tileLayouts.removeValue(forKey: id)

        // Remove the graph-only node instance.
        removeGraphOnlyModuleGroupNodeInstance(nodeId: id)

        // If we were linking from this node, reset link-drag state.
        if linkingFromNodeId == id {
            linkingFromNodeId = nil
            linkingFromPoint = nil
            linkingCurrentPoint = nil
            clearLinkHoverState()
        }
    }

    // Clear selection for deleted ids.
    selectedGraphNodeIds.subtract(graphOnlyIds)
    if selectedGraphNodeIds.isEmpty { selectedGraphNodeIds.removeAll() }
}

private func addNodeHelp(title: String, message: String) -> AddNodeHelpContent {
    AddNodeHelpContent(title: title, message: message)
}

private func unavailableAddNodeHelp(for group: AddableGroup) -> AddNodeHelpContent {
    switch group.id {
    case "destination.console":
        return addNodeHelp(
            title: "No Consoles Configured",
            message: "Add an audio console in Connections before adding this destination node."
        )
    case "destination.vista":
        return addNodeHelp(
            title: "No Vista Consoles Configured",
            message: "Add a Vista console in Connections before adding this destination node."
        )
    case "moduleGroup.shure":
        return addNodeHelp(
            title: "No Shure Devices Configured",
            message: "Add a Shure wireless device in Connections before adding this node."
        )
    case "moduleGroup.sennheiser":
        return addNodeHelp(
            title: "No Sennheiser Devices Configured",
            message: "Add a Sennheiser wireless device in Connections before adding this node."
        )
    case "action.shureSend":
        return addNodeHelp(
            title: "No Shure Control Devices",
            message: "Add a Shure device with control support in Connections before adding this action."
        )
    case "action.sennheiserSend":
        return addNodeHelp(
            title: "No Sennheiser Control Devices",
            message: "Add a Sennheiser device with control support in Connections before adding this action."
        )
    case "action.klang":
        return addNodeHelp(
            title: "No KLANG Processors",
            message: "Add a KLANG processor in Settings › External Devices before adding this action."
        )
    case "action.companion":
        return addNodeHelp(
            title: "No Companion Connections",
            message: "Add Companion in Settings › Companion before adding this action."
        )
    default:
        return addNodeHelp(
            title: "Node Unavailable",
            message: group.subtitle
        )
    }
}

private func canDeleteGraphNode(nodeId: UUID, key: String) -> Bool {
    if key == DashboardGraph.buttonTriggerGroupKey {
        return false
    }

    return !isCanvasBackedGroupNodeId(nodeId)
}

private func deleteGraphNode(nodeId: UUID, key: String) {
    guard canDeleteGraphNode(nodeId: nodeId, key: key) else { return }

    registerGraphUndo(actionName: "Delete Node", before: snapshotGraphForUndo())

    switch key {
    case "action.sendAllConsoles":
        tab.graph?.sendAllConsolesActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.oscSend":
        tab.graph?.oscSendActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.notify":
        tab.graph?.notifyActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.lanNotify":
        tab.graph?.lanNotifyActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.appControl":
        tab.graph?.appControlActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.midiSend":
        tab.graph?.midiSendActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.httpRequest":
        tab.graph?.httpRequestActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.setVariable":
        tab.graph?.setVariableActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.resolumeTrigger":
        tab.graph?.resolumeTriggerActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.proPresenterTrigger":
        tab.graph?.proPresenterTriggerActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        proPresenterTriggerErrors.removeValue(forKey: nodeId)
    case "action.smartLightControl":
        tab.graph?.smartLightActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        smartLightErrors.removeValue(forKey: nodeId)
        smartLightRunningNodeIds.remove(nodeId)
    case "action.shureSend":
        tab.graph?.shureSendActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.sennheiserSend":
        tab.graph?.sennheiserSendActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.klang":
        tab.graph?.klangActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.musicPlayer":
        tab.graph?.musicActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "action.companion":
        tab.graph?.companionActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.delay":
        tab.graph?.delayActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.condition":
        conditionComparisonTextDraftByNodeId.removeValue(forKey: nodeId)
        editingConditionComparisonNodeIds.remove(nodeId)
        tab.graph?.conditionNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        conditionMismatchErrors.removeValue(forKey: nodeId)
    case "utility.repeater":
        tab.graph?.repeaterActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.toggle":
        tab.graph?.toggleNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.counter":
        tab.graph?.counterNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.sequence":
        tab.graph?.sequenceNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "utility.latch":
        tab.graph?.latchNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "destination.console":
        tab.graph?.consoleDeviceIdByNodeId.removeValue(forKey: nodeId.uuidString)
        tab.graph?.quConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
        tab.graph?.digicoConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
        tab.graph?.digicoSnapshotMIDIActionsByNodeId.removeValue(forKey: nodeId.uuidString)
        tab.graph?.standardConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
        consoleActionErrors.removeValue(forKey: nodeId)
        consoleActionRunningNodeIds.remove(nodeId)
    case "moduleGroup.pcoItemChanged":
        tab.graph?.pcoItemChangedConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "moduleGroup.musicPlayer":
        tab.graph?.musicTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case "moduleGroup.appState":
        tab.graph?.appStateTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case DashboardGraph.valueTriggerGroupKey:
        tab.graph?.valueTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case DashboardGraph.timecodeTriggerGroupKey:
        tab.graph?.timecodeTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    case DashboardGraph.dawTransportTriggerGroupKey:
        tab.graph?.dawTransportTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
    default:
        break
    }

    if showPeopleNameSettingsNodeId == nodeId {
        showPeopleNameSettingsNodeId = nil
    }
    appControlErrors.removeValue(forKey: nodeId)
    appControlRunningNodeIds.remove(nodeId)
    smartLightErrors.removeValue(forKey: nodeId)
    smartLightRunningNodeIds.remove(nodeId)
    conditionMismatchErrors.removeValue(forKey: nodeId)
    consoleActionErrors.removeValue(forKey: nodeId)
    consoleActionRunningNodeIds.remove(nodeId)
    interaction.setDragPosition(nil, for: nodeId)
    measuredNodeSizes.removeValue(forKey: nodeId)

    removeGraphOnlyModuleGroupNodeInstance(nodeId: nodeId)
    selectedGraphNodeIds.remove(nodeId)
    clearLinkHoverState()
}

private func duplicateSelectedGraphNodes() {
    guard tab.graph != nil else { return }
    guard !selectedGraphNodeIds.isEmpty else { return }
    interaction.setSelectedLinkId(nil)

    let groups = allModuleGroups()
    let canvasBackedIds = Set(groups.filter { $0.isCanvasBacked }.map { boardNodeId(for: $0) })
    let buttonTriggerIds = Set(
        (tab.graph?.moduleGroupNodeInstances ?? [])
            .filter { $0.groupKey == DashboardGraph.buttonTriggerGroupKey }
            .map(\.id)
    )
    let duplicableIds = selectedGraphNodeIds
        .filter { !canvasBackedIds.contains($0) && !buttonTriggerIds.contains($0) }
        .sorted { lhs, rhs in
            let left = nodePosition(for: lhs)
            let right = nodePosition(for: rhs)
            if left.y == right.y { return left.x < right.x }
            return left.y < right.y
        }

    guard !duplicableIds.isEmpty else { return }
    registerGraphUndo(actionName: duplicableIds.count == 1 ? "Duplicate Node" : "Duplicate Nodes", before: snapshotGraphForUndo())

    let offset = CGPoint(x: 36, y: 36)
    var idMap: [UUID: UUID] = [:]
    var newSelection: Set<UUID> = []

    for sourceId in duplicableIds {
        guard let instance = tab.graph?.moduleGroupNodeInstances.first(where: { $0.id == sourceId }) else { continue }
        let destinationId = UUID()
        idMap[sourceId] = destinationId
        newSelection.insert(destinationId)

        tab.graph?.moduleGroupNodeInstances.append(.init(id: destinationId, groupKey: instance.groupKey))

        let sourcePosition = nodePosition(for: sourceId)
        tab.graph?.tileLayouts[destinationId] = TileGraphLayout(
            position: CGPoint(x: sourcePosition.x + offset.x, y: sourcePosition.y + offset.y)
        )
        tab.graph?.hiddenNodeIds.removeAll(where: { $0 == destinationId })
        tab.graph?.nodeIdByPortId["node:\(destinationId.uuidString)"] = destinationId
        cloneGraphNodeConfiguration(from: sourceId, to: destinationId, groupKey: instance.groupKey)
    }

    if let graph = tab.graph {
        let duplicatedLinks = graph.links.compactMap { link -> GraphLink? in
            guard let fromId = idMap[link.fromTileId], let toId = idMap[link.toTileId] else { return nil }
            return GraphLink(
                fromTileId: fromId,
                fromPortId: remapGraphPortId(link.fromPortId, using: idMap),
                toTileId: toId,
                toPortId: remapGraphPortId(link.toPortId, using: idMap),
                kind: link.kind,
                isEnabled: link.isEnabled,
                label: link.label
            )
        }
        tab.graph?.links.append(contentsOf: duplicatedLinks)
    }

    selectedGraphNodeIds = newSelection
    cachedModuleGroups = buildModuleGroups()
}

// MARK: - Copy and paste nodes

/// Selected nodes that can be copied or duplicated: not canvas-backed (those follow their
/// tiles) and not button triggers.
private func copyableSelectedGraphNodeIds() -> [UUID] {
    let instances = tab.graph?.moduleGroupNodeInstances ?? []
    let copyable = Set(instances
        .filter { $0.groupKey != DashboardGraph.buttonTriggerGroupKey }
        .map(\.id))
    return selectedGraphNodeIds.filter { copyable.contains($0) && !hiddenGraphNodeIds.contains($0) }
        .sorted { lhs, rhs in
            let left = nodePosition(for: lhs)
            let right = nodePosition(for: rhs)
            if left.y == right.y { return left.x < right.x }
            return left.y < right.y
        }
}

/// ⌘C / ⌘X / ⌘V on the graph. Returns whether it acted.
@discardableResult
private func performGraphClipboardCommand(_ command: DashboardClipboardCommand, viewSize: CGSize) -> Bool {
    switch command {
    case .copy:
        return copySelectedGraphNodes()
    case .cut:
        guard !isLiveMode, copySelectedGraphNodes() else { return false }
        deleteGraphSelection()
        return true
    case .paste:
        guard !isLiveMode, DashboardClipboard.hasGraphNodes else { return false }
        pasteGraphNodes(viewSize: viewSize)
        return true
    }
}

private func copySelectedGraphNodes() -> Bool {
    let ids = copyableSelectedGraphNodeIds()
    guard !ids.isEmpty, let graph = tab.graph,
          let data = GraphDashboardPersistenceAdapter.encodeGraph(graph) else { return false }
    var positions: [UUID: CGPoint] = [:]
    for id in ids { positions[id] = nodePosition(for: id) }
    DashboardClipboard.copyGraphNodes(.init(graph: data, nodeIds: ids, positions: positions))
    return true
}

/// Pastes copied nodes (from any tab or dashboard) with their settings and the links
/// between them: centred on the pointer when it's over the graph, otherwise where they
/// were copied from, stepping down and right while that spot is taken (or mid-view when
/// that's off screen). Selects them; one undo step.
private func pasteGraphNodes(viewSize: CGSize) {
    guard let payload = DashboardClipboard.pastedGraphNodes(),
          let source = GraphDashboardPersistenceAdapter.decodeGraph(payload.graph) else { return }
    let sourceInstances = Dictionary(
        source.moduleGroupNodeInstances.map { ($0.id, $0) },
        uniquingKeysWith: { first, _ in first }
    )
    let sourceIds = payload.nodeIds.filter { id in
        guard let instance = sourceInstances[id] else { return false }
        return instance.groupKey != DashboardGraph.buttonTriggerGroupKey
            && (isVistaIntegrationEnabled || instance.groupKey != "destination.vista")
    }
    guard !sourceIds.isEmpty else { return }

    finalizePendingGraphEditUndo()
    interaction.setSelectedLinkId(nil)
    if tab.graph == nil { tab.graph = DashboardGraph() }
    let before = snapshotGraphForUndo()

    // Where they go.
    let sourceRects = sourceIds.map { id -> CGRect in
        let center = payload.positions[id] ?? source.tileLayouts[id]?.position.cgPoint ?? .zero
        return CGRect(x: center.x, y: center.y, width: 0, height: 0)
    }
    let anchor = graphPointer.isOverEmptyCanvas ? graphPointer.viewportLocation.map { graphPoint(fromViewPoint: $0) } : nil
    let existingCenters = Set(allVisibleGraphNodeIds.map { DashboardClipboard.CGPointKey(nodePosition(for: $0)) })
    var delta = DashboardClipboard.pasteDelta(for: sourceRects, existingOrigins: existingCenters, anchor: anchor, step: 36)
    if anchor == nil, let first = sourceRects.first {
        let bounds = sourceRects.dropFirst().reduce(first) { $0.union($1) }.offsetBy(dx: delta.width, dy: delta.height)
        let visible = visibleGraphRect(viewSize: viewSize)
        if !visible.contains(CGPoint(x: bounds.midX, y: bounds.midY)) {
            delta = CGSize(width: visible.midX - bounds.midX + delta.width, height: visible.midY - bounds.midY + delta.height)
        }
    }

    var idMap: [UUID: UUID] = [:]
    for sourceId in sourceIds {
        guard let instance = sourceInstances[sourceId] else { continue }
        let destinationId = UUID()
        idMap[sourceId] = destinationId
        tab.graph?.moduleGroupNodeInstances.append(.init(id: destinationId, groupKey: instance.groupKey))
        let center = payload.positions[sourceId] ?? source.tileLayouts[sourceId]?.position.cgPoint ?? .zero
        tab.graph?.tileLayouts[destinationId] = TileGraphLayout(
            position: CGPoint(x: center.x + delta.width, y: center.y + delta.height)
        )
        tab.graph?.nodeIdByPortId["node:\(destinationId.uuidString)"] = destinationId
        cloneGraphNodeConfiguration(from: sourceId, to: destinationId, groupKey: instance.groupKey, sourceGraph: source)
    }

    let pastedLinks = source.links.compactMap { link -> GraphLink? in
        let fromId = source.nodeIdByPortId[link.fromPortId] ?? link.fromTileId
        let toId = source.nodeIdByPortId[link.toPortId] ?? link.toTileId
        guard let newFrom = idMap[fromId], let newTo = idMap[toId] else { return nil }
        return GraphLink(
            fromTileId: newFrom,
            fromPortId: remapGraphPortId(link.fromPortId, using: idMap),
            toTileId: newTo,
            toPortId: remapGraphPortId(link.toPortId, using: idMap),
            kind: link.kind,
            isEnabled: link.isEnabled,
            label: link.label
        )
    }
    tab.graph?.links.append(contentsOf: pastedLinks)

    // A single node gets the usual first-placement nudge off its neighbours.
    if idMap.count == 1, let only = idMap.values.first {
        tab.graph?.tileLayouts[only] = TileGraphLayout(
            position: resolveInitialPlacement(for: only, proposed: persistedNodePosition(for: only))
        )
    }
    unmeasuredAddedNodeIds.formUnion(idMap.values)
    selectedGraphNodeIds = Set(idMap.values)
    cachedModuleGroups = buildModuleGroups()
    registerGraphUndo(actionName: idMap.count == 1 ? "Paste Node" : "Paste Nodes", before: before)
    Task { @MainActor in
        automationRuntime.setActiveTabSnapshot(tab)
    }
}

private func postGraphSelectionCount() {
    NotificationCenter.default.post(
        name: .prodLinkGraphSelectionCountChanged,
        object: selectedGraphNodeIds.count
    )
}
    // MARK: - Undo (Graph)

    /// Snapshot the current graph for Undo/Redo.
    /// Uses Codable round-trip to avoid reference-sharing.
    private func snapshotGraphForUndo() -> Data? {
        encodeGraphForUndo(tab.graph)
    }

    private func encodeGraphForUndo(_ graph: DashboardGraph?) -> Data? {
        guard let g = graph else { return nil }
        let startedAt = CFAbsoluteTimeGetCurrent()
        let encoded = GraphDashboardPersistenceAdapter.encodeGraph(g)
        let duration = CFAbsoluteTimeGetCurrent() - startedAt
        let details = "nodes=\(g.moduleGroupNodeInstances.count) links=\(g.links.count) bytes=\(encoded?.count ?? 0)"
        recordGraphPerfMetric(
            "graph.undo.snapshot.encode",
            duration: duration,
            details: details,
            slowThreshold: 0.015
        )
        incrementGraphCounter("graph.undo.snapshot.encode.calls")
        return encoded
    }

    private func restoreGraphFromUndo(_ data: Data?) {
        if let data {
            let startedAt = CFAbsoluteTimeGetCurrent()
            let decoded = GraphDashboardPersistenceAdapter.decodeGraph(data)
            let duration = CFAbsoluteTimeGetCurrent() - startedAt
            let details = "bytes=\(data.count) success=\(decoded != nil)"
            recordGraphPerfMetric(
                "graph.undo.snapshot.decode",
                duration: duration,
                details: details,
                slowThreshold: 0.015
            )
            incrementGraphCounter("graph.undo.snapshot.decode.calls")
            if let decoded {
                tab.graph = decoded
            } else {
                // If decode fails, keep current state rather than corrupting graph.
                return
            }
        } else {
            tab.graph = nil
        }

        // Clear transient interaction state, and have the live view rebuild its caches
        // (see `graphUndoRestoreTick`; this copy's tiles snapshot may be stale).
        graphUndoRestoreTick &+= 1
        interaction.setSelectedLinkId(nil)
        interaction.setHoveredLinkId(nil)
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
       
    }

    private func registerGraphUndo(actionName: String, before: Data?) {
        undoProxy.register(actionName: actionName, before: before, undoManager: undoManager)
    }

    private func finalizePendingGraphEditUndo() {
        pendingGraphEditWorkItem?.cancel()
        pendingGraphEditWorkItem = nil
        guard let before = pendingGraphEditUndoBefore else { return }
        let actionName = pendingGraphEditActionName ?? "Edit Node"
        pendingGraphEditUndoBefore = nil
        pendingGraphEditActionName = nil
        registerGraphUndo(actionName: actionName, before: before)
    }

    private func schedulePendingGraphEditUndo(actionName: String, before: Data?) {
        if pendingGraphEditUndoBefore == nil {
            pendingGraphEditUndoBefore = before
            pendingGraphEditActionName = actionName
        }
        pendingGraphEditWorkItem?.cancel()
        let workItem = DispatchWorkItem {
            finalizePendingGraphEditUndo()
        }
        pendingGraphEditWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: workItem)
    }

    private func commitGraphEdit(actionName: String = "Edit Node", _ mutation: () -> Void) {
        // Compare graph values instead of JSON-encoding the whole graph before and after
        // every edit (this runs on each keystroke in node text fields). The copy is
        // copy-on-write, so holding it is cheap.
        let beforeGraph = tab.graph
        mutation()
        guard tab.graph != beforeGraph else { return }
        #if os(macOS)
        if isGraphTextInputActive() {
            // Typing bursts coalesce into one undo step; only the first edit of the
            // burst needs a "before" snapshot.
            let before = pendingGraphEditUndoBefore == nil ? encodeGraphForUndo(beforeGraph) : nil
            schedulePendingGraphEditUndo(actionName: actionName, before: before)
        } else {
            finalizePendingGraphEditUndo()
            registerGraphUndo(actionName: actionName, before: encodeGraphForUndo(beforeGraph))
        }
        #else
        registerGraphUndo(actionName: actionName, before: encodeGraphForUndo(beforeGraph))
        #endif
        Task { @MainActor in
            automationRuntime.setActiveTabSnapshot(tab)
        }
    }

    /// Records adding a node from the Add Node popover as one undo step.
    ///
    /// Unlike `commitGraphEdit`, this never coalesces with a typing burst: the popover's
    /// search field can still hold focus when a row is picked, and the add must stay its
    /// own step. The graph is created first (if missing) so Undo restores an empty graph
    /// rather than `nil`, which the shared-graph binding would ignore.
    ///
    /// The new node goes where the overlay was opened (`pendingAddNodeAnchor`): the
    /// double-click spot, the end of a dropped wire (and it's linked to that wire's output),
    /// or the middle of the view.
    private func commitAddNode(canvasSize: CGSize, _ mutation: () -> Void) {
        finalizePendingGraphEditUndo()
        if tab.graph == nil { tab.graph = DashboardGraph() }
        let beforeGraph = tab.graph
        let beforeIds = Set(beforeGraph?.moduleGroupNodeInstances.map(\.id) ?? [])
        mutation()
        guard tab.graph != beforeGraph else { return }
        var linkRefusal: String?
        if let addedId = tab.graph?.moduleGroupNodeInstances.map(\.id).first(where: { !beforeIds.contains($0) }) {
            placeAddedNode(addedId, canvasSize: canvasSize)
            if measuredNodeSizes[addedId] == nil {
                unmeasuredAddedNodeIds.insert(addedId)
            }
            if let link = pendingAddNodeAnchor?.link {
                linkRefusal = linkAddedNode(addedId, from: link)
            }
            revealNodeIfNeeded(nodeId: addedId, viewSize: canvasSize)
        }
        registerGraphUndo(actionName: "Add Node", before: encodeGraphForUndo(beforeGraph))
        Task { @MainActor in
            automationRuntime.setActiveTabSnapshot(tab)
        }
        if let linkRefusal {
            showLinkRejection(linkRefusal)
        }
    }

    private func placeAddedNode(_ nodeId: UUID, canvasSize: CGSize) {
        let proposed: CGPoint
        if let anchor = pendingAddNodeAnchor {
            if anchor.link != nil {
                // Input nub (left edge, vertical middle; see `receiverHitTestRect`) at the wire's end.
                proposed = CGPoint(
                    x: anchor.graphPoint.x + nodeHitTestSize(for: nodeId).width / 2 + 5,
                    y: anchor.graphPoint.y
                )
            } else {
                proposed = anchor.graphPoint
            }
        } else {
            let visible = visibleGraphRect(viewSize: canvasSize)
            proposed = CGPoint(x: visible.midX, y: visible.midY)
        }
        tab.graph?.tileLayouts[nodeId] = TileGraphLayout(
            position: resolveInitialPlacement(for: nodeId, proposed: proposed)
        )
    }

    /// Links a node just added from a dropped wire to that wire's output, from inside
    /// `commitAddNode`. Returns why it couldn't, if it couldn't.
    private func linkAddedNode(_ nodeId: UUID, from link: PendingAddNodeLink) -> String? {
        let sourceExists = isConsoleNodeId(link.fromNodeId)
            || allVisibleGraphNodeIds.contains(link.fromNodeId)
        guard sourceExists else { return nil }
        let validation = linkValidation(fromNodeId: link.fromNodeId, toReceiverNodeId: nodeId)
        guard validation.isAllowed else {
            return validation.failureReason?.message(
                sourceName: graphNodeDisplayName(link.fromNodeId),
                receiverName: graphNodeDisplayName(nodeId)
            )
        }
        currentRepeaterOutputIndex = link.repeaterOutputIndex
        currentConditionOutputBranch = link.conditionBranch
        currentToggleOutputIsOn = link.toggleIsOn
        currentSequenceOutputStep = link.sequenceStep
        currentSmartLightOutputKind = link.smartLightKind
        currentWordTriggerRuleId = link.wordTriggerRuleId
        currentButtonOutputConfigId = link.buttonConfigId
        isLinkingAddedNode = true
        defer {
            isLinkingAddedNode = false
            currentRepeaterOutputIndex = 0
            currentConditionOutputBranch = .`true`
            currentToggleOutputIsOn = true
            currentSequenceOutputStep = 0
            currentSmartLightOutputKind = "success"
            currentWordTriggerRuleId = UUID()
            currentButtonOutputConfigId = nil
        }
        if addOrReplaceLink(fromNodeId: link.fromNodeId, toReceiverNodeId: nodeId) {
            return nil
        }
        return "every output of \(graphNodeDisplayName(link.fromNodeId)) is already linked. Remove a link or add an output first."
    }

    private func performGraphEdit(actionName: String, mutation: @escaping () -> Void) {
        commitGraphEdit(actionName: actionName) {
            mutation()
        }
    }

private func remapGraphPortId(_ portId: String, using idMap: [UUID: UUID]) -> String {
    func remap(_ sourceId: UUID, transform: (UUID) -> String) -> String {
        guard let destinationId = idMap[sourceId] else { return portId }
        return transform(destinationId)
    }

    if portId.hasPrefix("node:") {
        let rawNodeId = String(portId.dropFirst(5))
        guard let sourceId = UUID(uuidString: rawNodeId) else { return portId }
        return remap(sourceId) { GraphAutomationTraversal.defaultPortId(for: $0) }
    }

    if portId.hasPrefix("repeater:") {
        let parts = portId.split(separator: ":")
        guard parts.count == 3,
              let sourceId = UUID(uuidString: String(parts[1])),
              let index = Int(parts[2]) else {
            return portId
        }
        return remap(sourceId) { GraphAutomationTraversal.repeaterOutputPortId(nodeId: $0, index: index) }
    }

    if portId.hasPrefix("condition:") {
        let parts = portId.split(separator: ":")
        guard parts.count == 3,
              let sourceId = UUID(uuidString: String(parts[1])) else {
            return portId
        }
        let branch: GraphAutomationTraversal.UtilityBranch = String(parts[2]) == "true" ? .`true` : .`false`
        return remap(sourceId) { GraphAutomationTraversal.conditionOutputPortId(nodeId: $0, branch: branch) }
    }

    if portId.hasPrefix("smartlight:") {
        let parts = portId.split(separator: ":")
        guard parts.count == 3,
              let sourceId = UUID(uuidString: String(parts[1])) else {
            return portId
        }
        let kind = String(parts[2])
        return remap(sourceId) { GraphAutomationTraversal.smartLightOutputPortId(nodeId: $0, kind: kind) }
    }

    return portId
}

private func recordGraphPerfMetric(
    _ key: String,
    duration: TimeInterval,
    details: String? = nil,
    slowThreshold: TimeInterval? = nil
) {
    Task { @MainActor in
        RelayDiagnosticsStore.shared.recordPerformanceMetric(
            key,
            duration: duration,
            details: details,
            slowThreshold: slowThreshold
        )
    }
}

private func incrementGraphCounter(_ key: String, by amount: Int = 1) {
    Task { @MainActor in
        RelayDiagnosticsStore.shared.incrementCounter(key, by: amount)
    }
}

private func graphCGSizeApproximatelyEqual(_ lhs: CGSize?, _ rhs: CGSize, tolerance: CGFloat = 0.5) -> Bool {
    guard let lhs else { return false }
    return abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
}

private func graphCGPointApproximatelyEqual(_ lhs: CGPoint, _ rhs: CGPoint, tolerance: CGFloat = 0.5) -> Bool {
    abs(lhs.x - rhs.x) <= tolerance && abs(lhs.y - rhs.y) <= tolerance
}

private func graphNodeSizeGrowthRequiresCollisionResolution(
    previous: CGSize?,
    current: CGSize,
    growthThreshold: CGFloat = 8
) -> Bool {
    guard let previous else { return false }
    return (current.width - previous.width) > growthThreshold || (current.height - previous.height) > growthThreshold
}

private func uniqueDuplicatedVariableName(
    from baseName: String,
    destinationId: UUID
) -> String {
    let trimmedBase = baseName.trimmingCharacters(in: .whitespacesAndNewlines)
    let seed = trimmedBase.isEmpty ? "variable" : trimmedBase
    let existingNormalizedNames = Set(
        tab.graph?.variableNodeConfigByNodeId.compactMap { key, value in
            key == destinationId.uuidString ? nil : normalizeGraphVariableName(value.name)
        } ?? []
    )

    var candidate = seed
    var suffix = 2
    while existingNormalizedNames.contains(normalizeGraphVariableName(candidate)) {
        candidate = "\(seed) \(suffix)"
        suffix += 1
    }
    return candidate
}

/// Copies a node's settings to a new node in this graph. `sourceGraph` is where the source
/// node lives when it isn't this graph (pasting from another tab or dashboard).
private func cloneGraphNodeConfiguration(
    from sourceId: UUID,
    to destinationId: UUID,
    groupKey: String,
    sourceGraph: DashboardGraph? = nil
) {
    let source = sourceGraph ?? tab.graph
    let sourceKey = sourceId.uuidString
    let destinationKey = destinationId.uuidString

    switch groupKey {
    case "action.appControl":
        if var config = source?.appControlActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.appControlActionConfigByNodeId[destinationKey] = config
        }
    case "action.notify":
        if var config = source?.notifyActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.notifyActionConfigByNodeId[destinationKey] = config
        }
    case "action.lanNotify":
        if var config = source?.lanNotifyActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.lanNotifyActionConfigByNodeId[destinationKey] = config
        }
    case "action.oscSend":
        if var config = source?.oscSendActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.oscSendActionConfigByNodeId[destinationKey] = config
        }
    case "action.sendAllConsoles":
        if var config = source?.sendAllConsolesActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.sendAllConsolesActionConfigByNodeId[destinationKey] = config
        }
    case "action.smartLightControl":
        if var config = source?.smartLightActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.smartLightActionConfigByNodeId[destinationKey] = config
        }
    case "trigger.oscReceive":
        if var config = source?.oscReceiveConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.oscReceiveConfigByNodeId[destinationKey] = config
        }
    case "trigger.midiReceive":
        if var config = source?.midiReceiveConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.midiReceiveConfigByNodeId[destinationKey] = config
        }
    case "trigger.wordTrigger":
        if var config = source?.wordTriggerConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.wordTriggerConfigByNodeId[destinationKey] = config
        }
    case "trigger.dbThreshold":
        if var config = source?.dbThresholdConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.dbThresholdConfigByNodeId[destinationKey] = config
        }
    case "utility.repeater":
        if var config = source?.repeaterActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.repeaterActionConfigByNodeId[destinationKey] = config
        }
    case "utility.delay":
        if var config = source?.delayActionConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.delayActionConfigByNodeId[destinationKey] = config
        }
    case "utility.condition":
        if var config = source?.conditionNodeConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.conditionNodeConfigByNodeId[destinationKey] = config
        }
    case "utility.variable":
        if var config = source?.variableNodeConfigByNodeId[sourceKey] {
            config.id = destinationId
            config.name = uniqueDuplicatedVariableName(from: config.name, destinationId: destinationId)
            config.currentTextValue = nil
            config.currentNumberValue = nil
            config.currentBooleanValue = nil
            config.lastUpdatedAt = nil
            config.sourceNodeId = nil
            tab.graph?.variableNodeConfigByNodeId[destinationKey] = config
        }
    case "moduleGroup.keystrokeTrigger":
        if var config = source?.keystrokeTriggerConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.keystrokeTriggerConfigByNodeId[destinationKey] = config
        }
    case "destination.console":
        if let actions = source?.quConsoleActionsByNodeId[sourceKey] {
            tab.graph?.quConsoleActionsByNodeId[destinationKey] = actions
        }
        if let digicoActions = source?.digicoConsoleActionsByNodeId[sourceKey] {
            tab.graph?.digicoConsoleActionsByNodeId[destinationKey] = digicoActions
        }
        if let snapshotActions = source?.digicoSnapshotMIDIActionsByNodeId[sourceKey] {
            tab.graph?.digicoSnapshotMIDIActionsByNodeId[destinationKey] = snapshotActions.map { action in
                var copy = action
                copy.id = UUID()
                return copy
            }
        }
        if let standardActions = source?.standardConsoleActionsByNodeId[sourceKey] {
            tab.graph?.standardConsoleActionsByNodeId[destinationKey] = standardActions
        }
        if let deviceId = source?.consoleDeviceIdByNodeId[sourceKey] {
            tab.graph?.consoleDeviceIdByNodeId[destinationKey] = deviceId
        }
    case "destination.vista":
        if var config = source?.vistaNodeConfigByNodeId[sourceKey] {
            config.id = destinationId
            config.externalDeviceConfig.id = UUID()
            tab.graph?.vistaNodeConfigByNodeId[destinationKey] = config
        }
    case "source.roster":
        if var config = source?.rosterSourceConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.rosterSourceConfigByNodeId[destinationKey] = config
        }
    case "source.consoleImport":
        if var config = source?.consoleLabelSourceConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.consoleLabelSourceConfigByNodeId[destinationKey] = config
        }
    case "source.wirelessImport":
        if var config = source?.wirelessLabelSourceConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.wirelessLabelSourceConfigByNodeId[destinationKey] = config
        }
    case "source.staticLabel":
        if var config = source?.staticLabelSourceConfigByNodeId[sourceKey] {
            config.id = destinationId
            tab.graph?.staticLabelSourceConfigByNodeId[destinationKey] = config
        }
    default:
        break
    }

    if let mode = source?.peopleSourceByNodeId[sourceKey] {
        tab.graph?.peopleSourceByNodeId[destinationKey] = mode
    }
    if let filters = source?.peopleTeamFiltersByNodeId[sourceKey] {
        tab.graph?.peopleTeamFiltersByNodeId[destinationKey] = filters
    }
    if let entries = source?.customPeopleByNodeId[sourceKey] {
        tab.graph?.customPeopleByNodeId[destinationKey] = entries.map {
            DashboardGraph.CustomPeopleEntry(position: $0.position, name: $0.name, teamName: $0.teamName)
        }
    }
}
private func handleNodeTapSelect(_ nodeId: UUID) {
    #if os(macOS)
    focusGraphSurface()
    #else
    graphIsFocused = true
    #endif
    #if os(macOS)
    // Prefer the click event's own modifiers; the global key state can lag or miss them.
    let isShift = NSEvent.modifierFlags.contains(.shift)
        || (NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
    #else
    let isShift = false
    #endif

    interaction.setSelectedLinkId(nil)
    if isShift {
        if selectedGraphNodeIds.contains(nodeId) {
            selectedGraphNodeIds.remove(nodeId)
        } else {
            selectedGraphNodeIds.insert(nodeId)
        }
    } else {
        selectedGraphNodeIds = [nodeId]
    }
}

private func selectAllVisibleGraphNodes() {
    #if os(macOS)
    focusGraphSurface()
    #else
    graphIsFocused = true
    #endif
    interaction.setSelectedLinkId(nil)
    selectedGraphNodeIds = Set(allVisibleGraphNodeIds)
}

/// Moves the selected nodes by a keyboard step, as one undo step.
private func nudgeSelectedGraphNodes(dx: CGFloat, dy: CGFloat) {
    let hidden = hiddenGraphNodeIds
    let ids = selectedGraphNodeIds.filter { !hidden.contains($0) && tab.graph?.tileLayouts[$0] != nil }
    guard !ids.isEmpty else { return }
    var positions: [UUID: CGPoint] = [:]
    for id in ids {
        let p = persistedNodePosition(for: id)
        positions[id] = CGPoint(x: p.x + dx, y: p.y + dy)
    }
    commitGraphEdit(actionName: ids.count == 1 ? "Move Node" : "Move Nodes") {
        setNodePositions(positions)
    }
}

/// Graph step for one arrow-key press; Shift moves a full grid cell.
private static func graphNudgeStep(shift: Bool) -> CGFloat { shift ? 40 : 10 }

// MARK: - Arrange (Edit ▸ Arrange in Automation View)

/// A node's drawn size: measured once it has been on screen, the collision guess before that.
private func graphNodeArrangeSize(for id: UUID) -> CGSize {
    if let measured = measuredNodeSizes[id], measured.width > 1, measured.height > 1 { return measured }
    return nodeCollisionSize(for: id)
}

private func graphArrangeRects(for ids: [UUID]) -> [UUID: CGRect] {
    var rects: [UUID: CGRect] = [:]
    for id in ids {
        rects[id] = nodeRect(center: persistedNodePosition(for: id), size: graphNodeArrangeSize(for: id))
    }
    return rects
}

/// Align, Distribute and Tidy Up, each as one undo step.
private func applyGraphArrangeCommand(_ command: GraphArrangeCommand) {
    let visible = allVisibleGraphNodeIds
    let selected = visible.filter { selectedGraphNodeIds.contains($0) }
    interaction.setSelectedLinkId(nil)

    let moved: [UUID: CGRect]
    let actionName: String
    switch command {
    case .align(let alignment):
        guard selected.count >= 2 else { return }
        moved = RectArrangement.aligned(graphArrangeRects(for: selected), to: alignment)
        actionName = "Align Nodes"
    case .distribute(let axis):
        guard selected.count >= 2 else { return }
        moved = RectArrangement.evenlySpaced(graphArrangeRects(for: selected), axis: axis, minimumGap: 40)
        actionName = "Distribute Nodes"
    case .tidyUp:
        // The selection when there is one to speak of, otherwise every visible node.
        let targets = selected.count >= 2 ? selected : visible
        guard targets.count >= 2 else { return }
        let rects = graphArrangeRects(for: targets)
        let bounds = rects.values.dropFirst().reduce(rects.values.first ?? .zero) { $0.union($1) }
        let links = (tab.graph?.links ?? []).map { link in
            (from: nodeIdFromPortId(link.fromPortId) ?? link.fromTileId,
             to: nodeIdFromPortId(link.toPortId) ?? link.toTileId)
        }
        let centers = GraphTidyLayout.layout(
            sizes: rects.mapValues(\.size),
            currentCenters: rects.mapValues { CGPoint(x: $0.midX, y: $0.midY) },
            links: links,
            origin: bounds.origin
        )
        var tidied: [UUID: CGRect] = [:]
        for (id, center) in centers {
            guard let rect = rects[id] else { continue }
            tidied[id] = CGRect(x: center.x - rect.width / 2, y: center.y - rect.height / 2, width: rect.width, height: rect.height)
        }
        moved = tidied
        actionName = "Tidy Up"
    }

    var positions: [UUID: CGPoint] = [:]
    for (id, rect) in moved {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        if !graphCGPointApproximatelyEqual(center, persistedNodePosition(for: id)) {
            positions[id] = center
        }
    }
    guard !positions.isEmpty else { return }
    commitGraphEdit(actionName: actionName) {
        setNodePositions(positions)
    }
}

/// The link within a few points of `viewPoint`, if any.
private func graphLinkHit(atViewPoint viewPoint: CGPoint) -> UUID? {
    #if os(macOS)
    let toleranceInView: CGFloat = 8
    #else
    let toleranceInView: CGFloat = 16
    #endif
    return GraphLinkGeometry.hitTest(
        graphPoint(fromViewPoint: viewPoint),
        curves: interaction.untrackedLinkCurves(),
        tolerance: toleranceInView / max(0.0001, zoom)
    )
}

/// Removes one link (undoable).
private func deleteGraphLink(id: UUID) {
    guard let link = tab.graph?.links.first(where: { $0.id == id }) else {
        interaction.setSelectedLinkId(nil)
        return
    }
    finalizePendingGraphEditUndo()
    registerGraphUndo(actionName: "Delete Link", before: snapshotGraphForUndo())
    tab.graph?.links.removeAll(where: { $0.id == id })

    // A variable keeps its last value only while something feeds it (as removeIncomingLinks).
    let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
    let stillFed = tab.graph?.links.contains(where: { (nodeIdFromPortId($0.toPortId) ?? $0.toTileId) == toId }) ?? false
    if isVariableNodeId(toId), !stillFed, var config = tab.graph?.variableNodeConfigByNodeId[toId.uuidString] {
        config.currentTextValue = nil
        config.currentNumberValue = nil
        config.currentBooleanValue = nil
        config.lastUpdatedAt = nil
        config.sourceNodeId = nil
        tab.graph?.variableNodeConfigByNodeId[toId.uuidString] = config
    }
    if interaction.untrackedSelectedLinkId == id { interaction.setSelectedLinkId(nil) }
    if interaction.untrackedHoveredLinkId == id { interaction.setHoveredLinkId(nil) }
    syncAutomationRuntimeActiveTab()
}

/// Delete key: the selected link if there is one, otherwise the selected nodes.
private func deleteGraphSelection() {
    if let linkId = interaction.untrackedSelectedLinkId {
        deleteGraphLink(id: linkId)
        return
    }
    deleteSelectedGraphNodes()
}

/// Nodes the given node can link to, for "Connect to…" (keyboard and VoiceOver users can't drag ports).
///
/// Every node's accessibility actions call this on each graph render, so roles and names come
/// from `connectTargetsMemo`: asking `linkNodeRole(for:)` (which scans the graph and derives
/// the canvas groups) for every pair made one render O(nodes²) of those, several seconds of
/// main-thread time for a 70-node graph. Same result as `receiverCandidateNodeIds(for:)`
/// filtered by `linkValidation(fromNodeId:toReceiverNodeId:)`.
private func connectTargets(from sourceNodeId: UUID) -> [GraphNodeMenuTarget] {
    let memo = connectTargetsMemo
    let role: (UUID) -> GraphLinkNodeRole = { id in memo.role(for: id) { linkNodeRole(for: $0) } }
    let features = graphLinkFeatureFlags
    let hidden = hiddenGraphNodeIds
    let sourceRole = role(sourceNodeId)
    let allowedReceiverRoles = GraphLinkPolicy.allowedReceiverRoles(for: sourceRole, features: features)
    let candidateIds = GraphConnectAccessibilityPolicy.uniqueCandidateIds(
        consoleNodeIds + (tab.graph?.moduleGroupNodeInstances ?? []).map(\.id)
    )
    return candidateIds
        .filter { candidateId in
            guard candidateId != sourceNodeId, !hidden.contains(candidateId) else { return false }
            let candidateRole = role(candidateId)
            guard GraphLinkPolicy.canReceiveLinks(nodeRole: candidateRole, features: features),
                  allowedReceiverRoles.contains(candidateRole) else { return false }
            return linkValidation(
                fromNodeId: sourceNodeId, toReceiverNodeId: candidateId,
                fromRole: sourceRole, toRole: candidateRole, features: features
            ).isAllowed
        }
        .map { GraphNodeMenuTarget(id: $0, name: memo.name(for: $0) { graphNodeDisplayName($0) }) }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

/// Links into or out of the node, for "Delete Link" in its menu.
private func linkMenuTargets(forNodeId nodeId: UUID) -> [GraphNodeMenuTarget] {
    guard let graph = tab.graph else { return [] }
    return graph.links.compactMap { link in
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        if fromId == nodeId {
            return GraphNodeMenuTarget(id: link.id, name: "To \(graphNodeDisplayName(toId))")
        }
        if toId == nodeId {
            return GraphNodeMenuTarget(id: link.id, name: "From \(graphNodeDisplayName(fromId))")
        }
        return nil
    }
}

/// Links `sourceNodeId` to `targetNodeId` from its first output (as a drag from that port would).
private func connectNodes(from sourceNodeId: UUID, to targetNodeId: UUID) {
    currentRepeaterOutputIndex = 0
    currentConditionOutputBranch = .`true`
    currentToggleOutputIsOn = true
    currentSequenceOutputStep = 0
    currentSmartLightOutputKind = "success"
    if isWordTriggerNodeId(sourceNodeId) {
        let canonicalId = isStandaloneWordTriggerNodeId(sourceNodeId)
            ? wordTriggerConfigNodeId
            : sourceNodeId
        if let firstRule = tab.graph?.wordTriggerConfigByNodeId[canonicalId.uuidString]?.rules.first {
            currentWordTriggerRuleId = firstRule.id
        }
    }
    currentButtonOutputConfigId = isMultiButtonNodeId(sourceNodeId) ? buttonsForButtonNode(sourceNodeId).first?.id : nil
    finalizePendingGraphEditUndo()
    let validation = linkValidation(fromNodeId: sourceNodeId, toReceiverNodeId: targetNodeId)
    let linked = commitLinkDrop(fromNodeId: sourceNodeId, hit: LinkReceiverHit(nodeId: targetNodeId, validation: validation))
    currentButtonOutputConfigId = nil
    // A refusal is already announced (with its reason) by showLinkRejection.
    if linked {
        AccessibilityNotification.Announcement("Linked \(graphNodeDisplayName(sourceNodeId)) to \(graphNodeDisplayName(targetNodeId))").post()
    }
}

/// "Connect to…" and "Delete Link" for a node's context menu. The menus build their
/// items only when opened.
/// Cut and Copy in a node's context menu: the selection when this node is part of it,
/// otherwise just this node (which becomes the selection, as Duplicate does).
@ViewBuilder
private func graphNodeClipboardMenuItems(nodeId: UUID) -> some View {
    let isCopyable = tab.graph?.moduleGroupNodeInstances.contains {
        $0.id == nodeId && $0.groupKey != DashboardGraph.buttonTriggerGroupKey
    } ?? false

    Button("Cut") {
        selectForGraphNodeMenu(nodeId)
        performGraphClipboardCommand(.cut, viewSize: .zero)
    }
    .disabled(!isCopyable || isLiveMode)

    Button("Copy") {
        selectForGraphNodeMenu(nodeId)
        performGraphClipboardCommand(.copy, viewSize: .zero)
    }
    .disabled(!isCopyable)
}

private func selectForGraphNodeMenu(_ nodeId: UUID) {
    if !selectedGraphNodeIds.contains(nodeId) {
        selectedGraphNodeIds = [nodeId]
    }
    // Cut deletes the selected wire instead of the nodes while one is selected.
    interaction.setSelectedLinkId(nil)
}

/// Right-click (long-press on iPad) on the empty graph. Nodes and wires keep their own menus.
@ViewBuilder
private func graphBackgroundContextMenu(viewSize: CGSize) -> some View {
    if isWorkEnabled && !isLiveMode {
        Button("Add Node\u{2026}") {
            openAddNodeOverlay(atViewPoint: graphPointer.isOverEmptyCanvas ? graphPointer.viewportLocation : nil)
        }

        // At the spot that was right-clicked (pointer), or where they were copied from (touch).
        DashboardPasteMenuItem(isAvailable: { DashboardClipboard.hasGraphNodes }) {
            performGraphClipboardCommand(.paste, viewSize: viewSize)
        }

        Button("Select All") {
            selectAllVisibleGraphNodes()
        }
        .disabled(allVisibleGraphNodeIds.isEmpty)

        Divider()

        Button("Tidy Up") {
            applyGraphArrangeCommand(.tidyUp)
        }
        .disabled(allVisibleGraphNodeIds.count < 2)
    }
}

/// Edit ▸ Arrange in a node's context menu. Align and Distribute act on the selection when
/// this node is one of two or more selected; Tidy Up works like the Edit menu's (the
/// selection, or every visible node when fewer than two are selected).
@ViewBuilder
private func graphNodeArrangeMenu(nodeId: UUID) -> some View {
    let canArrangeGroup = selectedGraphNodeIds.contains(nodeId) && selectedGraphNodeIds.count >= 2

    Menu("Arrange") {
        Menu("Align") {
            ForEach(ArrangeAlignment.allCases, id: \.self) { alignment in
                Button(alignment.title) {
                    applyGraphArrangeCommand(.align(alignment))
                }
                if alignment == .right {
                    Divider()
                }
            }
        }
        .disabled(!canArrangeGroup)

        Divider()

        Button("Distribute Horizontally") {
            applyGraphArrangeCommand(.distribute(.horizontal))
        }
        .disabled(!canArrangeGroup)

        Button("Distribute Vertically") {
            applyGraphArrangeCommand(.distribute(.vertical))
        }
        .disabled(!canArrangeGroup)

        Divider()

        Button("Tidy Up") {
            applyGraphArrangeCommand(.tidyUp)
        }
    }
}

@ViewBuilder
private func graphNodeLinkMenuItems(nodeId: UUID) -> some View {
    Menu("Connect to\u{2026}") {
        GraphNodeMenuTargetList(
            emptyText: "No compatible nodes",
            targets: { connectTargets(from: nodeId) },
            onSelect: { connectNodes(from: nodeId, to: $0) }
        )
    }
    Menu("Delete Link") {
        GraphNodeMenuTargetList(
            emptyText: "No links",
            targets: { linkMenuTargets(forNodeId: nodeId) },
            onSelect: { deleteGraphLink(id: $0) }
        )
    }
}

/// VoiceOver/keyboard path to connecting nodes: a "Connect to …" action per compatible node,
/// on boards small enough for that (`GraphConnectAccessibilityPolicy`). On bigger boards the
/// node's context menu ("Connect to…") is the way.
private func nodeConnectAccessibility(_ nodeId: UUID) -> GraphNodeConnectAccessibility {
    GraphNodeConnectAccessibility(
        targets: {
            let offers = connectTargetsMemo.offersAccessibilityActions {
                GraphConnectAccessibilityPolicy.offersActions(
                    nodeCount: allVisibleGraphNodeIds.count,
                    targetCount: tab.graph?.moduleGroupNodeInstances.count ?? 0
                )
            }
            return offers ? connectTargets(from: nodeId) : []
        },
        onConnect: { connectNodes(from: nodeId, to: $0) }
    )
}

private var hiddenGraphNodeIds: Set<UUID> {
    Set(tab.graph?.hiddenNodeIds ?? [])
}

private func updateHiddenNodesFlag() {
    GraphDashboardPersistenceAdapter.setHasHiddenNodesFlag(!hiddenGraphNodeIds.isEmpty)
}

private func toggleHiddenForSelectedGraphNodes() {
    guard !selectedGraphNodeIds.isEmpty else { return }
    if tab.graph == nil { tab.graph = DashboardGraph() }

    let currentHidden = hiddenGraphNodeIds
    let shouldHide = selectedGraphNodeIds.contains { !currentHidden.contains($0) }

    registerGraphUndo(actionName: shouldHide ? "Hide Nodes" : "Show Nodes", before: snapshotGraphForUndo())

    var updatedHidden = currentHidden
    if shouldHide {
        updatedHidden.formUnion(selectedGraphNodeIds)
        selectedGraphNodeIds.removeAll()
    } else {
        updatedHidden.subtract(selectedGraphNodeIds)
    }

    tab.graph?.hiddenNodeIds = Array(updatedHidden)
    updateHiddenNodesFlag()
}

private func unhideAllGraphNodes() {
    guard let graph = tab.graph, !graph.hiddenNodeIds.isEmpty else { return }
    registerGraphUndo(actionName: "Show Hidden Nodes", before: snapshotGraphForUndo())
    tab.graph?.hiddenNodeIds = []
    updateHiddenNodesFlag()
}

// Viewport pan/zoom live in `interaction`. Reads are untracked so gesture math and
// helpers never subscribe this body; writes (including inside withAnimation) update
// only GraphViewportTransform and the zoom controls.
private var pan: CGSize {
    get { interaction.untrackedPan }
    nonmutating set { interaction.pan = newValue }
}
private var zoom: CGFloat {
    get { interaction.untrackedZoom }
    nonmutating set { interaction.setZoom(newValue) }
}

// Node width constants for consistent layout and link offsets
private let senderNodeWidth: CGFloat = 420
private let consoleNodeWidth: CGFloat = 380

@AppStorage("relay.graph.forceDetailedNodeRendering")
private var forceDetailedNodeRendering: Bool = false
@State private var showGraphPerformanceNoticeDetails: Bool = false

// Read live mode directly from storage so node simplification is always
// current regardless of how isLiveMode is threaded from the parent.
@AppStorage("dashboard_live_mode_enabled")
private var liveModeFromStorage: Bool = false

private var graphNodeCountForPerformanceMode: Int {
    let canvasCount = cachedModuleGroups.filter(\.isCanvasBacked).count
    let graphCount = tab.graph?.moduleGroupNodeInstances.count ?? 0
    return canvasCount + graphCount
}

private var shouldUseGraphNodePerformanceMode: Bool {
    graphNodeCountForPerformanceMode >= 18
}

private var isGraphSimplifiedModeActive: Bool {
    // Zoomed out: show summary cards (see GraphInteractionStore.isZoomedOut). This read
    // is tracked, but the flag only changes when the zoom threshold is crossed.
    shouldUseGraphNodePerformanceMode || interaction.isZoomedOut
}

/// While zooming back in past the compact-card threshold: the nodes allowed to show full
/// forms so far, or nil when no reveal is in progress. Building every full form in one
/// frame stalled ~150 ms, so they're revealed a few per frame, nearest the center first.
@State private var detailRevealedNodeIds: Set<UUID>? = nil
@State private var detailRevealTask: Task<Void, Never>? = nil
private static let detailRevealBatchSize = 3

private func handleZoomedOutChange(wasZoomedOut: Bool, isZoomedOut: Bool, viewportSize: CGSize) {
    detailRevealTask?.cancel()
    detailRevealTask = nil
    guard wasZoomedOut, !isZoomedOut, !shouldUseGraphNodePerformanceMode else {
        detailRevealedNodeIds = nil
        return
    }
    let ordered = nodeIdsNearestViewportCenterFirst(viewportSize: viewportSize)
    guard ordered.count > Self.detailRevealBatchSize else {
        detailRevealedNodeIds = nil
        return
    }
    detailRevealedNodeIds = Set(ordered.prefix(Self.detailRevealBatchSize))
    detailRevealTask = Task { @MainActor in
        var index = Self.detailRevealBatchSize
        while index < ordered.count {
            // One batch per frame: let the previous batch render first.
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled else { return }
            let next = ordered[index..<min(index + Self.detailRevealBatchSize, ordered.count)]
            detailRevealedNodeIds?.formUnion(next)
            index += Self.detailRevealBatchSize
        }
        try? await Task.sleep(nanoseconds: 16_000_000)
        guard !Task.isCancelled else { return }
        // Anything without a stored position (and any node added meanwhile) shows now.
        detailRevealedNodeIds = nil
        detailRevealTask = nil
    }
}

private func nodeIdsNearestViewportCenterFirst(viewportSize: CGSize) -> [UUID] {
    let zoom = max(0.0001, interaction.untrackedZoom)
    let pan = interaction.untrackedPan
    let center = CGPoint(
        x: (viewportSize.width / 2 - pan.width) / zoom,
        y: (viewportSize.height / 2 - pan.height) / zoom
    )
    let layouts = tab.graph?.tileLayouts ?? [:]
    return layouts.keys.sorted { lhs, rhs in
        let a = nodePosition(for: lhs), b = nodePosition(for: rhs)
        return hypot(a.x - center.x, a.y - center.y) < hypot(b.x - center.x, b.y - center.y)
    }
}

private var showGraphPerformanceNotice: Bool {
    shouldUseGraphNodePerformanceMode
}

private func shouldRenderDetailedGraphNode(_ nodeId: UUID) -> Bool {
    if !isGraphSimplifiedModeActive {
        guard let revealed = detailRevealedNodeIds else { return true }
        if revealed.contains(nodeId) { return true }
    }
    if selectedGraphNodeIds.contains(nodeId) { return true }
    if linkingFromNodeId == nodeId { return true }
    if hoverReceiverNodeId == nodeId || hoverInvalidReceiverNodeId == nodeId { return true }
    return false
}

private func graphNodeSummaryIcon(for key: String) -> String {
    if key == DashboardGraph.buttonTriggerGroupKey { return "button.programmable" }
    if key.hasPrefix("source.console") { return "text.line.first.and.arrowtriangle.forward" }
    if key.hasPrefix("source.wireless") { return "antenna.radiowaves.left.and.right" }
    if key.hasPrefix("source.") { return "arrow.down.circle.fill" }
    if key.hasPrefix("destination.") { return "arrow.up.circle.fill" }
    if key.hasPrefix("moduleGroup.person") { return "person.2.fill" }
    if key.hasPrefix("moduleGroup.pco") { return "list.bullet.rectangle.portrait" }
    if key.hasPrefix("moduleGroup.") { return "square.stack.3d.up.fill" }
    if key.hasPrefix("utility.variable") { return "number.square.fill" }
    if key.hasPrefix("utility.") { return "switch.2" }
    return "circle.grid.2x2.fill"
}

private func graphNodeSummarySubtitle(for key: String) -> String {
    if key == DashboardGraph.buttonTriggerGroupKey { return "Canvas Button Trigger" }
    if key == "utility.variable" { return "Variable" }
    if key == "source.consoleImport" { return "Console Import Source" }
    if key == "source.wirelessImport" { return "Wireless Import Source" }
    if key == "moduleGroup.person" { return "People Group" }
    if key == "moduleGroup.pco" { return "Planning Center" }
    if key.hasPrefix("moduleGroup.") { return "Canvas Group" }
    if key.hasPrefix("source.") { return "Source" }
    if key.hasPrefix("destination.") { return "Destination" }
    if key.hasPrefix("action.") { return "Action" }
    if key.hasPrefix("utility.") { return "Utility" }
    return key
}

private func graphNodeSummaryDetailText(
    nodeId: UUID,
    key: String,
    syntheticGroup: ModuleGroup
) -> String {
    let memberCount = syntheticGroup.members.count
    if memberCount > 0 {
        return "\(memberCount) linked item\(memberCount == 1 ? "" : "s")"
    }

    guard let graph = tab.graph else { return "No linked items" }
    let links = graph.links
    let counts = nodeLookup.linkCounts.value(sources: [ArrayStorageToken(links)]) {
        GraphNodeLookupIndex.linkCountsByNodeId(links)
    }[nodeId] ?? GraphNodeLookupIndex.LinkCounts()
    let inboundCount = counts.inbound
    let outboundCount = counts.outbound

    if inboundCount == 0 && outboundCount == 0 {
        return "No linked items"
    }

    if key == "utility.variable" {
        var parts: [String] = []
        if inboundCount > 0 {
            parts.append("\(inboundCount) input link\(inboundCount == 1 ? "" : "s")")
        }
        if outboundCount > 0 {
            parts.append("\(outboundCount) output link\(outboundCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " • ")
    }

    let totalLinks = inboundCount + outboundCount
    return "\(totalLinks) linked connection\(totalLinks == 1 ? "" : "s")"
}

private var graphPerformanceNoticeButton: some View {
    Button {
        showGraphPerformanceNoticeDetails.toggle()
    } label: {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Color.yellow)
            .padding(8)
            .background(
                Circle()
                    .fill(Color.black.opacity(0.64))
            )
            .overlay(
                Circle().stroke(Color.yellow.opacity(0.45), lineWidth: 1)
            )
    }
    .buttonStyle(.plain)
    .help("Automation performance mode")
    .popover(isPresented: $showGraphPerformanceNoticeDetails, arrowEdge: .top) {
        VStack(alignment: .leading, spacing: 10) {
            Text("Large automation graph")
                .font(.headline)

            Text("To keep editing responsive, Relay can simplify unselected node cards when many nodes are visible.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(isGraphSimplifiedModeActive
                 ? "Simplified node cards are currently enabled."
                 : "Full node details are currently enabled. Responsiveness may decrease on very large graphs.")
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
}

private func graphNodeSummaryCard(
    title: String,
    subtitle: String,
    systemImage: String,
    accent: Color,
    width: CGFloat,
    detail: String? = nil,
    fullHeight: CGFloat? = nil
) -> some View {
    GraphNodeCompactSummary(
        systemImage: systemImage,
        title: title,
        subtitle: subtitle,
        detail: detail,
        accent: accent,
        minHeight: graphNodeCompactContentHeight(fullHeight: fullHeight, padding: 12)
    )
    .padding(12)
    .frame(width: width, alignment: .leading)
    // `accent` is the full-strength category color. The tint is a little stronger than
    // the full node chrome so the category stays readable when the canvas is zoomed out.
    .background(
        ZStack {
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.cornerRadius, style: .continuous)
                .fill(Color.white.opacity(GraphNodeStyleTokens.baseFillOpacity))
            RoundedRectangle(cornerRadius: GraphNodeStyleTokens.cornerRadius, style: .continuous)
                .fill(accent.opacity(0.18))
                .blendMode(.screen)
        }
    )
    .overlay(
        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.cornerRadius, style: .continuous)
            .stroke(accent.opacity(0.55), lineWidth: 1.5)
    )
}

private func recordGraphNodeMount(kind: String, detailed: Bool) {
    RelayDiagnosticsStore.shared.incrementCounter("ui.graph.nodeMount")
    RelayDiagnosticsStore.shared.incrementCounter("ui.graph.nodeMount.\(detailed ? "detailed" : "summary")")
    RelayDiagnosticsStore.shared.incrementCounter("ui.graph.nodeMount.kind.\(kind).\(detailed ? "detailed" : "summary")")
}

private func recordGraphLayerPreparation(
    key: String,
    duration: TimeInterval,
    details: String
) {
    RelayDiagnosticsStore.shared.recordPerformanceMetric(
        key,
        duration: duration,
        details: details,
        slowThreshold: 0.010
    )
}

// MARK: - PCO Rundown Snapshot Titles (captured)

/// Prefer the live tab snapshot titles when present so Automation can react to
/// Planning Center changes without forcing a mode switch. Fall back to the
/// caller-provided captured snapshot, then reflection-based extraction.
private var resolvedPCORundownSnapshotTitles: [String] {
    // Sanitize to avoid accidentally treating unrelated UI labels as rundown items.

    // 1) Prefer the live tab snapshot when available.
    if !tab.pcoRundownSnapshotTitles.isEmpty {
        return sanitizeRundownTitles(tab.pcoRundownSnapshotTitles)
    }

    // 2) Fall back to the explicit snapshot passed in from the caller.
    if !pcoRundownSnapshotTitles.isEmpty {
        return sanitizeRundownTitles(pcoRundownSnapshotTitles)
    }

    // 3) If the tab has a directly stored string array snapshot, use it.
    if let direct = GraphReflectionAdapter.reflectedStringArray(from: tab, keys: [
        "pcoRundownSnapshotTitles",
        "rundownSnapshotTitles",
        "capturedRundownTitles"
    ]), !direct.isEmpty {
        return sanitizeRundownTitles(direct)
    }

    // 4) Best-effort: try to extract titles from common PCO order/rundown collections on the tab.
    if let any = GraphReflectionAdapter.reflectedAny(from: tab, keys: [
        "pcoRundownItems",
        "pcoRundownRows",
        "pcoServiceOrder",
        "pcoServiceOrderItems",
        "pcoOrder",
        "pcoOrderItems",
        "serviceOrder",
        "serviceOrderItems",
        "rundownItems",
        "rundownRows"
    ]) {
        let extracted = GraphReflectionAdapter.extractTitlesAndKeys(fromArrayAny: any)
        if !extracted.isEmpty {
            let packed: [String] = extracted.map { pair in
                let t = pair.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let k = pair.key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return k.isEmpty ? t : (t + "\n__KEY__:" + k)
            }
            return sanitizeRundownTitles(packed)
        }

        // Fallback: titles only
        let extractedTitles = GraphReflectionAdapter.extractTitles(fromArrayAny: any)
        if !extractedTitles.isEmpty {
            return sanitizeRundownTitles(extractedTitles)
        }
    }

    return []
}

private func graphPeopleLabelsForSendAll() -> [String] {
    let groups = computedModuleGroups()
    let canvasPeopleMembers = computedCanvasPeopleMembers(groups: groups)
    let synthesizedPeopleMembers = canvasPeopleMembers.isEmpty ? cachedSynthesizedPeopleMembersFromPCO : []
    let allPeopleMembers: [ModuleMember] = !canvasPeopleMembers.isEmpty
        ? canvasPeopleMembers
        : synthesizedPeopleMembers
    return allPeopleMembers
        .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
}


private func installSendAllListenerIfNeeded() -> Bool {
    guard !didInstallSendAllListenerInGraph else { return false }
    didInstallSendAllListenerInGraph = true

    GraphActionExecutor.installSendAllToConsolesListener(
        snapshotDevicesProvider: {
            ExternalDevicesStore.shared.currentSnapshot().devices.map { $0 as Any }
        },
        rundownTitlesProvider: {
            resolvedPCORundownSnapshotTitles
        },
        peopleLabelsProvider: {
            graphPeopleLabelsForSendAll()
        },
        linkedConsoleIdsProvider: nil,
        pcoRundownLinkedConsoleIdsProvider: nil,
        rundownTitlesForConsoleProvider: { consoleId in
            let consoleNodeId = firstConsoleNodeId(forDeviceId: consoleId)
                ?? graphNodeId(forExternalDeviceId: consoleId)
            let groups = computedModuleGroups()
            let linked = isPCORundownLinked(toConsoleNodeId: consoleNodeId)
            return linked ? packedRundownSnapshotTitles(forConsoleNodeId: consoleNodeId, currentGroups: groups) : []
        },
        log: { _ in }
    )

    return true
}

private func refreshSendAllListenerForGraphChange() {
    didInstallSendAllListenerInGraph = false
    GraphActionExecutor.resetSendAllListener()
    _ = installSendAllListenerIfNeeded()
}

private func sanitizeRundownTitles(_ raw: [String]) -> [String] {
    // Remove empties, obvious non-rundown labels, and de-dup adjacent duplicates.
    // This prevents strings like tab names ("Tab 1"), generic "Tile"/"Person" labels,
    // or person assignment labels ("Soprano 1 — Beth") from being treated as snapshot titles.
    //
    // Supports packed key form: "Title\n__KEY__:A". Sanitization filters by the base title,
    // but preserves the packed key in the returned value.

    func unpack(_ s: String) -> (title: String, key: String?, raw: String) {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if let payload = VistaPCORundownPayloadCodec.decode(from: trimmed) {
            return (payload.title, payload.keyName, trimmed)
        }
        if let r = trimmed.range(of: "\n__KEY__:") {
            let t = String(trimmed[..<r.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let kRaw = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let k = kRaw.isEmpty ? nil : kRaw
            return (t, k, trimmed)
        }
        return (trimmed, nil, trimmed)
    }

    func repack(title: String, key: String?) -> String {
        guard let key, !key.isEmpty else { return title }
        return title + "\n__KEY__:" + key
    }

    let bannedExact: Set<String> = Set(
        [
            "tile", "tiles",
            "person", "people",
            "planning center",
            "pco",
            "tab", "tab 1", "tab 2",
            tab.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        ]
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        .filter { !$0.isEmpty }
    )

    let unpacked: [(title: String, key: String?, raw: String)] = raw
        .map { unpack($0) }
        .map {
            (
                title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines),
                key: $0.key?.trimmingCharacters(in: .whitespacesAndNewlines),
                raw: $0.raw
            )
        }
        .filter { !$0.title.isEmpty }
        .filter { !bannedExact.contains($0.title.lowercased()) }
        // Exclude person-style labels like "Role — Name" which are not rundown items.
        .filter { !$0.title.contains(" — ") }

    guard !unpacked.isEmpty else { return [] }

    var result: [String] = []
    result.reserveCapacity(unpacked.count)

    var lastTitle: String? = nil
    var lastKey: String? = nil
    for item in unpacked {
        // De-dup adjacent duplicates by (title,key)
        if lastTitle == item.title, lastKey == item.key {
            continue
        }
        lastTitle = item.title
        lastKey = item.key
        if VistaPCORundownPayloadCodec.decode(from: item.raw) != nil {
            result.append(item.raw)
        } else {
            result.append(repack(title: item.title, key: item.key))
        }
    }
    return result
}

// MARK: - Graph-only Add Node (module-group nodes)

private struct AddableGroup: Identifiable {
    let id: String   // key
    let title: String
    let systemImage: String
    let category: String
    let subtitle: String
    let isEnabled: Bool
    var isPreview: Bool = false
}

private struct DestinationPickerOption: Identifiable {
    let id: UUID
    let title: String
}

private struct DestinationPickerState: Identifiable {
    let id = UUID()
    let groupKey: String
    let title: String
    let options: [DestinationPickerOption]
}

/// The snapshot's devices of one kind, in snapshot order. The same array is returned until the
/// snapshot changes (see `GraphNodeLookupIndex.devicesByKind`).
private func externalDevices(ofKind kind: ExternalDeviceKind) -> [ExternalDeviceConfig] {
    let devices = externalDevicesSnapshot
    let byKind = nodeLookup.devicesByKind.value(sources: [ArrayStorageToken(devices)]) {
        GraphNodeLookupIndex.devicesByKind(devices)
    }
    return byKind[kind] ?? []
}

private var availableAudioConsoleDevices: [ExternalDeviceConfig] {
    externalDevices(ofKind: .audioConsole)
}

private var availableShureDevices: [ExternalDeviceConfig] {
    externalDevices(ofKind: .shureWireless)
}

private var availableSennheiserDevices: [ExternalDeviceConfig] {
    externalDevices(ofKind: .sennheiserWireless)
}

private var availableKLANGDevices: [ExternalDeviceConfig] {
    externalDevices(ofKind: .klangProcessor)
}

private var availableShureDestinationDevices: [ExternalDeviceConfig] {
    availableShureDevices.filter { $0.shureSupportsDestinationCommands }
}

    private var availableSennheiserDestinationDevices: [ExternalDeviceConfig] {
        availableSennheiserDevices.filter { $0.sennheiserSupportsDestinationCommands }
    }

private var addableGroups: [AddableGroup] {
    let sortedLANPeers = lanPeers.sorted {
        ($0.deviceName ?? $0.endpointKey).localizedCaseInsensitiveCompare($1.deviceName ?? $1.endpointKey) == .orderedAscending
    }
    let groups = [
        AddableGroup(
            id: "action.notify",
            title: "Show Notification",
            systemImage: "bell.fill",
            category: "Actions",
            subtitle: "Post an in-app notification",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.lanNotify",
            title: "Send LAN Notification",
            systemImage: "wifi",
            category: "Actions",
            subtitle: sortedLANPeers.isEmpty ? "Send a notification to Relay peers on LAN" : "Send a notification to a Relay peer",
            isEnabled: lanNotificationsEnabled
        ),
        AddableGroup(
            id: "action.appControl",
            title: "In-App Action",
            systemImage: "macwindow.on.rectangle",
            category: "Actions",
            subtitle: "Switch tabs, toggle modes, refresh PCO, and save",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.smartLightControl",
            title: "Smart Light Control",
            systemImage: "lightbulb.2",
            category: "Actions",
            subtitle: "Control Philips Hue, Govee, and future light providers",
            isEnabled: SmartLightFeatureFlags.isEnabled,
            isPreview: true
        ),
        AddableGroup(
            id: "action.midiSend",
            title: "MIDI Send",
            systemImage: "pianokeys",
            category: "Actions",
            subtitle: "Send a MIDI note, CC, PC, or SysEx message",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.oscSend",
            title: "OSC Send",
            systemImage: "paperplane",
            category: "Actions",
            subtitle: "Send a custom OSC message",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.httpRequest",
            title: "HTTP Request",
            systemImage: "network",
            category: "Actions",
            subtitle: "Send a GET, POST, or other HTTP request to any URL",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.setVariable",
            title: "Set Variable",
            systemImage: "equal.square.fill",
            category: "Actions",
            subtitle: "Set a Variable node to a fixed value",
            isEnabled: isGraphVariablesFeatureEnabled
        ),
        AddableGroup(
            id: "action.proPresenterTrigger",
            title: "ProPresenter",
            systemImage: "play.rectangle.on.rectangle",
            category: "Destinations",
            subtitle: "Slides, clear, macros, looks, timers and messages in ProPresenter",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.resolumeTrigger",
            title: "Resolume",
            systemImage: "square.grid.3x3.square",
            category: "Destinations",
            subtitle: "Fire a Resolume clip or column",
            isEnabled: true
        ),
        AddableGroup(
            id: "destination.console",
            title: "Console",
            systemImage: "slider.horizontal.3",
            category: "Destinations",
            subtitle: "Send assignments, snapshots, and cues to a console",
            isEnabled: !availableAudioConsoleDevices.isEmpty
        ),
        AddableGroup(
            id: "destination.vista",
            title: "Vista",
            systemImage: "light.beacon.max",
            category: "Destinations",
            subtitle: "Export cue lists and trigger basic Vista OSC commands",
            isEnabled: isVistaIntegrationEnabled && !availableVistaDestinationDevices.isEmpty,
            isPreview: true
        ),
        AddableGroup(
            id: "action.shureSend",
            title: "Shure Wireless",
            systemImage: "dot.radiowaves.left.and.right",
            category: "Destinations",
            subtitle: "Send commands to Shure receivers",
            isEnabled: !availableShureDestinationDevices.isEmpty
        ),
        AddableGroup(
            id: "action.sennheiserSend",
            title: "Sennheiser Wireless",
            systemImage: "dot.radiowaves.left.and.right",
            category: "Destinations",
            subtitle: "Send commands to Sennheiser receivers",
            isEnabled: !availableSennheiserDestinationDevices.isEmpty
        ),
        AddableGroup(
            id: "action.klang",
            title: "KLANG",
            systemImage: "headphones",
            category: "Destinations",
            subtitle: "Cue a mix, mute or set levels, or recall a snapshot on a KLANG processor",
            isEnabled: !availableKLANGDevices.isEmpty
        ),
        AddableGroup(
            id: "action.musicPlayer",
            title: "Music Player",
            systemImage: "music.note",
            category: "Destinations",
            subtitle: "Play a playlist, pause, skip, set the volume or fade Spotify or Apple Music",
            isEnabled: true
        ),
        AddableGroup(
            id: "action.companion",
            title: "Companion",
            systemImage: "square.grid.3x2",
            category: "Destinations",
            subtitle: "Press a Companion button or set a Companion variable",
            isEnabled: !CompanionProfilesStore.shared.profiles.isEmpty,
            isPreview: true
        ),
        AddableGroup(
            id: "action.sendAllConsoles",
            title: "Send to All Consoles",
            systemImage: "bolt.fill",
            category: "Actions",
            subtitle: "Fire Send All (assignments/snapshots) across every console",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.repeater",
            title: "Repeater",
            systemImage: "repeat",
            category: "Utility",
            subtitle: "Repeat downstream actions with a delay",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.delay",
            title: "Delay",
            systemImage: "clock.arrow.circlepath",
            category: "Utility",
            subtitle: "Pause a trigger before continuing",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.merge",
            title: "Merge",
            systemImage: "arrow.triangle.merge",
            category: "Utility",
            subtitle: "Combine multiple trigger inputs into a single output",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.toggle",
            title: "Toggle",
            systemImage: "switch.2",
            category: "Utility",
            subtitle: "Alternates between two outputs on each trigger fire",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.counter",
            title: "Counter",
            systemImage: "number.square",
            category: "Utility",
            subtitle: "Fire downstream only after receiving N triggers",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.sequence",
            title: "Sequence",
            systemImage: "list.number",
            category: "Utility",
            subtitle: "Cycle through outputs in order on each trigger fire",
            isEnabled: true
        ),
        AddableGroup(
            id: "utility.latch",
            title: "Latch / Gate",
            systemImage: "lock.open",
            category: "Utility",
            subtitle: "Block or allow triggers based on an enabled/disabled state",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.midiReceive",
            title: "MIDI Receive",
            systemImage: "pianokeys",
            category: "Triggers",
            subtitle: "Receive MIDI Program Change to trigger automations",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.oscReceive",
            title: "OSC Receive",
            systemImage: "dot.radiowaves.left.and.right",
            category: "Triggers",
            subtitle: "Receive OSC to trigger automations",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.sennheiser",
            title: "Sennheiser Wireless",
            systemImage: "music.microphone",
            category: "Triggers",
            subtitle: "Wireless status triggers",
            isEnabled: !availableSennheiserDevices.isEmpty
        ),
        AddableGroup(
            id: "moduleGroup.shure",
            title: "Shure Wireless",
            systemImage: "music.microphone",
            category: "Triggers",
            subtitle: "Wireless status triggers",
            isEnabled: !availableShureDevices.isEmpty
        ),
        AddableGroup(
            id: "moduleGroup.time",
            title: "Time",
            systemImage: "clock",
            category: "Triggers",
            subtitle: "Time-based triggers",
            isEnabled: true
        ),
        AddableGroup(
            id: DashboardGraph.valueTriggerGroupKey,
            title: "Value",
            systemImage: "number.square",
            category: "Triggers",
            subtitle: "Fire when a live value changes, matches something, or crosses a number",
            isEnabled: true,
            isPreview: true
        ),
        AddableGroup(
            id: DashboardGraph.timecodeTriggerGroupKey,
            title: "Timecode",
            systemImage: "timer",
            category: "Triggers",
            subtitle: "Fire when MIDI timecode reaches a set time, starts, or stops",
            isEnabled: true,
            isPreview: true
        ),
        AddableGroup(
            id: "moduleGroup.dbThreshold",
            title: "dB Threshold",
            systemImage: "speaker.wave.2.fill",
            category: "Triggers",
            subtitle: "Trigger events when a SPL Meter crosses a threshold",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.manualTrigger",
            title: "Manual Trigger",
            systemImage: "hand.tap",
            category: "Triggers",
            subtitle: "Tap a button to fire a trigger event",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.keystrokeTrigger",
            title: "Keystroke Trigger",
            systemImage: "keyboard",
            category: "Triggers",
            subtitle: "Trigger automations from Relay keyboard shortcuts",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.pcoItemChanged",
            title: "Planning Center",
            systemImage: "arrow.triangle.2.circlepath",
            category: "Triggers",
            subtitle: "Fire when LIVE moves to the next item or runs over, or the plan reloads",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.musicPlayer",
            title: "Music Player",
            systemImage: "music.note",
            category: "Triggers",
            subtitle: "Fire when Spotify or Apple Music changes track, starts, pauses or quits",
            isEnabled: true
        ),
        AddableGroup(
            id: DashboardGraph.dawTransportTriggerGroupKey,
            title: "DAW Transport",
            systemImage: "record.circle",
            category: "Triggers",
            subtitle: "Fire when a DAW Transport tile's DAW starts or stops playing or recording",
            isEnabled: true,
            isPreview: true
        ),
        AddableGroup(
            id: "moduleGroup.proPresenterTrigger",
            title: "ProPresenter State",
            systemImage: "tv",
            category: "Triggers",
            subtitle: "Fire when the current slide, presentation, message, or timer changes in ProPresenter",
            isEnabled: isProPresenterTriggerFeatureEnabled,
            isPreview: true
        ),
        AddableGroup(
            id: "moduleGroup.appState",
            title: "App State",
            systemImage: "app.badge",
            category: "Triggers",
            subtitle: "Fire on app launch, live mode changes, or tab switches",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.transcription",
            title: "Word Trigger",
            systemImage: "text.bubble.fill",
            category: "Triggers",
            subtitle: "Trigger events based on filtered words from Canvas Live Transcription module",
            isEnabled: false
        ),
        AddableGroup(
            id: "moduleGroup.pco",
            title: "Planning Center",
            systemImage: "list.bullet.rectangle",
            category: "Sources",
            subtitle: "Service plan, items, schedule, and LIVE",
            isEnabled: true
        ),
        AddableGroup(
            id: "moduleGroup.person",
            title: "People",
            systemImage: "person.3.fill",
            category: "Sources",
            subtitle: "Team members and assignments",
            isEnabled: true
        ),
        AddableGroup(
            id: "source.roster",
            title: "Roster Value",
            systemImage: "tablecells",
            category: "Sources",
            subtitle: "Use a value from the tab roster",
            isEnabled: true
        ),
        AddableGroup(
            id: "source.consoleImport",
            title: "Console Channel Name",
            systemImage: "slider.horizontal.3",
            category: "Sources",
            subtitle: "Use a synced/imported console channel name",
            isEnabled: !availableAudioConsoleDevices.isEmpty
        ),
        AddableGroup(
            id: "source.wirelessImport",
            title: "Wireless Channel Name",
            systemImage: "dot.radiowaves.left.and.right",
            category: "Sources",
            subtitle: "Use a cached wireless channel name",
            isEnabled: !availableShureDevices.isEmpty || !availableSennheiserDevices.isEmpty
        ),
        AddableGroup(
            id: "source.staticLabel",
            title: "Static Label",
            systemImage: "tag.fill",
            category: "Sources",
            subtitle: "Use a fixed text label",
            isEnabled: true
        ),
        AddableGroup(
            id: "source.currentTime",
            title: "Current Time",
            systemImage: "clock.fill",
            category: "Sources",
            subtitle: "Provides the current time of day as text or a number",
            isEnabled: true
        )
    ]

    var allGroups = groups

    if isGraphConditionalsFeatureEnabled {
        allGroups.append(
            AddableGroup(
                id: "utility.condition",
                title: "If / Else",
                systemImage: "arrow.triangle.branch",
                category: "Utility",
                subtitle: "Branch flow using payload or variable values",
                isEnabled: true,
                isPreview: true
            )
        )
    }

    if isGraphVariablesFeatureEnabled {
        allGroups.append(
            AddableGroup(
                id: "utility.variable",
                title: "Variable",
                systemImage: "textformat.alt",
                category: "Utility",
                subtitle: "Store a text, number, or boolean value for reuse",
                isEnabled: true
            )
        )
    }

    if !isVistaIntegrationEnabled {
        allGroups.removeAll { $0.id == "destination.vista" }
    }

    return allGroups.sorted { lhs, rhs in
        if lhs.category != rhs.category {
            return lhs.category < rhs.category
        }
        return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }
}

private func groupTitle(for key: String) -> String {
    groupTitle(for: key, addableTitles: nil)
}

/// `addableTitles`: Add Node titles by id, when the caller already built them (building
/// `addableGroups` once per node was a hot spot on big boards).
private func groupTitle(for key: String, addableTitles: [String: String]?) -> String {
    if key == "utility.condition" {
        return "If / Else"
    }
    if key == "utility.variable" {
        return "Variable"
    }
    if key == DashboardGraph.buttonTriggerGroupKey {
        return "Canvas Button"
    }
    if let addableTitles { return addableTitles[key] ?? key }
    return addableGroups.first(where: { $0.id == key })?.title ?? key
}

/// Tiles whose canvas Buttons have nodes on this board: this tab's, then the other board tabs'.
private var boardButtonTiles: [DashboardTileModel] {
    tab.tiles + otherBoardTabs.flatMap(\.tiles)
}

/// Looks up the live label of an auto-mirrored canvas Button node by its module id.
/// Falls back to "Canvas Button" if the source tile no longer exists.
private func resolveCanvasButtonTitle(forButtonModuleId moduleId: UUID) -> String {
    guard let entry = boardButtonModule(id: moduleId) else { return "Canvas Button" }
    let buttonModel = entry.model
    if buttonModel.buttons.count == 1 {
        let trimmed = buttonModel.buttons[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Canvas Button" : trimmed
    } else {
        // For multi-button: use tile name, or first button + count
        let tileName = entry.tileName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tileName.isEmpty { return tileName }
        let first = buttonModel.buttons[0].title.trimmingCharacters(in: .whitespacesAndNewlines)
        return first.isEmpty ? "Button Group (\(buttonModel.buttons.count))" : "\(first) +\(buttonModel.buttons.count - 1)"
    }
}

private func resolveCanvasButtonLabel(forButtonConfigId configId: UUID, inNodeId nodeId: UUID) -> String {
    for tile in boardButtonTiles {
        guard let modules = tile.modules else { continue }
        for module in modules {
            if case .button(let buttonModel) = module.kind, buttonModel.id == nodeId {
                if let config = buttonModel.buttons.first(where: { $0.id == configId }) {
                    let trimmed = config.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? "Button" : trimmed
                }
            }
        }
    }
    return "Button"
}

/// Returns the button configs for a multi-button canvas node (when count > 1), or empty array otherwise.
private func buttonsForButtonNode(_ nodeId: UUID) -> [ButtonConfig] {
    boardButtonModule(id: nodeId)?.model.buttons ?? []
}

private func isMultiButtonNodeId(_ nodeId: UUID) -> Bool {
    buttonsForButtonNode(nodeId).count > 1
}

private func enableModuleGroupNode(_ key: String) {
    guard key != "utility.condition" || isGraphConditionalsFeatureEnabled else { return }
    guard key != "utility.variable" || isGraphVariablesFeatureEnabled else { return }
    if tab.graph == nil { tab.graph = DashboardGraph() }
    guard tab.graph != nil else { return }

    let inst = DashboardGraph.ModuleGroupNodeInstance(groupKey: key)
    tab.graph?.moduleGroupNodeInstances.append(inst)

    ensureLayoutForModuleGroupNode(inst.id, groupKey: key)

    refreshGraphCaches()
}

private func enableConsoleDestinationNode(device: ExternalDeviceConfig) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    guard tab.graph != nil else { return }

    // Use a fresh UUID per instance so the same device can have multiple nodes.
    let inst = DashboardGraph.ModuleGroupNodeInstance(groupKey: "destination.console")
    tab.graph?.moduleGroupNodeInstances.append(inst)
    tab.graph?.consoleDeviceIdByNodeId[inst.id.uuidString] = device.id

    ensureLayoutForConsoleNode(inst.id, device: device)

    refreshGraphCaches()
}

private func enableVistaDestinationNode(device: ExternalDeviceConfig) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    guard tab.graph != nil else { return }

    let nodeId = graphNodeId(forExternalDeviceId: device.id)
    if tab.graph?.moduleGroupNodeInstances.contains(where: { $0.id == nodeId }) == true {
        addNodeHelpMessage = addNodeHelp(
            title: "Vista Console Already Added",
            message: "This Vista destination node is already on the automation canvas."
        )
        return
    }

    let inst = DashboardGraph.ModuleGroupNodeInstance(id: nodeId, groupKey: "destination.vista")
    tab.graph?.moduleGroupNodeInstances.append(inst)

    let target = device.vistaConsoleTarget?.trimmingCharacters(in: .whitespacesAndNewlines)
    tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] = DashboardGraph.VistaNodeConfig(
        id: nodeId,
        selectedDeviceID: device.id,
        externalDeviceConfig: DashboardGraph.VistaExternalDeviceConfig(
            id: device.id,
            displayName: device.name,
            host: device.host,
            oscPort: device.port,
            consoleTarget: (target?.isEmpty == false ? target! : "EX1"),
            isEnabled: device.isEnabled
        )
    )

    ensureLayoutForModuleGroupNode(nodeId, groupKey: "destination.vista")
    refreshGraphCaches()
}

private func enableWirelessDestinationNode(groupKey: String, deviceId: UUID) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    guard tab.graph != nil else { return }

    let inst = DashboardGraph.ModuleGroupNodeInstance(groupKey: groupKey)
    tab.graph?.moduleGroupNodeInstances.append(inst)

    var cfg = DashboardGraph.WirelessTriggerConfig()
    cfg.deviceID = deviceId
    if groupKey == "moduleGroup.shure" {
        tab.graph?.shureTriggerConfigByNodeId[inst.id.uuidString] = cfg
    } else if groupKey == "moduleGroup.sennheiser" {
        tab.graph?.sennheiserTriggerConfigByNodeId[inst.id.uuidString] = cfg
    }

    ensureLayoutForModuleGroupNode(inst.id, groupKey: groupKey)

    refreshGraphCaches()
}

private func handleDestinationSelection(groupKey: String, deviceId: UUID, canvasSize: CGSize) {
    addNodeHelpMessage = nil
    if groupKey == "destination.console" {
        guard let device = availableAudioConsoleDevices.first(where: { $0.id == deviceId }) else {
            addNodeHelpMessage = addNodeHelp(
                title: "Console Unavailable",
                message: "That console could not be found. Refresh Connections and try again."
            )
            return
        }
        commitAddNode(canvasSize: canvasSize) { enableConsoleDestinationNode(device: device) }
    } else if groupKey == "destination.vista" {
        guard let device = availableVistaDestinationDevices.first(where: { $0.id == deviceId }) else {
            addNodeHelpMessage = addNodeHelp(
                title: "Vista Console Unavailable",
                message: "That Vista console could not be found. Refresh Connections and try again."
            )
            return
        }
        commitAddNode(canvasSize: canvasSize) { enableVistaDestinationNode(device: device) }
    } else if groupKey == "moduleGroup.shure" || groupKey == "moduleGroup.sennheiser" {
        commitAddNode(canvasSize: canvasSize) { enableWirelessDestinationNode(groupKey: groupKey, deviceId: deviceId) }
    }
    rememberRecentAddNodeKey(groupKey)

    addNodeSearchText = ""
    showAddNodePopover = false
    destinationPickerState = nil
}

private var recentAddNodeKeys: [String] {
    recentAddNodeKeysStorage.split(separator: ",").map(String.init)
}

private func rememberRecentAddNodeKey(_ key: String) {
    let keys = [key] + recentAddNodeKeys.filter { $0 != key }
    recentAddNodeKeysStorage = keys.prefix(8).joined(separator: ",")
}

private func handleAddNodeSelection(_ group: AddableGroup, canvasSize: CGSize) {
    if !group.isEnabled {
        addNodeHelpMessage = unavailableAddNodeHelp(for: group)
        return
    }

    if group.id == "destination.console" {
        let options = availableAudioConsoleDevices
            .map { DestinationPickerOption(id: $0.id, title: $0.name) }
        destinationPickerState = DestinationPickerState(
            groupKey: group.id,
            title: "Select Console",
            options: options
        )
        return
    }

    if group.id == "destination.vista" {
        let options = availableVistaDestinationDevices
            .map { DestinationPickerOption(id: $0.id, title: $0.name) }
        destinationPickerState = DestinationPickerState(
            groupKey: group.id,
            title: "Select Vista Console",
            options: options
        )
        return
    }

    if group.id == "moduleGroup.shure" {
        let options = availableShureDevices
            .map { DestinationPickerOption(id: $0.id, title: $0.name) }
        destinationPickerState = DestinationPickerState(
            groupKey: group.id,
            title: "Select Shure Device",
            options: options
        )
        return
    }

    if group.id == "moduleGroup.sennheiser" {
        let options = availableSennheiserDevices
            .map { DestinationPickerOption(id: $0.id, title: $0.name) }
        destinationPickerState = DestinationPickerState(
            groupKey: group.id,
            title: "Select Sennheiser Device",
            options: options
        )
        return
    }

    addNodeHelpMessage = nil
    commitAddNode(canvasSize: canvasSize) { enableModuleGroupNode(group.id) }
    rememberRecentAddNodeKey(group.id)
    refreshGraphCaches()
    addNodeSearchText = ""
    showAddNodePopover = false
}

/// A row's scroll id, from the node it adds (not its position): iPad's lazy stack kept
/// drawing the old row at a position when the list was filtered and the id stayed the same.
/// A node can be in Recent and the full list at once, so the section is part of it.
private func addNodeRowScrollId(_ group: AddableGroup, recent: Bool) -> String {
    "addNodeRow-\(recent ? "recent" : "all")-\(group.id)"
}

@ViewBuilder
private func addNodeListHeading(_ title: String) -> some View {
    Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.top, 10)
        .accessibilityAddTraits(.isHeader)
}

@ViewBuilder
private func addNodeRow(_ group: AddableGroup, canvasSize: CGSize, isHighlighted: Bool = false) -> some View {
    Button {
        handleAddNodeSelection(group, canvasSize: canvasSize)
    } label: {
        addNodeRowLabel(group, isHighlighted: isHighlighted)
    }
    .buttonStyle(.plain)
    .disabled(false)
    .accessibilityAddTraits(isHighlighted ? .isSelected : [])
}

@ViewBuilder
private func addNodeRowLabel(_ group: AddableGroup, isHighlighted: Bool = false) -> some View {
    let tint = addNodeCategoryColor(group.category)
    HStack(spacing: 12) {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(tint.opacity(0.9))
            .frame(width: 4)

        Image(systemName: group.systemImage)
            .imageScale(.medium)
            .opacity(0.9)

        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(group.title)
                    .font(.subheadline)
                    .opacity(1.0)
                if group.isPreview {
                    PreviewBadgeView(fontSize: 9, backgroundOpacity: 0.08, borderOpacity: 0.12)
                }
            }
            Text(group.subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Spacer()

        if group.isEnabled {
            Image(systemName: "plus")
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(0.85)
        } else {
            Image(systemName: "info.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .opacity(0.7)
        }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(
        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
            .fill(Color.white.opacity(GraphNodeStyleTokens.subtleFillOpacity))
            .overlay(
                RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                    .fill(tint.opacity(GraphNodeStyleTokens.elevatedFillOpacity))
            )
    )
    .overlay(
        // The row Return adds.
        RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 1.5)
            .opacity(isHighlighted ? 1 : 0)
    )
}

@ViewBuilder
private func addNodeSidebar(categories: [String]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
        Button { addNodeSelectedCategory = "All" } label: {
            let tint = Color.white.opacity(0.35)
            HStack {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                Text("All").font(.subheadline)
                Spacer()
                if addNodeSelectedCategory == "All" {
                    Image(systemName: "checkmark")
                        .font(.caption)
                        .opacity(0.8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(addNodeSelectedCategory == "All" ? Color.white.opacity(0.08) : .clear)
            )
        }
        .buttonStyle(.plain)

        Text("Categories")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 6)

        ScrollView {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(categories.filter { $0 != "All" }, id: \.self) { cat in
                    Button { addNodeSelectedCategory = cat } label: {
                        let tint = addNodeCategoryColor(cat)
                        HStack {
                            Circle()
                                .fill(tint)
                                .frame(width: 6, height: 6)
                            Text(cat).font(.subheadline)
                            Spacer()
                            if addNodeSelectedCategory == cat {
                                Image(systemName: "checkmark")
                                    .font(.caption)
                                    .opacity(0.8)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(addNodeSelectedCategory == cat ? Color.white.opacity(0.08) : .clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
        }

        Spacer(minLength: 0)
    }
    .frame(width: 200)
    .padding(.top, 10)
    .padding(.bottom, 10)
    .padding(.leading, 12)
    .padding(.trailing, 8)
}

private func addNodeCategoryColor(_ category: String) -> Color {
    GraphNodeCategory(categoryLabel: category).menuColor
}

@ViewBuilder
private func addNodeCandidatesList(
    candidates: [AddableGroup],
    recents: [AddableGroup],
    highlightedIndex: Int,
    query: String,
    canvasSize: CGSize
) -> some View {
    VStack(spacing: 0) {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if !recents.isEmpty {
                        addNodeListHeading("Recent")
                        ForEach(Array(recents.enumerated()), id: \.element.id) { index, g in
                            addNodeRow(g, canvasSize: canvasSize, isHighlighted: index == highlightedIndex)
                                .id(addNodeRowScrollId(g, recent: true))
                        }
                    }
                    addNodeListHeading(addNodeSelectedCategory == "All" ? "Available" : addNodeSelectedCategory)
                    if candidates.isEmpty {
                        Text(query.isEmpty ? "No nodes available" : "No matches")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(16)
                    } else {
                        ForEach(Array(candidates.enumerated()), id: \.element.id) { offset, g in
                            let index = recents.count + offset
                            addNodeRow(g, canvasSize: canvasSize, isHighlighted: index == highlightedIndex)
                                .id(addNodeRowScrollId(g, recent: false))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
            .onChange(of: highlightedIndex) { _, index in
                // Keep the arrow-key row in view; no animation, it repeats while a key is held.
                if recents.indices.contains(index) {
                    proxy.scrollTo(addNodeRowScrollId(recents[index], recent: true))
                } else if candidates.indices.contains(index - recents.count) {
                    proxy.scrollTo(addNodeRowScrollId(candidates[index - recents.count], recent: false))
                }
            }
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(.top, 2)
}

private func removeGraphOnlyModuleGroupNodeInstance(nodeId: UUID) {
    // Protect canvas-backed stable nodes.
    if canvasGroups(forNodeId: nodeId).contains(where: \.isCanvasBacked) { return }

    // Protect auto-mirrored canvas Button trigger nodes — they only go away when
    // their backing canvas Button is deleted from the canvas.
    if tab.graph?.moduleGroupNodeInstances.contains(where: { $0.id == nodeId && $0.groupKey == DashboardGraph.buttonTriggerGroupKey }) == true {
        return
    }

    guard tab.graph != nil else { return }

    if let inst = graphOnlyInstance(nodeId) {
        if inst.groupKey == "action.appControl" {
            tab.graph?.appControlActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "action.smartLightControl" {
            tab.graph?.smartLightActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "utility.repeater" {
            tab.graph?.repeaterActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "utility.delay" {
            tab.graph?.delayActionConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "utility.condition" {
            tab.graph?.conditionNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "utility.variable" {
            tab.graph?.variableNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "moduleGroup.keystrokeTrigger" {
            tab.graph?.keystrokeTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "moduleGroup.wordTrigger" {
            // Only remove if this node still has its own (unmigrated) config entry —
            // never remove the canonical transcription node's shared config.
            let canonicalKey = wordTriggerConfigNodeId.uuidString
            if nodeId.uuidString != canonicalKey {
                tab.graph?.wordTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
            }
        }
        if inst.groupKey == "destination.console" {
            tab.graph?.quConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
            tab.graph?.digicoConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
            tab.graph?.digicoSnapshotMIDIActionsByNodeId.removeValue(forKey: nodeId.uuidString)
            tab.graph?.standardConsoleActionsByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "destination.vista" {
            tab.graph?.vistaNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "source.roster" {
            tab.graph?.rosterSourceConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "source.consoleImport" {
            tab.graph?.consoleLabelSourceConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "source.wirelessImport" {
            tab.graph?.wirelessLabelSourceConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "source.staticLabel" {
            tab.graph?.staticLabelSourceConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }
        if inst.groupKey == "source.currentTime" {
            tab.graph?.currentTimeSourceConfigByNodeId.removeValue(forKey: nodeId.uuidString)
            // Clean up synthetic variable slot (only if it has the synthetic name prefix).
            if let v = tab.graph?.variableNodeConfigByNodeId[nodeId.uuidString],
               v.name.hasPrefix("_currentTime_") {
                tab.graph?.variableNodeConfigByNodeId.removeValue(forKey: nodeId.uuidString)
            }
        }
    }

    tab.graph?.moduleGroupNodeInstances.removeAll(where: { $0.id == nodeId })

    let port = "node:\(nodeId.uuidString)"
    tab.graph?.tileLayouts.removeValue(forKey: nodeId)
    tab.graph?.links.removeAll(where: { $0.fromPortId == port || $0.toPortId == port || $0.fromTileId == nodeId || $0.toTileId == nodeId })
    tab.graph?.nodeIdByPortId = tab.graph?.nodeIdByPortId.filter { $0.value != nodeId } ?? [:]

    if linkingFromNodeId == nodeId {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
    }

    refreshGraphCaches()
}

// MARK: - Manual People Node (Custom People)

private func customPeopleEntries(forNodeId nodeId: UUID) -> [DashboardGraph.CustomPeopleEntry] {
    let key = nodeId.uuidString
    return tab.graph?.customPeopleByNodeId[key] ?? []
}

private func setCustomPeopleEntries(_ entries: [DashboardGraph.CustomPeopleEntry], forNodeId nodeId: UUID) {
    let key = nodeId.uuidString
    commitGraphEdit {
        if tab.graph == nil { tab.graph = DashboardGraph() }
        tab.graph?.customPeopleByNodeId[key] = entries
    }
}

private func customPeopleEntriesBinding(forNodeId nodeId: UUID) -> Binding<[DashboardGraph.CustomPeopleEntry]> {
    Binding<[DashboardGraph.CustomPeopleEntry]>(
        get: { customPeopleEntries(forNodeId: nodeId) },
        set: { setCustomPeopleEntries($0, forNodeId: nodeId) }
    )
}

private func sourceMembers(nodeId: UUID, groupKey: String, graph: DashboardGraph) -> [ModuleMember] {
    guard groupKey.hasPrefix("source.") else { return [] }
    let values = GraphRuntime.resolveTextValues(nodeId: nodeId, portId: "node:\(nodeId.uuidString)", tab: tab)
    var seen = Set<String>()
    return values.compactMap { value in
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return nil }
        return ModuleMember(
            tileId: tab.id,
            moduleId: stableUUID(for: "sourceMember|\(nodeId.uuidString)|\(trimmed)"),
            title: trimmed
        )
    }
}
// MARK: - People members per console (linked sources)

private func peopleMembersForConsoleNode(consoleNodeId: UUID,
                                     canvasPeopleMembers: [ModuleMember]) -> [ModuleMember] {
// If there is no graph yet, fall back to canvas members (legacy behavior).
guard let graph = tab.graph else { return canvasPeopleMembers }

let toPort = "node:\(consoleNodeId.uuidString)"
let canvasPeopleNodeId = groupNodeId(for: "moduleGroup.person")
let canvasFromPort = "node:\(canvasPeopleNodeId.uuidString)"

// Fast-path: if the canvas-backed People node is linked to this console, ALWAYS use the canvas list
let canvasLinked = graph.links.contains { link in
    link.isEnabled &&
    (link.fromPortId == canvasFromPort || link.fromTileId == canvasPeopleNodeId) &&
    (link.toPortId == toPort || link.toTileId == consoleNodeId)
}

if canvasLinked {
    return applyTeamFilter(canvasPeopleMembers, nodeId: canvasPeopleNodeId, graph: graph)
}
// Support both modern port-id links (node:<UUID>) and older links that only set tile ids.
let linkedFromNodeIds: [UUID] = graph.links
    .filter { link in
        guard link.isEnabled else { return false }
        // Prefer port-id matching; fall back to tile-id matching for older graphs.
        return (link.toPortId == toPort) || (link.toTileId == consoleNodeId)
    }
    .compactMap { link in
        nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
    }

// Only include people from People nodes that are actually linked to this console.
// If no People links exist, return an empty list (do NOT fall back to other People nodes or PCO).
guard !linkedFromNodeIds.isEmpty else {
    return []
}


var result: [ModuleMember] = []
var seen = Set<String>()

func appendUnique(_ members: [ModuleMember]) {
    for m in members {
        if seen.insert(m.title).inserted { result.append(m) }
    }
}

func customMembers(nodeId: UUID) -> [ModuleMember] {
    let entries = graph.customPeopleByNodeId[nodeId.uuidString] ?? []
    return entries.compactMap { entry in
        let pos = entry.position.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pos.isEmpty, !name.isEmpty else { return nil }
        return ModuleMember(
            tileId: tab.id,
            moduleId: stableUUID(for: "customPerson|\(nodeId.uuidString)|\(pos)|\(name)"),
            title: "\(pos) — \(name)",
            teamName: nil
        )
    }
}

for fromId in linkedFromNodeIds {
    // Canvas-backed People node
    if fromId == canvasPeopleNodeId {
        appendUnique(applyTeamFilter(canvasPeopleMembers, nodeId: fromId, graph: graph))
        continue
    }

    // Graph-only People instances
    if graph.moduleGroupNodeInstances.contains(where: { $0.id == fromId && $0.groupKey == "moduleGroup.person" }) {
        let mode = graph.peopleSourceByNodeId[fromId.uuidString] ?? "pco"

        if mode == "custom" {
            // Custom-only: no PCO, no team filter
            appendUnique(customMembers(nodeId: fromId))
        } else {
            // PCO mode: PCO + custom, with team filter
            // PERF: use cached synthesized list (rebuilt via refreshGraphCaches / PCO assignment onChange)
            var members = cachedSynthesizedPeopleMembersFromPCO
            members.append(contentsOf: customMembers(nodeId: fromId))
            appendUnique(applyTeamFilter(members, nodeId: fromId, graph: graph))
        }
        continue
    }

    if let sourceInstance = graph.moduleGroupNodeInstances.first(where: { $0.id == fromId && $0.groupKey.hasPrefix("source.") }) {
        appendUnique(sourceMembers(nodeId: fromId, groupKey: sourceInstance.groupKey, graph: graph))
    }
}

// If linked nodes produced no members (e.g. Custom mode with no entries), send nothing.
// PERF: hard-cap the list streamed into the console receiver UI.
let cap = 180
if result.count <= cap { return result }
return Array(result.prefix(cap))
}

private func peopleMembersForDestinationNode(destinationNodeId: UUID,
                                            canvasPeopleMembers: [ModuleMember]) -> [ModuleMember] {
    guard let graph = tab.graph else { return [] }

    let toPort = "node:\(destinationNodeId.uuidString)"
    let canvasPeopleNodeId = groupNodeId(for: "moduleGroup.person")

    let linkedFromNodeIds: [UUID] = graph.links
        .filter { link in
            guard link.isEnabled else { return false }
            return (link.toPortId == toPort) || (link.toTileId == destinationNodeId)
        }
        .compactMap { link in
            nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        }

    guard !linkedFromNodeIds.isEmpty else { return [] }

    var result: [ModuleMember] = []
    var seen = Set<String>()

    func appendUnique(_ members: [ModuleMember]) {
        for m in members {
            if seen.insert(m.title).inserted { result.append(m) }
        }
    }

    func customMembers(nodeId: UUID) -> [ModuleMember] {
        let entries = graph.customPeopleByNodeId[nodeId.uuidString] ?? []
        return entries.compactMap { entry in
            let pos = entry.position.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !pos.isEmpty, !name.isEmpty else { return nil }
            return ModuleMember(
                tileId: tab.id,
                moduleId: stableUUID(for: "customPerson|\(nodeId.uuidString)|\(pos)|\(name)"),
                title: "\(pos) — \(name)",
                teamName: nil
            )
        }
    }

    for fromId in linkedFromNodeIds {
        if fromId == canvasPeopleNodeId {
            appendUnique(applyTeamFilter(canvasPeopleMembers, nodeId: fromId, graph: graph))
            continue
        }

        if graph.moduleGroupNodeInstances.contains(where: { $0.id == fromId && $0.groupKey == "moduleGroup.person" }) {
            let mode = graph.peopleSourceByNodeId[fromId.uuidString] ?? "pco"

            if mode == "custom" {
                appendUnique(customMembers(nodeId: fromId))
            } else {
                var members = cachedSynthesizedPeopleMembersFromPCO
                members.append(contentsOf: customMembers(nodeId: fromId))
                appendUnique(applyTeamFilter(members, nodeId: fromId, graph: graph))
            }
            continue
        }

        if let sourceInstance = graph.moduleGroupNodeInstances.first(where: { $0.id == fromId && $0.groupKey.hasPrefix("source.") }) {
            appendUnique(sourceMembers(nodeId: fromId, groupKey: sourceInstance.groupKey, graph: graph))
        }
    }

    let cap = 180
    if result.count <= cap { return result }
    return Array(result.prefix(cap))
}

private func applyTeamFilter(_ members: [ModuleMember], nodeId: UUID, graph: DashboardGraph) -> [ModuleMember] {
    let nodeFilter = Set(graph.peopleTeamFiltersByNodeId[nodeId.uuidString] ?? [])
    // When no node-specific filter, fall back to the tab's selected teams.
    let effective = nodeFilter.isEmpty ? tabTeamFilter : nodeFilter
    guard !effective.isEmpty else { return members }

    return members.filter { m in
        // Only include members that have a valid team AND that team is selected.
        // This prevents "teamless" items from leaking through.
        guard let t = m.teamName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !t.isEmpty else {
            return false
        }
        return effective.contains(t)
    }
}

private func splitPeopleLabel(_ label: String) -> (position: String, fullName: String) {
    let parts = label.components(separatedBy: " — ")
    if parts.count >= 2 {
        return (
            parts[0].trimmingCharacters(in: .whitespacesAndNewlines),
            parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
    return ("", label.trimmingCharacters(in: .whitespacesAndNewlines))
}

private func formattedPeopleName(from label: String, format: String, casing: String) -> String {
    let parts = splitPeopleLabel(label)
    let full = parts.fullName.trimmingCharacters(in: .whitespacesAndNewlines)
    let comps = full.split(separator: " ").map(String.init)
    let first = comps.first ?? full
    let last = comps.last ?? full

    let base: String
    switch format {
    case "last":
        base = last
    case "position":
        base = parts.position.isEmpty ? full : parts.position
    default:
        base = first
    }

    let cased: String
    switch casing {
    case "upper":
        cased = base.uppercased()
    default:
        cased = base.lowercased().localizedCapitalized
    }

    if cased.count <= 8 { return cased }
    let shortened = NameShortener.shorten(cased, limit: 8)
    return shortened.count <= 8 ? shortened : String(shortened.prefix(8))
}

@ViewBuilder
private func peopleNameFormatSettingsPopover(
    title: String,
    nameFormat: Binding<String>,
    nameCasing: Binding<String>
) -> some View {
    let normalizedFormat = Binding(
        get: {
            let v = nameFormat.wrappedValue
            return v == "full" ? "first" : v
        },
        set: { nameFormat.wrappedValue = $0 }
    )

    let normalizedCasing = Binding(
        get: {
            let v = nameCasing.wrappedValue
            return v == "upper" ? "upper" : "title"
        },
        set: { nameCasing.wrappedValue = $0 }
    )

    VStack(alignment: .leading, spacing: 12) {
        HStack {
            Text(title)
                .font(.headline)
            Spacer()
            Button {
                showPeopleNameSettingsNodeId = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .imageScale(.medium)
                    .opacity(0.8)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Name Format")
                .font(.caption)
                .foregroundStyle(.secondary)

            GraphPicker("", selection: normalizedFormat) {
                Text("First").tag("first")
                Text("Last").tag("last")
                Text("Position").tag("position")
            }
            .graphPickerStyle(.segmented)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text("Casing")
                .font(.caption)
                .foregroundStyle(.secondary)

            GraphPicker("", selection: normalizedCasing) {
                Text("Title Case").tag("title")
                Text("UPPERCASE").tag("upper")
            }
            .graphPickerStyle(.segmented)
        }
    }
    .padding(14)
    .frame(width: 320)
    .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.black.opacity(0.85))
    )
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(Color.white.opacity(GraphNodeStyleTokens.secondaryBorderOpacity), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
    )
    .shadow(color: Color.black.opacity(0.45), radius: 14, x: 0, y: 8)
}

// MARK: - People Team Filters (Per Node)
private func peopleSourceModeBinding(forNodeId nodeId: UUID) -> Binding<String> {
    Binding<String>(
        get: { tab.graph?.peopleSourceByNodeId[nodeId.uuidString] ?? "pco" },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.peopleSourceByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}
private func peopleTeamSelection(forNodeId nodeId: UUID) -> Set<String> {
    let key = nodeId.uuidString
    let arr = tab.graph?.peopleTeamFiltersByNodeId[key] ?? []
    return Set(arr)
}

private func setPeopleTeamSelection(_ set: Set<String>, forNodeId nodeId: UUID) {
    commitGraphEdit {
        if tab.graph == nil { tab.graph = DashboardGraph() }
        tab.graph?.peopleTeamFiltersByNodeId[nodeId.uuidString] = Array(set).sorted()
    }
}

private func peopleTeamSelectionBinding(forNodeId nodeId: UUID) -> Binding<Set<String>> {
    Binding(
        get: { peopleTeamSelection(forNodeId: nodeId) },
        set: { setPeopleTeamSelection($0, forNodeId: nodeId) }
    )
}

/// Signature for the frozen tiles snapshot that changes when tiles or their module lists change.
/// Used to refresh graph caches when module composition changes but tile IDs stay the same.
private var tilesSnapshotSignature: Int {
    var h = 0
    for t in tilesSnapshot {
        h = h &* 31 &+ t.id.hashValue
        h = h &* 31 &+ (t.modules?.count ?? 0)
        h = h &* 31 &+ t.name.hashValue
    }
    return h
}

/// Like `tilesSnapshotSignature`, for the other board tabs' snapshot.
private var otherBoardTabsSignature: Int {
    var h = 0
    for boardTab in otherBoardTabs {
        h = h &* 31 &+ boardTab.id.hashValue
        h = h &* 31 &+ boardTab.name.hashValue
        for t in boardTab.tiles {
            h = h &* 31 &+ t.id.hashValue
            h = h &* 31 &+ (t.modules?.count ?? 0)
            h = h &* 31 &+ t.name.hashValue
        }
    }
    return h
}

/// Fast, compiler-friendly check for whether the frozen tiles snapshot contains any Person content.
private func snapshotHasPersonTiles(_ tiles: [DashboardTileModel]) -> Bool {
    for tile in tiles {
        if let modules = tile.modules, !modules.isEmpty {
            for m in modules {
                if case .person = m.kind { return true }
            }
        }
        if case .person = tile.kind { return true }
    }
    return false
}

// MARK: - Body helpers (type-checker friendly)

private func computedModuleGroups() -> [ModuleGroup] {
    cachedModuleGroups
}

/// This tab's groups followed by the other board tabs' canvas-backed groups. Use it to find
/// a group by node id; `computedModuleGroups()` (this tab's only) to find one by key.
private func allModuleGroups() -> [ModuleGroup] {
    cachedModuleGroups + cachedOtherTabModuleGroups
}

/// Group keys of the graph-only node instances with this id: normally one, none for
/// canvas-backed and console nodes. Read from `nodeLookup`, rebuilt when the instances change.
private func instanceGroupKeys(_ nodeId: UUID) -> [String] {
    let instances = tab.graph?.moduleGroupNodeInstances ?? []
    let keysById = nodeLookup.instanceGroupKeys.value(sources: [ArrayStorageToken(instances)]) {
        GraphNodeLookupIndex.groupKeysById(instances)
    }
    return keysById[nodeId] ?? []
}

/// The first graph-only node instance with this id, as
/// `moduleGroupNodeInstances.first { $0.id == nodeId }` would find it.
private func graphOnlyInstance(_ nodeId: UUID) -> DashboardGraph.ModuleGroupNodeInstance? {
    instanceGroupKeys(nodeId).first.map { DashboardGraph.ModuleGroupNodeInstance(id: nodeId, groupKey: $0) }
}

/// Module groups whose board node id is `nodeId`, in `allModuleGroups()` order. Normally one.
private func canvasGroups(forNodeId nodeId: UUID) -> [ModuleGroup] {
    let groupsById = nodeLookup.canvasGroups.value(
        sources: [ArrayStorageToken(cachedModuleGroups), ArrayStorageToken(cachedOtherTabModuleGroups)],
        extra: tab.id
    ) {
        var byId: [UUID: [ModuleGroup]] = [:]
        for group in allModuleGroups() {
            byId[boardNodeId(for: group), default: []].append(group)
        }
        return byId
    }
    return groupsById[nodeId] ?? []
}

/// As `allModuleGroups().first { boardNodeId(for: $0) == nodeId }` would find it.
private func canvasGroup(forNodeId nodeId: UUID) -> ModuleGroup? {
    canvasGroups(forNodeId: nodeId).first
}

/// The first canvas Button module with this id in `boardButtonTiles`, with its tile name.
private func boardButtonModule(id moduleId: UUID) -> GraphNodeLookupIndex.ButtonModuleEntry? {
    let tiles = tab.tiles
    let others = otherBoardTabs
    let modulesById = nodeLookup.buttonModules.value(sources: [ArrayStorageToken(tiles), ArrayStorageToken(others)]) {
        GraphNodeLookupIndex.buttonModulesById(tiles + others.flatMap(\.tiles))
    }
    return modulesById[moduleId]
}

/// A group's node id: this tab's groups derive it from this tab, other tabs' from theirs.
private func boardNodeId(for group: ModuleGroup) -> UUID {
    group.nodeId ?? groupNodeId(for: group.key)
}

/// What standalone Word Trigger nodes say when no Live Transcription tile can hear the rules
/// they share.
private var standaloneWordTriggerWarning: String? {
    let board = [GraphBoardTab(id: tab.id, name: tab.name, tiles: tilesSnapshot)] + otherBoardTabs
    return GraphBoardTabs.standaloneWordTriggerWarning(board: board, configTabId: wordTriggerConfigTabId ?? tab.id)
}

/// The Word Trigger node whose rules standalone Word Trigger nodes share.
private var wordTriggerConfigNodeId: UUID {
    ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: wordTriggerConfigTabId ?? tab.id, groupKey: "moduleGroup.transcription")
}

/// The tab a mirrored canvas Button's node names, once other tabs share the board.
private func boardTabName(forButtonModuleId moduleId: UUID) -> String? {
    guard !otherBoardTabs.isEmpty else { return nil }
    func holds(_ tiles: [DashboardTileModel]) -> Bool {
        tiles.contains { tile in
            (tile.modules ?? []).contains { module in
                if case .button(let model) = module.kind { return model.id == moduleId }
                return false
            }
        }
    }
    if holds(tilesSnapshot) { return tab.name }
    return otherBoardTabs.first { holds($0.tiles) }?.name
}

/// The tab a node's badge names: a group from another tab names that tab; this tab's own
/// canvas-backed nodes name this tab once other tabs share the board. Nil: no badge.
private func boardTabName(for group: ModuleGroup) -> String? {
    if let name = group.tabName { return name }
    return otherBoardTabs.isEmpty ? nil : tab.name
}

private func computedCanvasPeopleMembers(groups: [ModuleGroup]) -> [ModuleMember] {
    if let peopleGroup = groups.first(where: { $0.key == "moduleGroup.person" }) {
        return peopleGroup.members
    }

    // If the snapshot has any Person modules/tiles, ensure we have the People group.
    let hasPersonTiles = snapshotHasPersonTiles(tilesSnapshot)
    guard hasPersonTiles,
          let fallback = computedModuleGroups().first(where: { $0.key == "moduleGroup.person" })
    else {
        return []
    }

    DispatchQueue.main.async {
        if !cachedModuleGroups.contains(where: { $0.key == "moduleGroup.person" }) {
            cachedModuleGroups = cachedModuleGroups + [fallback]
        }
    }

    return fallback.members
}

private func graphSceneView(
    geoSize: CGSize,
    groups: [ModuleGroup],
    canvasPeopleMembers: [ModuleMember],
    teamOptions: [String]
)
-> some View {
    let scene = GraphDashboardCanvasView(
        geoSize: geoSize,
        isWorkEnabled: isWorkEnabled,
        showAddNodePopover: $showAddNodePopover,
        interaction: interaction,
        onBackgroundDoubleTap: { location in
            openAddNodeOverlay(atViewPoint: location)
        }
    ) {
        // Keep the viewport region stable and only transform the graph content inside it.
        // If the event monitor moves with pan/zoom, wheel and magnify handling can stop
        // once the transformed layer drifts outside its original bounds.
        linksLayer(in: geoSize)
        moduleGroupNodesLayer(in: geoSize, groups: groups, peopleTeamOptions: teamOptions)
        consoleNodesLayer(in: geoSize, canvasPeopleMembers: canvasPeopleMembers, currentGroups: groups)
        vistaNodesLayer()
    } popover: {
        addNodePopover(in: geoSize, currentGroups: groups)
    }
    .modifier(GraphSceneTutorialAnchorShield())
    .coordinateSpace(.named("GraphSceneSpace"))
    .contentShape(Rectangle())
    .contextMenu {
        graphBackgroundContextMenu(viewSize: geoSize)
    }
    #if os(macOS)
    .onContinuousHover { phase in
        switch phase {
        case .active(let location):
            graphPointer.viewportLocation = location
            graphPointer.isOverEmptyCanvas = true
        case .ended:
            graphPointer.isOverEmptyCanvas = false
        }
    }
    #endif
    .simultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { value in
                    guard isWorkEnabled, !showAddNodePopover else { return }
                    if linkingFromNodeId != nil { return }
                    if isNodeDragging { return }

                    if marqueeStart == nil {
                        let startView = value.startLocation
                        let startGraph = graphPoint(fromViewPoint: startView)

                    let overNode = allVisibleGraphNodeIds.contains { id in
                        let center = nodePosition(for: id)
                        let r = nodeRect(center: center, size: nodeHitTestSize(for: id))
                        return r.contains(startGraph)
                    }
                    if overNode { return }

                    graphIsFocused = true
                    DispatchQueue.main.async {
                        graphIsFocused = true
                    }
                    interaction.setSelectedLinkId(nil)
                    isMarqueeSelecting = true
                    marqueeStart = startView
                    marqueeCurrent = startView
                }

                guard isMarqueeSelecting else { return }
                // Focus was set when the marquee started; re-writing it on every mouse
                // move invalidated the whole graph view each event.
                marqueeCurrent = value.location

                if let rect = marqueeRectInGraphSpace() {
                    let hits = nodesIntersectingMarquee(rect)
                    if hits != selectedGraphNodeIds {
                        selectedGraphNodeIds = hits
                    }
                }
            }
                .onEnded { _ in
                    if isMarqueeSelecting {
                    suppressNextBackgroundTap = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        suppressNextBackgroundTap = false
                    }
                    clearMarquee()
                    #if os(macOS)
                    focusGraphSurface()
                    #else
                    graphIsFocused = true
                    DispatchQueue.main.async {
                        graphIsFocused = true
                    }
                    #endif
                    }
                }
        )
    .simultaneousGesture(
        SpatialTapGesture(count: 2, coordinateSpace: .named("GraphSceneSpace"))
            .onEnded { value in
                guard !showAddNodePopover, graphLinkHit(atViewPoint: value.location) != nil else { return }
                let tapGraphPoint = graphPoint(fromViewPoint: value.location)
                let onNode = allVisibleGraphNodeIds.contains { id in
                    nodeRect(center: nodePosition(for: id), size: nodeHitTestSize(for: id)).contains(tapGraphPoint)
                }
                if !onNode { openAddNodeOverlay(atViewPoint: value.location) }
            }
    )
    .simultaneousGesture(
        SpatialTapGesture(coordinateSpace: .named("GraphSceneSpace"))
            .onEnded { value in
                if suppressNextBackgroundTap { return }
                // This fires for clicks on nodes too (simultaneous with the node's own tap).
                // Clearing the selection there broke Shift-click multi-select whenever this
                // ran after the node's tap had added to the selection.
                let tapGraphPoint = graphPoint(fromViewPoint: value.location)
                let tappedNode = allVisibleGraphNodeIds.contains { id in
                    nodeRect(center: nodePosition(for: id), size: nodeHitTestSize(for: id)).contains(tapGraphPoint)
                }
                if tappedNode { return }
                selectedGraphNodeIds.removeAll()
                // A click on a wire (within a few points) selects it; Delete removes it.
                interaction.setSelectedLinkId(showAddNodePopover ? nil : graphLinkHit(atViewPoint: value.location))
                #if os(macOS)
                focusGraphSurface()
                #else
                graphIsFocused = true
                #endif
            }
    )
    // Outside the scene's gestures, so clicking the controls never selects a wire or
    // starts a marquee.
    .overlay(alignment: .bottom) {
        if !isLiveMode {
            GraphViewportZoomControls(
                store: interaction,
                viewportSize: geoSize,
                onActualSize: {
                    centerGraphBounds(in: geoSize, zoomLevel: 1.0)
                },
                onFitToWindow: {
                    fitGraphToViewport(geoSize)
                }
            )
            .padding(.bottom, 12)
        }
    }
    .overlay {
        GraphMarqueeOverlay(store: interaction)
            .zIndex(900)
    }
    .overlay {
        // Links are passed in (not read from the store's unobserved cache) so the toolbar
        // goes away as soon as an undo or delete removes its link.
        GraphSelectedLinkOverlay(
            store: interaction,
            links: interaction.linkHitSpecs,
            positions: interaction.linkHitPositions,
            onDelete: { deleteGraphLink(id: $0) }
        )
    }
    .overlay(alignment: .bottom) { linkRejectionToast }
    .overlay { automationEmptyStateOverlay }

    // Hoist complex onChange expressions into simple locals to help the type-checker.
    let pcoTabSelectionRefreshKey = pcoTabSelectionRefreshSignature
    let teamNameValue = tab.teamName ?? ""
    let pcoTeamRefreshKey = pcoTeamRefreshSignature
    let pcoPeopleRefreshKey = pcoPeopleRefreshSignature
    let pcoRundownRefreshKey = pcoRundownRefreshSignature

    return applyGraphLifecycle(
        to: scene,
        geoSize: geoSize,
        groups: groups,
        pcoTabSelectionRefreshKey: pcoTabSelectionRefreshKey,
        pcoTeamRefreshKey: pcoTeamRefreshKey,
        teamNameValue: teamNameValue,
        pcoPeopleRefreshKey: pcoPeopleRefreshKey,
        pcoRundownRefreshKey: pcoRundownRefreshKey
    )
}

private func applyGraphLifecycle<Content: View>(
    to content: Content,
    geoSize: CGSize,
    groups: [ModuleGroup],
    pcoTabSelectionRefreshKey: String,
    pcoTeamRefreshKey: String,
    teamNameValue: String,
    pcoPeopleRefreshKey: String,
    pcoRundownRefreshKey: String
) -> some View {
    let lifecycleContent = content
    .onAppear {
        // Provide the *value* tab (never a Binding) so the runtime can always resolve it on main.
        configureGraphRuntimeBindings()
        // Wire Undo proxy
        undoProxy.snapshot = { snapshotGraphForUndo() }
        undoProxy.restore  = { data in restoreGraphFromUndo(data) }
        postGraphSelectionCount()
    }
    .task {
        guard isWorkEnabled else { return }
        let builtGroups = Self.buildGroups(from: captureModuleGroupInputs())
        cachedModuleGroups = builtGroups
        cachedOtherTabModuleGroups = Self.otherTabModuleGroups(otherBoardTabs)
        cachedSynthesizedPeopleMembersFromPCO = synthesizedPeopleMembersFromPCO()
        cachedPeopleTeamOptionsFromTab = recomputePCOTeamOptionsFromTab()
        ensureGraphInitialized(canvasSize: geoSize)
        pruneGraphStateForRemovedCanvasNodes(currentGroups: builtGroups)
    }
    .onChange(of: tab.id, initial: false) { _, _ in
        configureGraphRuntimeBindings()
    }
    .onChange(of: interaction.isZoomedOut, initial: false) { wasZoomedOut, isZoomedOut in
        handleZoomedOutChange(wasZoomedOut: wasZoomedOut, isZoomedOut: isZoomedOut, viewportSize: geoSize)
    }
    .onAppear {
        NotificationCenter.default.post(
            name: Notification.Name("Relay.GraphSendAllAvailability"),
            object: computeSendAllAvailability()
        )
    }
    .onChange(of: consoleExternalDeviceIds, initial: false) { _, _ in
        NotificationCenter.default.post(
            name: Notification.Name("Relay.GraphSendAllAvailability"),
            object: computeSendAllAvailability()
        )
    }
    .onChange(of: graphUndoRestoreTick, initial: false) { _, _ in
        refreshGraphCaches()
    }
    .onChange(of: tilesSnapshotSignature, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        scheduleGraphCacheRefresh()
        ensureGraphInitialized(canvasSize: geoSize)
        pruneGraphStateForRemovedCanvasNodes(currentGroups: groups)
    }
    .onChange(of: otherBoardTabsSignature, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        refreshGraphCaches()
        ensureGraphInitialized(canvasSize: geoSize)
    }
    .onChange(of: notificationHub.addNodeRequestedTick, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        pendingAddNodeAnchor = nil
        addNodeSearchText = ""
        addNodeSelectedCategory = "All"
        addNodeHighlightedIndex = 0
        showAddNodePopover = true
    }
    .onChange(of: notificationHub.dismissPopoversTick, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        showAddNodePopover = false
    }
    .onChange(of: selectedGraphNodeIds, initial: true) { _, newValue in
        postGraphSelectionCount()
        // Nodes and a link are never selected together, so Delete can't hit the wrong one.
        if !newValue.isEmpty {
            interaction.setSelectedLinkId(nil)
        }
    }
    .onChange(of: showAddNodePopover, initial: false) { _, isShowing in
        guard !isShowing else { return }
        pendingAddNodeAnchor = nil
        // The click that closed the overlay (a row, the backdrop) also reaches the scene's
        // tap gesture; don't let it select a wire underneath.
        suppressNextBackgroundTap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            suppressNextBackgroundTap = false
        }
    }

    // Trigger execution lives only in GraphAutomationRuntime (in Canvas and Automation view).
    // This view used to run triggers too, so actions could run twice here.
    return applyOverviewBridge(to: lifecycleContent, geoSize: geoSize)
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.proPresenterTriggerFailed)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        let message = ui[ActionNodeUserInfoKeys.errorMessage] as? String
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        proPresenterTriggerErrors[id] = trimmed?.isEmpty == false ? trimmed : "ProPresenter trigger failed"
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.proPresenterTriggerSucceeded)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        proPresenterTriggerErrors.removeValue(forKey: id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.appControlFailed)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        let message = ui[ActionNodeUserInfoKeys.errorMessage] as? String
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        appControlRunningNodeIds.remove(id)
        appControlErrors[id] = trimmed?.isEmpty == false ? trimmed : "Refresh failed"
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.appControlSucceeded)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        appControlRunningNodeIds.remove(id)
        appControlErrors.removeValue(forKey: id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.appControlStarted)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        appControlErrors.removeValue(forKey: id)
        appControlRunningNodeIds.insert(id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.smartLightStarted)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        smartLightErrors.removeValue(forKey: id)
        smartLightRunningNodeIds.insert(id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.smartLightSucceeded)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        smartLightRunningNodeIds.remove(id)
        smartLightErrors.removeValue(forKey: id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.smartLightFailed)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        let message = (ui[ActionNodeUserInfoKeys.errorMessage] as? String) ?? (ui[SmartLightActionUserInfoKeys.message] as? String)
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        smartLightRunningNodeIds.remove(id)
        smartLightErrors[id] = trimmed?.isEmpty == false ? trimmed : "Smart light action failed"
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.conditionEvaluationResolved)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        conditionMismatchErrors.removeValue(forKey: id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.conditionEvaluationMismatch)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        let message = ui[ActionNodeUserInfoKeys.errorMessage] as? String
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        conditionMismatchErrors[id] = trimmed?.isEmpty == false ? trimmed : "Operator doesn't apply to this value type"
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.runStatusChanged)) { note in
        guard isWorkEnabled else { return }
        handleActionRunStatus(note)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.consoleActionStarted)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        consoleActionErrors.removeValue(forKey: id)
        consoleActionRunningNodeIds.insert(id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.consoleActionSucceeded)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        consoleActionRunningNodeIds.remove(id)
        consoleActionErrors.removeValue(forKey: id)
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.consoleActionFailed)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID else { return }
        let message = ui[ActionNodeUserInfoKeys.errorMessage] as? String
        let trimmed = message?.trimmingCharacters(in: .whitespacesAndNewlines)
        consoleActionRunningNodeIds.remove(id)
        consoleActionErrors[id] = trimmed?.isEmpty == false ? trimmed : "Console action failed"
    }
    .onReceive(NotificationCenter.default.publisher(for: ActionNodeNotifications.consoleSendFailed)) { note in
        guard isWorkEnabled else { return }
        let ui = note.userInfo ?? [:]
        guard let deviceId = ui[ActionNodeUserInfoKeys.externalDeviceId] as? UUID,
              let byNode = tab.graph?.consoleDeviceIdByNodeId else { return }
        let message = (ui[ActionNodeUserInfoKeys.errorMessage] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for (key, linkedId) in byNode where linkedId == deviceId {
            guard let nodeId = UUID(uuidString: key) else { continue }
            consoleActionErrors[nodeId] = message?.isEmpty == false ? message : "Console send failed"
        }
    }
    .onChange(of: pcoTabSelectionRefreshKey, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        scheduleGraphCacheRefresh()
    }
    .onChange(of: pcoTeamRefreshKey, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        cachedPeopleTeamOptionsFromTab = recomputePCOTeamOptionsFromTab()
    }
    .onChange(of: teamNameValue, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        cachedPeopleTeamOptionsFromTab = recomputePCOTeamOptionsFromTab()
    }
    .onChange(of: pcoPeopleRefreshKey, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        cachedSynthesizedPeopleMembersFromPCO = synthesizedPeopleMembersFromPCO()
    }
    .onChange(of: pcoRundownRefreshKey, initial: false) { _, _ in
        guard isWorkEnabled else { return }
        scheduleGraphCacheRefresh()
    }
}
// MARK: - Action Nodes (persisted in graph)

private func ensureGraphForActionConfig() {
    if tab.graph == nil { tab.graph = DashboardGraph() }
}

private func configureGraphRuntimeBindings() {
    runtimeCoordinator.configureBindings(
        runtime: automationRuntime,
        tabProvider: { self.tab },
        updater: { tabId, graph in
            guard self.tab.id == tabId else { return }
            applyRuntimeGraphUpdate(graph)
        }
    )
}

private func activateGraphRuntime() {
    runtimeCoordinator.activate(
        runtime: automationRuntime,
        tabProvider: { self.tab },
        updater: { tabId, graph in
            guard self.tab.id == tabId else { return }
            applyRuntimeGraphUpdate(graph)
        }
    )
}

private func sendAllConsolesActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.SendAllConsolesActionConfig> {
    Binding(
        get: {
            tab.graph?.sendAllConsolesActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.SendAllConsolesActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.sendAllConsolesActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func oscSendActionConfigBindingPersisted(forNodeId nodeId: UUID) -> Binding<DashboardGraph.OSCSendActionConfig> {
    Binding(
        get: {
            tab.graph?.oscSendActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.OSCSendActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.oscSendActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func notifyActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.NotifyActionConfig> {
    Binding(
        get: {
            tab.graph?.notifyActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.NotifyActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.notifyActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func lanNotifyActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.LANNotifyActionConfig> {
    Binding(
        get: {
            tab.graph?.lanNotifyActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.LANNotifyActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.lanNotifyActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func appControlActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.AppControlActionConfig> {
    Binding(
        get: {
            tab.graph?.appControlActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.AppControlActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.appControlActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func midiSendActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.MIDISendActionConfig> {
    Binding(
        get: {
            tab.graph?.midiSendActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.MIDISendActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.midiSendActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func httpRequestActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.HTTPRequestActionConfig> {
    Binding(
        get: { self.tab.graph?.httpRequestActionConfigByNodeId[nodeId.uuidString]
            ?? DashboardGraph.HTTPRequestActionConfig() },
        set: { self.tab.graph?.httpRequestActionConfigByNodeId[nodeId.uuidString] = $0 }
    )
}

private func setVariableActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.SetVariableActionConfig> {
    Binding(
        get: { self.tab.graph?.setVariableActionConfigByNodeId[nodeId.uuidString]
            ?? DashboardGraph.SetVariableActionConfig() },
        set: { self.tab.graph?.setVariableActionConfigByNodeId[nodeId.uuidString] = $0 }
    )
}

private func resolumeTriggerActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.ResolumeTriggerActionConfig> {
    Binding(
        get: {
            tab.graph?.resolumeTriggerActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.ResolumeTriggerActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.resolumeTriggerActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func proPresenterTriggerActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.ProPresenterTriggerActionConfig> {
    Binding(
        get: {
            tab.graph?.proPresenterTriggerActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.ProPresenterTriggerActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.proPresenterTriggerActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func smartLightActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.SmartLightActionConfig> {
    Binding(
        get: {
            tab.graph?.smartLightActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.SmartLightActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.smartLightActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func shureSendActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.ShureSendActionConfig> {
    Binding(
        get: {
            tab.graph?.shureSendActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.ShureSendActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.shureSendActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func sennheiserSendActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.SennheiserSendActionConfig> {
    Binding(
        get: {
            tab.graph?.sennheiserSendActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.SennheiserSendActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.sennheiserSendActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func klangActionConfigBinding(forNodeId nodeId: UUID) -> Binding<KLANGActionConfig> {
    Binding(
        get: {
            tab.graph?.klangActionConfigByNodeId[nodeId.uuidString]
                ?? KLANGActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.klangActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func musicActionConfigBinding(forNodeId nodeId: UUID) -> Binding<MusicActionConfig> {
    Binding(
        get: {
            tab.graph?.musicActionConfigByNodeId[nodeId.uuidString] ?? MusicActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                var clamped = newValue
                clamped.clamp()
                tab.graph?.musicActionConfigByNodeId[nodeId.uuidString] = clamped
            }
        }
    )
}

private func companionActionConfigBinding(forNodeId nodeId: UUID) -> Binding<CompanionActionConfig> {
    Binding(
        get: {
            tab.graph?.companionActionConfigByNodeId[nodeId.uuidString] ?? CompanionActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.companionActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

/// Why a Companion node can't run as set up, or nil.
private func companionActionWarning(forNodeId nodeId: UUID) -> String? {
    let cfg = tab.graph?.companionActionConfigByNodeId[nodeId.uuidString] ?? CompanionActionConfig()
    return CompanionProfilesStore.shared.problem(for: cfg.profileId) ?? cfg.problem
}

/// Why a Music Player node can't run as set up, or nil.
private func musicActionWarning(forNodeId nodeId: UUID) -> String? {
    let cfg = tab.graph?.musicActionConfigByNodeId[nodeId.uuidString] ?? MusicActionConfig()
    if case .failure(let error) = cfg.command { return error.errorDescription }
    return nil
}

/// Why a KLANG node can't run as set up, or nil.
private func klangActionWarning(forNodeId nodeId: UUID) -> String? {
    let devices = availableKLANGDevices
    guard !devices.isEmpty else { return "No KLANG processors configured" }
    let cfg = tab.graph?.klangActionConfigByNodeId[nodeId.uuidString] ?? KLANGActionConfig()
    guard let device = devices.first(where: { $0.id == cfg.deviceId }) else { return "Choose a KLANG processor" }
    return KLANGProcessorHub.settingsProblem(
        cfg.command, device: device, control: KLANGControlStore.shared.settings(for: device.id)
    )?.errorDescription
}

private func shureAdditionalChannelBinding(forNodeId nodeId: UUID, index: Int) -> Binding<Int> {
    let cfg = shureSendActionConfigBinding(forNodeId: nodeId)
    return Binding(
        get: {
            let values = cfg.wrappedValue.additionalChannelIndices
            guard values.indices.contains(index) else { return 1 }
            return values[index]
        },
        set: { newValue in
            var value = cfg.wrappedValue
            guard value.additionalChannelIndices.indices.contains(index) else { return }
            value.additionalChannelIndices[index] = newValue
            cfg.wrappedValue = value
        }
    )
}

private func sennheiserAdditionalChannelBinding(forNodeId nodeId: UUID, index: Int) -> Binding<Int> {
    let cfg = sennheiserSendActionConfigBinding(forNodeId: nodeId)
    return Binding(
        get: {
            let values = cfg.wrappedValue.additionalChannelIndices
            guard values.indices.contains(index) else { return 1 }
            return values[index]
        },
        set: { newValue in
            var value = cfg.wrappedValue
            guard value.additionalChannelIndices.indices.contains(index) else { return }
            value.additionalChannelIndices[index] = newValue
            cfg.wrappedValue = value
        }
    )
}

private func shureChannelAssignmentBinding(forNodeId nodeId: UUID, sourceName: String) -> Binding<Int?> {
    let cfg = shureSendActionConfigBinding(forNodeId: nodeId)
    return Binding(
        get: { cfg.wrappedValue.channelAssignments[sourceName] },
        set: { newValue in
            var value = cfg.wrappedValue
            if let newValue {
                value.channelAssignments[sourceName] = newValue
            } else {
                value.channelAssignments.removeValue(forKey: sourceName)
            }
            cfg.wrappedValue = value
        }
    )
}

private func sennheiserChannelAssignmentBinding(forNodeId nodeId: UUID, sourceName: String) -> Binding<Int?> {
    let cfg = sennheiserSendActionConfigBinding(forNodeId: nodeId)
    return Binding(
        get: { cfg.wrappedValue.channelAssignments[sourceName] },
        set: { newValue in
            var value = cfg.wrappedValue
            if let newValue {
                value.channelAssignments[sourceName] = newValue
            } else {
                value.channelAssignments.removeValue(forKey: sourceName)
            }
            cfg.wrappedValue = value
        }
    )
}

private func repeaterActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.RepeaterActionConfig> {
    Binding(
        get: {
            tab.graph?.repeaterActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.RepeaterActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.repeaterActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func delayActionConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.DelayActionConfig> {
    Binding(
        get: {
            tab.graph?.delayActionConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.DelayActionConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.delayActionConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func conditionNodeConfigBinding(forNodeId nodeId: UUID) -> Binding<DashboardGraph.ConditionNodeConfig> {
    Binding(
        get: {
            tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.ConditionNodeConfig()
        },
        set: { newValue in
            commitGraphEdit {
                ensureGraphForActionConfig()
                tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func mergedGraphPreservingEditorState(_ incomingGraph: DashboardGraph) -> DashboardGraph {
    guard let currentGraph = tab.graph else {
        return incomingGraph
    }

    var mergedGraph = incomingGraph

    for (nodeId, currentConfig) in currentGraph.variableNodeConfigByNodeId {
        guard var incomingConfig = mergedGraph.variableNodeConfigByNodeId[nodeId] else {
            mergedGraph.variableNodeConfigByNodeId[nodeId] = currentConfig
            continue
        }

        incomingConfig.id = currentConfig.id
        incomingConfig.name = currentConfig.name
        incomingConfig.valueType = currentConfig.valueType
        incomingConfig.manualTextValue = currentConfig.manualTextValue
        incomingConfig.manualNumberValue = currentConfig.manualNumberValue
        incomingConfig.manualBooleanValue = currentConfig.manualBooleanValue
        incomingConfig.sharedValueToken = currentConfig.sharedValueToken
        mergedGraph.variableNodeConfigByNodeId[nodeId] = incomingConfig
    }

    for (nodeId, currentConfig) in currentGraph.conditionNodeConfigByNodeId {
        guard var incomingConfig = mergedGraph.conditionNodeConfigByNodeId[nodeId] else {
            mergedGraph.conditionNodeConfigByNodeId[nodeId] = currentConfig
            continue
        }

        let draftText: String?
        if let nodeUUID = UUID(uuidString: nodeId) {
            draftText = conditionComparisonTextDraftByNodeId[nodeUUID]
        } else {
            draftText = nil
        }

        incomingConfig.id = currentConfig.id
        incomingConfig.sourceKind = currentConfig.sourceKind
        incomingConfig.operator = currentConfig.operator
        incomingConfig.variableNodeId = currentConfig.variableNodeId
        incomingConfig.comparisonText = draftText ?? currentConfig.comparisonText
        incomingConfig.comparisonNumber = currentConfig.comparisonNumber
        incomingConfig.comparisonBoolean = currentConfig.comparisonBoolean
        mergedGraph.conditionNodeConfigByNodeId[nodeId] = incomingConfig
    }

    return mergedGraph
}

private func applyRuntimeGraphUpdate(_ graph: DashboardGraph) {
    let mergedGraph = mergedGraphPreservingEditorState(graph)
    let changed = mergedGraph != tab.graph
    tab.graph = mergedGraph
    if changed { onAutomationResultChanged?() }
    Task { @MainActor in
        automationRuntime.setActiveTabSnapshot(tab)
    }

    for (nodeIdString, config) in mergedGraph.conditionNodeConfigByNodeId {
        guard let nodeId = UUID(uuidString: nodeIdString) else { continue }
        syncConditionComparisonTextDraft(forNodeId: nodeId, config: config)
    }
}

private func conditionComparisonTextBinding(
    forNodeId nodeId: UUID,
    config: Binding<DashboardGraph.ConditionNodeConfig>
) -> Binding<String> {
    Binding(
        get: {
            conditionComparisonTextDraftByNodeId[nodeId] ?? config.wrappedValue.comparisonText
        },
        set: { newValue in
            conditionComparisonTextDraftByNodeId[nodeId] = newValue
            commitGraphEdit {
                ensureGraphForActionConfig()
                var updated = tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] ?? config.wrappedValue
                updated.comparisonText = newValue
                tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] = updated
            }
        }
    )
}

private func beginEditingConditionComparisonText(forNodeId nodeId: UUID, config: DashboardGraph.ConditionNodeConfig) {
    editingConditionComparisonNodeIds.insert(nodeId)
    if conditionComparisonTextDraftByNodeId[nodeId] == nil {
        conditionComparisonTextDraftByNodeId[nodeId] = config.comparisonText
    }
}

private func endEditingConditionComparisonText(forNodeId nodeId: UUID, config: Binding<DashboardGraph.ConditionNodeConfig>) {
    editingConditionComparisonNodeIds.remove(nodeId)
    let finalValue = conditionComparisonTextDraftByNodeId[nodeId] ?? config.wrappedValue.comparisonText
    let currentValue = tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString]?.comparisonText ?? config.wrappedValue.comparisonText
    if currentValue != finalValue {
        commitGraphEdit {
            ensureGraphForActionConfig()
            var updated = tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] ?? config.wrappedValue
            updated.comparisonText = finalValue
            tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] = updated
        }
    }
}

private func syncConditionComparisonTextDraft(forNodeId nodeId: UUID, config: DashboardGraph.ConditionNodeConfig) {
    guard !editingConditionComparisonNodeIds.contains(nodeId) else { return }
    if conditionComparisonTextDraftByNodeId[nodeId] != config.comparisonText {
        conditionComparisonTextDraftByNodeId[nodeId] = config.comparisonText
    }
}

#if os(macOS)
private func shouldHandleGraphDeleteKey() -> Bool {
    (!selectedGraphNodeIds.isEmpty || interaction.untrackedSelectedLinkId != nil)
        && !showAddNodePopover && !isGraphTextInputActive()
}

/// ⌘A and arrow keys act on the graph only while its surface has focus (not a node control).
private func shouldHandleGraphNavigationKey() -> Bool {
    graphIsFocused && !showAddNodePopover && !isGraphTextInputActive()
}
#else
/// Only while the graph surface itself has focus, so keys typed into a node's text field
/// never delete or move nodes. `graphIsFocused` stays true while a field inside the graph
/// is focused, so the text input is checked as well.
private func shouldHandleGraphKeyboardCommand() -> Bool {
    graphIsFocused && !showAddNodePopover && !isGraphTextInputActive()
}

private func isGraphTextInputActive() -> Bool {
    addNodeSearchIsFocused || CommandPalettePresence.isOpen || UIResponder.relayFirstResponder is UITextInput
}
#endif

private func conditionOperatorNeedsText(
    _ op: DashboardGraph.ConditionNodeConfig.Operator,
    sourceKind: DashboardGraph.ConditionNodeConfig.SourceKind
) -> Bool {
    switch op {
    case .equals, .notEquals, .contains:
        return sourceKind != .payloadBoolean
    default:
        return false
    }
}

private func conditionOperatorNeedsNumber(
    _ op: DashboardGraph.ConditionNodeConfig.Operator,
    sourceKind: DashboardGraph.ConditionNodeConfig.SourceKind
) -> Bool {
    switch op {
    case .greaterThan, .lessThan:
        return true
    case .equals, .notEquals:
        return sourceKind == .payloadNumber
    default:
        return false
    }
}

private func conditionOperatorNeedsBoolean(
    _ op: DashboardGraph.ConditionNodeConfig.Operator,
    sourceKind: DashboardGraph.ConditionNodeConfig.SourceKind
) -> Bool {
    switch op {
    case .equals, .notEquals:
        return sourceKind == .payloadBoolean
    default:
        return false
    }
}


@ViewBuilder
private func actionGraphOnlyNodeView(nodeId: UUID, key: String) -> some View {
    let title = DashboardActionDescriptor.title(for: key)
    let subtitle = DashboardActionDescriptor.subtitle(for: key)

    let runNow: () -> Void = {
        if key == "action.proPresenterTrigger" {
            proPresenterTriggerErrors.removeValue(forKey: nodeId)
        }
        if key == "action.appControl" {
            appControlErrors.removeValue(forKey: nodeId)
            appControlRunningNodeIds.insert(nodeId)
        }
        if key == "action.smartLightControl" {
            smartLightErrors.removeValue(forKey: nodeId)
            smartLightRunningNodeIds.insert(nodeId)
        }
        actionRunStatuses.removeValue(forKey: nodeId)
        runActionNode(nodeId: nodeId, key: key)
    }
    let onRun: () -> Void = {
        guard Self.liveGuardedActionKeys.contains(key) else {
            runNow()
            return
        }
        confirmIfLive(
            title: "Run \u{201C}\(title)\u{201D} in Live Mode?",
            message: "Live Mode is on. This sends to \(liveRunTargetDescription(nodeId: nodeId, key: key)) now.",
            action: runNow
        )
    }
    let runStatus = actionRunStatuses[nodeId]

    let isSelected = selectedGraphNodeIds.contains(nodeId)
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)
    let isLinkingTarget = (linkingFromNodeId != nil)

    // Only ProPresenter nodes need these, and never the Keychain password: this runs on
    // every graph render for every action node.
    let isProPresenterNode = key == "action.proPresenterTrigger"
    let proPresenterProfiles = isProPresenterNode ? ProPresenterProfilesStore.loadProfilesCached() : []
    let showProPresenterWarning = isProPresenterNode
        && proPresenterProfiles.isEmpty
        && !ProPresenterGlobalConnectionSettings.hasValidHostAndPort()
    let proPresenterError = proPresenterTriggerErrors[nodeId]
    let appControlError = key == "action.appControl" ? appControlErrors[nodeId] : nil
    let isAppControlRunning = key == "action.appControl" && appControlRunningNodeIds.contains(nodeId)
    let smartLightProfiles = smartLightProfilesStore.enabledProfiles
    let showSmartLightWarning = key == "action.smartLightControl" && smartLightProfiles.isEmpty
    let smartLightError = key == "action.smartLightControl" ? smartLightErrors[nodeId] : nil
    let isSmartLightRunning = key == "action.smartLightControl" && smartLightRunningNodeIds.contains(nodeId)

    let shureWarning = key == "action.shureSend" && availableShureDestinationDevices.isEmpty
        ? "No Shure devices with control support configured"
        : nil
    let sennheiserWarning = key == "action.sennheiserSend" && availableSennheiserDestinationDevices.isEmpty
        ? "No Sennheiser devices with control support configured"
        : nil
    let resolumeWarning = key == "action.resolumeTrigger" && ResolumeProfilesStore.shared.profiles.isEmpty
        ? "No Resolume connections configured"
        : nil
    let klangWarning: String? = key == "action.klang" ? klangActionWarning(forNodeId: nodeId) : nil
    let musicWarning: String? = key == "action.musicPlayer" ? musicActionWarning(forNodeId: nodeId) : nil
    let companionWarning: String? = key == "action.companion" ? companionActionWarning(forNodeId: nodeId) : nil
    let destinationWarning: String? = shureWarning ?? sennheiserWarning ?? resolumeWarning ?? klangWarning ?? musicWarning ?? companionWarning

    let warningText = appControlError
        ?? proPresenterError
        ?? smartLightError
        ?? (showProPresenterWarning ? "No ProPresenter connections configured" : nil)
        ?? (showSmartLightWarning ? "No Smart Light connections configured" : nil)
        ?? destinationWarning
    let warningStyle: ActionNodeWarningStyle = appControlError != nil || proPresenterError != nil || smartLightError != nil
        ? .error
        : .warning
    let dismissWarning: (() -> Void)? = {
        if appControlError != nil {
            return {
                appControlErrors.removeValue(forKey: nodeId)
                appControlRunningNodeIds.remove(nodeId)
            }
        }
        if proPresenterError != nil {
            return {
                proPresenterTriggerErrors.removeValue(forKey: nodeId)
            }
        }
        if smartLightError != nil {
            return {
                smartLightErrors.removeValue(forKey: nodeId)
                smartLightRunningNodeIds.remove(nodeId)
            }
        }
        return nil
    }()

    let category = GraphNodeCategory(nodeKey: key)
    let isDestinationNode = category == .destinations
    let nodeTypeLabel = isDestinationNode ? "DESTINATION" : "ACTION"
    let nodeTypeAccessibilityLabel = isDestinationNode ? "Destination node" : "Action node"
    let nodeTypeBadgeColor = category.badgeColor
    let nodeTintColor = category.tintColor
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)

    let base = Group {
        if showDetailed {
            if key == "action.smartLightControl" {
                let cfg = smartLightActionConfigBinding(forNodeId: nodeId)
                let outputs = connectedSmartLightOutputs(from: nodeId)
                SmartLightGraphNodeView(
                    nodeId: nodeId,
                    successConnected: outputs.success,
                    failureConnected: outputs.failure,
                    stateConnected: outputs.currentState,
                    showOutputPorts: cfg.wrappedValue.showOutputPorts,
                    isSelected: isSelected,
                    isHoverReceiver: isHoverReceiver,
                    isLinkingTarget: isLinkingTarget,
                    warningText: warningText,
                    warningStyle: warningStyle,
                    isRunning: isSmartLightRunning,
                    onDismissWarning: dismissWarning,
                    onTapSelect: { handleNodeTapSelect(nodeId) },
                    onRun: onRun,
                    onOutputDragChanged: { kind, value in
                        handleSmartLightOutputDragChanged(nodeId: nodeId, kind: kind, value: value)
                    },
                    onOutputDragEnded: { kind, value in
                        handleSmartLightOutputDragEnded(nodeId: nodeId, kind: kind, value: value)
                    },
                    settings: {
                        SmartLightNodeSettingsView(
                            config: cfg,
                            profiles: smartLightProfiles,
                            onTestAction: onRun
                        )
                    }
                )
            } else {
                ActionGraphNodeView(
                    nodeId: nodeId,
                    title: title,
                    subtitle: subtitle,
                    systemImage: DashboardActionDescriptor.systemImage(for: key),
                    nodeTypeLabel: nodeTypeLabel,
                    nodeTypeAccessibilityLabel: nodeTypeAccessibilityLabel,
                    nodeTypeBadgeColor: nodeTypeBadgeColor,
                    nodeTintColor: nodeTintColor,
                    isPreview: DashboardActionDescriptor.kind(for: key)?.isPreview ?? false,
                    warningText: warningText,
                    warningStyle: warningStyle,
                    isRunning: isAppControlRunning,
                    onDismissWarning: dismissWarning,
                    runStatus: runStatus,
                    onDismissRunStatus: { actionRunStatuses.removeValue(forKey: nodeId) },
                    isSelected: isSelected,
                    isHoverReceiver: isHoverReceiver,
                    isLinkingTarget: isLinkingTarget,
                    onTapSelect: { handleNodeTapSelect(nodeId) },
                    onRun: onRun,
                    settings: {
            if key == "action.sendAllConsoles" {
                let cfg = sendAllConsolesActionConfigBinding(forNodeId: nodeId)

                // Bridge Double <-> Int for the reusable settings view.
                let staggerInt = Binding<Int>(
                    get: { cfg.wrappedValue.staggerMs },
                    set: { newValue in
                        var v = cfg.wrappedValue
                        v.staggerMs = max(0, newValue)
                        cfg.wrappedValue = v
                    }
                )

                SendAllActionSettingsView(
                    includeAssignments: Binding(
                        get: { cfg.wrappedValue.includeAssignments },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.includeAssignments = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    includeSnapshots: Binding(
                        get: { cfg.wrappedValue.includeSnapshots },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.includeSnapshots = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    staggerMs: staggerInt
                )

            } else if key == "action.oscSend" {
                let cfg = oscSendActionConfigBindingPersisted(forNodeId: nodeId)
                OSCSendActionSettingsView(
                    targetIP: Binding(
                        get: { cfg.wrappedValue.targetIP },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.targetIP = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    targetPort: Binding(
                        get: { cfg.wrappedValue.targetPort },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.targetPort = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    address: Binding(
                        get: { cfg.wrappedValue.address },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.address = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    arguments: Binding(
                        get: { cfg.wrappedValue.arguments },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.arguments = newValue
                            cfg.wrappedValue = v
                        }
                    )
                )
            } else if key == "action.proPresenterTrigger" {
                let cfg = proPresenterTriggerActionConfigBinding(forNodeId: nodeId)
                ProPresenterTriggerActionSettingsView(
                    config: cfg,
                    profiles: proPresenterProfiles,
                    showMissingProfilesWarning: showProPresenterWarning
                )
            } else if key == "action.resolumeTrigger" {
                ResolumeTriggerActionSettingsView(config: resolumeTriggerActionConfigBinding(forNodeId: nodeId))
            } else if key == "action.klang" {
                KLANGActionSettingsView(config: klangActionConfigBinding(forNodeId: nodeId), devices: availableKLANGDevices)
            } else if key == "action.musicPlayer" {
                MusicActionSettingsView(config: musicActionConfigBinding(forNodeId: nodeId))
            } else if key == "action.companion" {
                CompanionActionSettingsView(
                    config: companionActionConfigBinding(forNodeId: nodeId),
                    variableValues: { GraphRuntime.universalVariableValuesByName(tab: tab) },
                    showsProblem: false
                )
            } else if key == "action.shureSend" {
                let cfg = shureSendActionConfigBinding(forNodeId: nodeId)
                let devices = availableShureDestinationDevices
                let selectedDevice = devices.first(where: { $0.id == cfg.wrappedValue.deviceId })
                let channelCount = max(1, selectedDevice?.effectiveShureChannelCount ?? 1)
                let linkedSourceNames = linkedPatchSourceTexts(forDestinationNodeId: nodeId)
                let linkedSourceName = linkedSourceNames.first

                VStack(alignment: .leading, spacing: 10) {
                    Text("Destination")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    GraphPicker("Device", selection: Binding<UUID?>(
                        get: { cfg.wrappedValue.deviceId },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.deviceId = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        Text("Select device").tag(UUID?.none)
                        ForEach(devices, id: \.id) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                    }
                    .graphPickerStyle(.menu)

                    if devices.isEmpty {
                        Text("No Shure devices with control support are configured.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    GraphPicker("Command", selection: Binding(
                        get: { cfg.wrappedValue.commandKind },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.commandKind = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        Text("Set Channel Name").tag(DashboardGraph.ShureSendActionConfig.CommandKind.setChannelName)
                        Text("Raw Command").tag(DashboardGraph.ShureSendActionConfig.CommandKind.rawCommand)
                    }
                    .graphPickerStyle(.segmented)

                    if cfg.wrappedValue.commandKind == .setChannelName {
                        if linkedSourceNames.count <= 1 {
                            GraphPicker("Channel", selection: Binding(
                                get: { cfg.wrappedValue.channelIndex },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.channelIndex = newValue
                                    cfg.wrappedValue = v
                                }
                            )) {
                                ForEach(1...channelCount, id: \.self) { idx in
                                    Text("CH \(idx)").tag(idx)
                                }
                            }
                            .graphPickerStyle(.menu)
                        }

                        if let linkedSourceName {
                            if linkedSourceNames.count > 1 {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Assignments (\(linkedSourceNames.count))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Auto") {
                                            var v = cfg.wrappedValue
                                            v.channelAssignments = [:]
                                            let channels = Array(1...channelCount)
                                            let startIndex = max(0, channels.firstIndex(of: max(1, min(channelCount, v.channelIndex))) ?? 0)
                                            var available = Array(channels[startIndex...]) + Array(channels[..<startIndex])
                                            for name in linkedSourceNames where !available.isEmpty {
                                                v.channelAssignments[name] = available.removeFirst()
                                            }
                                            cfg.wrappedValue = v
                                        }
                                        .font(.caption2)

                                        Button("Clear") {
                                            var v = cfg.wrappedValue
                                            v.channelAssignments.removeAll()
                                            cfg.wrappedValue = v
                                        }
                                        .font(.caption2)
                                    }

                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ForEach(Array(linkedSourceNames.enumerated()), id: \.offset) { _, sourceName in
                                                HStack(spacing: 10) {
                                                    Text(sourceName)
                                                        .font(.caption)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    GraphPicker("", selection: shureChannelAssignmentBinding(forNodeId: nodeId, sourceName: sourceName)) {
                                                        Text("—").tag(Int?.none)
                                                        ForEach(1...channelCount, id: \.self) { idx in
                                                            Text("CH \(idx)").tag(Optional(idx))
                                                        }
                                                    }
                                                    .labelsHidden()
                                                    .frame(width: 120)
                                                }
                                                .frame(height: 24)
                                            }
                                        }
                                    }
                                    .frame(maxHeight: min(CGFloat(max(linkedSourceNames.count, 1)) * 28, 220))
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Linked Source")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(linkedSourceName)
                                        .font(.subheadline)
                                        .lineLimit(2)
                                }
                            }
                        } else {
                            let groups = computedModuleGroups()
                            let canvasPeopleMembers = computedCanvasPeopleMembers(groups: groups)
                            let linkedPeople = peopleMembersForDestinationNode(
                                destinationNodeId: nodeId,
                                canvasPeopleMembers: canvasPeopleMembers
                            )

                            if !linkedPeople.isEmpty {
                            HStack {
                                Text("Channel name")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                Spacer()

                                let isPresented = Binding(
                                    get: { showPeopleNameSettingsNodeId == nodeId },
                                    set: { newValue in
                                        if newValue {
                                            showPeopleNameSettingsNodeId = nodeId
                                        } else if showPeopleNameSettingsNodeId == nodeId {
                                            showPeopleNameSettingsNodeId = nil
                                        }
                                    }
                                )

                                Button {
                                    isPresented.wrappedValue = true
                                } label: {
                                    Label("Settings", systemImage: "gearshape")
                                        .labelStyle(.titleAndIcon)
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .popover(isPresented: isPresented, arrowEdge: .trailing) {
                                    let settingsBinding = shureSendActionConfigBinding(forNodeId: nodeId)
                                    peopleNameFormatSettingsPopover(
                                        title: "Assignment Settings",
                                        nameFormat: Binding(
                                            get: { settingsBinding.wrappedValue.nameFormat },
                                            set: { newValue in
                                                var v = settingsBinding.wrappedValue
                                                v.nameFormat = newValue
                                                settingsBinding.wrappedValue = v
                                            }
                                        ),
                                        nameCasing: Binding(
                                            get: { settingsBinding.wrappedValue.nameCasing },
                                            set: { newValue in
                                                var v = settingsBinding.wrappedValue
                                                v.nameCasing = newValue
                                                settingsBinding.wrappedValue = v
                                            }
                                        )
                                    )
                                }
                            }

                            GraphPicker("Channel name", selection: Binding(
                                get: { cfg.wrappedValue.channelName },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.channelName = newValue
                                    v.channelNameSource = "people"
                                    cfg.wrappedValue = v
                                }
                            )) {
                                let current = cfg.wrappedValue.channelName
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                if !current.isEmpty, !linkedPeople.contains(where: { $0.title == current }) {
                                    Text(current).tag(current)
                                }
                                ForEach(linkedPeople) { person in
                                    let formatted = formattedPeopleName(
                                        from: person.title,
                                        format: cfg.wrappedValue.nameFormat,
                                        casing: cfg.wrappedValue.nameCasing
                                    )
                                    Text(formatted).tag(person.title)
                                }
                            }
                            .graphPickerStyle(.menu)
                            } else {
                                GraphTextField("Channel name (max 8 chars)", text: Binding(
                                    get: { cfg.wrappedValue.channelName },
                                    set: { newValue in
                                        var v = cfg.wrappedValue
                                        v.channelName = newValue
                                        v.channelNameSource = "manual"
                                        cfg.wrappedValue = v
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                            }
                        }
                    } else {
                        AutomationVariableTokenField(title: "Raw command (ex: GET 1 CHAN_NAME)", text: Binding(
                            get: { cfg.wrappedValue.rawCommand },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.rawCommand = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))
                    }
                }
            } else if key == "action.sennheiserSend" {
                let cfg = sennheiserSendActionConfigBinding(forNodeId: nodeId)
                let devices = availableSennheiserDestinationDevices
                let selectedDevice = devices.first(where: { $0.id == cfg.wrappedValue.deviceId })
                let selectedModel = selectedDevice?.sennheiserNetworkModel
                let channelCount = selectedDevice.map { ExternalDevicesStore.shared.sennheiserChannelCount(for: $0) } ?? 1
                let supportsActions = selectedModel?.supportsSscV1Control ?? false
                let linkedSourceNames = linkedPatchSourceTexts(forDestinationNodeId: nodeId)
                let linkedSourceName = linkedSourceNames.first
                let actionOptions: [(DashboardGraph.SennheiserSendActionConfig.CommandKind, String)] = supportsActions
                    ? [
                        (.setChannelName, "Set Channel Name"),
                        (.setMute, "Mute/Unmute"),
                        (.setGain, "Set Gain"),
                        (.setRfMute, "RF On/Off"),
                        (.advanced, "Advanced (Raw)")
                    ]
                    : [
                        (.advanced, "Advanced (Raw)")
                    ]

                VStack(alignment: .leading, spacing: 10) {
                    Text("Destination")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    GraphPicker("Device", selection: Binding<UUID?>(
                        get: { cfg.wrappedValue.deviceId },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.deviceId = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        Text("Select device").tag(UUID?.none)
                        ForEach(devices, id: \.id) { device in
                            Text(device.name).tag(Optional(device.id))
                        }
                    }
                    .graphPickerStyle(.menu)

                    if devices.isEmpty {
                        Text("No Sennheiser devices with control support are configured.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if !supportsActions {
                        Text("No action templates are available for this model. Use Advanced (Raw) to send direct requests.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    GraphPicker("Action", selection: Binding(
                        get: { cfg.wrappedValue.commandKind },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.commandKind = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        ForEach(actionOptions, id: \.0) { option in
                            Text(option.1).tag(option.0)
                        }
                    }
                    .graphPickerStyle(.menu)

                    if cfg.wrappedValue.commandKind == .setChannelName {
                        if linkedSourceNames.count <= 1 {
                            GraphPicker("Channel", selection: Binding(
                                get: { cfg.wrappedValue.channelIndex },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.channelIndex = max(1, min(channelCount, newValue))
                                    cfg.wrappedValue = v
                                }
                            )) {
                                ForEach(1...channelCount, id: \.self) { idx in
                                    Text("CH \(idx)").tag(idx)
                                }
                            }
                            .graphPickerStyle(.menu)
                        }

                        if let linkedSourceName {
                            if linkedSourceNames.count > 1 {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Text("Assignments (\(linkedSourceNames.count))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Spacer()
                                        Button("Auto") {
                                            var v = cfg.wrappedValue
                                            v.channelAssignments = [:]
                                            let channels = Array(1...channelCount)
                                            let startIndex = max(0, channels.firstIndex(of: max(1, min(channelCount, v.channelIndex))) ?? 0)
                                            var available = Array(channels[startIndex...]) + Array(channels[..<startIndex])
                                            for name in linkedSourceNames where !available.isEmpty {
                                                v.channelAssignments[name] = available.removeFirst()
                                            }
                                            cfg.wrappedValue = v
                                        }
                                        .font(.caption2)

                                        Button("Clear") {
                                            var v = cfg.wrappedValue
                                            v.channelAssignments.removeAll()
                                            cfg.wrappedValue = v
                                        }
                                        .font(.caption2)
                                    }

                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 6) {
                                            ForEach(Array(linkedSourceNames.enumerated()), id: \.offset) { _, sourceName in
                                                HStack(spacing: 10) {
                                                    Text(sourceName)
                                                        .font(.caption)
                                                        .lineLimit(1)
                                                    Spacer()
                                                    GraphPicker("", selection: sennheiserChannelAssignmentBinding(forNodeId: nodeId, sourceName: sourceName)) {
                                                        Text("—").tag(Int?.none)
                                                        ForEach(1...channelCount, id: \.self) { idx in
                                                            Text("CH \(idx)").tag(Optional(idx))
                                                        }
                                                    }
                                                    .labelsHidden()
                                                    .frame(width: 120)
                                                }
                                                .frame(height: 24)
                                            }
                                        }
                                    }
                                    .frame(maxHeight: min(CGFloat(max(linkedSourceNames.count, 1)) * 28, 220))
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("Linked Source")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(linkedSourceName)
                                        .font(.subheadline)
                                        .lineLimit(2)
                                }
                            }
                        } else {
                            let groups = computedModuleGroups()
                            let canvasPeopleMembers = computedCanvasPeopleMembers(groups: groups)
                            let linkedPeople = peopleMembersForDestinationNode(
                                destinationNodeId: nodeId,
                                canvasPeopleMembers: canvasPeopleMembers
                            )

                            if !linkedPeople.isEmpty {
                            HStack {
                                Text("Channel name")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                Spacer()

                                let isPresented = Binding(
                                    get: { showPeopleNameSettingsNodeId == nodeId },
                                    set: { newValue in
                                        if newValue {
                                            showPeopleNameSettingsNodeId = nodeId
                                        } else if showPeopleNameSettingsNodeId == nodeId {
                                            showPeopleNameSettingsNodeId = nil
                                        }
                                    }
                                )

                                Button {
                                    isPresented.wrappedValue = true
                                } label: {
                                    Label("Settings", systemImage: "gearshape")
                                        .labelStyle(.titleAndIcon)
                                        .font(.caption2)
                                }
                                .buttonStyle(.plain)
                                .popover(isPresented: isPresented, arrowEdge: .trailing) {
                                    let settingsBinding = sennheiserSendActionConfigBinding(forNodeId: nodeId)
                                    peopleNameFormatSettingsPopover(
                                        title: "Assignment Settings",
                                        nameFormat: Binding(
                                            get: { settingsBinding.wrappedValue.nameFormat },
                                            set: { newValue in
                                                var v = settingsBinding.wrappedValue
                                                v.nameFormat = newValue
                                                settingsBinding.wrappedValue = v
                                            }
                                        ),
                                        nameCasing: Binding(
                                            get: { settingsBinding.wrappedValue.nameCasing },
                                            set: { newValue in
                                                var v = settingsBinding.wrappedValue
                                                v.nameCasing = newValue
                                                settingsBinding.wrappedValue = v
                                            }
                                        )
                                    )
                                }
                            }

                            GraphPicker("Channel name", selection: Binding(
                                get: { cfg.wrappedValue.channelName },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.channelName = newValue
                                    v.channelNameSource = "people"
                                    cfg.wrappedValue = v
                                }
                            )) {
                                let current = cfg.wrappedValue.channelName
                                    .trimmingCharacters(in: .whitespacesAndNewlines)
                                if !current.isEmpty, !linkedPeople.contains(where: { $0.title == current }) {
                                    Text(current).tag(current)
                                }
                                ForEach(linkedPeople) { person in
                                    let formatted = formattedPeopleName(
                                        from: person.title,
                                        format: cfg.wrappedValue.nameFormat,
                                        casing: cfg.wrappedValue.nameCasing
                                    )
                                    Text(formatted).tag(person.title)
                                }
                            }
                            .graphPickerStyle(.menu)
                            } else {
                                GraphTextField("Channel name (max 8 chars)", text: Binding(
                                    get: { cfg.wrappedValue.channelName },
                                    set: { newValue in
                                        var v = cfg.wrappedValue
                                        v.channelName = String(newValue.prefix(8))
                                        v.channelNameSource = "manual"
                                        cfg.wrappedValue = v
                                    }
                                ))
                                .textFieldStyle(.roundedBorder)
                            }
                        }
                    } else if cfg.wrappedValue.commandKind == .setMute {
                        GraphPicker("Channel", selection: Binding(
                            get: { cfg.wrappedValue.channelIndex },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.channelIndex = max(1, min(channelCount, newValue))
                                cfg.wrappedValue = v
                            }
                        )) {
                            ForEach(1...channelCount, id: \.self) { idx in
                                Text("CH \(idx)").tag(idx)
                            }
                        }
                        .graphPickerStyle(.menu)

                        Toggle("Muted", isOn: Binding(
                            get: { cfg.wrappedValue.muteEnabled },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.muteEnabled = newValue
                                cfg.wrappedValue = v
                            }
                        ))
                    } else if cfg.wrappedValue.commandKind == .setGain {
                        GraphPicker("Channel", selection: Binding(
                            get: { cfg.wrappedValue.channelIndex },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.channelIndex = max(1, min(channelCount, newValue))
                                cfg.wrappedValue = v
                            }
                        )) {
                            ForEach(1...channelCount, id: \.self) { idx in
                                Text("CH \(idx)").tag(idx)
                            }
                        }
                        .graphPickerStyle(.menu)

                        let gainBinding = Binding<Double>(
                            get: { cfg.wrappedValue.gainDb },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                let clamped = min(42, max(-3, newValue))
                                v.gainDb = (clamped / 3).rounded() * 3
                                cfg.wrappedValue = v
                            }
                        )

                        HStack(spacing: 10) {
                            Text("Gain (dB)")
                                .font(.caption)
                                .opacity(0.8)
                                .frame(width: 70, alignment: .leading)

                            GraphTextField("dB", value: gainBinding, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 80)

                            GraphStepper("", value: gainBinding, in: -3...42, step: 3)
                        }
                    } else if cfg.wrappedValue.commandKind == .setRfMute {
                        Text("RF On/Off is not supported for EW-DX SSC v1. Use Advanced (Raw) if your model exposes an endpoint.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if cfg.wrappedValue.commandKind == .advanced {
                        HStack(spacing: 12) {
                            GraphPicker("Method", selection: Binding(
                                get: { cfg.wrappedValue.method },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.method = newValue
                                    cfg.wrappedValue = v
                                }
                            )) {
                                ForEach(DashboardGraph.SennheiserSendActionConfig.HTTPMethod.allCases, id: \.self) { method in
                                    Text(method.rawValue).tag(method)
                                }
                            }
                            .graphPickerStyle(.menu)

                            GraphPicker("Scheme", selection: Binding(
                                get: { cfg.wrappedValue.scheme },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.scheme = newValue
                                    cfg.wrappedValue = v
                                }
                            )) {
                                Text("http").tag("http")
                                Text("https").tag("https")
                            }
                            .graphPickerStyle(.menu)
                        }

                        AutomationVariableTokenField(title: "Path", text: Binding(
                            get: { cfg.wrappedValue.path },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.path = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                        Text("JSON Body")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        AutomationVariableTokenField(title: "JSON Body", text: Binding(
                            get: { cfg.wrappedValue.jsonBody },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.jsonBody = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab), multiline: true)
                        .frame(height: 90)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(Color.white.opacity(GraphNodeStyleTokens.secondaryBorderOpacity), lineWidth: GraphNodeStyleTokens.borderStrokeWidth)
                        )
                    }
                }
            } else if key == "action.notify" {
                let cfg = notifyActionConfigBinding(forNodeId: nodeId)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Notification")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Text("Title")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        AutomationVariableTokenField(title: "Title", text: Binding(
                            get: { cfg.wrappedValue.title },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.title = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Text("Message")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        AutomationVariableTokenField(title: "Message", text: Binding(
                            get: { cfg.wrappedValue.message },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.message = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Text("Duration")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        GraphTextField("Seconds", value: Binding(
                            get: { cfg.wrappedValue.durationSeconds },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.durationSeconds = max(0.5, min(30, newValue))
                                cfg.wrappedValue = v
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)

                        Text("sec")
                            .font(.caption)
                            .opacity(0.7)

                        Spacer(minLength: 0)
                    }
                }
            } else if key == "action.lanNotify" {
                let cfg = lanNotifyActionConfigBinding(forNodeId: nodeId)
                let availablePeers = lanPeers.sorted {
                    ($0.deviceName ?? $0.endpointKey).localizedCaseInsensitiveCompare($1.deviceName ?? $1.endpointKey) == .orderedAscending
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text("LAN Notification")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    GraphPicker("Target", selection: Binding(
                        get: { cfg.wrappedValue.targetMode },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.targetMode = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        ForEach(DashboardGraph.LANNotifyActionConfig.TargetMode.allCases, id: \.self) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .graphPickerStyle(.menu)

                    if cfg.wrappedValue.targetMode == .specificPeer {
                        if availablePeers.isEmpty {
                            Text("No LAN peers discovered yet.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else {
                            GraphPicker("Peer", selection: Binding(
                                // A target saved by an older build may be the peer's name; show it
                                // as that peer so the next selection saves the real deviceId.
                                get: {
                                    let saved = cfg.wrappedValue.peerDeviceId
                                    return availablePeers.first(where: { $0.matchesSavedTarget(saved) })?.deviceId ?? saved
                                },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.peerDeviceId = newValue
                                    cfg.wrappedValue = v
                                }
                            )) {
                                Text("Select Peer").tag("")
                                ForEach(availablePeers, id: \.deviceId) { peer in
                                    Text(peer.deviceName ?? peer.endpointKey).tag(peer.deviceId)
                                }
                            }
                            .graphPickerStyle(.menu)
                        }
                    }

                    HStack(spacing: 10) {
                        Text("Title")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        AutomationVariableTokenField(title: "Title", text: Binding(
                            get: { cfg.wrappedValue.title },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.title = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Text("Message")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        AutomationVariableTokenField(title: "Message", text: Binding(
                            get: { cfg.wrappedValue.message },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.message = newValue
                                cfg.wrappedValue = v
                            }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                        Spacer(minLength: 0)
                    }

                    HStack(spacing: 10) {
                        Text("Duration")
                            .font(.caption)
                            .opacity(0.8)
                            .frame(width: 60, alignment: .leading)

                        GraphTextField("Seconds", value: Binding(
                            get: { cfg.wrappedValue.durationSeconds },
                            set: { newValue in
                                var v = cfg.wrappedValue
                                v.durationSeconds = max(0.5, min(30, newValue))
                                cfg.wrappedValue = v
                            }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 110)

                        Text("sec")
                            .font(.caption)
                            .opacity(0.7)

                        Spacer(minLength: 0)
                    }
                }
            } else if key == "action.appControl" {
                let cfg = appControlActionConfigBinding(forNodeId: nodeId)
                VStack(alignment: .leading, spacing: 10) {
                    Text("Relay Action")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    GraphPicker("Action", selection: Binding(
                        get: { cfg.wrappedValue.actionKind },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.actionKind = newValue
                            cfg.wrappedValue = v
                        }
                    )) {
                        ForEach(DashboardGraph.AppControlActionConfig.ActionKind.allCases, id: \.self) { actionKind in
                            Text(actionKind.displayName).tag(actionKind)
                        }
                    }
                    .graphPickerStyle(.menu)

                    if cfg.wrappedValue.actionKind == .resyncDeviceNames {
                        NameRefreshDeviceOptionsEditor(
                            options: Binding(
                                get: { cfg.wrappedValue.refreshDeviceOptions },
                                set: { newValue in
                                    var v = cfg.wrappedValue
                                    v.refreshDeviceOptions = newValue
                                    cfg.wrappedValue = v
                                }
                            )
                        )
                    }
                }
            } else if key == "action.midiSend" {
                let cfg = midiSendActionConfigBinding(forNodeId: nodeId)
                MIDISendActionSettingsView(
                    destinationUniqueID: Binding(
                        get: { cfg.wrappedValue.destinationUniqueID },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.destinationUniqueID = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    messageKind: Binding(
                        get: { cfg.wrappedValue.messageKind },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.messageKind = newValue
                            cfg.wrappedValue = v
                        }
                    ),
                    channel: Binding(
                        get: { cfg.wrappedValue.channel },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.channel = max(1, min(16, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    note: Binding(
                        get: { cfg.wrappedValue.note },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.note = max(0, min(127, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    velocity: Binding(
                        get: { cfg.wrappedValue.velocity },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.velocity = max(0, min(127, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    program: Binding(
                        get: { cfg.wrappedValue.program },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.program = max(0, min(127, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    control: Binding(
                        get: { cfg.wrappedValue.control },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.control = max(0, min(127, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    value: Binding(
                        get: { cfg.wrappedValue.value },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.value = max(0, min(127, newValue))
                            cfg.wrappedValue = v
                        }
                    ),
                    sysexHex: Binding(
                        get: { cfg.wrappedValue.sysexHex },
                        set: { newValue in
                            var v = cfg.wrappedValue
                            v.sysexHex = newValue
                            cfg.wrappedValue = v
                        }
                    )
                )
            } else if key == "action.httpRequest" {
                let cfg = httpRequestActionConfigBinding(forNodeId: nodeId)
                VStack(alignment: .leading, spacing: 8) {
                    AutomationVariableTokenField(title: "URL", text: Binding(
                        get: { cfg.wrappedValue.urlString },
                        set: { var v = cfg.wrappedValue; v.urlString = $0; cfg.wrappedValue = v }
                    ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))

                    GraphPicker("Method", selection: Binding(
                        get: { cfg.wrappedValue.method },
                        set: { var v = cfg.wrappedValue; v.method = $0; cfg.wrappedValue = v }
                    )) {
                        ForEach(DashboardGraph.HTTPRequestActionConfig.Method.allCases, id: \.self) {
                            Text($0.rawValue).tag($0)
                        }
                    }
                    .graphPickerStyle(.segmented)

                    AutomationVariableTokenField(title: "Headers JSON (optional)", text: Binding(
                        get: { cfg.wrappedValue.headersJSON },
                        set: { var v = cfg.wrappedValue; v.headersJSON = $0; cfg.wrappedValue = v }
                    ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab), multiline: true)

                    AutomationVariableTokenField(title: "Body (optional)", text: Binding(
                        get: { cfg.wrappedValue.body },
                        set: { var v = cfg.wrappedValue; v.body = $0; cfg.wrappedValue = v }
                    ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab), multiline: true)

                    HStack {
                        Text("Timeout (s)")
                        Spacer()
                        GraphTextField("", value: Binding(
                            get: { cfg.wrappedValue.timeoutSeconds },
                            set: { var v = cfg.wrappedValue; v.timeoutSeconds = max(1, $0); cfg.wrappedValue = v }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 60)
                    }
                }
            } else if key == "action.setVariable" {
                let cfg = setVariableActionConfigBinding(forNodeId: nodeId)
                let targetType = cfg.wrappedValue.targetVariableNodeId
                    .flatMap { tab.graph?.variableNodeConfigByNodeId[$0.uuidString]?.valueType }
                    ?? cfg.wrappedValue.valueType
                let variableOptions = (tab.graph?.moduleGroupNodeInstances ?? [])
                    .filter { $0.groupKey == "utility.variable" }
                    .compactMap { inst -> (UUID, String)? in
                        guard let v = tab.graph?.variableNodeConfigByNodeId[inst.id.uuidString] else { return nil }
                        let name = v.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        return (inst.id, name.isEmpty ? "Unnamed Variable" : name)
                    }
                    .sorted { $0.1 < $1.1 }

                VStack(alignment: .leading, spacing: 8) {
                    GraphPicker("Variable", selection: Binding<UUID?>(
                        get: { cfg.wrappedValue.targetVariableNodeId },
                        set: { var v = cfg.wrappedValue; v.targetVariableNodeId = $0; cfg.wrappedValue = v }
                    )) {
                        Text("Select Variable").tag(Optional<UUID>.none)
                        ForEach(variableOptions, id: \.0) { opt in
                            Text(opt.1).tag(Optional(opt.0))
                        }
                    }
                    .graphPickerStyle(.menu)

                    Text("Type: \(targetType.displayName)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let targetID = cfg.wrappedValue.targetVariableNodeId,
                       tab.graph?.variableNodeConfigByNodeId[targetID.uuidString]?.sharedValueToken != nil {
                        Text("This Variable node reads a universal variable and cannot be set by an action.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    switch targetType {
                    case .text:
                        AutomationVariableTokenField(title: "Value", text: Binding(
                            get: { cfg.wrappedValue.textValue },
                            set: { var v = cfg.wrappedValue; v.textValue = $0; cfg.wrappedValue = v }
                        ), variableValues: GraphRuntime.universalVariableValuesByName(tab: tab))
                    case .number:
                        GraphTextField("Value", value: Binding(
                            get: { Int(cfg.wrappedValue.numberValue) },
                            set: { var v = cfg.wrappedValue; v.numberValue = Double($0); cfg.wrappedValue = v }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                    case .float:
                        GraphTextField("Value", value: Binding(
                            get: { cfg.wrappedValue.numberValue },
                            set: { var v = cfg.wrappedValue; v.numberValue = $0; cfg.wrappedValue = v }
                        ), format: .number)
                        .textFieldStyle(.roundedBorder)
                    case .boolean:
                        Toggle("Value", isOn: Binding(
                            get: { cfg.wrappedValue.booleanValue },
                            set: { var v = cfg.wrappedValue; v.booleanValue = $0; cfg.wrappedValue = v }
                        ))
                        .toggleStyle(GraphSwitchToggleStyle())
                    }
                }
            } else {
                Text("(More action types coming)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
                    }
                )
            }
        } else {
            graphNodeSummaryCard(
                title: title,
                subtitle: graphNodeSummarySubtitle(for: key),
                systemImage: DashboardActionDescriptor.systemImage(for: key),
                accent: category.accentColor,
                width: senderNodeWidth,
                detail: {
                    if case .failed(let message) = runStatus { return "Failed: \(message)" }
                    return warningText ?? subtitle
                }(),
                fullHeight: measuredNodeSizes[nodeId]?.height
            )
        }
    }

    base
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .frame(width: 420)
        .background {
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .modifier(nodePositioner(nodeId))
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            graphNodeClipboardMenuItems(nodeId: nodeId)
            Button("Duplicate Node") {
                if !selectedGraphNodeIds.contains(nodeId) {
                    selectedGraphNodeIds = [nodeId]
                }
                duplicateSelectedGraphNodes()
            }

            Divider()
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeIncomingLinks(toNodeId: nodeId)
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            Divider()

            Button("Remove Node", role: .destructive) {
                deleteGraphNode(nodeId: nodeId, key: key)
            }
        }
        .onAppear {
            recordGraphNodeMount(kind: key, detailed: showDetailed)
            ensureLayoutForModuleGroupNode(nodeId, groupKey: key)
            ensureGraphForActionConfig()

            if key == "action.sendAllConsoles" {
                if tab.graph?.sendAllConsolesActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.sendAllConsolesActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.SendAllConsolesActionConfig()
                }
            }

            if key == "action.oscSend" {
                if tab.graph?.oscSendActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.oscSendActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.OSCSendActionConfig()
                }
            }

            if key == "action.proPresenterTrigger" {
                if tab.graph?.proPresenterTriggerActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.proPresenterTriggerActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.ProPresenterTriggerActionConfig()
                }
            }

            if key == "action.resolumeTrigger" {
                if tab.graph?.resolumeTriggerActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.resolumeTriggerActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.ResolumeTriggerActionConfig()
                }
            }

            if key == "action.smartLightControl" {
                if tab.graph?.smartLightActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.smartLightActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.SmartLightActionConfig()
                }
                tab.graph?.nodeIdByPortId[GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "success")] = nodeId
                tab.graph?.nodeIdByPortId[GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "failure")] = nodeId
                tab.graph?.nodeIdByPortId[GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "currentState")] = nodeId
            }

            if key == "action.shureSend" {
                if tab.graph?.shureSendActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.shureSendActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.ShureSendActionConfig()
                }
            }

            if key == "action.sennheiserSend" {
                if tab.graph?.sennheiserSendActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.sennheiserSendActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.SennheiserSendActionConfig()
                }
            }

            if key == "action.musicPlayer" {
                if tab.graph?.musicActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.musicActionConfigByNodeId[nodeId.uuidString] = MusicActionConfig()
                }
            }

            if key == "action.companion" {
                if tab.graph?.companionActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.companionActionConfigByNodeId[nodeId.uuidString] = CompanionProfilesStore.shared.newAction()
                }
            }

            if key == "action.klang" {
                if tab.graph?.klangActionConfigByNodeId[nodeId.uuidString] == nil {
                    let devices = availableKLANGDevices
                    tab.graph?.klangActionConfigByNodeId[nodeId.uuidString] = KLANGActionConfig(
                        deviceId: devices.count == 1 ? devices.first?.id : nil
                    )
                }
            }

            if key == "action.notify" {
                if tab.graph?.notifyActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.notifyActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.NotifyActionConfig()
                }
            }

            if key == "action.lanNotify" {
                if tab.graph?.lanNotifyActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.lanNotifyActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.LANNotifyActionConfig()
                }
            }

            if key == "action.appControl" {
                if tab.graph?.appControlActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.appControlActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.AppControlActionConfig()
                }
            }

            if key == "action.midiSend" {
                if tab.graph?.midiSendActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.midiSendActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.MIDISendActionConfig()
                }
            }

            if key == "action.httpRequest" {
                if tab.graph?.httpRequestActionConfigByNodeId[nodeId.uuidString] == nil {
                    tab.graph?.httpRequestActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.HTTPRequestActionConfig()
                }
            }

            if key == "action.setVariable",
               tab.graph?.setVariableActionConfigByNodeId[nodeId.uuidString] == nil {
                tab.graph?.setVariableActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.SetVariableActionConfig()
            }
        }
}

@ViewBuilder
private func delayGraphOnlyNodeView(nodeId: UUID) -> some View {
    let isSelected = selectedGraphNodeIds.contains(nodeId)
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)
    let isLinkingTarget = (linkingFromNodeId != nil)

    let cfg = delayActionConfigBinding(forNodeId: nodeId)
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)

    let base = DelayGraphNodeView(
        nodeId: nodeId,
        isSelected: isSelected,
        isHoverReceiver: isHoverReceiver,
        isLinkingTarget: isLinkingTarget,
        onTapSelect: { handleNodeTapSelect(nodeId) },
        onRun: {
            let downstream = tab.graph.map { actionsDownstream(ofDelay: nodeId, graph: $0) } ?? []
            confirmIfLive(
                title: "Run \u{201C}Delay\u{201D} in Live Mode?",
                message: liveDownstreamActionsMessage(downstream)
            ) {
                runDelayNode(nodeId: nodeId)
            }
        },
        onOutputDragChanged: { value in
            handleDelayOutputDragChanged(nodeId: nodeId, value: value)
        },
        onOutputDragEnded: { value in
            handleDelayOutputDragEnded(nodeId: nodeId, value: value)
        },
        compactDetail: showDetailed ? nil : "Waits \(max(0, cfg.wrappedValue.delayMs)) ms",
        compactFullHeight: measuredNodeSizes[nodeId]?.height,
        settings: {
            let delayBinding = Binding<Int>(
                get: { max(0, cfg.wrappedValue.delayMs) },
                set: { newValue in
                    var v = cfg.wrappedValue
                    v.delayMs = max(0, min(10000, newValue))
                    cfg.wrappedValue = v
                }
            )

            DelayActionSettingsView(delayMs: delayBinding)
        }
    )

    base
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .frame(width: 420)
        .background {
            // Only measure the full form, so switching to the compact form doesn't move nodes.
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .modifier(nodePositioner(nodeId))
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            graphNodeClipboardMenuItems(nodeId: nodeId)
            Button("Duplicate Node") {
                if !selectedGraphNodeIds.contains(nodeId) {
                    selectedGraphNodeIds = [nodeId]
                }
                duplicateSelectedGraphNodes()
            }

            Divider()
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeIncomingLinks(toNodeId: nodeId)
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            Divider()

            Button("Remove Node", role: .destructive) {
                deleteGraphNode(nodeId: nodeId, key: "utility.delay")
            }
        }
        .onAppear {
            ensureLayoutForModuleGroupNode(nodeId, groupKey: "utility.delay")
            ensureGraphForActionConfig()

            if tab.graph?.delayActionConfigByNodeId[nodeId.uuidString] == nil {
                tab.graph?.delayActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.DelayActionConfig()
            }

            if tab.graph == nil { tab.graph = DashboardGraph() }
            let portId = "node:\(nodeId.uuidString)"
            tab.graph?.nodeIdByPortId[portId] = nodeId
        }
}

@ViewBuilder
private func conditionGraphOnlyNodeView(nodeId: UUID) -> some View {
    let isSelected = selectedGraphNodeIds.contains(nodeId)
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)
    let isLinkingTarget = (linkingFromNodeId != nil)
    let cfg = conditionNodeConfigBinding(forNodeId: nodeId)

    let variableOptions = (tab.graph?.moduleGroupNodeInstances ?? [])
        .filter { $0.groupKey == "utility.variable" }
        .compactMap { inst -> (UUID, String)? in
            guard let variable = tab.graph?.variableNodeConfigByNodeId[inst.id.uuidString] else { return nil }
            let name = variable.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return (inst.id, name.isEmpty ? "Unnamed Variable" : name)
        }
        .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }

    let connections = connectedConditionBranches(from: nodeId)
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)

    let base = ConditionGraphNodeView(
        nodeId: nodeId,
        trueConnected: connections.trueConnected,
        falseConnected: connections.falseConnected,
        isSelected: isSelected,
        isHoverReceiver: isHoverReceiver,
        isLinkingTarget: isLinkingTarget,
        onTapSelect: { handleNodeTapSelect(nodeId) },
        onRun: {
            confirmIfLive(
                title: "Run \u{201C}Condition\u{201D} in Live Mode?",
                message: "Live Mode is on. Actions connected to the matching branch run now."
            ) {
                GraphAutomationRuntime.shared.debugRunConditionNode(nodeId: nodeId)
            }
        },
        onOutputDragChanged: { branch, value in
            handleConditionOutputDragChanged(nodeId: nodeId, branch: branch, value: value)
        },
        onOutputDragEnded: { branch, value in
            handleConditionOutputDragEnded(nodeId: nodeId, branch: branch, value: value)
        },
        warningText: conditionMismatchErrors[nodeId],
        warningStyle: .error,
        onDismissWarning: conditionMismatchErrors[nodeId] != nil ? {
            conditionMismatchErrors.removeValue(forKey: nodeId)
        } : nil,
        compactDetail: showDetailed ? nil : conditionSummaryText(cfg.wrappedValue, variableOptions: variableOptions),
        compactFullHeight: measuredNodeSizes[nodeId]?.height,
        settings: {
            VStack(alignment: .leading, spacing: 10) {
                    GraphPicker("Source", selection: Binding(
                        get: { cfg.wrappedValue.sourceKind },
                        set: {
                            var v = cfg.wrappedValue
                            v.sourceKind = $0
                            cfg.wrappedValue = v
                        }
                    )) {
                        ForEach(DashboardGraph.ConditionNodeConfig.SourceKind.allCases, id: \.self) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .graphPickerStyle(.menu)

                    if cfg.wrappedValue.sourceKind == .variable {
                        GraphPicker("Variable", selection: Binding<UUID?>(
                            get: { cfg.wrappedValue.variableNodeId },
                            set: {
                                var v = cfg.wrappedValue
                                v.variableNodeId = $0
                                cfg.wrappedValue = v
                            }
                        )) {
                            Text("Select Variable").tag(Optional<UUID>.none)
                            ForEach(variableOptions, id: \.0) { option in
                                Text(option.1).tag(Optional(option.0))
                            }
                        }
                        .graphPickerStyle(.menu)
                    }

                    GraphPicker("Operator", selection: Binding(
                        get: { cfg.wrappedValue.operator },
                        set: {
                            var v = cfg.wrappedValue
                            v.operator = $0
                            cfg.wrappedValue = v
                        }
                    )) {
                        ForEach(DashboardGraph.ConditionNodeConfig.Operator.allCases, id: \.self) { op in
                            Text(op.displayName).tag(op)
                        }
                    }
                    .graphPickerStyle(.menu)

                    if conditionOperatorNeedsText(cfg.wrappedValue.operator, sourceKind: cfg.wrappedValue.sourceKind) {
                        HStack(spacing: 6) {
                            GraphTextField(
                                "Comparison Text",
                                text: conditionComparisonTextBinding(forNodeId: nodeId, config: cfg),
                                onEditingChanged: { editing in
                                    if editing {
                                        beginEditingConditionComparisonText(forNodeId: nodeId, config: cfg.wrappedValue)
                                    } else {
                                        endEditingConditionComparisonText(forNodeId: nodeId, config: cfg)
                                    }
                                }
                            )
                            .textFieldStyle(.roundedBorder)
                            AutomationVariableInsertButton(
                                title: "Comparison Text",
                                text: conditionComparisonTextBinding(forNodeId: nodeId, config: cfg)
                            )
                        }
                        .onAppear {
                            syncConditionComparisonTextDraft(forNodeId: nodeId, config: cfg.wrappedValue)
                        }
                        .onChange(of: cfg.wrappedValue.comparisonText, initial: true) { _, _ in
                            syncConditionComparisonTextDraft(forNodeId: nodeId, config: cfg.wrappedValue)
                        }
                    }

                    if conditionOperatorNeedsNumber(cfg.wrappedValue.operator, sourceKind: cfg.wrappedValue.sourceKind) {
                        HStack(spacing: 8) {
                            Text("Number")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            GraphTextField("0", value: Binding(
                                get: { cfg.wrappedValue.comparisonNumber },
                                set: {
                                    var v = cfg.wrappedValue
                                    v.comparisonNumber = $0
                                    cfg.wrappedValue = v
                                }
                            ), format: .number)
                            .textFieldStyle(.roundedBorder)
                        }
                    }

                    if conditionOperatorNeedsBoolean(cfg.wrappedValue.operator, sourceKind: cfg.wrappedValue.sourceKind) {
                        Toggle("Expected Boolean", isOn: Binding(
                            get: { cfg.wrappedValue.comparisonBoolean },
                            set: {
                                var v = cfg.wrappedValue
                                v.comparisonBoolean = $0
                                cfg.wrappedValue = v
                            }
                        ))
                        .toggleStyle(GraphSwitchToggleStyle())
                    }

                    Divider()

                    VStack(alignment: .leading, spacing: 6) {
                        let lastMessage = cfg.wrappedValue.lastPayloadText
                            ?? cfg.wrappedValue.lastPayloadNumber.map { String($0) }
                            ?? cfg.wrappedValue.lastPayloadBoolean.map { $0 ? "true" : "false" }
                            ?? "—"

                        Text("Last Payload")
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        Text("Message: \(lastMessage)")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("Resolved Input: \(cfg.wrappedValue.lastResolvedValueSummary ?? "—")")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text("Last Result: \(cfg.wrappedValue.lastEvaluationResult.map { $0 ? "TRUE" : "FALSE" } ?? "—")")
                            .font(.caption)
                            .foregroundStyle(cfg.wrappedValue.lastEvaluationResult == true ? .green : cfg.wrappedValue.lastEvaluationResult == false ? .red : .secondary)
                    }
                }
        }
    )

    base
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .frame(width: 420)
        .background {
            // Only measure the full form, so switching to the compact form doesn't move nodes.
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .modifier(nodePositioner(nodeId))
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            graphNodeClipboardMenuItems(nodeId: nodeId)
            Button("Duplicate Node") {
                if !selectedGraphNodeIds.contains(nodeId) {
                    selectedGraphNodeIds = [nodeId]
                }
                duplicateSelectedGraphNodes()
            }

            Divider()
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeIncomingLinks(toNodeId: nodeId)
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            Divider()

            Button("Remove Node", role: .destructive) {
                deleteGraphNode(nodeId: nodeId, key: "utility.condition")
            }
        }
        .onAppear {
            ensureLayoutForModuleGroupNode(nodeId, groupKey: "utility.condition")
            ensureGraphForActionConfig()
            if tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] == nil {
                tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] = DashboardGraph.ConditionNodeConfig()
            }
            if let config = tab.graph?.conditionNodeConfigByNodeId[nodeId.uuidString] {
                syncConditionComparisonTextDraft(forNodeId: nodeId, config: config)
            }

            let portId = GraphAutomationTraversal.defaultPortId(for: nodeId)
            tab.graph?.nodeIdByPortId[portId] = nodeId
            tab.graph?.nodeIdByPortId[GraphAutomationTraversal.conditionOutputPortId(nodeId: nodeId, branch: .`true`)] = nodeId
            tab.graph?.nodeIdByPortId[GraphAutomationTraversal.conditionOutputPortId(nodeId: nodeId, branch: .`false`)] = nodeId
        }
}

/// One-line description of an If / Else node for its compact (zoomed-out) form,
/// e.g. "Variable Score Greater Than 10".
private func conditionSummaryText(
    _ config: DashboardGraph.ConditionNodeConfig,
    variableOptions: [(UUID, String)]
) -> String {
    var parts: [String] = []
    if config.sourceKind == .variable {
        let name = config.variableNodeId.flatMap { id in variableOptions.first { $0.0 == id }?.1 }
        parts.append(name.map { "Variable \($0)" } ?? "No variable selected")
    } else {
        parts.append(config.sourceKind.displayName)
    }
    parts.append(config.operator.displayName)
    if conditionOperatorNeedsText(config.operator, sourceKind: config.sourceKind) {
        parts.append("\u{201C}\(config.comparisonText)\u{201D}")
    } else if conditionOperatorNeedsNumber(config.operator, sourceKind: config.sourceKind) {
        parts.append(config.comparisonNumber.formatted())
    } else if conditionOperatorNeedsBoolean(config.operator, sourceKind: config.sourceKind) {
        parts.append(config.comparisonBoolean ? "true" : "false")
    }
    return parts.joined(separator: " ")
}

@ViewBuilder
private func repeaterGraphOnlyNodeView(nodeId: UUID) -> some View {
    let isSelected = selectedGraphNodeIds.contains(nodeId)
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)
    let isLinkingTarget = (linkingFromNodeId != nil)

    let cfg = repeaterActionConfigBinding(forNodeId: nodeId)

    let outputCount = max(1, cfg.wrappedValue.outputCount)
    let connectedOutputs = min(connectedActionCount(from: nodeId), outputCount)
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)
    let repeatCount = max(1, cfg.wrappedValue.repeatCount)
    let repeaterDetail = "\(outputCount) output\(outputCount == 1 ? "" : "s") • \(repeatCount)× every \(max(0, cfg.wrappedValue.delayMs)) ms"

    let base = RepeaterGraphNodeView(
        nodeId: nodeId,
        outputCount: outputCount,
        connectedOutputCount: connectedOutputs,
        isSelected: isSelected,
        isHoverReceiver: isHoverReceiver,
        isLinkingTarget: isLinkingTarget,
        onTapSelect: { handleNodeTapSelect(nodeId) },
        onRun: {
            let downstream = tab.graph.map { actionsDownstream(ofRepeater: nodeId, graph: $0) } ?? []
            confirmIfLive(
                title: "Run \u{201C}Repeater\u{201D} in Live Mode?",
                message: liveDownstreamActionsMessage(downstream)
            ) {
                runRepeaterNode(nodeId: nodeId)
            }
        },
        onOutputDragChanged: { index, value in
            handleRepeaterOutputDragChanged(nodeId: nodeId, index: index, total: outputCount, value: value)
        },
        onOutputDragEnded: { index, value in
            handleRepeaterOutputDragEnded(nodeId: nodeId, index: index, total: outputCount, value: value)
        },
        compactDetail: showDetailed ? nil : repeaterDetail,
        compactFullHeight: measuredNodeSizes[nodeId]?.height,
        settings: {
            let outputBinding = Binding<Int>(
                get: { max(1, cfg.wrappedValue.outputCount) },
                set: { newValue in
                    var v = cfg.wrappedValue
                    v.outputCount = max(1, min(8, newValue))
                    cfg.wrappedValue = v
                }
            )

            let repeatBinding = Binding<Int>(
                get: { max(1, cfg.wrappedValue.repeatCount) },
                set: { newValue in
                    var v = cfg.wrappedValue
                    v.repeatCount = max(1, min(50, newValue))
                    cfg.wrappedValue = v
                }
            )

            let delayBinding = Binding<Int>(
                get: { max(0, cfg.wrappedValue.delayMs) },
                set: { newValue in
                    var v = cfg.wrappedValue
                    v.delayMs = max(0, min(5000, newValue))
                    cfg.wrappedValue = v
                }
            )

            RepeaterActionSettingsView(
                outputCount: outputBinding,
                repeatCount: repeatBinding,
                delayMs: delayBinding
            )
        }
    )

    base
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .frame(width: 420)
        .background {
            // Only measure the full form, so switching to the compact form doesn't move nodes.
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .modifier(nodePositioner(nodeId))
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            graphNodeClipboardMenuItems(nodeId: nodeId)
            Button("Duplicate Node") {
                if !selectedGraphNodeIds.contains(nodeId) {
                    selectedGraphNodeIds = [nodeId]
                }
                duplicateSelectedGraphNodes()
            }

            Divider()
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeIncomingLinks(toNodeId: nodeId)
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            Divider()

            Button("Remove Node", role: .destructive) {
                deleteGraphNode(nodeId: nodeId, key: "utility.repeater")
            }
        }
        .onAppear {
            ensureLayoutForModuleGroupNode(nodeId, groupKey: "utility.repeater")
            ensureGraphForActionConfig()

            if tab.graph?.repeaterActionConfigByNodeId[nodeId.uuidString] == nil {
                tab.graph?.repeaterActionConfigByNodeId[nodeId.uuidString] = DashboardGraph.RepeaterActionConfig()
            }

            if tab.graph == nil { tab.graph = DashboardGraph() }
            let portId = "node:\(nodeId.uuidString)"
            tab.graph?.nodeIdByPortId[portId] = nodeId
            let outputCount = max(1, tab.graph?.repeaterActionConfigByNodeId[nodeId.uuidString]?.outputCount ?? 1)
            for index in 0..<outputCount {
                let outputPortId = GraphAutomationTraversal.repeaterOutputPortId(nodeId: nodeId, index: index)
                tab.graph?.nodeIdByPortId[outputPortId] = nodeId
            }
        }
}
@ViewBuilder private var automationEmptyStateOverlay: some View {
    if !(tab.graph?.hasAutomationContent ?? false) && !showAddNodePopover {
        VStack(spacing: 6) {
            Image(systemName: tab.automationMode == .universal ? "square.on.square" : "lock")
                .font(.system(size: 22))
                .foregroundStyle(Color.white.opacity(0.5))
                .allowsHitTesting(false)
            Text(tab.automationMode == .universal
                 ? "This automation runs on every tab."
                 : "\u{201C}\(tab.name)\u{201D} runs the automation of the computer it\u{2019}s synced from.")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.white.opacity(0.85))
                .allowsHitTesting(false)
            Group {
                #if os(macOS)
                Text("Add a trigger to get started: double-click the canvas or use Add Node.")
                #else
                Text("Add a trigger to get started: double-tap the canvas or use Add Node.")
                #endif
            }
            .font(.system(size: 12))
            .foregroundStyle(Color.white.opacity(0.6))
            .multilineTextAlignment(.center)
            .allowsHitTesting(false)
            Button {
                openAddNodeOverlay()
            } label: {
                Label("Add Node", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: graphMinimumHitTarget)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.white)
            .background(Capsule().fill(Color.accentColor.opacity(0.85)))
            .padding(.top, 6)
            .disabled(!isWorkEnabled)
        }
        .padding(20)
    }
}

/// Opens Add Node. With a view point, the node goes there (a double-click, or the end of a
/// wire dropped on empty canvas, which then links to it); without one, mid-view.
private func openAddNodeOverlay(atViewPoint viewPoint: CGPoint? = nil, linkingFrom link: PendingAddNodeLink? = nil) {
    guard isWorkEnabled, !showAddNodePopover else { return }
    pendingAddNodeAnchor = viewPoint.map {
        PendingAddNodeAnchor(graphPoint: graphPoint(fromViewPoint: $0), link: link)
    }
    graphIsFocused = true
    addNodeSearchText = ""
    addNodeSelectedCategory = "All"
    addNodeHighlightedIndex = 0
    showAddNodePopover = true
}

/// Brief note at the bottom of the canvas saying why a link drop was refused.
@ViewBuilder private var linkRejectionToast: some View {
    if let message = linkRejectionMessage {
        HStack(spacing: 8) {
            Image(systemName: "nosign")
                .foregroundStyle(Color.red)
                .accessibilityHidden(true)
            Text("Can\u{2019}t link: \(message)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Capsule().fill(Color.black.opacity(0.85)))
        .overlay(Capsule().stroke(Color.red.opacity(0.6), lineWidth: 1))
        .padding(.bottom, 64)
        .transition(.opacity)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

private func showLinkRejection(_ message: String) {
    withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)) {
        linkRejectionMessage = message
    }
    AccessibilityNotification.Announcement("Can\u{2019}t link: \(message)").post()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
        guard linkRejectionMessage == message else { return }
        withAnimation(reduceMotion ? nil : .spring(duration: 0.3, bounce: 0)) {
            linkRejectionMessage = nil
        }
    }
}

/// Adds the link if the drop target accepts it; otherwise says why it was refused.
/// A wire dropped on empty canvas (`droppedAt`, view space) opens Add Node there, showing
/// the nodes it can link to; the one picked is added at the drop point and linked.
/// Returns whether the link exists afterwards.
@discardableResult
private func commitLinkDrop(fromNodeId: UUID, hit: LinkReceiverHit?, droppedAt dropPoint: CGPoint? = nil) -> Bool {
    guard let hit else {
        if let dropPoint, isWireDropFarEnoughFromOutput(dropPoint) {
            openAddNodeOverlay(atViewPoint: dropPoint, linkingFrom: pendingLinkFromCurrentOutput(of: fromNodeId))
        }
        return false
    }
    if hit.validation.isAllowed {
        if addOrReplaceLink(fromNodeId: fromNodeId, toReceiverNodeId: hit.nodeId) {
            return true
        }
        showLinkRejection("every output of \(graphNodeDisplayName(fromNodeId)) is already linked. Remove a link or add an output first.")
    } else if let reason = hit.validation.failureReason {
        showLinkRejection(reason.message(
            sourceName: graphNodeDisplayName(fromNodeId),
            receiverName: graphNodeDisplayName(hit.nodeId)
        ))
    }
    return false
}

/// A wire let go right next to its own output was a slip, not a request for a new node.
private func isWireDropFarEnoughFromOutput(_ dropViewPoint: CGPoint) -> Bool {
    guard let from = linkingFromPoint else { return false }
    let drop = graphPoint(fromViewPoint: dropViewPoint)
    return hypot(drop.x - from.x, drop.y - from.y) * max(zoom, 0.0001) >= 40
}

/// The output being dragged, read before the drag handler resets it.
private func pendingLinkFromCurrentOutput(of nodeId: UUID) -> PendingAddNodeLink {
    PendingAddNodeLink(
        fromNodeId: nodeId,
        repeaterOutputIndex: currentRepeaterOutputIndex,
        conditionBranch: currentConditionOutputBranch,
        toggleIsOn: currentToggleOutputIsOn,
        sequenceStep: currentSequenceOutputStep,
        smartLightKind: currentSmartLightOutputKind,
        wordTriggerRuleId: currentWordTriggerRuleId,
        buttonConfigId: currentButtonOutputConfigId
    )
}

/// Name for a node in menus and messages ("OSC Send", a console's name, a trigger's name).
// MARK: - Command palette (⌘K)

/// What this view adds to the command palette: Add Node entries (outside Live Mode) and its
/// nodes to jump to.
private func commandPaletteGraphItems(viewSize: CGSize) -> [CommandPaletteItem] {
    var items: [CommandPaletteItem] = []
    if !isLiveMode && isWorkEnabled {
        for group in addableGroups where group.isEnabled {
            items.append(CommandPaletteItem(
                id: "add.node.\(group.id)",
                title: "Add \(group.title)",
                section: .add,
                systemImage: group.systemImage,
                keywords: ["node", "new", "insert", "automation", group.category],
                subtitle: "\(group.category) node"
            ) {
                // Mid-view, not where an earlier Add Node was anchored.
                pendingAddNodeAnchor = nil
                handleAddNodeSelection(group, canvasSize: viewSize)
            })
        }
    }
    var seen = Set<UUID>()
    for nodeId in allVisibleGraphNodeIds where seen.insert(nodeId).inserted {
        // A canvas-backed node's card shows its module group's title ("Timecode"), which
        // `graphNodeDisplayName` gives as the trigger type ("Time") unless the tile is named.
        let displayName = graphNodeDisplayName(nodeId)
        let group = canvasGroup(forNodeId: nodeId)
        let title: String = {
            guard let group, group.isCanvasBacked,
                  canvasTriggerTileName(for: group) == nil else { return displayName }
            return group.title
        }()
        items.append(CommandPaletteItem(
            id: "goto.node.\(nodeId.uuidString)",
            title: title,
            section: .automation,
            systemImage: "point.3.connected.trianglepath.dotted",
            keywords: ["node", "automation", "go to", displayName] + (group.map { [$0.title] } ?? []),
            subtitle: isTriggerNodeId(nodeId) ? "Trigger node" : "Node"
        ) {
            revealGraphNode(nodeId, viewSize: viewSize)
        })
    }
    return items
}

/// Selects a node and centres the view on it at the current zoom.
private func revealGraphNode(_ nodeId: UUID, viewSize: CGSize) {
    graphIsFocused = true
    interaction.setSelectedLinkId(nil)
    selectedGraphNodeIds = [nodeId]
    let position = persistedNodePosition(for: nodeId)
    let safeZoom = max(0.0001, zoom)
    pan = CGSize(
        width: viewSize.width / 2 - position.x * safeZoom,
        height: viewSize.height / 2 - position.y * safeZoom
    )
}

private func graphNodeDisplayName(_ nodeId: UUID) -> String {
    if let device = consoleDevice(forNodeId: nodeId) {
        return device.name.isEmpty ? "Audio Console" : device.name
    }
    if isVistaNodeId(nodeId), let device = vistaDevice(forNodeId: nodeId) {
        return device.name.isEmpty ? "Vista" : device.name
    }
    if isTriggerNodeId(nodeId) {
        return displayNameForTriggerNode(nodeId)
    }
    if let inst = graphOnlyInstance(nodeId) {
        if inst.groupKey.hasPrefix("action.") {
            return DashboardActionDescriptor.title(for: inst.groupKey)
        }
        return groupTitle(for: inst.groupKey)
    }
    if let group = canvasGroup(forNodeId: nodeId) {
        return group.title
    }
    return "Node"
}

var body: some View {
    // Only build the graph while it's showing (or about to be: see `hasMountedGraphContent`).
    if !isWorkEnabled && !hasMountedGraphContent {
        Color.clear
            #if os(macOS)
            .onReceive(NotificationCenter.default.publisher(for: .relayPrewarmAutomationView)) { _ in
                hasMountedGraphContent = true
            }
            #endif
    } else {
        GeometryReader { geo in
            let _ = connectTargetsMemo.reset()
            let groups = computedModuleGroups()
            let canvasPeopleMembers = computedCanvasPeopleMembers(groups: groups)
            let peopleContext = GraphDashboardDataModel.resolvePeopleContext(
                groups: groups,
                canvasPeopleMembers: canvasPeopleMembers,
                cachedSynthesizedPeopleMembersFromPCO: cachedSynthesizedPeopleMembersFromPCO,
                pcoTeamOptionsFromTab: pcoTeamOptionsFromTab
            )

            graphSceneView(
                geoSize: geo.size,
                groups: peopleContext.groups,
                canvasPeopleMembers: peopleContext.canvasPeopleMembers,
                teamOptions: peopleContext.teamOptions
            )
            .focusable(true)
            .focused($graphIsFocused)
            #if os(macOS)
            .focusEffectDisabled(true)
            .onDeleteCommand {
                guard shouldHandleGraphDeleteKey() else { return }
                deleteGraphSelection()
            }
            .background(
                GraphDeleteKeyMonitor(
                    isEnabled: { shouldHandleGraphDeleteKey() },
                    onDelete: deleteGraphSelection,
                    isNavigationEnabled: { shouldHandleGraphNavigationKey() },
                    onSelectAll: selectAllVisibleGraphNodes,
                    onNudge: { dx, dy, shift in
                        let step = Self.graphNudgeStep(shift: shift)
                        nudgeSelectedGraphNodes(dx: dx * step, dy: dy * step)
                    },
                    onClipboard: { command in
                        performGraphClipboardCommand(command, viewSize: geo.size)
                    }
                )
            )
            #else
            // iPad with a hardware keyboard: Delete, ⌘A, ⌘C / ⌘X / ⌘V and arrow-key nudge.
            .onKeyPress(keys: [.delete, .deleteForward]) { _ in
                guard shouldHandleGraphKeyboardCommand(),
                      !selectedGraphNodeIds.isEmpty || interaction.untrackedSelectedLinkId != nil else { return .ignored }
                deleteGraphSelection()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "aA"), phases: .down) { press in
                guard press.modifiers.contains(.command), shouldHandleGraphKeyboardCommand() else { return .ignored }
                selectAllVisibleGraphNodes()
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "cCxXvV"), phases: .down) { press in
                guard press.modifiers.contains(.command), shouldHandleGraphKeyboardCommand() else { return .ignored }
                let command: DashboardClipboardCommand
                switch press.characters.lowercased() {
                case "c": command = .copy
                case "x": command = .cut
                default: command = .paste
                }
                return performGraphClipboardCommand(command, viewSize: geo.size) ? .handled : .ignored
            }
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
                guard shouldHandleGraphKeyboardCommand(), !selectedGraphNodeIds.isEmpty else { return .ignored }
                let step = Self.graphNudgeStep(shift: press.modifiers.contains(.shift))
                switch press.key {
                case .upArrow: nudgeSelectedGraphNodes(dx: 0, dy: -step)
                case .downArrow: nudgeSelectedGraphNodes(dx: 0, dy: step)
                case .leftArrow: nudgeSelectedGraphNodes(dx: -step, dy: 0)
                default: nudgeSelectedGraphNodes(dx: step, dy: 0)
                }
                return .handled
            }
            #endif
            // ⌘K: this view's nodes and Add Node entries, added as the palette opens.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardCommandPaletteCollectGraphItems)) { note in
                (note.object as? CommandPaletteGraphRequest)?.deliver(commandPaletteGraphItems(viewSize: geo.size))
            }
            .onReceive(NotificationCenter.default.publisher(for: .duplicateGraphNodesRequested)) { _ in
                duplicateSelectedGraphNodes()
            }
            // Edit ▸ Select All from the menu bar while the graph is showing.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardGraphSelectAllRequested)) { _ in
                guard isWorkEnabled else { return }
                selectAllVisibleGraphNodes()
            }
            // Edit ▸ Copy / Cut / Paste from the menu bar while the graph is showing.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardGraphClipboardRequested)) { note in
                guard isWorkEnabled, let command = note.object as? DashboardClipboardCommand else { return }
                _ = performGraphClipboardCommand(command, viewSize: geo.size)
            }
            // Edit ▸ Arrange (Align, Distribute, Tidy Up) while the graph is showing.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardGraphArrangeRequested)) { note in
                guard isWorkEnabled, !isLiveMode,
                      let command = note.object as? GraphArrangeCommand else { return }
                applyGraphArrangeCommand(command)
            }
            // View ▸ Zoom In / Zoom Out / Actual Size while the graph is showing.
            .onReceive(NotificationCenter.default.publisher(for: .dashboardGraphZoomRequested)) { note in
                guard isWorkEnabled, !isLiveMode,
                      let command = note.object as? ViewportZoomCommand else { return }
                applyGraphZoomCommand(command, viewSize: geo.size)
            }
        }
        .onAppear {
            _ = installSendAllListenerIfNeeded()
            // A prewarmed (hidden) graph must not take over the runtime from Canvas mode;
            // activation happens in `onChange(of: isWorkEnabled)` when it's shown.
            guard isWorkEnabled else { return }
            // Graph view must explicitly point the always-on runtime at the live bound tab.
            activateGraphRuntime()
            #if os(macOS)
            dismissGraphTextInput()
            #endif
        }
        .onDisappear {
            finalizePendingGraphEditUndo()
            dropRunningActionStatuses()
            interaction.setSelectedLinkId(nil)
            interaction.setHoveredLinkId(nil)
            addNodeSearchIsFocused = false
            graphIsFocused = false
            #if os(macOS)
            NSApp.keyWindow?.makeFirstResponder(nil)
            #endif
            selectedGraphNodeIds.removeAll()
            linkingFromNodeId = nil
            linkingFromPoint = nil
            linkingCurrentPoint = nil
            clearLinkHoverState()
        }
        .onChange(of: tab.id, initial: false) { _, _ in
            interaction.setSelectedLinkId(nil)
            activateGraphRuntime()
            #if os(macOS)
            dismissGraphTextInput()
            #endif
        }
        .animation(.none, value: liveModeFromStorage)
        .onChange(of: isWorkEnabled, initial: false) { _, enabled in
            dropRunningActionStatuses()
            guard enabled else {
                // Unmount once hidden; `onDisappear` does the interaction cleanup.
                hasMountedGraphContent = false
                return
            }
            // Never disable automations from the Graph view; only re-enable when graph becomes active.
            activateGraphRuntime()
            #if os(macOS)
            dismissGraphTextInput()
            #endif
        }
        .onChange(of: tab.graph?.links, initial: false) { _, links in
            refreshSendAllListenerForGraphChange()
            if let selected = interaction.untrackedSelectedLinkId,
               !(links ?? []).contains(where: { $0.id == selected }) {
                interaction.setSelectedLinkId(nil)
            }
        }
        .onChange(of: linkingFromNodeId, initial: false) { _, fromNodeId in
            linkDragIncompatibleNodeIds = fromNodeId.map { incompatibleReceiverNodeIds(for: $0) } ?? []
        }
        .onChange(of: tab.graph?.nodeIdByPortId.count ?? 0, initial: false) { _, _ in
            refreshSendAllListenerForGraphChange()
        }
        .onChange(of: tab.graph, initial: false) { _, _ in
            onGraphChanged?()
            scheduleOverviewPublish()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prodlinkGraphSendAllToConsoles)) { note in
            let installedNow = installSendAllListenerIfNeeded()
            if installedNow {
                NotificationCenter.default.post(
                    name: .prodlinkGraphSendAllToConsoles,
                    object: note.object,
                    userInfo: note.userInfo
                )
            }

        }
        .onReceive(NotificationCenter.default.publisher(for: .prodLinkToggleGraphNodeVisibilityRequested)) { _ in
            toggleHiddenForSelectedGraphNodes()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prodLinkDeleteGraphSelectionRequested)) { _ in
            deleteSelectedGraphNodes()
        }
        // Edit ▸ Delete, and on iPad the Delete key when the menu's shortcut takes it before
        // the graph's key handler: the same action as the graph's own Delete key.
        .onReceive(NotificationCenter.default.publisher(for: .dashboardDeleteGraphSelectionRequested)) { _ in
            guard isWorkEnabled, !showAddNodePopover else { return }
            deleteGraphSelection()
        }
        .onReceive(NotificationCenter.default.publisher(for: .prodLinkUnhideAllGraphNodesRequested)) { _ in
            unhideAllGraphNodes()
        }
        .onDisappear {
            NotificationCenter.default.post(name: .prodLinkGraphSelectionCountChanged, object: 0)
        }
        .onChange(of: hiddenGraphNodeIds, initial: true) { _, _ in
            updateHiddenNodesFlag()
        }
        .onAppear {
            if !didShowMigrationNotice {
                let assignmentsJSON = UserDefaults.standard.string(forKey: "osc.directSend.assignments") ?? "{}"
                let snapshotsJSON = UserDefaults.standard.string(forKey: "osc.directSend.snapshots") ?? "{}"
                let hasOldData = (assignmentsJSON != "{}" && !assignmentsJSON.isEmpty)
                    || (snapshotsJSON != "{}" && !snapshotsJSON.isEmpty)
                if hasOldData {
                    showTriggerSendMigrationAlert = true
                } else {
                    didShowMigrationNotice = true
                }
            }
        }
        .alert("Trigger-to-Console Settings Moved", isPresented: $showTriggerSendMigrationAlert) {
            Button("OK") {
                didShowMigrationNotice = true
            }
        } message: {
            Text("Your trigger-to-console send settings have moved to the console node. Please reconfigure your trigger bindings on each console node in the Automation view.")
        }
        .graphLiveConfirmationDialog($pendingLiveConfirmation)
        #if os(iOS)
        // The graph is drawn for its dark canvas (white-tinted node fills on black), so it
        // sets its own appearance: on a light-mode iPad node text was black on dark nodes.
        // `.preferredColorScheme` isn't enough (see DashboardInspectorPanelView).
        .environment(\.colorScheme, .dark)
        #endif
    }
}


/// The Add Node list as the current state draws it: the nodes added most recently (until you
/// search or pick a category), then every node that matches.
private func addNodeListRows() -> (recents: [AddableGroup], candidates: [AddableGroup]) {
    let query = addNodeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    // After a wire is dropped on empty canvas, offer only nodes that wire can link to.
    let linkableRoles: Set<GraphLinkNodeRole>? = pendingAddNodeAnchor?.link.map {
        GraphLinkPolicy.allowedReceiverRoles(for: linkNodeRole(for: $0.fromNodeId), features: graphLinkFeatureFlags)
    }

    var candidates = addableGroups.filter { $0.isEnabled }
    if let linkableRoles {
        candidates = candidates.filter { linkableRoles.contains(linkNodeRole(forAddableGroupKey: $0.id)) }
    }
    if addNodeSelectedCategory != "All" {
        candidates = candidates.filter { $0.category == addNodeSelectedCategory }
    }
    if !query.isEmpty {
        candidates = candidates.filter { g in
            g.title.lowercased().contains(query) ||
            g.id.lowercased().contains(query) ||
            g.category.lowercased().contains(query)
        }
    }
    if addNodeSelectedCategory == "All" {
        candidates = candidates.sorted { lhs, rhs in
            lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
        }
    }

    let recents: [AddableGroup] = (query.isEmpty && addNodeSelectedCategory == "All")
        ? Array(recentAddNodeKeys.compactMap { key in candidates.first { $0.id == key } }.prefix(4))
        : []
    return (recents, candidates)
}

/// What the arrow keys move through, top to bottom: recents, then the list.
private func addNodeKeyboardRows() -> [AddableGroup] {
    let rows = addNodeListRows()
    return rows.recents + rows.candidates
}

private func addHighlightedNode(canvasSize: CGSize) {
    let rows = addNodeKeyboardRows()
    guard !rows.isEmpty else { return }
    handleAddNodeSelection(rows[min(addNodeHighlightedIndex, rows.count - 1)], canvasSize: canvasSize)
}

private func moveAddNodeHighlight(by step: Int) -> KeyPress.Result {
    let rows = addNodeKeyboardRows()
    guard !rows.isEmpty else { return .ignored }
    let current = min(addNodeHighlightedIndex, rows.count - 1)
    addNodeHighlightedIndex = min(max(current + step, 0), rows.count - 1)
    return .handled
}

@ViewBuilder
private func addNodePopover(in canvasSize: CGSize, currentGroups: [ModuleGroup]) -> some View {
    let query = addNodeSearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    let categories: [String] = {
        let cats = Array(Set(addableGroups.map { $0.category })).sorted()
        return ["All"] + cats
    }()

    let linkSource = pendingAddNodeAnchor?.link
    let listRows = addNodeListRows()
    let candidates = listRows.candidates
    let recents = listRows.recents
    let highlightedIndex = min(addNodeHighlightedIndex, max(0, recents.count + candidates.count - 1))

    ZStack {
        // Dimmed backdrop (tap to dismiss)
        Button {
            showAddNodePopover = false
        } label: {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss add node popover")

        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                Image(systemName: "square.grid.2x2")
                    .imageScale(.medium)
                    .opacity(0.85)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Node")
                        .font(.headline)
                    if let linkSource {
                        Text("Links from \(graphNodeDisplayName(linkSource.fromNodeId))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                Button { showAddNodePopover = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .imageScale(.medium)
                        .opacity(0.75)
                        .frame(minWidth: graphMinimumHitTarget, minHeight: graphMinimumHitTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close")
                .help("Close (Esc)")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // Search (module-browser style)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)

                TextField("Search nodes", text: $addNodeSearchText)
                    .textFieldStyle(.plain)
                    .focused($addNodeSearchIsFocused)
                    // Return adds the highlighted row (the top one until you press an arrow key).
                    // These read the rows and highlight when the key arrives, not when the
                    // closure was made: a submit action can be an earlier body's, which still
                    // held the top row after the arrow keys had moved on. Only onSubmit takes
                    // Return: an onKeyPress(.return) as well ran the add twice, which undid it.
                    .onSubmit { addHighlightedNode(canvasSize: canvasSize) }
                    .onKeyPress(.downArrow) { moveAddNodeHighlight(by: 1) }
                    .onKeyPress(.upArrow) { moveAddNodeHighlight(by: -1) }
                    .onKeyPress(.escape) {
                        showAddNodePopover = false
                        return .handled
                    }

                if !addNodeSearchText.isEmpty {
                    Button { addNodeSearchText = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear Search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                    .fill(Color.white.opacity(GraphNodeStyleTokens.cardFillOpacity))
            )
            .padding(.horizontal, 16)
            .padding(.bottom, 12)

            Divider().opacity(0.25)

            // Two-column layout
            HStack(spacing: 0) {
                // Left sidebar
                addNodeSidebar(categories: categories)

                Divider().opacity(0.20)

                // Right list
                addNodeCandidatesList(
                    candidates: candidates,
                    recents: recents,
                    highlightedIndex: highlightedIndex,
                    query: query,
                    canvasSize: canvasSize
                )
            }
            .frame(height: 420)
        }
        .frame(width: 660)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(.ultraThinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(radius: 28)
        .overlay {
            if let help = addNodeHelpMessage {
                ZStack {
                    Color.black.opacity(0.55)
                        .ignoresSafeArea()
                        .overlay {
                            Button {
                                addNodeHelpMessage = nil
                            } label: {
                                Color.clear
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss help message")
                        }

                    VStack(spacing: 12) {
                        HStack(spacing: 8) {
                            Image(systemName: "info.circle.fill")
                                .imageScale(.medium)
                                .foregroundStyle(.secondary)
                            Text(help.title)
                                .font(.subheadline)
                            Spacer(minLength: 0)
                            Button {
                                addNodeHelpMessage = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .imageScale(.medium)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss")
                        }

                        Text(help.message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.ultraThinMaterial)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .shadow(radius: 22)
                    .frame(maxWidth: 420)
                    .padding(24)
                }
            }
        }
    }
    .sheet(
        isPresented: Binding(
            get: { destinationPickerState != nil },
            set: { if !$0 { destinationPickerState = nil } }
        )
    ) {
        if let state = destinationPickerState {
            VStack(spacing: 12) {
                HStack {
                    Text("Select Destination")
                        .font(.headline)
                    Spacer(minLength: 0)
                    Button("Cancel") {
                        destinationPickerState = nil
                    }
                    .keyboardShortcut(.cancelAction)
                }

                Text(state.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                Divider()

                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(state.options) { option in
                            Button {
                                handleDestinationSelection(groupKey: state.groupKey, deviceId: option.id, canvasSize: canvasSize)
                            } label: {
                                HStack {
                                    Text(option.title)
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 8)
                                .padding(.horizontal, 10)
                                .background(
                                    RoundedRectangle(cornerRadius: GraphNodeStyleTokens.secondaryCornerRadius, style: .continuous)
                                        .fill(Color.white.opacity(GraphNodeStyleTokens.cardFillOpacity))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 320)
            }
            .padding(16)
            .frame(width: 360)
        }
    }
    .onChange(of: addNodeSearchText) { _, _ in addNodeHighlightedIndex = 0 }
    .onChange(of: addNodeSelectedCategory) { _, _ in addNodeHighlightedIndex = 0 }
    .onAppear {
        if !categories.contains(addNodeSelectedCategory) {
            addNodeSelectedCategory = "All"
        }
        DispatchQueue.main.async {
            addNodeSearchIsFocused = true
        }
        addNodeHelpMessage = nil
    }
//        .onTapGesture {
//            addNodeSearchIsFocused = false
//            showAddNodePopover = false
//        }
}

// MARK: - Module group node view builders (type-checker friendly)

@ViewBuilder
private func canvasBackedModuleGroupNodeView(
    nodeId: UUID,
    group: ModuleGroup,
    peopleTeamOptions: [String]
) -> some View {
    // Canvas-backed nodes (Time, dB Threshold, Word Trigger, Planning Center, People, ...)
    // also collapse to a summary card when zoomed out or in performance mode.
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)
    let base = Group {
        if showDetailed {
            ModuleGroupNodeView(
                nodeId: nodeId,
                group: group,
                tab: tab,
                consoleDevices: availableAudioConsoleDevices,
                shureDevices: availableShureDevices,
                sennheiserDevices: availableSennheiserDevices,
                peopleTeamOptions: (group.key == "moduleGroup.person" ? peopleTeamOptions : []),
                selectedPeopleTeams: (group.key == "moduleGroup.person"
                                      ? peopleTeamSelectionBinding(forNodeId: nodeId)
                                      : Binding.constant(Set<String>())),
                customPeople: Binding.constant([]),
                isSelected: selectedGraphNodeIds.contains(nodeId),
                peopleSourceMode: Binding.constant("pco"),
                graph: $tab.graph,
                performGraphEdit: performGraphEdit
            )
        } else {
            graphNodeSummaryCard(
                title: group.title,
                subtitle: graphNodeSummarySubtitle(for: group.key),
                systemImage: graphNodeSummaryIcon(for: group.key),
                accent: GraphNodeCategory(nodeKey: group.key).accentColor,
                width: senderNodeWidth,
                detail: graphNodeSummaryDetailText(nodeId: nodeId, key: group.key, syntheticGroup: group),
                fullHeight: measuredNodeSizes[nodeId]?.height
            )
        }
    }

    base
        .frame(width: 420)
        .background {
            // Only measure the full form; card sizes must not overwrite it, or switching
            // back to the full form would trigger collision resolution and move nodes.
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(linkingFromNodeId == nodeId ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(selectedGraphNodeIds.contains(nodeId) ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 2)
        )
        .overlay(alignment: .trailing) {
            let isWordOrTranscriptionTrigger = group.key.contains("wordTrigger") || group.key.contains("transcription")
            let rules = isWordOrTranscriptionTrigger ? (tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString]?.rules ?? []) : []

            if isWordOrTranscriptionTrigger && !rules.isEmpty {
                // Per-rule output nubs — one per word trigger rule
                VStack(spacing: 14) {
                    ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                        Group {
                            ZStack(alignment: .trailing) {
                                Rectangle()
                                    .fill(Color.clear)
                                    .frame(width: 26, height: 20)
                                    .contentShape(GraphPortHitShape())
                                    .graphPortHoverFeedback()
                                    .highPriorityGesture(
                                        DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
                                            .onChanged { handleWordTriggerOutputDragChanged(nodeId: nodeId, ruleId: rule.id, ruleIndex: index, total: max(1, rules.count), value: $0) }
                                            .onEnded   { handleWordTriggerOutputDragEnded(nodeId: nodeId, ruleId: rule.id, value: $0) }
                                    )
                                Circle()
                                    .fill(linkingFromNodeId == nodeId && currentWordTriggerRuleId == rule.id
                                          ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                                    .frame(width: 10, height: 10)
                                    .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                                    .offset(x: 5)
                                    .allowsHitTesting(false)
                            }
                            .graphOutputPortLabel(rule.phrase.isEmpty ? "Rule \(index + 1)" : rule.phrase)
                        }
                    }
                }
            } else {
                // Default single output nub (Q‑Sys style)
                ZStack(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 26, height: 26)
                        .contentShape(GraphPortHitShape(maxHeight: 44))
                        .graphPortHoverFeedback()
                        .highPriorityGesture(linkDragGestureFromSenderNub(nodeId: nodeId))
                        .accessibilityLabel("Link output")
                    Circle()
                        .fill(linkingFromNodeId == nodeId ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                        .offset(x: 5)
                        .allowsHitTesting(false)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if let tabName = boardTabName(for: group) {
                GraphNodeTabBadge(tabName: tabName)
            }
        }
        .contentShape(Rectangle())
        .modifier(nodePositioner(nodeId))
        .simultaneousGesture(
            TapGesture().onEnded { handleNodeTapSelect(nodeId) }
        )
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            // Canvas-backed group nodes are not removable.
        }
        .onAppear {
            ensureLayoutForModuleGroupNode(nodeId, groupKey: group.key)

            if tab.graph == nil { tab.graph = DashboardGraph() }
            let portId = "node:\(nodeId.uuidString)"
            tab.graph?.nodeIdByPortId[portId] = nodeId

            // Register per-rule ports for word/transcription trigger nodes.
            if group.key.contains("wordTrigger") || group.key.contains("transcription") {
                sweepOrphanedWordTriggerConfigs(canonicalNodeId: nodeId)
                let rules = tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString]?.rules ?? []
                for rule in rules {
                    tab.graph?.nodeIdByPortId[GraphAutomationTraversal.wordTriggerRulePortId(nodeId: nodeId, ruleId: rule.id)] = nodeId
                }
            }
        }
        .onChange(of: tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString]?.rules.count) { _, _ in
            guard group.key.contains("wordTrigger") || group.key.contains("transcription") else { return }
            let rules = tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString]?.rules ?? []
            for rule in rules {
                tab.graph?.nodeIdByPortId[GraphAutomationTraversal.wordTriggerRulePortId(nodeId: nodeId, ruleId: rule.id)] = nodeId
            }
        }
}

/// Output nubs for graph-only nodes: per-state (toggle), per-step (sequence), per-rule
/// (word trigger) or per-button outputs, else a single nub. Kept separate from
/// `graphOnlyModuleGroupNodeView` so that modifier chain stays small enough for older
/// compilers to type-check (Xcode 26.6 timed out on it).
@ViewBuilder
private func graphOnlyModuleGroupOutputNubs(nodeId: UUID, key: String) -> some View {
    if isToggleNodeId(nodeId) {
        // Two output nubs: top = On, bottom = Off
        VStack(spacing: 14) {
            ForEach([true, false], id: \.self) { isOn in
                ZStack(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 26, height: 20)
                        .contentShape(GraphPortHitShape())
                        .graphPortHoverFeedback()
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
                                .onChanged { handleToggleOutputDragChanged(nodeId: nodeId, isOn: isOn, value: $0) }
                                .onEnded   { handleToggleOutputDragEnded(nodeId: nodeId, isOn: isOn, value: $0) }
                        )
                    Circle()
                        .fill(linkingFromNodeId == nodeId && currentToggleOutputIsOn == isOn
                              ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                        .offset(x: 5)
                        .allowsHitTesting(false)
                }
            }
        }
    } else if isSequenceNodeId(nodeId) {
        // N output nubs (top → bottom = step 1 → step N)
        let total = sequenceOutputLimit(for: nodeId)
        VStack(spacing: 14) {
            ForEach(0..<total, id: \.self) { step in
                ZStack(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 26, height: 20)
                        .contentShape(GraphPortHitShape())
                        .graphPortHoverFeedback()
                        .highPriorityGesture(
                            DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
                                .onChanged { handleSequenceOutputDragChanged(nodeId: nodeId, step: step, total: total, value: $0) }
                                .onEnded   { handleSequenceOutputDragEnded(nodeId: nodeId, step: step, total: total, value: $0) }
                        )
                    Circle()
                        .fill(linkingFromNodeId == nodeId && currentSequenceOutputStep == step
                              ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                        .frame(width: 10, height: 10)
                        .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                        .offset(x: 5)
                        .allowsHitTesting(false)
                }
            }
        }
    } else if isWordTriggerNodeId(nodeId) {
        // Standalone word trigger nodes share the transcription node's config.
        let canonicalId = isStandaloneWordTriggerNodeId(nodeId)
            ? wordTriggerConfigNodeId
            : nodeId
        let rules = tab.graph?.wordTriggerConfigByNodeId[canonicalId.uuidString]?.rules ?? []
        let total = max(1, rules.count)
        VStack(spacing: 14) {
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                Group {
                    ZStack(alignment: .trailing) {
                        Rectangle()
                            .fill(Color.clear)
                            .frame(width: 26, height: 20)
                            .contentShape(GraphPortHitShape())
                            .graphPortHoverFeedback()
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
                                    .onChanged { handleWordTriggerOutputDragChanged(nodeId: canonicalId, ruleId: rule.id, ruleIndex: index, total: total, value: $0) }
                                    .onEnded   { handleWordTriggerOutputDragEnded(nodeId: canonicalId, ruleId: rule.id, value: $0) }
                            )
                        Circle()
                            .fill(linkingFromNodeId == nodeId && currentWordTriggerRuleId == rule.id
                                  ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                            .offset(x: 5)
                            .allowsHitTesting(false)
                    }
                    .graphOutputPortLabel(rule.phrase.isEmpty ? "Rule \(index + 1)" : rule.phrase)
                }
            }
        }
    } else if isMultiButtonNodeId(nodeId) {
        let buttons = buttonsForButtonNode(nodeId)
        VStack(spacing: 14) {
            ForEach(Array(buttons.enumerated()), id: \.element.id) { index, button in
                Group {
                    // Label: title → icon symbol name → "Button N"
                    let title = button.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    let iconLabel: String = {
                        switch button.icon.source {
                        case .preset: return button.icon.preset.title
                        case .symbol, .customSymbol:
                            let s = button.icon.systemName.trimmingCharacters(in: .whitespacesAndNewlines)
                            return s.isEmpty ? "Button \(index + 1)" : s
                        case .none: return "Button \(index + 1)"
                        }
                    }()
                    ZStack(alignment: .trailing) {
                        Rectangle()
                            .fill(Color.clear)
                            .frame(width: 26, height: 20)
                            .contentShape(GraphPortHitShape())
                            .graphPortHoverFeedback()
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
                                    .onChanged { handleButtonOutputDragChanged(nodeId: nodeId, buttonIndex: index, buttons: buttons, value: $0) }
                                    .onEnded { handleButtonOutputDragEnded(nodeId: nodeId, buttonIndex: index, buttons: buttons, value: $0) }
                            )
                        Circle()
                            .fill(linkingFromNodeId == nodeId && currentButtonOutputConfigId == button.id
                                  ? Color.accentColor.opacity(0.95) : Color.white.opacity(0.70))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                            .offset(x: 5)
                            .allowsHitTesting(false)
                    }
                    .graphOutputPortLabel(title.isEmpty ? iconLabel : title)
                }
            }
        }
    } else {
    ZStack(alignment: .trailing) {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 26, height: 26)
            .contentShape(GraphPortHitShape(maxHeight: 44))
            .graphPortHoverFeedback()
            .highPriorityGesture(linkDragGestureFromSenderNub(nodeId: nodeId))
            .accessibilityLabel("Link output")

        Circle()
            .fill(
                linkingFromNodeId == nodeId
                ? Color.accentColor.opacity(0.95)
                : (isGraphVariablesFeatureEnabled && key == "utility.variable" ? Color.purple.opacity(0.80) : Color.white.opacity(0.70))
            )
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
            .offset(x: 5)
            .allowsHitTesting(false)
    }
    } // end else (single nub)
}

@ViewBuilder
private func graphOnlyModuleGroupNodeView(
    nodeId: UUID,
    key: String,
    syntheticGroup: ModuleGroup,
    peopleTeamOptions: [String]
) -> some View {
    if key == "destination.vista" {
        EmptyView()
    } else {
    let canReceiveLinks = GraphLinkPolicy.canReceiveLinks(
        nodeRole: linkNodeRole(for: nodeId),
        features: graphLinkFeatureFlags
    )
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)
    let isHoverInvalidReceiver = (hoverInvalidReceiverNodeId == nodeId)
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)
    let detailText = graphNodeSummaryDetailText(nodeId: nodeId, key: key, syntheticGroup: syntheticGroup)
    moduleGroupNodeBaseView(
        nodeId: nodeId,
        key: key,
        syntheticGroup: syntheticGroup,
        peopleTeamOptions: peopleTeamOptions,
        showDetailed: showDetailed,
        detailText: detailText
    )
        .frame(width: 420)
        .background {
            if showDetailed {
                nodeSizeReporter(nodeId)
            }
        }
        .overlay(invalidLinkHoverOverlay(for: nodeId))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(linkingFromNodeId == nodeId ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(selectedGraphNodeIds.contains(nodeId) ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(canReceiveLinks && isHoverReceiver ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
        )
        .overlay(alignment: .leading) {
            if canReceiveLinks {
                Circle()
                    .fill(
                        isHoverInvalidReceiver
                        ? Color.red.opacity(0.90)
                        : (isHoverReceiver ? Color.accentColor.opacity(0.95) : Color.purple.opacity(0.80))
                    )
                    .frame(width: 10, height: 10)
                    .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
                    .offset(x: -5)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .trailing) {
            graphOnlyModuleGroupOutputNubs(nodeId: nodeId, key: key)
        }
        .overlay(alignment: .topLeading) {
            if key == DashboardGraph.buttonTriggerGroupKey, let tabName = boardTabName(forButtonModuleId: nodeId) {
                GraphNodeTabBadge(tabName: tabName)
            }
        }
        .contentShape(Rectangle())
        .modifier(nodePositioner(nodeId))
        .simultaneousGesture(
            TapGesture().onEnded { handleNodeTapSelect(nodeId) }
        )
        .gesture(nodeDragGesture(tileId: nodeId))
        .modifier(nodeConnectAccessibility(nodeId))
        .contextMenu {
            let isButtonTrigger = key == DashboardGraph.buttonTriggerGroupKey

            graphNodeClipboardMenuItems(nodeId: nodeId)
            Button("Duplicate Node") {
                if !selectedGraphNodeIds.contains(nodeId) {
                    selectedGraphNodeIds = [nodeId]
                }
                duplicateSelectedGraphNodes()
            }
            .disabled(isButtonTrigger)

            Divider()
            graphNodeArrangeMenu(nodeId: nodeId)
            Divider()
            graphNodeLinkMenuItems(nodeId: nodeId)
            Button("Clear Links") {
                removeIncomingLinks(toNodeId: nodeId)
                removeOutgoingLinks(fromNodeId: nodeId)
            }
            .disabled(tab.graph?.links.isEmpty ?? true)

            if !isButtonTrigger {
                Divider()
                Button("Remove Node", role: .destructive) {
                    deleteGraphNode(nodeId: nodeId, key: key)
                }
            }
        }
        .onAppear {
            recordGraphNodeMount(kind: key, detailed: showDetailed)
            registerGraphOnlyModuleGroupNodeAppearance(nodeId: nodeId, key: key)
        }
        .onChange(of: tab.graph?.wordTriggerConfigByNodeId[wordTriggerConfigNodeId.uuidString]?.rules.count) { _, _ in
            guard key == "moduleGroup.wordTrigger" else { return }
            registerGraphOnlyModuleGroupNodeAppearance(nodeId: nodeId, key: key)
        }
    }
}

@ViewBuilder
private func moduleGroupNodeBaseView(
    nodeId: UUID,
    key: String,
    syntheticGroup: ModuleGroup,
    peopleTeamOptions: [String],
    showDetailed: Bool,
    detailText: String
) -> some View {
    if showDetailed {
        if isTriggerGroupKey(key) {
            let sharedWordTriggerKey: String? = (key == "moduleGroup.wordTrigger")
                ? wordTriggerConfigNodeId.uuidString
                : nil
            TriggerGraphNodeView(
                nodeId: nodeId,
                group: syntheticGroup,
                graph: $tab.graph,
                isSelected: selectedGraphNodeIds.contains(nodeId),
                performGraphEdit: performGraphEdit,
                pcoRundownSnapshotTitles: tab.pcoRundownSnapshotTitles,
                wordTriggerSharedConfigKey: sharedWordTriggerKey,
                wordTriggerListenerWarning: key == "moduleGroup.wordTrigger" ? standaloneWordTriggerWarning : nil
            )
        } else {
            ModuleGroupNodeView(
                nodeId: nodeId,
                group: syntheticGroup,
                tab: tab,
                consoleDevices: availableAudioConsoleDevices,
                shureDevices: availableShureDevices,
                sennheiserDevices: availableSennheiserDevices,
                peopleTeamOptions: (key == "moduleGroup.person" ? peopleTeamOptions : []),
                selectedPeopleTeams: (key == "moduleGroup.person"
                                      ? peopleTeamSelectionBinding(forNodeId: nodeId)
                                      : Binding.constant(Set<String>())),
                customPeople: (key == "moduleGroup.person" ? customPeopleEntriesBinding(forNodeId: nodeId) : Binding.constant([])),
                isSelected: selectedGraphNodeIds.contains(nodeId),
                peopleSourceMode: (key == "moduleGroup.person"
                                  ? peopleSourceModeBinding(forNodeId: nodeId)
                                  : Binding.constant("pco")),
                graph: $tab.graph,
                performGraphEdit: performGraphEdit
            )
        }
    } else {
        graphNodeSummaryCard(
            title: syntheticGroup.title,
            subtitle: graphNodeSummarySubtitle(for: key),
            systemImage: graphNodeSummaryIcon(for: key),
            accent: GraphNodeCategory(nodeKey: key).accentColor,
            width: senderNodeWidth,
            detail: detailText,
            fullHeight: measuredNodeSizes[nodeId]?.height
        )
    }
}

@ViewBuilder
private func moduleGroupNodesLayer(in size: CGSize, groups: [ModuleGroup], peopleTeamOptions: [String]) -> some View {
    let prepStart = CFAbsoluteTimeGetCurrent()
    let instances: [DashboardGraph.ModuleGroupNodeInstance] = tab.graph?.moduleGroupNodeInstances ?? []  
    let hidden = hiddenGraphNodeIds

    // Canvas-backed nodes should always appear when their backing tiles/modules exist.
    // Defensive: if caches are mid-refresh and `groups` is missing People even though person tiles exist,
    // build it once and include it so the node doesn't disappear.
    let canvasGroups: [ModuleGroup] = {
        // Normal path
        if groups.contains(where: { $0.key ==   "moduleGroup.person" }) {
            return groups.filter { $0.isCanvasBacked }
        }

        // If the snapshot has any Person modules/tiles, ensure the People group exists.
        let hasPersonTiles = snapshotHasPersonTiles(tilesSnapshot)

        guard hasPersonTiles,
              let fallback = computedModuleGroups().first(where: { $0.key == "moduleGroup.person" })
        else {
            return groups.filter { $0.isCanvasBacked }
        }

        return (groups + [fallback]).filter { $0.isCanvasBacked }
    }() + cachedOtherTabModuleGroups

    let visibleCanvasGroups = canvasGroups.filter { !hidden.contains(boardNodeId(for: $0)) }
    let visibleInstances = instances.filter { !hidden.contains($0.id) }
    // Built once per layer rather than searched once per node.
    let groupByKey = Dictionary(groups.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
    let addableTitles = Dictionary(addableGroups.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    let detailedCanvasCount = visibleCanvasGroups.reduce(into: 0) { count, group in
        if shouldRenderDetailedGraphNode(boardNodeId(for: group)) { count += 1 }
    }
    let detailedInstanceCount = visibleInstances.reduce(into: 0) { count, inst in
        if shouldRenderDetailedGraphNode(inst.id) { count += 1 }
    }
    let _ = {
        recordGraphLayerPreparation(
            key: "ui.graph.moduleGroups.prepare",
            duration: CFAbsoluteTimeGetCurrent() - prepStart,
            details: "canvas=\(visibleCanvasGroups.count) instances=\(visibleInstances.count) detailed=\(detailedCanvasCount + detailedInstanceCount) summary=\((visibleCanvasGroups.count + visibleInstances.count) - (detailedCanvasCount + detailedInstanceCount))"
        )
        return 0
    }()
    ForEach(visibleCanvasGroups) { group in
        let nodeId = boardNodeId(for: group)
        canvasBackedModuleGroupNodeView(nodeId: nodeId, group: group, peopleTeamOptions: peopleTeamOptions)
    }

    ForEach(visibleInstances, id: \.id) { inst in
        let nodeId = inst.id
        let key = inst.groupKey

        Group {
            // Action nodes are graph-only and have their own UI.
            if key == "destination.console" {
                EmptyView()
            } else if key == "destination.vista" {
                EmptyView()
            } else if key.hasPrefix("action.") {
                actionGraphOnlyNodeView(nodeId: nodeId, key: key)
            } else if key == "utility.condition", isGraphConditionalsFeatureEnabled {
                conditionGraphOnlyNodeView(nodeId: nodeId)
            } else if key == "utility.condition" {
                EmptyView()
            } else if key == "utility.repeater" {
                repeaterGraphOnlyNodeView(nodeId: nodeId)
            } else if key == "utility.delay" {
                delayGraphOnlyNodeView(nodeId: nodeId)
            } else {
                let baseGroup = groupByKey[key]

                let members: [ModuleMember] = {
                    if key == "moduleGroup.person" {
                        let mode = tab.graph?.peopleSourceByNodeId[nodeId.uuidString] ?? "pco"

                        func customMembers() -> [ModuleMember] {
                            let custom = tab.graph?.customPeopleByNodeId[nodeId.uuidString] ?? []
                            return custom.compactMap { entry in
                                let pos = entry.position.trimmingCharacters(in: .whitespacesAndNewlines)
                                let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !pos.isEmpty, !name.isEmpty else { return nil }
                                return ModuleMember(
                                    tileId: tab.id,
                                    moduleId: stableUUID(for: "customPerson|\(nodeId.uuidString)|\(entry.id.uuidString)"),
                                    title: "\(pos) — \(name)",
                                    teamName: entry.teamName
                                )
                            }
                        }

                        if mode == "custom" {
                            // Custom-only: no PCO
                            let custom = customMembers()
                            var seen = Set<String>()
                            return custom.filter { seen.insert($0.title).inserted }
                        } else {
                            // PCO mode: PCO list + custom additions (filtered by selected teams)
                            let nodeFilter = Set(tab.graph?.peopleTeamFiltersByNodeId[nodeId.uuidString] ?? [])
                            let effectiveTeams: Set<String> = nodeFilter.isEmpty ? tabTeamFilter : nodeFilter
                            func applyTeamFilter(_ members: [ModuleMember]) -> [ModuleMember] {
                                guard !effectiveTeams.isEmpty else { return members }
                                return members.filter { member in
                                    guard let team = member.teamName?.trimmingCharacters(in: .whitespacesAndNewlines),
                                          !team.isEmpty else {
                                        return false
                                    }
                                    return effectiveTeams.contains(team)
                                }
                            }

                            var combined = cachedSynthesizedPeopleMembersFromPCO
                            combined.append(contentsOf: customMembers())
                            combined = applyTeamFilter(combined)

                            var seen = Set<String>()
                            return combined.filter { seen.insert($0.title).inserted }
                        }
                    }

                    // Other instance nodes: mirror canvas-backed members (if any)
                    if key.hasPrefix("source."), let graph = tab.graph {
                        return sourceMembers(nodeId: nodeId, groupKey: key, graph: graph)
                    }
                    return baseGroup?.members ?? []
                }()

                let resolvedTitle: String = {
                    if key == DashboardGraph.buttonTriggerGroupKey {
                        return resolveCanvasButtonTitle(forButtonModuleId: nodeId)
                    }
                    return baseGroup?.title ?? groupTitle(for: key, addableTitles: addableTitles)
                }()

                let synthetic = ModuleGroup(
                    key: key,
                    title: resolvedTitle,
                    members: members,
                    isCanvasBacked: key == DashboardGraph.buttonTriggerGroupKey
                )

                graphOnlyModuleGroupNodeView(
                    nodeId: nodeId,
                    key: key,
                    syntheticGroup: synthetic,
                    peopleTeamOptions: peopleTeamOptions
                )
            }
        }
    }
}

// MARK: - Console node view builders (type-checker friendly)

private func handleConsoleAssign(deviceId: UUID, personLabel: String, channel: Int?) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        if let channel {
            cfg.consoleChannelAssignments[personLabel] = channel
        } else {
            cfg.consoleChannelAssignments.removeValue(forKey: personLabel)
        }
    }
}

private func normalizedConsolePositionKey(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\u{00A0}", with: " ")
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        .lowercased()
}

private func autoAssignedConsoleChannels(
    startingWith existingAssignments: [String: Int],
    config: ExternalDeviceConfig,
    members: [ModuleMember]
) -> [String: Int] {
    var assignments = existingAssignments

    // Channel options come from imported DiGiCo RTF when available.
    let options: [Int] = {
        if !config.digicoInputChannels.isEmpty { return config.digicoInputChannels.map(\.channel) }
        return Array(1...128)
    }()

    let normalizedDefaults: [String: Int] = Dictionary(
        uniqueKeysWithValues: config.consolePositionChannelDefaults.compactMap { key, channel in
            let normalized = normalizedConsolePositionKey(key)
            guard !normalized.isEmpty else { return nil }
            return (normalized, channel)
        }
    )

    // 1) Apply fixed position defaults first (e.g. "Soprano 1" -> 45).
    // Defaults are authoritative when Auto is pressed, even if a row
    // already has an older auto/manual assignment.
    for m in members {
        let position = m.title.components(separatedBy: " — ").first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !position.isEmpty else { continue }

        let normalizedPosition = normalizedConsolePositionKey(position)
        if let fixed = normalizedDefaults[normalizedPosition], fixed > 0 {
            assignments[m.title] = fixed
        }
    }

    // 2) Fill remaining from the available list, avoiding duplicates.
    var used = Set(assignments.values)
    var available = options.filter { !used.contains($0) }

    for m in members {
        if assignments[m.title] != nil { continue }
        guard let next = available.first else { break }
        assignments[m.title] = next
        used.insert(next)
        available.removeFirst()
    }

    return assignments
}

private func handleConsoleAutoAssign(deviceId: UUID, members: [ModuleMember]) -> [String: Int] {
    guard let device = ExternalDevicesStore.shared.devices.first(where: { $0.id == deviceId }) else { return [:] }
    let previous = device.consoleChannelAssignments
    let assignments = autoAssignedConsoleChannels(
        startingWith: previous,
        config: device,
        members: members
    )

    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleChannelAssignments = assignments
    }
    if assignments != previous {
        registerConsoleAssignmentsUndo(actionName: "Auto-Assign Channels", deviceId: deviceId, previous: previous)
    }

    return assignments
}

private func handleConsoleClearAssignments(deviceId: UUID) {
    let previous = ExternalDevicesStore.shared.devices.first(where: { $0.id == deviceId })?.consoleChannelAssignments ?? [:]
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleChannelAssignments.removeAll()
    }
    if !previous.isEmpty {
        registerConsoleAssignmentsUndo(actionName: "Clear Channel Assignments", deviceId: deviceId, previous: previous)
    }
}

/// Channel assignments live on the device (ExternalDevicesStore), outside the graph's own
/// undo snapshots, so Auto and Clear register their own step on the same undo manager.
private func registerConsoleAssignmentsUndo(actionName: String, deviceId: UUID, previous: [String: Int]) {
    finalizePendingGraphEditUndo()
    undoProxy.registerValueUndo(actionName: actionName, previous: previous, undoManager: undoManager) { value in
        Self.replaceConsoleAssignments(value, deviceId: deviceId)
    }
}

/// Installs `assignments` on the device, tells its console node, and returns what it replaced.
private static func replaceConsoleAssignments(_ assignments: [String: Int], deviceId: UUID) -> [String: Int] {
    let replaced = ExternalDevicesStore.shared.devices.first(where: { $0.id == deviceId })?.consoleChannelAssignments ?? [:]
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleChannelAssignments = assignments
    }
    NotificationCenter.default.post(
        name: .graphConsoleAssignmentsReplaced,
        object: deviceId,
        userInfo: ["assignments": assignments]
    )
    return replaced
}

private func handleConsoleNameFormat(deviceId: UUID, format: String) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleNameFormat = format
    }
}

private func handleConsoleNameCasing(deviceId: UUID, casing: String) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleNameCasing = casing
    }
}

private func handleConsoleSnapshotCasing(deviceId: UUID, casing: String) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleSnapshotNameCasing = casing
    }
}

private func handleConsoleSnapshotShortenEnabled(deviceId: UUID, enabled: Bool) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleSnapshotShortenEnabled = enabled
    }
}

private func handleConsoleSnapshotShortenLimit(deviceId: UUID, limit: Int) {
    ExternalDevicesStore.shared.updateDevice(id: deviceId) { cfg in
        cfg.consoleSnapshotShortenLimit = limit
    }
}

private func registerGraphOnlyModuleGroupNodeAppearance(nodeId: UUID, key: String) {
    ensureLayoutForModuleGroupNode(nodeId, groupKey: key)

    if tab.graph == nil { tab.graph = DashboardGraph() }
    let portId = "node:\(nodeId.uuidString)"
    tab.graph?.nodeIdByPortId[portId] = nodeId

    let isVariableNode = key == "utility.variable"
    let hasVariableConfig = tab.graph?.variableNodeConfigByNodeId[nodeId.uuidString] != nil
    if isGraphVariablesFeatureEnabled && isVariableNode && !hasVariableConfig {
        tab.graph?.variableNodeConfigByNodeId[nodeId.uuidString] =
            DashboardGraph.VariableNodeConfig(id: nodeId)
    }

    // Register toggle output port IDs so link resolution works.
    if key == "utility.toggle" {
        let onPortId  = GraphAutomationTraversal.toggleOutputPortId(nodeId: nodeId, isOn: true)
        let offPortId = GraphAutomationTraversal.toggleOutputPortId(nodeId: nodeId, isOn: false)
        tab.graph?.nodeIdByPortId[onPortId]  = nodeId
        tab.graph?.nodeIdByPortId[offPortId] = nodeId
    }

    // Register sequence output port IDs (re-registers whenever stepCount changes).
    if key == "utility.sequence" {
        let stepCount = tab.graph?.sequenceNodeConfigByNodeId[nodeId.uuidString]?.stepCount ?? 3
        for step in 0..<stepCount {
            let stepPortId = GraphAutomationTraversal.sequenceOutputPortId(nodeId: nodeId, step: step)
            tab.graph?.nodeIdByPortId[stepPortId] = nodeId
        }
    }

    // Register word trigger rule port IDs (one per rule).
    // Standalone word trigger nodes share the transcription node's config and port IDs
    // so that rules added on either node are treated as identical by the runtime.
    if key == "moduleGroup.wordTrigger" {
        let canonicalNodeId = wordTriggerConfigNodeId
        let canonicalKey = canonicalNodeId.uuidString

        // One-time migration: a stale per-node config from before nodes were synced
        // (or before this node existed as an alias) would otherwise sit as an orphaned
        // entry that the runtime still evaluates independently, causing duplicate fires
        // and stale rules. Merge it into the canonical config, repoint any links that used
        // the old per-node port IDs to the matching canonical rule's port, then delete the
        // stale entry so it's never evaluated again.
        if nodeId.uuidString != canonicalKey,
           let staleCfg = tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString] {
            var canonicalCfg = tab.graph?.wordTriggerConfigByNodeId[canonicalKey] ?? DashboardGraph.WordTriggerConfig()
            var canonicalRuleIdByPhrase: [String: UUID] = [:]
            for canonicalRule in canonicalCfg.rules {
                let phraseKey = canonicalRule.phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !phraseKey.isEmpty else { continue }
                canonicalRuleIdByPhrase[phraseKey] = canonicalRule.id
            }

            for staleRule in staleCfg.rules {
                let phraseKey = staleRule.phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard !phraseKey.isEmpty else { continue }

                let canonicalRuleId: UUID
                if let existingId = canonicalRuleIdByPhrase[phraseKey] {
                    canonicalRuleId = existingId
                } else {
                    canonicalCfg.rules.append(staleRule)
                    canonicalRuleIdByPhrase[phraseKey] = staleRule.id
                    canonicalRuleId = staleRule.id
                }

                let oldPortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: nodeId, ruleId: staleRule.id)
                let newPortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: canonicalNodeId, ruleId: canonicalRuleId)
                for idx in (tab.graph?.links.indices ?? 0..<0) {
                    if tab.graph?.links[idx].fromPortId == oldPortId {
                        tab.graph?.links[idx].fromPortId = newPortId
                    }
                }
                tab.graph?.nodeIdByPortId.removeValue(forKey: oldPortId)
            }

            tab.graph?.wordTriggerConfigByNodeId[canonicalKey] = canonicalCfg
            tab.graph?.wordTriggerConfigByNodeId.removeValue(forKey: nodeId.uuidString)
        }

        let rules = tab.graph?.wordTriggerConfigByNodeId[canonicalKey]?.rules ?? []
        for rule in rules {
            let rulePortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: canonicalNodeId, ruleId: rule.id)
            tab.graph?.nodeIdByPortId[rulePortId] = canonicalNodeId
        }
    }

    // Register button trigger output port IDs (one per button config).
    if key == DashboardGraph.buttonTriggerGroupKey {
        let buttons = buttonsForButtonNode(nodeId)
        for button in buttons {
            let portId = GraphAutomationTraversal.buttonOutputPortId(nodeId: nodeId, buttonConfigId: button.id)
            tab.graph?.nodeIdByPortId[portId] = nodeId
        }
    }

    let isCurrentTimeNode = key == "source.currentTime"
    let hasCurrentTimeConfig = tab.graph?.currentTimeSourceConfigByNodeId[nodeId.uuidString] != nil
    if isCurrentTimeNode && !hasCurrentTimeConfig {
        tab.graph?.currentTimeSourceConfigByNodeId[nodeId.uuidString] =
            DashboardGraph.CurrentTimeSourceConfig(id: nodeId)
        // Seed synthetic variable slot so patch resolution works via existing GraphRuntime path.
        tab.graph?.variableNodeConfigByNodeId[nodeId.uuidString] =
            DashboardGraph.VariableNodeConfig(
                id: nodeId,
                name: "_currentTime_\(nodeId.uuidString.prefix(6))",
                valueType: .text
            )
    }
}

private func makeDetailedConsoleNodeView(
    device: ExternalDeviceConfig,
    nodeId: UUID,
    people: [ModuleMember],
    showAssignments: Bool,
    showSnapshots: Bool,
    showQuActions: Bool,
    showDigiCoActions: Bool,
    showStandardActions: Bool,
    packedTitles: [String],
    availablePositions: [String]
) -> ConsoleGraphNodeView {
    ConsoleGraphNodeView(
        device: device,
        nodeId: nodeId,
        linkedTriggerNodes: linkedTriggerNodes(forConsoleNodeId: nodeId),
        triggerSendConfig: consoleTriggerSendConfigBinding(forConsoleNodeId: nodeId),
        linkableTriggerNodes: { [self] in linkableTriggerNodes(forConsoleNodeId: nodeId) },
        onLinkTrigger: { [self] triggerId in connectNodes(from: triggerId, to: nodeId) },
        onUnlinkTrigger: { [self] triggerId in unlinkTrigger(triggerId, fromConsoleNodeId: nodeId) },
        showAssignments: showAssignments,
        showSnapshots: showSnapshots,
        showQuActions: showQuActions,
        showStandardActions: showStandardActions,
        quActions: quActionsBinding(forConsoleNodeId: nodeId),
        standardActions: standardActionsBinding(forConsoleNodeId: nodeId),
        rundownSnapshotTitles: packedTitles,
        people: people,
        availablePositions: availablePositions,
        onAssign: { [self] personLabel, channel in
            handleConsoleAssign(deviceId: device.id, personLabel: personLabel, channel: channel)
        },
        onAutoAssign: { [self] in
            handleConsoleAutoAssign(deviceId: device.id, members: people)
        },
        onClearAssignments: { [self] in
            handleConsoleClearAssignments(deviceId: device.id)
        },
        onSetNameFormat: { [self] format in
            handleConsoleNameFormat(deviceId: device.id, format: format)
        },
        onSetNameCasing: { [self] casing in
            handleConsoleNameCasing(deviceId: device.id, casing: casing)
        },
        onSetSnapshotCasing: { [self] casing in
            handleConsoleSnapshotCasing(deviceId: device.id, casing: casing)
        },
        onSetSnapshotShortenEnabled: { [self] enabled in
            handleConsoleSnapshotShortenEnabled(deviceId: device.id, enabled: enabled)
        },
        onSetSnapshotShortenLimit: { [self] limit in
            handleConsoleSnapshotShortenLimit(deviceId: device.id, limit: limit)
        },
        onSetPositionDefault: { position, channel in
            ExternalDevicesStore.shared.updateDevice(id: device.id) { cfg in
                if let channel {
                    cfg.consolePositionChannelDefaults[position] = channel
                } else {
                    cfg.consolePositionChannelDefaults.removeValue(forKey: position)
                }
            }
        },
        onTestQuActions: { [self] in
            guard let graph = tab.graph else { return }
            consoleActionErrors.removeValue(forKey: nodeId)
            consoleActionRunningNodeIds.insert(nodeId)
            GraphAutomationRuntime.shared.testQuConsoleActions(graph: graph, consoleNodeId: nodeId)
        },
        onTestStandardActions: { [self] in
            guard let graph = tab.graph else { return }
            consoleActionErrors.removeValue(forKey: nodeId)
            consoleActionRunningNodeIds.insert(nodeId)
            GraphAutomationRuntime.shared.testStandardConsoleActions(graph: graph, consoleNodeId: nodeId)
        },
        showDigiCoActions: showDigiCoActions,
        digicoActions: digicoActionsBinding(forConsoleNodeId: nodeId),
        digicoSnapshotActions: digicoSnapshotMIDIActionsBinding(forConsoleNodeId: nodeId),
        onTestDigiCoActions: { [self] in
            guard let graph = tab.graph else { return }
            consoleActionErrors.removeValue(forKey: nodeId)
            consoleActionRunningNodeIds.insert(nodeId)
            GraphAutomationRuntime.shared.testDigiCoConsoleActions(graph: graph, consoleNodeId: nodeId)
        },
        capabilityMismatchedSources: capabilityMismatchedSourceNames(forConsoleNodeId: nodeId, device: device),
        consoleActionWarningText: consoleActionErrors[nodeId],
        consoleActionWarningStyle: .error,
        isTestingConsoleAction: consoleActionRunningNodeIds.contains(nodeId),
        onDismissConsoleActionWarning: consoleActionErrors[nodeId] != nil ? {
            consoleActionErrors.removeValue(forKey: nodeId)
        } : nil,
        graph: $tab.graph
    )
}

@ViewBuilder
private func consoleNodeView(
    device: ExternalDeviceConfig,
    nodeId: UUID,
    pos: CGPoint,
    canvasPeopleMembers: [ModuleMember],
    currentGroups: [ModuleGroup]
) -> some View {
    let people = peopleMembersForConsoleNode(consoleNodeId: nodeId, canvasPeopleMembers: canvasPeopleMembers)
    let showAssignments = isPeopleLinked(toConsoleNodeId: nodeId)
    let showSnapshots = isPCORundownLinked(toConsoleNodeId: nodeId)
    // Actions show whether or not a trigger is linked; the node says when nothing will run them.
    let showQuActions = isQuConsole(device)
    let showDigiCoActions = isDigiCoConsole(device)
    let showStandardActions = isStandardActionConsole(device)
    let takesTriggerActions = showQuActions || showDigiCoActions || showStandardActions
    let triggerLinked = takesTriggerActions && isTriggerLinked(toConsoleNodeId: nodeId)
    let packedTitles = packedRundownSnapshotTitles(forConsoleNodeId: nodeId, currentGroups: currentGroups)
    let availablePositions = allPCOPositions
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)

    Group {
        if showDetailed {
            makeDetailedConsoleNodeView(device: device, nodeId: nodeId, people: people,
                showAssignments: showAssignments, showSnapshots: showSnapshots,
                showQuActions: showQuActions, showDigiCoActions: showDigiCoActions,
                showStandardActions: showStandardActions,
                packedTitles: packedTitles, availablePositions: availablePositions)
        } else {
            graphNodeSummaryCard(
                title: device.name,
                subtitle: "Console Destination",
                systemImage: "hifispeaker.fill",
                accent: GraphNodeCategory(nodeKey: "destination.console").accentColor,
                width: consoleNodeWidth,
                detail: [
                    showAssignments ? "\(people.count) assignments" : nil,
                    showSnapshots ? "\(packedTitles.count) snapshots" : nil,
                    takesTriggerActions ? (triggerLinked ? "trigger linked" : "no trigger linked") : nil
                ]
                .compactMap { $0 }
                .joined(separator: " • "),
                fullHeight: measuredNodeSizes[nodeId]?.height
            )
        }
    }
    .frame(width: consoleNodeWidth)
    .background {
        if showDetailed {
            nodeSizeReporter(nodeId)
        }
    }
    .overlay(invalidLinkHoverOverlay(for: nodeId))
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(hoverReceiverNodeId == nodeId ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
    )
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(selectedGraphNodeIds.contains(nodeId) ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 2)
    )
    .overlay(alignment: .leading) {
        // A console with actions but no trigger gets a hollow, dashed orange input, matching
        // the "No trigger linked" strip inside the node.
        let awaitingTrigger = takesTriggerActions && !triggerLinked && hoverReceiverNodeId != nodeId
        Circle()
            .fill(hoverReceiverNodeId == nodeId ? Color.accentColor.opacity(0.95)
                  : (awaitingTrigger ? Color.black.opacity(0.35) : Color.white.opacity(0.55)))
            .frame(width: 10, height: 10)
            .overlay {
                if awaitingTrigger {
                    Circle().strokeBorder(Color.orange.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2]))
                } else {
                    Circle().stroke(Color.black.opacity(0.55), lineWidth: 1)
                }
            }
            .offset(x: -5)
            .accessibilityLabel(awaitingTrigger ? "Link input, no trigger linked" : "Link input")
    }
    .modifier(nodePositioner(nodeId))
    .simultaneousGesture(
        TapGesture().onEnded { handleNodeTapSelect(nodeId) }
    )
    .gesture(nodeDragGesture(tileId: nodeId))
    .modifier(nodeConnectAccessibility(nodeId))
    .contextMenu {
        graphNodeClipboardMenuItems(nodeId: nodeId)
        Button("Duplicate Node") {
            if !selectedGraphNodeIds.contains(nodeId) {
                selectedGraphNodeIds = [nodeId]
            }
            duplicateSelectedGraphNodes()
        }

        Divider()
        graphNodeArrangeMenu(nodeId: nodeId)
        Divider()
        graphNodeLinkMenuItems(nodeId: nodeId)
        Button("Clear Links") {
            removeIncomingLinks(toNodeId: nodeId)
            removeOutgoingLinks(fromNodeId: nodeId)
        }
        .disabled(tab.graph?.links.isEmpty ?? true)

        Divider()

        Button("Remove Node", role: .destructive) {
            deleteGraphNode(nodeId: nodeId, key: "destination.console")
        }
    }
    .onAppear { handleConsoleNodeAppear(nodeId: nodeId, device: device, showDetailed: showDetailed) }
}

private func handleConsoleNodeAppear(nodeId: UUID, device: ExternalDeviceConfig, showDetailed: Bool) {
    recordGraphNodeMount(kind: "destination.console", detailed: showDetailed)
    ensureLayoutForConsoleNode(nodeId, device: device)
    if tab.graph == nil { tab.graph = DashboardGraph() }
    let portId = "node:\(nodeId.uuidString)"
    tab.graph?.nodeIdByPortId[portId] = nodeId
}

@ViewBuilder
private func missingConsoleNodeView(nodeId: UUID) -> some View {
    let isSelected = selectedGraphNodeIds.contains(nodeId)
    let isHoverReceiver = (hoverReceiverNodeId == nodeId)

    VStack(alignment: .leading, spacing: 6) {
        Text("Console Missing")
            .font(.headline)
        Text("This console isn\u{2019}t set up on this computer.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
    .padding(12)
    .frame(width: consoleNodeWidth, alignment: .leading)
    .background(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.white.opacity(GraphNodeStyleTokens.cardFillOpacity))
    )
    .overlay(invalidLinkHoverOverlay(for: nodeId))
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isHoverReceiver ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
    )
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isSelected ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 2)
    )
    .modifier(nodePositioner(nodeId))
    .simultaneousGesture(TapGesture().onEnded { handleNodeTapSelect(nodeId) })
    .gesture(nodeDragGesture(tileId: nodeId))
    .modifier(nodeConnectAccessibility(nodeId))
    .contextMenu {
        graphNodeClipboardMenuItems(nodeId: nodeId)
        Button("Duplicate Node") {
            if !selectedGraphNodeIds.contains(nodeId) {
                selectedGraphNodeIds = [nodeId]
            }
            duplicateSelectedGraphNodes()
        }

        Divider()
        graphNodeArrangeMenu(nodeId: nodeId)
        Divider()
        graphNodeLinkMenuItems(nodeId: nodeId)
        Button("Clear Links") {
            removeIncomingLinks(toNodeId: nodeId)
            removeOutgoingLinks(fromNodeId: nodeId)
        }
        .disabled(tab.graph?.links.isEmpty ?? true)

        Divider()

        Button("Remove Node", role: .destructive) {
            deleteGraphNode(nodeId: nodeId, key: "destination.console")
        }
    }
    .onAppear {
        ensureLayoutForModuleGroupNode(nodeId, groupKey: "destination.console")

        if tab.graph == nil { tab.graph = DashboardGraph() }
        let portId = "node:\(nodeId.uuidString)"
        tab.graph?.nodeIdByPortId[portId] = nodeId
    }
}

@ViewBuilder
private func consoleNodesLayer(in size: CGSize, canvasPeopleMembers: [ModuleMember], currentGroups: [ModuleGroup]) -> some View {
    let prepStart = CFAbsoluteTimeGetCurrent()
    let hidden = hiddenGraphNodeIds
    let visibleConsoleIds = consoleNodeIds.filter { !hidden.contains($0) }
    let detailedCount = visibleConsoleIds.reduce(into: 0) { count, nodeId in
        if shouldRenderDetailedGraphNode(nodeId) { count += 1 }
    }
    let _ = {
        recordGraphLayerPreparation(
            key: "ui.graph.consoleNodes.prepare",
            duration: CFAbsoluteTimeGetCurrent() - prepStart,
            details: "visible=\(visibleConsoleIds.count) detailed=\(detailedCount) summary=\(visibleConsoleIds.count - detailedCount)"
        )
        return 0
    }()

    Group {
        if !visibleConsoleIds.isEmpty {
            ForEach(visibleConsoleIds, id: \.self) { nodeId in
                if let device = consoleDevice(forNodeId: nodeId) {
                    let pos = nodePosition(for: nodeId)

                    consoleNodeView(
                        device: device,
                        nodeId: nodeId,
                        pos: pos,
                        canvasPeopleMembers: canvasPeopleMembers,
                        currentGroups: currentGroups
                    )
                } else {
                    missingConsoleNodeView(nodeId: nodeId)
                }
            }
        }
    }
}

private func vistaNodeConfigBinding(for nodeId: UUID) -> Binding<DashboardGraph.VistaNodeConfig> {
    Binding(
        get: {
            let current = tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] ?? DashboardGraph.VistaNodeConfig(id: nodeId)
            return syncedVistaNodeConfig(
                current,
                linkedItems: linkedVistaRundownItems(for: nodeId),
                availableDevices: availableVistaDestinationDevices
            )
        },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func syncedVistaNodeConfig(
    _ current: DashboardGraph.VistaNodeConfig,
    linkedItems: [VistaPCORundownItem],
    availableDevices: [ExternalDeviceConfig]
) -> DashboardGraph.VistaNodeConfig {
    let defaultLabel = VistaCSVBuilder.defaultCuelistLabel(from: linkedItems)
    let currentLabel = current.cuelistLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    let lastAutoLabel = current.lastAutoGeneratedCuelistLabel.trimmingCharacters(in: .whitespacesAndNewlines)
    let legacyAutoLabel = VistaCSVBuilder.defaultCuelistLabel(from: [])
    let selectedDevice = availableDevices.first(where: { $0.id == current.selectedDeviceID })
    let fallbackDevice: ExternalDeviceConfig? = {
        if availableDevices.count == 1 {
            return availableDevices[0]
        }
        return availableDevices.first { device in
            let target = device.vistaConsoleTarget?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return device.host == current.externalDeviceConfig.host &&
                device.port == current.externalDeviceConfig.oscPort &&
                target == current.externalDeviceConfig.consoleTarget
        }
    }()
    let shouldUseAutoLabel =
        currentLabel.isEmpty ||
        (!lastAutoLabel.isEmpty && currentLabel == lastAutoLabel) ||
        (lastAutoLabel.isEmpty && currentLabel == legacyAutoLabel)

    var synced = current
    if shouldUseAutoLabel {
        synced.cuelistLabel = defaultLabel
        synced.lastAutoGeneratedCuelistLabel = defaultLabel
    }
    let resolvedDevice = selectedDevice ?? fallbackDevice
    synced.selectedDeviceID = resolvedDevice?.id
    if let resolvedDevice {
        synced.externalDeviceConfig.displayName = resolvedDevice.name
        synced.externalDeviceConfig.host = resolvedDevice.host
        synced.externalDeviceConfig.oscPort = resolvedDevice.port
        let target = resolvedDevice.vistaConsoleTarget?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        synced.externalDeviceConfig.consoleTarget = target.isEmpty ? "EX1" : target
        synced.externalDeviceConfig.isEnabled = resolvedDevice.isEnabled
    }
    return synced
}

private func reconcileVistaNodeConfig(for nodeId: UUID, linkedItems: [VistaPCORundownItem]) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    let existing = tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] ?? DashboardGraph.VistaNodeConfig(id: nodeId)
    let synced = syncedVistaNodeConfig(
        existing,
        linkedItems: linkedItems,
        availableDevices: availableVistaDestinationDevices
    )
    guard tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] != synced else { return }
    tab.graph?.vistaNodeConfigByNodeId[nodeId.uuidString] = synced
}

private func linkedVistaRundownItems(for vistaNodeId: UUID) -> [VistaPCORundownItem] {
    guard isVistaIntegrationEnabled,
          isVistaLinkedToPCO(vistaNodeId: vistaNodeId),
          let graph = tab.graph else {
        return []
    }

    let toPort = "node:\(vistaNodeId.uuidString)"
    let groups = computedModuleGroups()
    let inboundLinks = graph.links.filter { link in
        link.isEnabled && (link.toPortId == toPort || link.toTileId == vistaNodeId)
    }

    for link in inboundLinks {
        let fromId = graph.nodeIdByPortId[link.fromPortId] ?? link.fromTileId
        guard isPCONodeId(fromId) else { continue }
        if let group = groups.first(where: { $0.key == "moduleGroup.pco" }) {
            return group.members.compactMap { member in
                VistaPCORundownPayloadCodec.decode(from: member.payload ?? member.title)
            }
        }
    }

    return tab.pcoRundownSnapshotTitles.compactMap { VistaPCORundownPayloadCodec.decode(from: $0) }
}

private func isVistaLinkedToPCO(vistaNodeId: UUID) -> Bool {
    guard isVistaIntegrationEnabled, let graph = tab.graph else { return false }
    let toPort = "node:\(vistaNodeId.uuidString)"
    return graph.links.contains { link in
        guard link.isEnabled, (link.toPortId == toPort || link.toTileId == vistaNodeId) else { return false }
        let fromId = graph.nodeIdByPortId[link.fromPortId] ?? link.fromTileId
        return isPCONodeId(fromId)
    }
}

@ViewBuilder
private func vistaNodeView(nodeId: UUID, pos: CGPoint) -> some View {
    let config = vistaNodeConfigBinding(for: nodeId)
    let items = linkedVistaRundownItems(for: nodeId)
    let device = vistaDevice(forNodeId: nodeId)
    let showDetailed = shouldRenderDetailedGraphNode(nodeId)

    Group {
        if showDetailed {
            VistaGraphNodeView(
                nodeId: nodeId,
                config: config,
                device: device,
                linkedItems: items,
                showTriggerControls: isTriggerLinked(toVistaNodeId: nodeId),
                isSelected: selectedGraphNodeIds.contains(nodeId)
            )
        } else {
            graphNodeSummaryCard(
                title: device?.name ?? "Vista",
                subtitle: "Vista Destination",
                systemImage: "light.beacon.max.fill",
                accent: GraphNodeCategory(nodeKey: "destination.vista").accentColor,
                width: senderNodeWidth,
                detail: items.isEmpty ? "No linked PCO items" : "\(items.count) linked PCO item\(items.count == 1 ? "" : "s")",
                fullHeight: measuredNodeSizes[nodeId]?.height
            )
        }
    }
    .frame(width: 420)
    .background {
        if showDetailed {
            nodeSizeReporter(nodeId)
        }
    }
    .overlay(invalidLinkHoverOverlay(for: nodeId))
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(hoverReceiverNodeId == nodeId ? Color.accentColor.opacity(0.9) : Color.clear, lineWidth: 2)
    )
    .overlay(
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(selectedGraphNodeIds.contains(nodeId) ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 2)
    )
    .overlay(alignment: .leading) {
        Circle()
            .fill(
                hoverInvalidReceiverNodeId == nodeId
                ? Color.red.opacity(0.90)
                : (hoverReceiverNodeId == nodeId ? Color.accentColor.opacity(0.95) : Color.blue.opacity(0.80))
            )
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(Color.black.opacity(0.55), lineWidth: 1))
            .offset(x: -5)
            .accessibilityLabel("Link input")
    }
    .modifier(nodePositioner(nodeId))
    .simultaneousGesture(TapGesture().onEnded { handleNodeTapSelect(nodeId) })
    .gesture(nodeDragGesture(tileId: nodeId))
    .modifier(nodeConnectAccessibility(nodeId))
    .contextMenu {
        graphNodeClipboardMenuItems(nodeId: nodeId)
        Button("Duplicate Node") {
            if !selectedGraphNodeIds.contains(nodeId) {
                selectedGraphNodeIds = [nodeId]
            }
            duplicateSelectedGraphNodes()
        }

        Divider()
        graphNodeArrangeMenu(nodeId: nodeId)
        Divider()
        graphNodeLinkMenuItems(nodeId: nodeId)
        Button("Clear Links") {
            removeIncomingLinks(toNodeId: nodeId)
            removeOutgoingLinks(fromNodeId: nodeId)
        }
        .disabled(tab.graph?.links.isEmpty ?? true)

        Divider()
        Button("Remove Node", role: .destructive) {
            deleteGraphNode(nodeId: nodeId, key: "destination.vista")
        }
    }
    .onAppear {
        recordGraphNodeMount(kind: "destination.vista", detailed: showDetailed)
        ensureLayoutForModuleGroupNode(nodeId, groupKey: "destination.vista")
        if tab.graph == nil { tab.graph = DashboardGraph() }
        let portId = "node:\(nodeId.uuidString)"
        tab.graph?.nodeIdByPortId[portId] = nodeId
        reconcileVistaNodeConfig(for: nodeId, linkedItems: items)
    }
    .onChange(of: items, initial: true) { _, newItems in
        reconcileVistaNodeConfig(for: nodeId, linkedItems: newItems)
    }
}

@ViewBuilder
private func vistaNodesLayer() -> some View {
    if isVistaIntegrationEnabled {
        let prepStart = CFAbsoluteTimeGetCurrent()
        let hidden = hiddenGraphNodeIds
        let vistaIds = (tab.graph?.moduleGroupNodeInstances ?? [])
            .filter { $0.groupKey == "destination.vista" && !hidden.contains($0.id) }
            .map(\.id)
        let detailedCount = vistaIds.reduce(into: 0) { count, nodeId in
            if shouldRenderDetailedGraphNode(nodeId) { count += 1 }
        }
        let _ = {
            recordGraphLayerPreparation(
                key: "ui.graph.vistaNodes.prepare",
                duration: CFAbsoluteTimeGetCurrent() - prepStart,
                details: "visible=\(vistaIds.count) detailed=\(detailedCount) summary=\(vistaIds.count - detailedCount)"
            )
            return 0
        }()

        ForEach(vistaIds, id: \.self) { nodeId in
            vistaNodeView(nodeId: nodeId, pos: nodePosition(for: nodeId))
        }
    }
}

private func isPCORundownLinked(toConsoleNodeId consoleNodeId: UUID) -> Bool {
    guard let graph = tab.graph else { return false }
    let toPort = "node:\(consoleNodeId.uuidString)"

    let canvasId = groupNodeId(for: "moduleGroup.pco")
    let pcoInstanceIds = Set(graph.moduleGroupNodeInstances
        .filter { $0.groupKey == "moduleGroup.pco" }
        .map { $0.id }
    )

    func resolveFromNodeId(for link: GraphLink) -> UUID? {
        if link.fromTileId == canvasId || pcoInstanceIds.contains(link.fromTileId) {
            return link.fromTileId
        }
        return graph.nodeIdByPortId[link.fromPortId]
    }

    for link in graph.links where link.isEnabled {
        let toMatches = (link.toPortId == toPort || link.toTileId == consoleNodeId)
        guard toMatches else { continue }

        if let fromNodeId = resolveFromNodeId(for: link) {
            if fromNodeId == canvasId || pcoInstanceIds.contains(fromNodeId) {
                return true
            }
        }
    }
    return false
}

private func isTriggerLinked(toConsoleNodeId consoleNodeId: UUID) -> Bool {
    guard let graph = tab.graph else { return false }
    let toPort = "node:\(consoleNodeId.uuidString)"

    for link in graph.links where link.isEnabled {
        let toMatches = (link.toPortId == toPort || link.toTileId == consoleNodeId)
        guard toMatches else { continue }
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        if isTriggerNodeId(fromId) { return true }
    }
    return false
}

private func isTriggerLinked(toVistaNodeId vistaNodeId: UUID) -> Bool {
    guard let graph = tab.graph else { return false }
    let toPort = "node:\(vistaNodeId.uuidString)"

    for link in graph.links where link.isEnabled {
        let toMatches = (link.toPortId == toPort || link.toTileId == vistaNodeId)
        guard toMatches else { continue }
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        if isTriggerNodeId(fromId) { return true }
    }
    return false
}

private func isQuConsole(_ device: ExternalDeviceConfig) -> Bool {
    guard let model = device.audioConsoleModel else { return false }
    switch model {
    case .allenHeathQu:
        return true
    default:
        return false
    }
}

private func isDigiCoConsole(_ device: ExternalDeviceConfig) -> Bool {
    device.audioConsoleModel == .digico
}

private func isStandardActionConsole(_ device: ExternalDeviceConfig) -> Bool {
    device.supportsStandardConsoleActions
}

private func quActionsBinding(forConsoleNodeId nodeId: UUID) -> Binding<[DashboardGraph.QuConsoleAction]> {
    Binding<[DashboardGraph.QuConsoleAction]>(
        get: {
            tab.graph?.quConsoleActionsByNodeId[nodeId.uuidString] ?? []
        },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.quConsoleActionsByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func standardActionsBinding(forConsoleNodeId nodeId: UUID) -> Binding<[DashboardGraph.StandardConsoleAction]> {
    Binding<[DashboardGraph.StandardConsoleAction]>(
        get: {
            tab.graph?.standardConsoleActionsByNodeId[nodeId.uuidString] ?? []
        },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.standardConsoleActionsByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func digicoSnapshotMIDIActionsBinding(forConsoleNodeId nodeId: UUID) -> Binding<[DashboardGraph.DiGiCoSnapshotMIDIAction]> {
    Binding(
        get: {
            tab.graph?.digicoSnapshotMIDIActionsByNodeId[nodeId.uuidString] ?? []
        },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.digicoSnapshotMIDIActionsByNodeId[nodeId.uuidString] = newValue.isEmpty ? nil : newValue
            }
        }
    )
}

private func digicoActionsBinding(forConsoleNodeId nodeId: UUID) -> Binding<[DashboardGraph.DiGiCoConsoleAction]> {
    Binding<[DashboardGraph.DiGiCoConsoleAction]>(
        get: {
            tab.graph?.digicoConsoleActionsByNodeId[nodeId.uuidString] ?? []
        },
        set: { newValue in
            commitGraphEdit {
                if tab.graph == nil { tab.graph = DashboardGraph() }
                tab.graph?.digicoConsoleActionsByNodeId[nodeId.uuidString] = newValue
            }
        }
    )
}

private func consoleTriggerSendConfigBinding(forConsoleNodeId nodeId: UUID) -> Binding<DashboardGraph.ConsoleTriggerSendConfig> {
    Binding(
        get: {
            self.tab.graph?.consoleTriggerSendConfigByNodeId[nodeId.uuidString]
                ?? DashboardGraph.ConsoleTriggerSendConfig()
        },
        set: { newValue in
            if self.tab.graph == nil { self.tab.graph = DashboardGraph() }
            self.tab.graph?.consoleTriggerSendConfigByNodeId[nodeId.uuidString] = newValue
        }
    )
}

    private let canvasDrawPadding: CGFloat = 2400

    /// Builds node-relative link geometry here (cheap, runs only when this body runs) and
    /// hands drawing to GraphLinksCanvasView, which follows live drag positions and the
    /// in-progress link line from `interaction` without re-running this body.
    private func linksLayer(in size: CGSize) -> some View {
        // Each helper below returns an offset from the node's center (they compute
        // center + delta with center = .zero).
        func senderNubCenter(for nodeId: UUID) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
            let nubOffset: CGFloat = 5
            return CGPoint(x: center.x + (width / 2.0) + nubOffset, y: center.y)
        }

        func senderNubCenter(for link: GraphLink, nodeId: UUID) -> CGPoint {
            if isRepeaterNodeId(nodeId) {
                if let index = repeaterOutputIndex(fromPortId: link.fromPortId) {
                    return repeaterNubCenter(nodeId: nodeId, index: index)
                }
                return repeaterNubCenter(nodeId: nodeId, index: 0)
            }
            if isConditionNodeId(nodeId) {
                if let branch = conditionOutputBranch(fromPortId: link.fromPortId) {
                    return conditionNubCenter(nodeId: nodeId, branch: branch)
                }
                return conditionNubCenter(nodeId: nodeId, branch: .true)
            }
            if isToggleNodeId(nodeId) {
                let isOn = link.fromPortId.hasSuffix(":on")
                return toggleNubCenter(nodeId: nodeId, isOn: isOn)
            }
            if isSequenceNodeId(nodeId) {
                if let step = sequenceOutputStep(fromPortId: link.fromPortId) {
                    return sequenceNubCenter(nodeId: nodeId, step: step)
                }
                return sequenceNubCenter(nodeId: nodeId, step: 0)
            }
            if isSmartLightNodeId(nodeId) {
                return smartLightNubCenter(nodeId: nodeId, kind: smartLightOutputKind(fromPortId: link.fromPortId) ?? "success")
            }
            if isWordTriggerNodeId(nodeId) {
                let rules = tab.graph?.wordTriggerConfigByNodeId[nodeId.uuidString]?.rules ?? []
                if let ruleId = wordTriggerRuleId(fromPortId: link.fromPortId),
                   let idx = rules.firstIndex(where: { $0.id == ruleId }) {
                    return wordTriggerRuleNubCenter(nodeId: nodeId, ruleIndex: idx, total: rules.count)
                }
                // Legacy link (node:<uuid> port): anchor to first rule nub so it doesn't float
                if !rules.isEmpty {
                    return wordTriggerRuleNubCenter(nodeId: nodeId, ruleIndex: 0, total: rules.count)
                }
                return senderNubCenter(for: nodeId)
            }
            if isMultiButtonNodeId(nodeId) {
                let buttons = buttonsForButtonNode(nodeId)
                if let configId = buttonConfigId(fromPortId: link.fromPortId),
                   let idx = buttons.firstIndex(where: { $0.id == configId }) {
                    return buttonNubCenter(nodeId: nodeId, index: idx, total: buttons.count)
                }
                return senderNubCenter(for: nodeId)
            }
            return senderNubCenter(for: nodeId)
        }

        func repeaterOutputIndex(fromPortId portId: String) -> Int? {
            guard portId.hasPrefix("repeater:") else { return nil }
            let parts = portId.split(separator: ":")
            if let last = parts.last, let idx = Int(last) {
                return idx
            }
            return nil
        }

        func repeaterNubCenter(nodeId: UUID, index: Int) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
            let x = center.x + (width / 2.0)

            let total = max(1, repeaterOutputLimit(for: nodeId))
            let stackSpacing: CGFloat = 14
            let nubHeight: CGFloat = 10
            let stackHeight = CGFloat(total) * nubHeight + CGFloat(total - 1) * stackSpacing
            let yOffset = -stackHeight / 2 + nubHeight / 2 + CGFloat(index) * (nubHeight + stackSpacing)
            return CGPoint(x: x, y: center.y + yOffset)
        }

        func conditionOutputBranch(fromPortId portId: String) -> GraphAutomationTraversal.UtilityBranch? {
            guard portId.hasPrefix("condition:") else { return nil }
            let parts = portId.split(separator: ":")
            guard let rawBranch = parts.last else { return nil }
            return GraphAutomationTraversal.UtilityBranch(rawValue: String(rawBranch))
        }

        func conditionNubCenter(nodeId: UUID, branch: GraphAutomationTraversal.UtilityBranch) -> CGPoint {
            let yOffset: CGFloat = branch == .true ? -12 : 12
            return senderNubCenter(for: nodeId).applying(.init(translationX: 0, y: yOffset))
        }

        func toggleNubCenter(nodeId: UUID, isOn: Bool) -> CGPoint {
            let yOffset: CGFloat = isOn ? -12 : 12
            return senderNubCenter(for: nodeId).applying(.init(translationX: 0, y: yOffset))
        }

        func sequenceOutputStep(fromPortId portId: String) -> Int? {
            guard portId.hasPrefix("sequence:") else { return nil }
            let parts = portId.split(separator: ":")
            if let last = parts.last, let step = Int(last) { return step }
            return nil
        }

        func sequenceNubCenter(nodeId: UUID, step: Int) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
            let x = center.x + (width / 2.0)
            let total = max(2, sequenceOutputLimit(for: nodeId))
            let stackSpacing: CGFloat = 14
            let nubHeight: CGFloat = 10
            let stackHeight = CGFloat(total) * nubHeight + CGFloat(total - 1) * stackSpacing
            let yOffset = -stackHeight / 2 + nubHeight / 2 + CGFloat(step) * (nubHeight + stackSpacing)
            return CGPoint(x: x, y: center.y + yOffset)
        }

        func smartLightOutputKind(fromPortId portId: String) -> String? {
            guard portId.hasPrefix("smartlight:") else { return nil }
            let parts = portId.split(separator: ":")
            guard let raw = parts.last else { return nil }
            return String(raw)
        }

        func smartLightNubCenter(nodeId: UUID, kind: String) -> CGPoint {
            let yOffset: CGFloat
            switch kind {
            case "success":
                yOffset = -24
            case "failure":
                yOffset = 0
            default:
                yOffset = 24
            }
            return senderNubCenter(for: nodeId).applying(.init(translationX: 0, y: yOffset))
        }

        func wordTriggerRuleId(fromPortId portId: String) -> UUID? {
            // Format: "wordTrigger:<nodeId>:rule:<ruleId>"
            guard portId.hasPrefix("wordTrigger:") else { return nil }
            let parts = portId.split(separator: ":")
            guard parts.count == 4, let ruleId = UUID(uuidString: String(parts[3])) else { return nil }
            return ruleId
        }

        func wordTriggerRuleNubCenter(nodeId: UUID, ruleIndex: Int, total: Int) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
            let x = center.x + (width / 2.0)
            let stackSpacing: CGFloat = 14
            let itemHeight: CGFloat = 20  // ZStack height (Rectangle frame), not circle diameter
            let totalCount = max(1, total)
            let stackHeight = CGFloat(totalCount) * itemHeight + CGFloat(totalCount - 1) * stackSpacing
            let yOffset = -stackHeight / 2 + itemHeight / 2 + CGFloat(ruleIndex) * (itemHeight + stackSpacing)
            return CGPoint(x: x, y: center.y + yOffset)
        }

        func buttonConfigId(fromPortId portId: String) -> UUID? {
            // Format: "button:<nodeId>:<configId>"
            guard portId.hasPrefix("button:") else { return nil }
            let parts = portId.split(separator: ":")
            guard parts.count == 3, let configId = UUID(uuidString: String(parts[2])) else { return nil }
            return configId
        }

        func buttonNubCenter(nodeId: UUID, index: Int, total: Int) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
            let x = center.x + (width / 2.0) + 5
            let itemHeight: CGFloat = 20
            let stackSpacing: CGFloat = 14
            let totalCount = max(1, total)
            let totalHeight = CGFloat(totalCount) * itemHeight + CGFloat(totalCount - 1) * stackSpacing
            let topY = center.y - totalHeight / 2 + CGFloat(index) * (itemHeight + stackSpacing) + itemHeight / 2
            return CGPoint(x: x, y: topY)
        }

        func receiverNubCenter(for nodeId: UUID) -> CGPoint {
            let center = CGPoint.zero  // offsets are node-center-relative
            let width = measuredNodeSizes[nodeId]?.width ?? consoleNodeWidth
            let nubOffset: CGFloat = 5
            return CGPoint(x: center.x - (width / 2.0) - nubOffset, y: center.y)
        }


        var specs: [GraphLinkSpec] = []
        var positions: [UUID: CGPoint] = [:]
        if let graph = tab.graph {
            let hidden = hiddenGraphNodeIds
            specs.reserveCapacity(graph.links.count)
            for link in graph.links where link.isEnabled {
                let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
                let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId

                if hidden.contains(fromId) || hidden.contains(toId) {
                    continue
                }

                guard
                    let fromLayout = graph.tileLayouts[fromId],
                    let toLayout = graph.tileLayouts[toId]
                else {
                    continue // Skip stale/ghost links
                }

                positions[fromId] = fromLayout.position.cgPoint
                positions[toId] = toLayout.position.cgPoint
                specs.append(GraphLinkSpec(
                    linkId: link.id,
                    fromNodeId: fromId,
                    fromOffset: senderNubCenter(for: link, nodeId: fromId),
                    toNodeId: toId,
                    toOffset: receiverNubCenter(for: toId),
                    isEventFlow: link.kind == .automation
                ))
            }
        }

        var pending: GraphPendingLinkSpec? = nil
        if let fromNode = linkingFromNodeId {
            positions[fromNode] = persistedNodePosition(for: fromNode)
            let color: Color
            if hoverInvalidReceiverNodeId != nil {
                color = Color.red.opacity(0.75)
            } else if hoverReceiverNodeId != nil {
                color = Color.accentColor.opacity(0.75)
            } else {
                color = Color.white.opacity(0.35)
            }
            pending = GraphPendingLinkSpec(
                fromNodeId: fromNode,
                fallbackFromOffset: senderNubCenter(for: fromNode),
                color: color
            )
        }

        // Cached for click hit-testing and the selected-link toolbar (not observed).
        interaction.linkHitSpecs = specs
        interaction.linkHitPositions = positions

        return GraphLinksCanvasView(
            links: specs,
            pendingLink: pending,
            persistedPositions: positions,
            store: interaction,
            size: size,
            drawPadding: canvasDrawPadding,
            onDeleteLink: { deleteGraphLink(id: $0) }
        )
        .equatable()
    }


/// If we encode node ids into port ids, recover them. Otherwise nil.
private func nodeIdFromPortId(_ portId: String) -> UUID? {
    // Prefer the persisted reverse index (works even if we change portId formatting later).
    if let mapped = tab.graph?.nodeIdByPortId[portId] { return mapped }

    if portId.hasPrefix("node:") {
        let raw = String(portId.dropFirst("node:".count))
        return UUID(uuidString: raw)
    }

    if portId.hasPrefix("repeater:") || portId.hasPrefix("condition:") ||
        portId.hasPrefix("toggle:") || portId.hasPrefix("sequence:") ||
        portId.hasPrefix("smartlight:") || portId.hasPrefix("currentTime:") {
        let parts = portId.split(separator: ":")
        guard parts.count >= 2 else { return nil }
        return UUID(uuidString: String(parts[1]))
    }

    return nil
}

private func linkedPatchSourceNodeId(forDestinationNodeId destinationNodeId: UUID) -> UUID? {
    guard let graph = tab.graph else { return nil }
    for link in graph.links where link.isEnabled && link.kind == .patch {
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        guard toId == destinationNodeId else { continue }
        return nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
    }
    return nil
}

private func linkedPatchSourceText(forDestinationNodeId destinationNodeId: UUID) -> String? {
    linkedPatchSourceTexts(forDestinationNodeId: destinationNodeId).first
}

private func linkedPatchSourceTexts(forDestinationNodeId destinationNodeId: UUID) -> [String] {
    guard let graph = tab.graph else { return [] }
    for link in graph.links where link.isEnabled && link.kind == .patch {
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        guard toId == destinationNodeId else { continue }
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        return GraphRuntime.resolveTextValues(nodeId: fromId, portId: link.fromPortId, tab: tab)
            .map { raw in
                raw.unicodeScalars
                    .filter { !CharacterSet.controlCharacters.contains($0) }
                    .map(String.init)
                    .joined()
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
            .filter { !$0.isEmpty }
    }
    return []
}

private func isActionNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains(where: { $0.hasPrefix("action.") })
}

private func isDestinationActionGroupKey(_ key: String) -> Bool {
    key == "action.shureSend" ||
    key == "action.sennheiserSend" ||
    key == "action.proPresenterTrigger" ||
    key == "action.resolumeTrigger"
}

private func isSmartLightNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("action.smartLightControl")
}

private func isVistaNodeId(_ nodeId: UUID) -> Bool {
    guard isVistaIntegrationEnabled else { return false }
    return instanceGroupKeys(nodeId).contains("destination.vista")
}

private func isDestinationActionNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains(where: { isDestinationActionGroupKey($0) })
}

private func isRepeaterNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.repeater")
}

private func isDelayNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.delay")
}

private func isConditionNodeId(_ nodeId: UUID) -> Bool {
    guard isGraphConditionalsFeatureEnabled else { return false }
    return instanceGroupKeys(nodeId).contains("utility.condition")
}

private func isMergeNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.merge")
}

private func isToggleNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.toggle")
}

private func isCounterNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.counter")
}

private func isSequenceNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.sequence")
}

private func isWordTriggerNodeId(_ nodeId: UUID) -> Bool {
    // Standalone graph-only word trigger node
    if instanceGroupKeys(nodeId).contains("moduleGroup.wordTrigger") { return true }
    // Canvas-backed word trigger or transcription node
    return canvasGroups(forNodeId: nodeId).contains(where: { group in
        group.key.contains("wordTrigger") || group.key.contains("transcription")
    })
}

private func isStandaloneWordTriggerNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("moduleGroup.wordTrigger")
}

/// Merges and removes any `wordTriggerConfigByNodeId` entries that no longer correspond to
/// a Live Transcription node on the board, the node standalone Word Trigger nodes share, or
/// a live standalone word trigger node instance. These orphans accumulate when a standalone
/// word trigger node is deleted (pre-fix builds never cleaned up its config) or when nodes
/// were synced retroactively. Left alone, the runtime still evaluates them every transcript
/// update, causing duplicate fires from stale rules. Every board tab's transcription node
/// keeps its own rules.
private func sweepOrphanedWordTriggerConfigs(canonicalNodeId: UUID) {
    guard var graph = tab.graph else { return }
    var kept = Set(allModuleGroups().filter { $0.key == "moduleGroup.transcription" }.map(boardNodeId(for:)))
    kept.insert(wordTriggerConfigNodeId)
    graph.mergeOrphanedWordTriggerConfigs(into: canonicalNodeId, keeping: kept)
    if graph != tab.graph { tab.graph = graph }
}

private func isLatchNodeId(_ nodeId: UUID) -> Bool {
    instanceGroupKeys(nodeId).contains("utility.latch")
}

private func isVariableNodeId(_ nodeId: UUID) -> Bool {
    guard isGraphVariablesFeatureEnabled else { return false }
    return instanceGroupKeys(nodeId).contains("utility.variable")
}

private func isTriggerGroupKey(_ key: String) -> Bool {
    if key.contains("time") { return true }
    if key.contains("shure") { return true }
    if key.contains("sennheiser") { return true }
    if key.contains("oscReceive") { return true }
    if key.contains("midiReceive") { return true }
    if key.contains("transcription") { return true }
    if key.contains("wordTrigger") { return true }
    if key.contains("dbThreshold") { return true }
    if key.contains("manualTrigger") { return true }
    if key.contains("keystrokeTrigger") { return true }
    if key.contains("pcoItemChanged") { return true }
    if key.contains("musicPlayer") { return true }
    if key.contains("appState") { return true }
    if key == DashboardGraph.buttonTriggerGroupKey { return true }
    return false
}

private func isTriggerNodeId(_ nodeId: UUID) -> Bool {
    if let inst = graphOnlyInstance(nodeId) {
        return isTriggerGroupKey(inst.groupKey)
    }

    if let group = canvasGroup(forNodeId: nodeId) {
        return isTriggerGroupKey(group.key)
    }

    return false
}

/// Returns a human-readable display name for a trigger node (graph-only or canvas-backed).
private func displayNameForTriggerNode(_ nodeId: UUID) -> String {
    // Graph-only instances: type name + brief config detail
    if let inst = graphOnlyInstance(nodeId) {
        let typeName = triggerGroupKeyDisplayName(inst.groupKey)
        let detail = triggerNodeConfigDetail(nodeId: nodeId, groupKey: inst.groupKey)
        return detail.isEmpty ? typeName : "\(typeName) — \(detail)"
    }
    // Canvas-backed triggers: prefer the tile's user-set name
    if let group = canvasGroup(forNodeId: nodeId) {
        if group.isCanvasBacked, let tileName = canvasTriggerTileName(for: group) {
            return tileName
        }
        return triggerGroupKeyDisplayName(group.key)
    }
    return "Trigger"
}

/// Returns a brief config detail string to distinguish multiple graph-only trigger instances of the same type.
private func triggerNodeConfigDetail(nodeId: UUID, groupKey: String) -> String {
    let key = nodeId.uuidString
    switch groupKey {
    case "moduleGroup.oscReceive":
        let filter = tab.graph?.oscReceiveConfigByNodeId[key]?.addressFilter?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (filter?.isEmpty == false) ? (filter ?? "") : ""
    case "moduleGroup.midiReceive":
        guard let cfg = tab.graph?.midiReceiveConfigByNodeId[key] else { return "" }
        switch cfg.messageType {
        case .any:           return "Any"
        case .programChange: return "PC"
        case .noteOn:        return "Note On"
        case .noteOff:       return "Note Off"
        case .controlChange: return "CC"
        case .sysex:         return "SysEx"
        }
    case DashboardGraph.valueTriggerGroupKey:
        return tab.graph?.valueTriggerConfigByNodeId[key]?.valueName ?? ""
    case DashboardGraph.timecodeTriggerGroupKey:
        guard let cfg = tab.graph?.timecodeTriggerConfigByNodeId[key] else { return "" }
        switch cfg.event {
        case .atTimecode: return cfg.timecode
        case .started:    return "Start"
        case .stopped:    return "Stop"
        }
    case "moduleGroup.time":
        guard let cfg = tab.graph?.timeTriggerConfigByNodeId[key] else { return "" }
        switch cfg.mode {
        case .interval: return "\(Int(cfg.intervalSeconds))s"
        case .atTime:   return cfg.timeOfDay
        }
    case "moduleGroup.keystrokeTrigger":
        let k = tab.graph?.keystrokeTriggerConfigByNodeId[key]?.keyEquivalent ?? ""
        return k.isEmpty ? "" : "⌘\(k.uppercased())"
    case "moduleGroup.wordTrigger":
        let phrase = tab.graph?.wordTriggerConfigByNodeId[key]?.rules.first?.phrase ?? ""
        return phrase.isEmpty ? "" : "\"\(phrase)\""
    case DashboardGraph.dawTransportTriggerGroupKey:
        return tab.graph?.dawTransportTriggerConfigByNodeId[key]?.event.shortName ?? ""
    default:
        return ""
    }
}

/// For a canvas-backed trigger group, returns the tile name if there is exactly one
/// contributing tile with a non-empty user-set name.
/// The tile name a canvas-backed trigger node shows, read from the tiles of the group's tab.
private func canvasTriggerTileName(for group: ModuleGroup) -> String? {
    let tiles = group.tabId.flatMap { id in otherBoardTabs.first { $0.id == id }?.tiles } ?? tilesSnapshot
    return canvasTriggerTileName(forGroupKey: group.key, in: tiles)
}

private func canvasTriggerTileName(forGroupKey key: String, in tiles: [DashboardTileModel]) -> String? {
    let matchingTiles = tiles.filter { tile in
        guard let modules = tile.modules else { return false }
        return modules.contains { module in
            switch module.kind {
            case .shureWireless:     return key == "moduleGroup.shure"
            case .sennheiserWireless: return key == "moduleGroup.sennheiser"
            case .liveTranscription: return key == "moduleGroup.transcription"
            case .dbReader:          return key == "moduleGroup.dbThreshold"
            default:                 return false
            }
        }
    }
    guard matchingTiles.count == 1,
          let name = matchingTiles.first?.name,
          !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return name
}

private func triggerGroupKeyDisplayName(_ key: String) -> String {
    switch key {
    case "moduleGroup.midiReceive":      return "MIDI Receive"
    case "moduleGroup.oscReceive":       return "OSC Receive"
    case "moduleGroup.time":             return "Time"
    case "moduleGroup.shure":            return "Shure"
    case "moduleGroup.sennheiser":       return "Sennheiser"
    case "moduleGroup.transcription":    return "Transcription"
    case "moduleGroup.dbThreshold":      return "dB Threshold"
    case "moduleGroup.manualTrigger":    return "Manual Trigger"
    case "moduleGroup.keystrokeTrigger": return "Keystroke"
    case "moduleGroup.wordTrigger":      return "Word Trigger"
    case "moduleGroup.appState":         return "App State"
    case "moduleGroup.pcoItemChanged":   return "Planning Center"
    case "moduleGroup.musicPlayer":      return "Music Player"
    case DashboardGraph.timecodeTriggerGroupKey: return "Timecode"
    case DashboardGraph.valueTriggerGroupKey: return "Value"
    case "source.currentTime":           return "Current Time"
    case DashboardGraph.dawTransportTriggerGroupKey: return "DAW Transport"
    default:
        if key == DashboardGraph.buttonTriggerGroupKey { return "Button" }
        return "Trigger"
    }
}

/// Returns ordered (id, displayName) pairs for all trigger nodes linked to this console.
private func linkedTriggerNodes(forConsoleNodeId nodeId: UUID) -> [ConsoleTriggerNodeRef] {
    guard let graph = tab.graph else { return [] }
    var seen = Set<UUID>()
    var result: [ConsoleTriggerNodeRef] = []
    for link in graph.links where link.isEnabled {
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        guard toId == nodeId else { continue }
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        guard isTriggerNodeId(fromId), seen.insert(fromId).inserted else { continue }
        result.append(ConsoleTriggerNodeRef(id: fromId, name: displayNameForTriggerNode(fromId)))
    }
    return result
}

/// Trigger nodes on this tab that aren't linked to the console yet and may link to it,
/// for the node's "Link Trigger…" menu.
private func linkableTriggerNodes(forConsoleNodeId nodeId: UUID) -> [ConsoleTriggerNodeRef] {
    let alreadyLinked = Set(linkedTriggerNodes(forConsoleNodeId: nodeId).map(\.id))
    let hidden = hiddenGraphNodeIds
    return allVisibleGraphNodeIds
        .filter { id in
            !alreadyLinked.contains(id) && !hidden.contains(id) && isTriggerNodeId(id)
                && linkValidation(fromNodeId: id, toReceiverNodeId: nodeId).isAllowed
        }
        .map { ConsoleTriggerNodeRef(id: $0, name: displayNameForTriggerNode($0)) }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

/// Removes every link from the trigger to the console (the node's "Unlink").
private func unlinkTrigger(_ triggerId: UUID, fromConsoleNodeId nodeId: UUID) {
    guard let graph = tab.graph else { return }
    let linkIds = graph.links.compactMap { link -> UUID? in
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        return (fromId == triggerId && toId == nodeId) ? link.id : nil
    }
    for id in linkIds {
        deleteGraphLink(id: id)
    }
}

private struct LinkReceiverHit {
    let nodeId: UUID
    let validation: GraphLinkValidation
}

private func clearLinkHoverState() {
    if hoverReceiverNodeId != nil { hoverReceiverNodeId = nil }
    if hoverInvalidReceiverNodeId != nil { hoverInvalidReceiverNodeId = nil }
}

private func setLinkHoverState(_ hit: LinkReceiverHit?) {
    // Called on every mouse move during a link drag. Only write when the hover target
    // actually changes; these are body-read @State and each write re-renders the graph.
    let newValid: UUID? = (hit?.validation.isAllowed == true) ? hit?.nodeId : nil
    let newInvalid: UUID? = (hit != nil && hit?.validation.isAllowed == false) ? hit?.nodeId : nil
    if hoverReceiverNodeId != newValid { hoverReceiverNodeId = newValid }
    if hoverInvalidReceiverNodeId != newInvalid { hoverInvalidReceiverNodeId = newInvalid }
}

@ViewBuilder
private func invalidLinkHoverOverlay(for nodeId: UUID) -> some View {
    let isInvalidHover = hoverInvalidReceiverNodeId == nodeId
    // During a link drag, nodes that can't take the link are dimmed so valid targets stand out.
    let isDimmed = linkingFromNodeId != nil && linkDragIncompatibleNodeIds.contains(nodeId)
    ZStack(alignment: .top) {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(Color.black.opacity(isDimmed ? 0.5 : 0))
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(isInvalidHover ? Color.red.opacity(0.9) : Color.clear, lineWidth: 2)
        if isInvalidHover {
            Label("Can\u{2019}t link here", systemImage: "nosign")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Color.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.red.opacity(0.85)))
                .offset(y: -12)
        }
    }
    .allowsHitTesting(false)
}

/// Every link-accepting node that can't take a link from `sourceNodeId`.
private func incompatibleReceiverNodeIds(for sourceNodeId: UUID) -> Set<UUID> {
    let compatible = Set(receiverCandidateNodeIds(for: sourceNodeId).filter {
        linkValidation(fromNodeId: sourceNodeId, toReceiverNodeId: $0).isAllowed
    })
    return Set(allVisibleGraphNodeIds).subtracting(compatible).subtracting([sourceNodeId])
}

private var graphLinkFeatureFlags: GraphLinkFeatureFlags {
    GraphLinkFeatureFlags(
        conditionalsEnabled: isGraphConditionalsFeatureEnabled,
        variablesEnabled: isGraphVariablesFeatureEnabled
    )
}

private func linkNodeRole(for nodeId: UUID) -> GraphLinkNodeRole {
    if isConsoleNodeId(nodeId) {
        return .consoleDestination
    }
    if isVistaNodeId(nodeId) {
        return .vistaDestination
    }
    if let inst = graphOnlyInstance(nodeId),
       inst.groupKey == DashboardGraph.buttonTriggerGroupKey {
        return .trigger
    }
    if let canvasGroup = canvasGroup(forNodeId: nodeId) {
        return isTriggerGroupKey(canvasGroup.key) ? .trigger : .source
    }
    if isTriggerNodeId(nodeId) {
        return .trigger
    }
    if isRepeaterNodeId(nodeId) {
        return .repeater
    }
    if isDelayNodeId(nodeId) {
        return .delay
    }
    if isConditionNodeId(nodeId) {
        return .condition
    }
    if isVariableNodeId(nodeId) {
        return .variable
    }
    if isMergeNodeId(nodeId) {
        return .merge
    }
    if isToggleNodeId(nodeId) || isCounterNodeId(nodeId) || isSequenceNodeId(nodeId) || isLatchNodeId(nodeId) {
        return .repeater
    }
    if isActionNodeId(nodeId) {
        if isSmartLightNodeId(nodeId) {
            return .actionWithResults
        }
        return isDestinationActionNodeId(nodeId) ? .destinationAction : .action
    }
    if let inst = graphOnlyInstance(nodeId) {
        return (inst.groupKey.hasPrefix("moduleGroup.") || inst.groupKey.hasPrefix("source."))
            ? .source : .unknown
    }
    return .unknown
}

/// The link role a node added from this Add Node row will have. Mirrors `linkNodeRole(for:)`
/// for graph-only nodes, which can't be asked before the node exists.
private func linkNodeRole(forAddableGroupKey key: String) -> GraphLinkNodeRole {
    switch key {
    case "destination.console": return .consoleDestination
    case "destination.vista": return isVistaIntegrationEnabled ? .vistaDestination : .unknown
    default: break
    }
    if isTriggerGroupKey(key) { return .trigger }
    switch key {
    case "utility.repeater", "utility.toggle", "utility.counter", "utility.sequence", "utility.latch":
        return .repeater
    case "utility.delay": return .delay
    case "utility.condition": return isGraphConditionalsFeatureEnabled ? .condition : .unknown
    case "utility.variable": return isGraphVariablesFeatureEnabled ? .variable : .unknown
    case "utility.merge": return .merge
    case "action.smartLightControl": return .actionWithResults
    default: break
    }
    if key.hasPrefix("action.") {
        return isDestinationActionGroupKey(key) ? .destinationAction : .action
    }
    if key.hasPrefix("moduleGroup.") || key.hasPrefix("source.") { return .source }
    return .unknown
}

private func linkValidation(fromNodeId: UUID, toReceiverNodeId: UUID) -> GraphLinkValidation {
    linkValidation(
        fromNodeId: fromNodeId,
        toReceiverNodeId: toReceiverNodeId,
        fromRole: linkNodeRole(for: fromNodeId),
        toRole: linkNodeRole(for: toReceiverNodeId),
        features: graphLinkFeatureFlags
    )
}

/// `linkValidation(fromNodeId:toReceiverNodeId:)` with both roles already known.
private func linkValidation(
    fromNodeId: UUID,
    toReceiverNodeId: UUID,
    fromRole: GraphLinkNodeRole,
    toRole: GraphLinkNodeRole,
    features: GraphLinkFeatureFlags
) -> GraphLinkValidation {
    let roleValidation = GraphLinkPolicy.validate(
        from: fromRole,
        to: toRole,
        isSameNode: fromNodeId == toReceiverNodeId,
        features: features
    )
    guard roleValidation.isAllowed else { return roleValidation }

    // Capability gate: only applies when the target is a console destination node
    // (`linkNodeRole(for:)` gives exactly the console nodes this role).
    if toRole == .consoleDestination,
       let device = consoleDevice(forNodeId: toReceiverNodeId),
       let groupKey = sourceGroupKey(for: fromNodeId) {
        let caps = device.consoleCapabilities
        // Treat .unknown capability as unsupported (safe default — unrecognized models are blocked
        // until their capabilities are registered in AudioConsoleModel.capabilities).
        if groupKey.hasPrefix("moduleGroup.person") && caps.channelNameChange != .supported {
            return .rejected(.consoleCapabilityMismatch)
        }
        if groupKey.hasPrefix("moduleGroup.pco") && !caps.canManageSnapshots {
            return .rejected(.consoleCapabilityMismatch)
        }
    }

    return roleValidation
}

/// Returns the moduleGroup.* key for any source node (canvas-backed or graph-only).
private func sourceGroupKey(for nodeId: UUID) -> String? {
    if let inst = graphOnlyInstance(nodeId) {
        return inst.groupKey
    }
    if let group = canvasGroup(forNodeId: nodeId) {
        return group.key
    }
    return nil
}

/// Returns human-readable names of source nodes whose links to this console
/// are now capability-mismatched (e.g. People → Qu which doesn't support channel naming).
private func capabilityMismatchedSourceNames(forConsoleNodeId nodeId: UUID, device: ExternalDeviceConfig) -> [String] {
    guard let graph = tab.graph else { return [] }
    let caps = device.consoleCapabilities
    var names = Set<String>()
    for link in graph.links where link.isEnabled {
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        guard toId == nodeId else { continue }
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        guard let groupKey = sourceGroupKey(for: fromId) else { continue }
        if groupKey.hasPrefix("moduleGroup.person") && caps.channelNameChange != .supported {
            names.insert("People")
        } else if groupKey.hasPrefix("moduleGroup.pco") && !caps.canManageSnapshots {
            names.insert("Planning Center")
        }
    }
    return names.sorted()
}

private func isPCONodeId(_ nodeId: UUID) -> Bool {
    if groupNodeId(for: "moduleGroup.pco") == nodeId {
        return true
    }
    return instanceGroupKeys(nodeId).contains("moduleGroup.pco")
}

private func receiverCandidateNodeIds(for sourceNodeId: UUID? = nil) -> [UUID] {
    let allowedReceiverRoles: Set<GraphLinkNodeRole>? = sourceNodeId.map {
        GraphLinkPolicy.allowedReceiverRoles(for: linkNodeRole(for: $0), features: graphLinkFeatureFlags)
    }
    let candidateIds = consoleNodeIds + (tab.graph?.moduleGroupNodeInstances ?? [])
        .map(\.id)
    return candidateIds.filter { candidateId in
        let role = linkNodeRole(for: candidateId)
        guard GraphLinkPolicy.canReceiveLinks(nodeRole: role, features: graphLinkFeatureFlags) else {
            return false
        }
        guard let allowedReceiverRoles else {
            return true
        }
        return allowedReceiverRoles.contains(role)
    }
}

private func receiverHitTestRect(for nodeId: UUID) -> CGRect {
    let size = nodeHitTestSize(for: nodeId)
    let nubCenter = CGPoint(
        x: nodePosition(for: nodeId).x - (size.width / 2.0) - 5,
        y: nodePosition(for: nodeId).y
    )

    let role = linkNodeRole(for: nodeId)
    let hotspotWidth: CGFloat = role == .variable ? 88 : 56
    let hotspotHeight: CGFloat = role == .variable
        ? min(max(size.height * 0.72, 132), size.height + 28)
        : min(max(size.height * 0.42, 96), size.height + 24)
    return CGRect(
        x: nubCenter.x - 18,
        y: nubCenter.y - hotspotHeight / 2.0,
        width: hotspotWidth,
        height: hotspotHeight
    )
}

private func distanceSquared(from point: CGPoint, to rect: CGRect) -> CGFloat {
    let clampedX = min(max(point.x, rect.minX), rect.maxX)
    let clampedY = min(max(point.y, rect.minY), rect.maxY)
    let dx = point.x - clampedX
    let dy = point.y - clampedY
    return dx * dx + dy * dy
}

/// Hold Option and drag from a source (module-group) node to a destination node to create a link.
/// Destinations are endpoints only (no output nub). Today: Consoles + Action nodes.
/// Returns the nearest receiver and whether the link is allowed.
private func receiverNodeHitTest(at viewPoint: CGPoint, fromNodeId: UUID? = nil) -> LinkReceiverHit? {
    let graphPointValue = graphPoint(fromViewPoint: viewPoint)
    let candidates = receiverCandidateNodeIds(for: fromNodeId)

    func nearest(_ ids: [UUID]) -> (id: UUID, dist2: CGFloat)? {
        var best: (id: UUID, dist2: CGFloat)? = nil
        for id in ids {
            let dist2 = distanceSquared(from: graphPointValue, to: receiverHitTestRect(for: id))
            if best == nil || dist2 < best!.dist2 {
                best = (id, dist2)
            }
        }
        return best
    }

    // Use a small outer snap margin around the receiver-side hotspot.
    let snapMargin: CGFloat = 12
    var best = nearest(candidates)
    if fromNodeId != nil, best.map({ $0.dist2 > snapMargin * snapMargin }) ?? true {
        // Not over a compatible receiver: report an incompatible one, so the drag turns red
        // over it and a drop says why it was refused.
        best = nearest(receiverCandidateNodeIds(for: nil).filter { !candidates.contains($0) })
    }
    if let best, best.dist2 <= snapMargin * snapMargin {
        let validation: GraphLinkValidation
        if let fromNodeId {
            validation = linkValidation(fromNodeId: fromNodeId, toReceiverNodeId: best.id)
        } else {
            validation = .allowed
        }
        return LinkReceiverHit(nodeId: best.id, validation: validation)
    }
    return nil
}

private func linkDragGestureFromSender(nodeId: UUID) -> some Gesture {
    DragGesture(minimumDistance: 6, coordinateSpace: .named("GraphSceneSpace"))
        .onChanged { value in
            #if os(macOS)
            let flags = NSEvent.modifierFlags
            let isOption = flags.contains(.option)
            #else
            let isOption = true // iOS: always allow for now (we can add a toggle later)
            #endif

            guard isOption else { return }

            if linkingFromNodeId == nil {
                linkingFromNodeId = nodeId
                linkingFromPoint = senderNubCenterPoint(nodeId: nodeId)
            }

            linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
            setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
        }
        .onEnded { value in
            defer {
                linkingFromNodeId = nil
                linkingFromPoint = nil
                linkingCurrentPoint = nil
                clearLinkHoverState()
            }

            guard let fromNode = linkingFromNodeId else { return }
            let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)

            if let hit {
                commitLinkDrop(fromNodeId: fromNode, hit: hit)
            } else {
                // Dropped on empty space: treat as "unlatch" for this sender.
                removeOutgoingLinks(fromNodeId: fromNode)
            }
        }
}

/// Drag from the source node’s output nub to a destination node (console or action) to create a link.
/// This does NOT require holding Option.
private func linkDragGestureFromSenderNub(nodeId: UUID) -> some Gesture {
    DragGesture(minimumDistance: 2, coordinateSpace: .named("GraphSceneSpace"))
        .onChanged { value in
            if linkingFromNodeId == nil {
                linkingFromNodeId = nodeId
                linkingFromPoint = senderNubCenterPoint(nodeId: nodeId)
            }

            linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
            setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
        }
        .onEnded { value in
            defer {
                linkingFromNodeId = nil
                linkingFromPoint = nil
                linkingCurrentPoint = nil
                clearLinkHoverState()
            }

            guard let fromNode = linkingFromNodeId else { return }
            let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)

            commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
        }
}

private func senderNubCenterPoint(nodeId: UUID, yOffset: CGFloat = 0) -> CGPoint {
    let center = nodePosition(for: nodeId)
    let width = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
    let nubOffset: CGFloat = 5
    return CGPoint(x: center.x + (width / 2.0) + nubOffset, y: center.y + yOffset)
}

private func handleRepeaterOutputDragChanged(nodeId: UUID, index: Int, total: Int, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentRepeaterOutputIndex = max(0, index)
        let stackSpacing: CGFloat = 14
        let nubHeight: CGFloat = 10
        let totalCount = max(1, total)
        let stackHeight = CGFloat(totalCount) * nubHeight + CGFloat(totalCount - 1) * stackSpacing
        let yOffset = -stackHeight / 2 + nubHeight / 2 + CGFloat(index) * (nubHeight + stackSpacing)
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }

    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleRepeaterOutputDragEnded(nodeId: UUID, index: Int, total: Int, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentRepeaterOutputIndex = 0
    }

    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)

    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleDelayOutputDragChanged(nodeId: UUID, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId)
    }

    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleDelayOutputDragEnded(nodeId: UUID, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
    }

    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)

    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleConditionOutputDragChanged(nodeId: UUID, branch: GraphAutomationTraversal.UtilityBranch, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentConditionOutputBranch = branch
        let yOffset: CGFloat = branch == .true ? -12 : 12
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }

    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleConditionOutputDragEnded(nodeId: UUID, branch: GraphAutomationTraversal.UtilityBranch, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentConditionOutputBranch = .`true`
    }

    currentConditionOutputBranch = branch
    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)
    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleToggleOutputDragChanged(nodeId: UUID, isOn: Bool, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentToggleOutputIsOn = isOn
        let yOffset: CGFloat = isOn ? -12 : 12
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }
    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleToggleOutputDragEnded(nodeId: UUID, isOn: Bool, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentToggleOutputIsOn = true
    }
    currentToggleOutputIsOn = isOn
    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)
    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleSequenceOutputDragChanged(nodeId: UUID, step: Int, total: Int, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentSequenceOutputStep = max(0, step)
        let stackSpacing: CGFloat = 14
        let nubHeight: CGFloat = 10
        let totalCount = max(2, total)
        let stackHeight = CGFloat(totalCount) * nubHeight + CGFloat(totalCount - 1) * stackSpacing
        let yOffset = -stackHeight / 2 + nubHeight / 2 + CGFloat(step) * (nubHeight + stackSpacing)
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }
    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleSequenceOutputDragEnded(nodeId: UUID, step: Int, total: Int, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentSequenceOutputStep = 0
    }
    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)
    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleButtonOutputDragChanged(nodeId: UUID, buttonIndex: Int, buttons: [ButtonConfig], value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentButtonOutputConfigId = buttons[buttonIndex].id
        let nodeCenter = nodePosition(for: nodeId)
        let nodeWidth = measuredNodeSizes[nodeId]?.width ?? senderNodeWidth
        let nubOffset: CGFloat = 5
        let itemHeight: CGFloat = 20
        let totalHeight = CGFloat(buttons.count) * itemHeight + CGFloat(buttons.count - 1) * 14
        let topY = nodeCenter.y - totalHeight / 2 + CGFloat(buttonIndex) * (itemHeight + 14) + itemHeight / 2
        linkingFromPoint = CGPoint(x: nodeCenter.x + nodeWidth / 2 + nubOffset, y: topY)
    }
    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleButtonOutputDragEnded(nodeId: UUID, buttonIndex: Int, buttons: [ButtonConfig], value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        currentButtonOutputConfigId = nil
        clearLinkHoverState()
    }
    guard linkingFromNodeId != nil else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: nodeId)
    commitLinkDrop(fromNodeId: nodeId, hit: hit, droppedAt: value.location)
}

private func handleSmartLightOutputDragChanged(nodeId: UUID, kind: String, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentSmartLightOutputKind = kind
        let yOffset: CGFloat
        switch kind {
        case "success":
            yOffset = -24
        case "failure":
            yOffset = 0
        default:
            yOffset = 24
        }
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }

    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleSmartLightOutputDragEnded(nodeId: UUID, kind: String, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentSmartLightOutputKind = "success"
    }

    currentSmartLightOutputKind = kind
    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)
    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func handleWordTriggerOutputDragChanged(nodeId: UUID, ruleId: UUID, ruleIndex: Int, total: Int, value: DragGesture.Value) {
    if linkingFromNodeId == nil {
        linkingFromNodeId = nodeId
        currentWordTriggerRuleId = ruleId
        let stackSpacing: CGFloat = 14
        let itemHeight: CGFloat = 20  // ZStack height (Rectangle frame), not circle diameter
        let totalCount = max(1, total)
        let stackHeight = CGFloat(totalCount) * itemHeight + CGFloat(totalCount - 1) * stackSpacing
        let yOffset = -stackHeight / 2 + itemHeight / 2 + CGFloat(ruleIndex) * (itemHeight + stackSpacing)
        linkingFromPoint = senderNubCenterPoint(nodeId: nodeId, yOffset: yOffset)
    }
    linkingCurrentPoint = graphPoint(fromViewPoint: value.location)
    setLinkHoverState(receiverNodeHitTest(at: value.location, fromNodeId: nodeId))
}

private func handleWordTriggerOutputDragEnded(nodeId: UUID, ruleId: UUID, value: DragGesture.Value) {
    defer {
        linkingFromNodeId = nil
        linkingFromPoint = nil
        linkingCurrentPoint = nil
        clearLinkHoverState()
        currentWordTriggerRuleId = UUID()
    }
    guard let fromNode = linkingFromNodeId else { return }
    let hit = receiverNodeHitTest(at: value.location, fromNodeId: fromNode)
    commitLinkDrop(fromNodeId: fromNode, hit: hit, droppedAt: value.location)
}

private func repeaterOutputLimit(for nodeId: UUID) -> Int {
    let key = nodeId.uuidString
    let fallback = DashboardGraph.RepeaterActionConfig().outputCount
    return tab.graph?.repeaterActionConfigByNodeId[key]?.outputCount ?? fallback
}

private func sequenceOutputLimit(for nodeId: UUID) -> Int {
    tab.graph?.sequenceNodeConfigByNodeId[nodeId.uuidString]?.stepCount ?? 3
}

private func connectedActionCount(from nodeId: UUID) -> Int {
    let links = tab.graph?.links ?? []
    var count = 0
    for link in links where link.isEnabled {
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        guard fromId == nodeId else { continue }
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        if isActionNodeId(toId) {
            count += 1
        }
    }
    return count
}

private func connectedConditionBranches(from nodeId: UUID) -> (trueConnected: Bool, falseConnected: Bool) {
    let links = tab.graph?.links ?? []
    let truePort = GraphAutomationTraversal.conditionOutputPortId(nodeId: nodeId, branch: .`true`)
    let falsePort = GraphAutomationTraversal.conditionOutputPortId(nodeId: nodeId, branch: .`false`)
    var trueConnected = false
    var falseConnected = false
    for link in links where link.isEnabled {
        if link.fromPortId == truePort {
            trueConnected = true
        } else if link.fromPortId == falsePort {
            falseConnected = true
        }
    }
    return (trueConnected, falseConnected)
}

private func connectedSmartLightOutputs(from nodeId: UUID) -> (success: Bool, failure: Bool, currentState: Bool) {
    let links = tab.graph?.links ?? []
    let successPort = GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "success")
    let failurePort = GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "failure")
    let currentStatePort = GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: "currentState")
    var success = false
    var failure = false
    var currentState = false
    for link in links where link.isEnabled {
        if link.fromPortId == successPort {
            success = true
        } else if link.fromPortId == failurePort {
            failure = true
        } else if link.fromPortId == currentStatePort {
            currentState = true
        }
    }
    return (success, failure, currentState)
}

private func syncAutomationRuntimeActiveTab() {
    Task { @MainActor in
        automationRuntime.setActiveTabSnapshot(tab)
    }
}

/// Returns false when no link was made (refused, or the source's outputs are all in use).
@discardableResult
private func addOrReplaceLink(fromNodeId: UUID, toReceiverNodeId: UUID) -> Bool {
    if tab.graph == nil { tab.graph = DashboardGraph() }

    guard linkValidation(fromNodeId: fromNodeId, toReceiverNodeId: toReceiverNodeId).isAllowed else {
        return false
    }

    // MVP: one link per sender->receiver pair (replace if exists)
        let fromPort: String = {
            if isRepeaterNodeId(fromNodeId) {
                let idx = max(0, min(repeaterOutputLimit(for: fromNodeId) - 1, currentRepeaterOutputIndex))
                return GraphAutomationTraversal.repeaterOutputPortId(nodeId: fromNodeId, index: idx)
            }
            if isConditionNodeId(fromNodeId) {
                return GraphAutomationTraversal.conditionOutputPortId(nodeId: fromNodeId, branch: currentConditionOutputBranch)
            }
            if isToggleNodeId(fromNodeId) {
                return GraphAutomationTraversal.toggleOutputPortId(nodeId: fromNodeId, isOn: currentToggleOutputIsOn)
            }
            if isSequenceNodeId(fromNodeId) {
                let limit = max(2, sequenceOutputLimit(for: fromNodeId))
                let step = max(0, min(limit - 1, currentSequenceOutputStep))
                return GraphAutomationTraversal.sequenceOutputPortId(nodeId: fromNodeId, step: step)
            }
            if isSmartLightNodeId(fromNodeId) {
                return GraphAutomationTraversal.smartLightOutputPortId(nodeId: fromNodeId, kind: currentSmartLightOutputKind)
            }
            if isWordTriggerNodeId(fromNodeId) {
                // Standalone word trigger nodes share the transcription node's port ID namespace.
                let canonicalId = isStandaloneWordTriggerNodeId(fromNodeId)
                    ? wordTriggerConfigNodeId
                    : fromNodeId
                return GraphAutomationTraversal.wordTriggerRulePortId(nodeId: canonicalId, ruleId: currentWordTriggerRuleId)
            }
            if isMultiButtonNodeId(fromNodeId), let configId = currentButtonOutputConfigId {
                return GraphAutomationTraversal.buttonOutputPortId(nodeId: fromNodeId, buttonConfigId: configId)
            }
            return GraphAutomationTraversal.defaultPortId(for: fromNodeId)
        }()

        let toPort = GraphAutomationTraversal.defaultPortId(for: toReceiverNodeId)

    if isRepeaterNodeId(fromNodeId) && isActionNodeId(toReceiverNodeId) {
        let limit = max(1, repeaterOutputLimit(for: fromNodeId))
        let existingLinks = tab.graph?.links.filter { link in
            let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
            let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
            return fromId == fromNodeId && isActionNodeId(toId)
        } ?? []

        let alreadyLinked = existingLinks.contains { link in
            let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
            return toId == toReceiverNodeId
        }

        if existingLinks.count >= limit && !alreadyLinked {
            return false
        }
    }

    // Keep a stable reverse index so other views/runtimes can resolve portId -> nodeId reliably.
    tab.graph?.nodeIdByPortId[fromPort] = fromNodeId
    tab.graph?.nodeIdByPortId[toPort] = toReceiverNodeId

    if let idx = tab.graph?.links.firstIndex(where: {
        $0.fromPortId == fromPort && $0.toPortId == toPort
    }) {
        tab.graph?.links[idx].isEnabled = true
        tab.graph?.nodeIdByPortId[fromPort] = fromNodeId
        tab.graph?.nodeIdByPortId[toPort] = toReceiverNodeId
        syncAutomationRuntimeActiveTab()
        return true
    }

    if isVariableNodeId(toReceiverNodeId) {
        removeIncomingLinks(toNodeId: toReceiverNodeId)
    }

    // Trigger/utility/actionWithResults sources carry events, not data — use .automation so the
    // automation traversal (downstreamConnections) can find them. Pure data flows stay .patch.
    let linkKind: LinkKind = {
        switch linkNodeRole(for: fromNodeId) {
        case .trigger, .buttonTrigger, .repeater, .delay, .condition, .merge, .actionWithResults:
            return .automation
        default:
            return .patch
        }
    }()

    let link = GraphLink(
        fromTileId: fromNodeId,
        fromPortId: fromPort,
        toTileId: toReceiverNodeId,
        toPortId: toPort,
        kind: linkKind,
        isEnabled: true,
        label: nil
    )
    if !isLinkingAddedNode {
        registerGraphUndo(actionName: "Link Nodes", before: snapshotGraphForUndo())
    }
    tab.graph?.links.append(link)
    syncAutomationRuntimeActiveTab()
    return true
}

// MARK: - Link removal helpers

private func removeOutgoingLinks(fromNodeId: UUID) {
    guard tab.graph != nil else { return }
    let fromPort = "node:\(fromNodeId.uuidString)"

    // Remove links created by either the newer port-id path or older tile-id-only path.
    let willRemove = tab.graph?.links.contains(where: { link in
        link.fromPortId == fromPort || link.fromTileId == fromNodeId
    }) ?? false

    if willRemove {
        // Avoid nested undo steps when called as part of a node delete.
        if !isBatchDeletingNodes {
            registerGraphUndo(actionName: "Unlink", before: snapshotGraphForUndo())
        }
    }

    tab.graph?.links.removeAll(where: { link in
        link.fromPortId == fromPort || link.fromTileId == fromNodeId
    })
    syncAutomationRuntimeActiveTab()
}

private func removeIncomingLinks(toNodeId: UUID) {
    guard tab.graph != nil else { return }
    let toPort = "node:\(toNodeId.uuidString)"

    // Remove links created by either the newer port-id path or older tile-id-only path.
    let willRemove = tab.graph?.links.contains(where: { link in
        link.toPortId == toPort || link.toTileId == toNodeId
    }) ?? false

    if willRemove {
        // Avoid nested undo steps when called as part of a node delete.
        if !isBatchDeletingNodes {
            registerGraphUndo(actionName: "Unlink", before: snapshotGraphForUndo())
        }
    }

    tab.graph?.links.removeAll(where: { link in
        link.toPortId == toPort || link.toTileId == toNodeId
    })

    if isVariableNodeId(toNodeId), var config = tab.graph?.variableNodeConfigByNodeId[toNodeId.uuidString] {
        config.currentTextValue = nil
        config.currentNumberValue = nil
        config.currentBooleanValue = nil
        config.lastUpdatedAt = nil
        config.sourceNodeId = nil
        tab.graph?.variableNodeConfigByNodeId[toNodeId.uuidString] = config
    }
    syncAutomationRuntimeActiveTab()
}


private func ensureLayoutForConsoleNode(_ nodeId: UUID, device: ExternalDeviceConfig) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    if tab.graph?.tileLayouts[nodeId] == nil {
        let seed = abs(device.id.uuidString.hashValue)
        let dx = CGFloat(seed % 640) - 320

        let proposed = CGPoint(x: 520 + dx, y: 120)
        let resolved = resolveInitialPlacement(for: nodeId, proposed: proposed)
        tab.graph?.tileLayouts[nodeId] = TileGraphLayout(position: resolved)
    }
}

/// Derive a stable, non-colliding graph node id for an external device id.
/// (We avoid using `device.id` directly to reduce the chance of colliding with a tile UUID.)
private func graphNodeId(forExternalDeviceId id: UUID) -> UUID {
    let data = Data(id.uuidString.utf8)
    let digest = SHA256.hash(data: data)
    // Use first 16 bytes as UUID bytes.
    let byteArray = Array(digest.prefix(16))
    var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
        (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)

    withUnsafeMutableBytes(of: &uuidBytes) { buf in
        buf.copyBytes(from: byteArray)
    }

    return UUID(uuid: uuidBytes)
}

private func stableUUID(for seed: String) -> UUID {
    if let cached = stableUUIDByKey[seed] { return cached }
    let result = Self.stableUUIDStatic(for: seed)
    stableUUIDByKey[seed] = result
    return result
}
// (pcoPositionLabel(forFullName:) removed)
// MARK: - Graph init / layout helpers

private func ensureGraphInitialized(canvasSize: CGSize) {
    if tab.graph == nil {
        tab.graph = DashboardGraph()
    }
    guard tab.graph != nil else { return }
    // Ensure expensive caches are primed early so canvas-backed nodes (especially People)
    // have members available immediately. Without this, `canvasPeopleMembers` can be empty
    // until a later graph mutation (e.g., adding a graph-only node) triggers a refresh.
    if cachedModuleGroups.isEmpty && cachedOtherTabModuleGroups.isEmpty {
        // Caches not yet primed — skip layout; .task will call us again after priming.
        return
    }
    // Ensure layouts for module-group nodes.
    let groups = allModuleGroups()
    for g in groups {
        let nodeId = boardNodeId(for: g)
        ensureLayoutForModuleGroupNode(nodeId, groupKey: g.key)
    }

    // Ensure layouts for graph-only module-group node instances
    let instances = tab.graph?.moduleGroupNodeInstances ?? []
    for inst in instances {
        ensureLayoutForModuleGroupNode(inst.id, groupKey: inst.groupKey)
    }

    // Console nodes whose console isn't set up on this computer stay, shown as "Console
    // Missing": the shared board may come from another computer, or the console may be set
    // up again. They're only removed by hand.

    for nodeId in consoleNodeIds {
        if let device = consoleDevice(forNodeId: nodeId) {
            ensureLayoutForConsoleNode(nodeId, device: device)
        }
    }
}

// MARK: - People label resolving
/// Available team names from the PCO tab (best-effort).
/// Available team names from the PCO tab (cached; avoid recomputing during SwiftUI graph updates).
private var pcoTeamOptionsFromTab: [String] {
    cachedPeopleTeamOptionsFromTab
}

private var pcoTabSelectionRefreshSignature: String {
    [
        tab.serviceTypeID ?? "",
        tab.serviceTypeName ?? "",
        tab.planID ?? "",
        tab.planTitle ?? "",
        tab.planDateLabel ?? "",
        tab.serviceTimeName ?? "",
        tab.teamName ?? ""
    ].joined(separator: "|")
}

private var pcoTeamRefreshSignature: String {
    let teamMap = (tab.pcoPositionToTeamName ?? [:])
        .sorted { lhs, rhs in
            lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
        }
        .map { "\($0.key)=\($0.value)" }
        .joined(separator: "||")
    return "\(tab.pcoSnapshotKey ?? "")|\(teamMap)"
}

private var pcoPeopleRefreshSignature: String {
    let assignments = (pcoAssignmentsDict() ?? [:])
        .sorted { lhs, rhs in
            lhs.key.localizedCaseInsensitiveCompare(rhs.key) == .orderedAscending
        }
        .map { "\($0.key)=\($0.value)" }
        .joined(separator: "||")
    return "\(tab.pcoSnapshotKey ?? "")|\(assignments)"
}

private var pcoRundownRefreshSignature: String {
    "\(tab.pcoSnapshotKey ?? "")|\(tab.pcoRundownSnapshotTitles.joined(separator: "||"))"
}

/// Teams explicitly selected in the PCO tab settings (parsed from `tab.teamName`).
/// Used as the default filter for People nodes that have no node-specific team selection saved.
private var tabTeamFilter: Set<String> {
    let raw = (tab.teamName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !raw.isEmpty, raw.lowercased() != "all" else { return [] }
    return Set(raw.components(separatedBy: "||")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty })
}

/// Recompute the PCO team options from tab state.
private func recomputePCOTeamOptionsFromTab() -> [String] {
    // Primary: the per-position team map (built from time-filtered assignments)
    let fromMap = Array(Set((tab.pcoPositionToTeamName ?? [:]).values
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }))

    // Secondary: teamName can be a single team or comma-separated list
    let fromTeamName: [String] = {
        let raw = (tab.teamName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return [] }
        if raw.lowercased() == "all" { return [] }
        if raw.contains(",") {
            return raw.split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return [raw]
    }()

    return Array(Set(fromMap + fromTeamName)).sorted()
}
/// Build people members from PCO assignments when there are no person tiles.
/// Each member title is "Position — Name" so the console assignment UI works unchanged.
/// Prefer the filtered assignment map (team-selected) when available.
private func synthesizedPeopleMembersFromPCO() -> [ModuleMember] {
    let dict: [String: String]
    if let filtered = tab.pcoPositionAssignments, !filtered.isEmpty {
        dict = filtered
    } else if let all = tab.pcoAllPositionAssignments, !all.isEmpty {
        dict = all
    } else {
        dict = [:]
    }
    guard !dict.isEmpty else { return [] }

    let teamMap = tab.pcoPositionToTeamName ?? [:]
    let positions = dict.keys.sorted()

    return positions.compactMap { posRaw in
        let pos = posRaw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pos.isEmpty else { return nil }

        let name = (dict[posRaw] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }

        let team = teamMap[pos] ?? teamMap[posRaw] ?? teamMap[pos.trimmingCharacters(in: .whitespacesAndNewlines)]
        return ModuleMember(
            tileId: tab.id,
            moduleId: stableUUID(for: "pcoPerson|\(pos)|\(name)"),
            title: "\(pos) — \(name)",
            teamName: team
        )
    }
}
private func pcoAssignmentsDict() -> [String: String]? {
    tab.pcoAllPositionAssignments ?? tab.pcoPositionAssignments
}
/// All available PCO position labels for this tab (across teams), used for console default rules.
private var allPCOPositions: [String] {
    let dict = pcoAssignmentsDict() ?? [:]
    return dict.keys
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
        .sorted()
}
/// Resolve a human display name for a person module.
/// If the module's name is empty or a placeholder ("Person"), and it has a PCO position name,
/// look up the assigned name from the tab's PCO assignment dictionaries.
private func resolvedPersonDisplayName(_ person: PersonTileModel, tileFallback: String) -> String {
    let trimmed = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, trimmed.lowercased() != "person" {
        return trimmed
    }

    if let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines), !pos.isEmpty,
       let dict = pcoAssignmentsDict() {
        // Most common: position -> name
        if let name = dict[pos], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        // Fallback: name -> position (reverse)
        if let match = dict.first(where: { $0.value == pos })?.key, !match.isEmpty {
            return match
        }
    }

    return tileFallback
}

private func resolvedPersonPositionLabel(_ person: PersonTileModel) -> String {
    let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !pos.isEmpty { return pos }
    return person.role.trimmingCharacters(in: .whitespacesAndNewlines)
}
// MARK: - Graph cache refresh (perf)
/// Schedules a refreshGraphCaches() call, coalescing multiple same-cycle requests into one.
private func scheduleGraphCacheRefresh() {
    pendingCacheRefreshWorkItem?.cancel()
    let item = DispatchWorkItem { refreshGraphCaches() }
    pendingCacheRefreshWorkItem = item
    DispatchQueue.main.async(execute: item)
}

private func cachedRundownItem(for packed: String) -> VistaPCORundownItem? {
    if let cached = rundownItemCache[packed] { return cached }
    let item = VistaPCORundownPayloadCodec.decode(from: packed)
    rundownItemCache[packed] = item
    return item
}

private func captureModuleGroupInputs() -> ModuleGroupInputs {
    let titles = resolvedPCORundownSnapshotTitles
    return ModuleGroupInputs(
        tilesSnapshot: tilesSnapshot,
        pcoPositionToTeamName: tab.pcoPositionToTeamName,
        pcoAssignmentsDict: pcoAssignmentsDict(),
        resolvedRundownTitles: titles,
        resolvedRundownItems: titles.map { cachedRundownItem(for: $0) },
        hasPCORundownModuleOnCanvas: hasPCORundownModuleOnCanvas,
        tabId: tab.id
    )
}

/// Rebuild expensive derived lists once, then reuse during view updates.
private func refreshGraphCaches() {
    let startedAt = CFAbsoluteTimeGetCurrent()
    // Module groups can be expensive (walk all tiles/modules, sort, de-dup).
    let groups = buildModuleGroups()
    cachedModuleGroups = groups
    cachedOtherTabModuleGroups = Self.otherTabModuleGroups(otherBoardTabs)

    cachedSynthesizedPeopleMembersFromPCO = synthesizedPeopleMembersFromPCO()
    // Team options are derived from tab mappings and can be large.
    cachedPeopleTeamOptionsFromTab = recomputePCOTeamOptionsFromTab()
    RelayDiagnosticsStore.shared.updateActiveGraphComposition(
        tabName: tab.name,
        canvasGroups: groups.filter(\.isCanvasBacked).map(\.key),
        graphNodeKeys: tab.graph?.moduleGroupNodeInstances.map(\.groupKey) ?? [],
        consoleNodeCount: consoleNodeIds.count,
        vistaNodeCount: isVistaIntegrationEnabled
            ? (tab.graph?.moduleGroupNodeInstances.filter { $0.groupKey == "destination.vista" }.count ?? 0)
            : 0,
        linkCount: tab.graph?.links.count ?? 0
    )
    let duration = CFAbsoluteTimeGetCurrent() - startedAt
    let graphNodeCount = tab.graph?.moduleGroupNodeInstances.count ?? 0
    let details = "groups=\(groups.count) pcoPeople=\(cachedSynthesizedPeopleMembersFromPCO.count) teamOptions=\(cachedPeopleTeamOptionsFromTab.count) graphOnlyNodes=\(graphNodeCount)"
    recordGraphPerfMetric(
        "graph.caches.refresh",
        duration: duration,
        details: details,
        slowThreshold: 0.020
    )
    incrementGraphCounter("graph.caches.refresh.calls")
}
// MARK: - Module grouping
/// Returns the packed rundown strings for the console node (supports "Title\n__KEY__:A").
/// Priority:
/// 1) If the console is linked from a Planning Center node, use that node's members (preserves keys).
/// 2) Otherwise fall back to the tab-level cached titles (`tab.pcoRundownSnapshotTitles`).
private func packedRundownSnapshotTitles(forConsoleNodeId consoleNodeId: UUID, currentGroups: [ModuleGroup]) -> [String] {
    // 1) Linked from Planning Center node?
    guard let graph = tab.graph else {
        return []
    }

    // Strict: only expose titles when a PCO node is linked to this console.
    guard isPCORundownLinked(toConsoleNodeId: consoleNodeId) else {
        return []
    }

    let toPort = "node:\(consoleNodeId.uuidString)"

    // Find a source node id that links into this console.
    // We accept either fromTileId or fromPortId because older links used tile ids.
    let inbound = graph.links.first(where: { link in
        link.isEnabled &&
        (link.toPortId == toPort || link.toTileId == consoleNodeId)
    })

    if let inbound {
        // If the source is a module group node, try to map it to a group and return its members.
        // Links always carry both `fromTileId` and `fromPortId` in our graph model.
        let fromId: UUID? = {
            // Prefer the explicit UUID on the link.
            let from = inbound.fromTileId
            if from != UUID(uuidString: "00000000-0000-0000-0000-000000000000") {
                return from
            }

            // Fallback: parse fromPortId (format "node:<UUID>")
            let pid = inbound.fromPortId
            if pid.hasPrefix("node:") {
                let raw = String(pid.dropFirst("node:".count))
                return UUID(uuidString: raw)
            }
            return nil
        }()

        if let fromId {
            // Canvas-backed Planning Center group id
            let pcoCanvasId = groupNodeId(for: "moduleGroup.pco")
            if fromId == pcoCanvasId {
                // Use the group members (these should already be packed if available).
                if let g = currentGroups.first(where: { $0.key == "moduleGroup.pco" }) {
                    let titles = g.members.map { $0.payload ?? $0.title }
                    return titles
                }
            }

            // Graph-only instances: match against moduleGroupNodeInstances
            if let inst = graph.moduleGroupNodeInstances.first(where: { $0.id == fromId && $0.groupKey == "moduleGroup.pco" }) {
                if let g = currentGroups.first(where: { $0.key == inst.groupKey }) {
                    return g.members.map { $0.payload ?? $0.title }
                }
            }
        }
    }

    // 2) Fallback: use the latest captured rundown titles when linked (even if link points to canvas PCO).
    return resolvedPCORundownSnapshotTitles
}
/// True if the current canvas snapshot contains at least one PCO rundown module.
/// Used to avoid showing stale cached rundown titles after the PCO module is removed from the canvas.
private var hasPCORundownModuleOnCanvas: Bool {
    for tile in tilesSnapshot {
        // Prefer modules list; fall back to legacy tile.kind.
        if let ms = tile.modules, !ms.isEmpty {
            if ms.contains(where: { module in
                if case .pcoRundown = module.kind { return true }
                return false
            }) {
                return true
            }
        } else {
            // legacy fallback
            if case .pcoPlaceholder = tile.kind { return true }
        }
    }
    return false
}

struct ModuleMember: Identifiable, Equatable {
    var id: UUID { moduleId }
    let tileId: UUID
    let moduleId: UUID
    let title: String
    let payload: String?
    /// Optional PCO team name (used for People node filtering)
    let teamName: String?

    init(tileId: UUID, moduleId: UUID, title: String, payload: String? = nil, teamName: String? = nil) {
        self.tileId = tileId
        self.moduleId = moduleId
        self.title = title
        self.payload = payload
        let t = teamName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.teamName = (t?.isEmpty ?? true) ? nil : t
    }
}

struct ModuleGroup: Identifiable, Equatable {
var id: String { tabId.map { "\($0.uuidString)|\(key)" } ?? key }
/// Stable key for this group (used to derive a stable node id).
let key: String
let title: String
let members: [ModuleMember]
/// True when this group is derived from the dashboard canvas (tile/module snapshot).
/// False when the node is graph-only (added/enabled in graph mode with no backing canvas modules).
let isCanvasBacked: Bool
/// Set for a group from another tab's tiles; nil for the selected tab's own groups.
var tabId: UUID? = nil
var tabName: String? = nil

/// The node id of a group from another tab. The selected tab's groups use `groupNodeId(for:)`.
var nodeId: UUID? {
    tabId.map { ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: $0, groupKey: key) }
}
}

/// Canvas-backed groups from the board's other tabs, each carrying its tab, as the
/// selected tab's own are built (`buildGroups`). Planning Center rundown items and team
/// lookups come from the selected tab, so they aren't repeated for other tabs.
static func otherTabModuleGroups(_ boardTabs: [GraphBoardTab]) -> [ModuleGroup] {
    boardTabs.flatMap { boardTab -> [ModuleGroup] in
        let inputs = ModuleGroupInputs(
            tilesSnapshot: boardTab.tiles,
            pcoPositionToTeamName: nil,
            pcoAssignmentsDict: nil,
            resolvedRundownTitles: [],
            resolvedRundownItems: [],
            hasPCORundownModuleOnCanvas: false,
            tabId: boardTab.id
        )
        return buildGroups(from: inputs)
            .filter(\.isCanvasBacked)
            .map { group in
                var labelled = group
                labelled.tabId = boardTab.id
                labelled.tabName = boardTab.name
                return labelled
            }
    }
}

private struct GroupBucket {
    var title: String
    var members: [ModuleMember]
    var isCanvasBacked: Bool
}

/// Replaces the anonymous (key:title:memberTitle:) return tuple from describeModuleForGrouping.
/// Named struct eliminates Swift runtime TupleCacheEntry metadata lookups on both main and background threads.
private struct ModuleDescription {
    let key: String
    let title: String
    let memberTitle: String
}

/// Pre-computed sort key paired with its member — avoids anonymous tuple TupleCacheEntry pressure in buildGroups.
private struct KeyedMember {
    let sortKey: String
    let member: ModuleMember
}

/// Replaces (title: String, key: String?) return tuple from unpackLegacyRundownTitleAndKey.
private struct LegacyRundownUnpack {
    let title: String
    let key: String?
}

/// Value-typed snapshot of inputs needed to build module groups off the main thread.
private struct ModuleGroupInputs {
    let tilesSnapshot: [DashboardTileModel]
    let pcoPositionToTeamName: [String: String]?
    let pcoAssignmentsDict: [String: String]?
    let resolvedRundownTitles: [String]
    /// Pre-decoded rundown items parallel to resolvedRundownTitles.
    /// Populated by captureModuleGroupInputs() using rundownItemCache so buildGroups()
    /// never allocates a JSONDecoder or NSMutableDictionary in the hot path.
    let resolvedRundownItems: [VistaPCORundownItem?]
    let hasPCORundownModuleOnCanvas: Bool
    let tabId: UUID
}

/// Builds group nodes from all modules in this tab, grouped by module kind.
/// MVP grouping:
/// - Person modules: all `.person` modules across all tiles
/// - Shure: all `.shureWireless`
/// - Sennheiser: all `.sennheiserWireless`
/// - PCO: all `.pcoRundown`
/// - Time and the other kinds `ModuleGraphNodeCatalog` gives a node likewise
private func buildModuleGroups() -> [ModuleGroup] {
    let startedAt = CFAbsoluteTimeGetCurrent()
    let groups = Self.buildGroups(from: captureModuleGroupInputs())
    let duration = CFAbsoluteTimeGetCurrent() - startedAt
    let memberCount = groups.reduce(0) { $0 + $1.members.count }
    let details = "tiles=\(tilesSnapshot.count) groups=\(groups.count) members=\(memberCount)"
    recordGraphPerfMetric("graph.moduleGroups.build", duration: duration, details: details, slowThreshold: 0.020)
    incrementGraphCounter("graph.moduleGroups.build.calls")
    return groups
}

nonisolated private static func stableUUIDStatic(for seed: String) -> UUID {
    let digest = SHA256.hash(data: Data(seed.utf8))
    let byteArray = Array(digest.prefix(16))
    var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
        (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    withUnsafeMutableBytes(of: &uuidBytes) { buf in buf.copyBytes(from: byteArray) }
    return UUID(uuid: uuidBytes)
}

private static func unpackLegacyRundownTitleAndKeyStatic(from raw: String) -> LegacyRundownUnpack {
    if let payload = VistaPCORundownPayloadCodec.decode(from: raw) {
        return LegacyRundownUnpack(title: payload.title, key: payload.keyName)
    }
    return LegacyRundownUnpack(title: raw.trimmingCharacters(in: .whitespacesAndNewlines), key: nil)
}

nonisolated private static func resolvedPersonDisplayNameStatic(_ person: PersonTileModel, tileFallback: String, pcoAssignmentsDict: [String: String]?) -> String {
    let trimmed = person.name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty, trimmed.lowercased() != "person" {
        return trimmed
    }
    if let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines), !pos.isEmpty,
       let dict = pcoAssignmentsDict {
        if let name = dict[pos], !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let match = dict.first(where: { $0.value == pos })?.key, !match.isEmpty {
            return match
        }
    }
    return tileFallback
}

nonisolated private static func resolvedPersonPositionLabelStatic(_ person: PersonTileModel) -> String {
    let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !pos.isEmpty { return pos }
    return person.role.trimmingCharacters(in: .whitespacesAndNewlines)
}

nonisolated private static func resolvedPersonTeamNameStatic(_ person: PersonTileModel, pcoPositionToTeamName: [String: String]?) -> String {
    if let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !pos.isEmpty,
       let mapped = pcoPositionToTeamName?[pos] {
        let t = mapped.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
    }
    return person.pcoTeamName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

private static func describeModuleForGroupingStatic(module: DashboardModuleModel, tileName: String, pcoAssignmentsDict: [String: String]?, pcoPositionToTeamName: [String: String]?) -> ModuleDescription {
    // Which modules get a node lives in ModuleGraphNodeCatalog; this only adds titles.
    guard let key = ModuleGraphNodeCatalog.nodeKey(for: module.kind) else {
        return ModuleDescription(key: "", title: "", memberTitle: "")
    }
    switch module.kind {
    case .person(let personModel):
        let fullName = resolvedPersonDisplayNameStatic(personModel, tileFallback: tileName, pcoAssignmentsDict: pcoAssignmentsDict)
        let position = resolvedPersonPositionLabelStatic(personModel)
        let label = position.isEmpty ? fullName : "\(position) — \(fullName)"
        let team = resolvedPersonTeamNameStatic(personModel, pcoPositionToTeamName: pcoPositionToTeamName)
        let packed = team.isEmpty ? label : (label + "\n__TEAM__:" + team)
        return ModuleDescription(key: key, title: "People", memberTitle: packed)
    case .shureWireless:
        return ModuleDescription(key: key, title: "Shure Wireless", memberTitle: tileName)
    case .shureOverview:
        return ModuleDescription(key: key, title: "Shure Overview", memberTitle: tileName)
    case .sennheiserWireless:
        return ModuleDescription(key: key, title: "Sennheiser Wireless", memberTitle: tileName)
    case .youtubeStreamMonitor:
        return ModuleDescription(key: key, title: "YouTube Stream Monitor", memberTitle: tileName)
    case .pcoRundown:
        return ModuleDescription(key: key, title: "Planning Center", memberTitle: "Rundown")
    case .pcoTeamAssignments:
        return ModuleDescription(key: key, title: "Planning Center", memberTitle: "Team Assignments")
    case .time:
        return ModuleDescription(key: key, title: "Time", memberTitle: tileName)
    case .timecode:
        return ModuleDescription(key: key, title: "Timecode", memberTitle: tileName)
    case .resolume:
        return ModuleDescription(key: key, title: "Resolume", memberTitle: tileName)
    case .dbReader:
        return ModuleDescription(key: key, title: "dB Threshold", memberTitle: tileName)
    case .liveTranscription:
        return ModuleDescription(key: key, title: "Word Trigger", memberTitle: tileName)
    case .rosterTeamAssignments, .rosterPicker, .text, .image, .document, .ndi, .webpage, .separator,
         .dawTransport, .proPresenter, .button, .rta, .spectrograph, .consoleMeters, .klangCue, .pcoLive, .musicPlayer, .unsupported:
        // The catalog gives these no node, so the guard above has already returned.
        return ModuleDescription(key: "", title: "", memberTitle: "")
    }
}

private static func buildGroups(from inputs: ModuleGroupInputs) -> [ModuleGroup] {
    var buckets: [String: GroupBucket] = [:]
    for tile in inputs.tilesSnapshot {
        let tileDisplay = tile.name.isEmpty ? "Tile" : tile.name
        let modules: [DashboardModuleModel]
        if let ms = tile.modules, !ms.isEmpty {
            modules = ms
        } else {
            switch tile.kind {
            case .person(let personModel):
                modules = [DashboardModuleModel(kind: .person(personModel), order: 0)]
            case .time:
                modules = [DashboardModuleModel(kind: .time, order: 0, timeConfig: TimeModuleConfig.default())]
            case .pcoPlaceholder:
                modules = [DashboardModuleModel(kind: .pcoRundown, order: 0)]
            default:
                modules = []
            }
        }
        for module in modules {
            let desc = describeModuleForGroupingStatic(
                module: module,
                tileName: tileDisplay,
                pcoAssignmentsDict: inputs.pcoAssignmentsDict,
                pcoPositionToTeamName: inputs.pcoPositionToTeamName
            )
            let key = desc.key
            let title = desc.title
            let memberTitle = desc.memberTitle
            guard !key.isEmpty else { continue }
            var titleText = memberTitle
            var teamName: String? = nil
            if let range = memberTitle.range(of: "\n__TEAM__:") {
                titleText = String(memberTitle[..<range.lowerBound])
                let teamPart = String(memberTitle[range.upperBound...])
                let t = teamPart.trimmingCharacters(in: .whitespacesAndNewlines)
                teamName = t.isEmpty ? nil : t
            }
            if key == "moduleGroup.person" {
                let pos = titleText.components(separatedBy: " — ").first?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !pos.isEmpty, let mapped = inputs.pcoPositionToTeamName?[pos] {
                    let t = mapped.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !t.isEmpty { teamName = t }
                }
            }
            let member = ModuleMember(tileId: tile.id, moduleId: module.id, title: titleText, teamName: teamName)
            if buckets[key] == nil {
                // Any group discovered from the frozen tile snapshot is canvas-backed.
                buckets[key] = GroupBucket(title: title, members: [], isCanvasBacked: true)
            } else {
                buckets[key]!.isCanvasBacked = true
            }
            buckets[key]!.members.append(member)
        }
    }
    if !inputs.resolvedRundownTitles.isEmpty {
        // resolvedRundownItems is pre-decoded by captureModuleGroupInputs() — zero JSONDecoder allocations here.
        let members: [ModuleMember] = zip(inputs.resolvedRundownTitles, inputs.resolvedRundownItems).map { (packed, preDecoded) in
            let uuid = stableUUIDStatic(for: "pcoRundownTitle|\(packed)")
            let title = preDecoded?.title ?? unpackLegacyRundownTitleAndKeyStatic(from: packed).title
            return ModuleMember(
                tileId: inputs.tabId,
                moduleId: uuid,
                title: title,
                payload: packed
            )
        }
        buckets["moduleGroup.pco"] = GroupBucket(
            title: "Planning Center",
            members: members,
            isCanvasBacked: inputs.hasPCORundownModuleOnCanvas
        )
    }
    var groups: [ModuleGroup] = buckets.map { (key, value) in
        var members = value.members
        if key != "moduleGroup.pco" {
            // Pre-compute sort keys once per member (O(N)) using named struct to avoid TupleCacheEntry pressure.
            // \u{0000} separator is safe because member titles never contain null bytes.
            let keyed = members.map { m in
                KeyedMember(sortKey: m.title + "\u{0000}" + m.moduleId.uuidString, member: m)
            }
            members = keyed.sorted { $0.sortKey < $1.sortKey }.map(\.member)
            var seen = Set<String>()
            members = members.filter { seen.insert($0.title).inserted }
        }
        return ModuleGroup(key: key, title: value.title, members: members, isCanvasBacked: value.isCanvasBacked)
    }
    groups.sort { $0.title < $1.title }
    return groups
}

private func unpackLegacyRundownTitleAndKey(from raw: String) -> LegacyRundownUnpack {
    if let payload = VistaPCORundownPayloadCodec.decode(from: raw) {
        return LegacyRundownUnpack(title: payload.title, key: payload.keyName)
    }
    return LegacyRundownUnpack(title: raw.trimmingCharacters(in: .whitespacesAndNewlines), key: nil)
}

private func resolvedPersonTeamName(_ person: PersonTileModel) -> String {
    // Prefer authoritative mapping: position -> team.
    if let pos = person.pcoPositionName?.trimmingCharacters(in: .whitespacesAndNewlines),
       !pos.isEmpty,
       let mapped = tab.pcoPositionToTeamName?[pos] {
        let t = mapped.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty { return t }
    }

    // Fallback: whatever is currently stored on the person model.
    return person.pcoTeamName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
}

private func ensureLayoutForModuleGroupNode(_ nodeId: UUID, groupKey: String) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    if tab.graph?.tileLayouts[nodeId] == nil {
        let seed = abs(groupKey.hashValue)
        let dy = CGFloat(seed % 520) - 260

        let proposed = CGPoint(x: 220, y: 320 + dy)
        let resolved = resolveInitialPlacement(for: nodeId, proposed: proposed)
        tab.graph?.tileLayouts[nodeId] = TileGraphLayout(position: resolved)
    }
}

/// Stable node id for a module group key (derived from tab id + group key).
private func groupNodeId(for groupKey: String) -> UUID {
    let data = Data((tab.id.uuidString + "|" + groupKey).utf8)
    let digest = SHA256.hash(data: data)
    let byteArray = Array(digest.prefix(16))
    var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
        (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    withUnsafeMutableBytes(of: &uuidBytes) { buf in
        buf.copyBytes(from: byteArray)
    }
    return UUID(uuid: uuidBytes)
}

/// Current position including any live drag. Safe to call anywhere: the store read is
/// untracked. Don't use it for on-screen placement (it won't follow a drag); use
/// `nodePositioner(_:)` for that.
private func nodePosition(for tileId: UUID) -> CGPoint {
    if let transient = interaction.untrackedDragPosition(for: tileId) { return transient }
    return persistedNodePosition(for: tileId)
}

/// Committed position from `tab.graph`. Never mutates the graph, so it's safe in body.
private func persistedNodePosition(for tileId: UUID) -> CGPoint {
    tab.graph?.tileLayouts[tileId]?.position.cgPoint ?? .zero
}

/// Places a node view at its position and follows live drags without re-running this body.
/// Use as `.modifier(nodePositioner(nodeId))` in place of `.position(...)`.
private func nodePositioner(_ nodeId: UUID) -> GraphNodePositioner {
    GraphNodePositioner(
        nodeId: nodeId,
        persistedPosition: persistedNodePosition(for: nodeId),
        store: interaction
    )
}

/// Commits several node positions in one graph write (one re-render and one autosave
/// instead of one per node), then drops their live drag positions.
private func setNodePositions(_ positions: [UUID: CGPoint]) {
    guard !positions.isEmpty else { return }
    var graph = tab.graph ?? DashboardGraph()
    for (id, p) in positions {
        var layout = graph.tileLayouts[id] ?? TileGraphLayout(position: .zero)
        layout.position = CGPointCodable(p)
        graph.tileLayouts[id] = layout
    }
    tab.graph = graph
    interaction.clearDragPositions(Array(positions.keys))
}

private func setNodePosition(_ p: CGPoint, for tileId: UUID) {
    if tab.graph == nil { tab.graph = DashboardGraph() }
    var layout = tab.graph?.tileLayouts[tileId] ?? TileGraphLayout(position: .zero)
    layout.position = CGPointCodable(p)
    tab.graph?.tileLayouts[tileId] = layout
    interaction.setDragPosition(nil, for: tileId)
}

// MARK: - Collision avoidance (prevent nodes overlapping)

private var allVisibleGraphNodeIds: [UUID] {
    var ids: [UUID] = []

    // Canvas-backed module group nodes
    let groups = allModuleGroups()
    ids.append(contentsOf: groups.map { boardNodeId(for: $0) })

    // Graph-only module group node instances
    if let graph = tab.graph {
        ids.append(contentsOf: graph.moduleGroupNodeInstances
            .filter { isVistaIntegrationEnabled || $0.groupKey != "destination.vista" }
            .map { $0.id })
    }

    // Console nodes
    ids.append(contentsOf: consoleNodeIds)

    let hidden = hiddenGraphNodeIds

    // De-dup
    var seen = Set<UUID>()
    return ids.filter { seen.insert($0).inserted && !hidden.contains($0) }
}

/// Size used for hit-testing (marquee selection + "started over a node" checks).
private func nodeHitTestSize(for nodeId: UUID) -> CGSize {
    if let measured = measuredNodeSizes[nodeId], measured.width > 1, measured.height > 1 {
        return CGSize(width: measured.width + 8, height: measured.height + 8)
    }

    if isConsoleNodeId(nodeId) {
        return CGSize(width: consoleNodeWidth, height: 320)
    }
    return CGSize(width: senderNodeWidth, height: 300)
}

/// Size used for collision avoidance only ("nodes can’t sit on top of each other").
/// Slightly smaller than hit-testing so layout feels less conservative.
private func nodeCollisionSize(for nodeId: UUID) -> CGSize {
    if let measured = measuredNodeSizes[nodeId], measured.width > 1, measured.height > 1 {
        return CGSize(width: max(1, measured.width - 8),
                      height: max(1, measured.height - 8))
    }

    // fallback until first measurement arrives
    if isConsoleNodeId(nodeId) {
        return CGSize(width: max(1, consoleNodeWidth - 24), height: 280)
    }
    return CGSize(width: max(1, senderNodeWidth - 32), height: 260)
}

private func nodeRect(center: CGPoint, size: CGSize) -> CGRect {
    CGRect(
        x: center.x - size.width / 2.0,
        y: center.y - size.height / 2.0,
        width: size.width,
        height: size.height
    )
}

private func marqueeRectInGraphSpace() -> CGRect? {
    guard let rectView = marqueeRectInViewSpace() else { return nil }
    let startGraph = graphPoint(fromViewPoint: CGPoint(x: rectView.minX, y: rectView.minY))
    let endGraph = graphPoint(fromViewPoint: CGPoint(x: rectView.maxX, y: rectView.maxY))
    return CGRect(
        x: min(startGraph.x, endGraph.x),
        y: min(startGraph.y, endGraph.y),
        width: max(1, abs(endGraph.x - startGraph.x)),
        height: max(1, abs(endGraph.y - startGraph.y))
    )
}

private func marqueeRectInViewSpace() -> CGRect? {
    guard let s = marqueeStart, let c = marqueeCurrent else { return nil }
    let x0 = min(s.x, c.x)
    let y0 = min(s.y, c.y)
    let x1 = max(s.x, c.x)
    let y1 = max(s.y, c.y)
    return CGRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
}

private func nodesIntersectingMarquee(_ rect: CGRect) -> Set<UUID> {
    var hits = Set<UUID>()
    for id in allVisibleGraphNodeIds {
        let center = nodePosition(for: id)
        let r = nodeRect(center: center, size: nodeHitTestSize(for: id))
        if r.intersects(rect) {
            hits.insert(id)
        }
    }
    return hits
}

private func clearMarquee() {
    isMarqueeSelecting = false
    marqueeStart = nil
    marqueeCurrent = nil
}
/// When spawning a node for the first time, nudge it away from existing nodes so we don't start overlapped.
private func resolveInitialPlacement(for nodeId: UUID, proposed: CGPoint) -> CGPoint {
    let padding: CGFloat = 4
    var p = proposed
    let size = nodeCollisionSize(for: nodeId)
    // Built once: the node list doesn't change while this runs.
    let otherIds = allVisibleGraphNodeIds

    // Try a few nudges; prefer moving down.
    for _ in 0..<40 {
        let rect = nodeRect(center: p, size: size)

        var collided = false
        for otherId in otherIds where otherId != nodeId {
            let otherCenter = nodePosition(for: otherId)
            let otherSize = nodeCollisionSize(for: otherId)
            let otherRect = nodeRect(center: otherCenter, size: otherSize)
                .insetBy(dx: -padding, dy: -padding)

            if rect.intersects(otherRect) {
                collided = true
                p.y += max(18, otherSize.height * 0.22)
                break
            }
        }

        if !collided { break }
    }

    return p
}
/// Push `movedNodeId` out of overlaps with all other nodes.
/// We only move the dragged node (not all nodes), which keeps the layout stable.
private func resolveCollisionsForMovedNode(_ movedNodeId: UUID, startingAt start: CGPoint) -> CGPoint {
    let padding: CGFloat = 4
    var p = start

    let movedSize = nodeCollisionSize(for: movedNodeId)
    // Built once: the node list doesn't change while this runs.
    let otherIds = allVisibleGraphNodeIds

    // Iterate a few times in case we collide with multiple nodes.
    for _ in 0..<12 {
        var moved = false
        let movedRect = nodeRect(center: p, size: movedSize)

        for otherId in otherIds where otherId != movedNodeId {
            let otherCenter = nodePosition(for: otherId)
            let otherSize = nodeCollisionSize(for: otherId)
            let otherRect = nodeRect(center: otherCenter, size: otherSize)

            // If rectangles overlap (with padding), push out along the axis of least penetration.
            let expandedOther = otherRect.insetBy(dx: -padding, dy: -padding)
            if movedRect.intersects(expandedOther) {
                let ix = min(movedRect.maxX, expandedOther.maxX) - max(movedRect.minX, expandedOther.minX)
                let iy = min(movedRect.maxY, expandedOther.maxY) - max(movedRect.minY, expandedOther.minY)

                if ix > 0, iy > 0 {
                    // Move away from other, choosing the smallest correction axis.
                    let dx = (p.x >= otherCenter.x) ? (ix + 0.5) : -(ix + 0.5)
                    let dy = (p.y >= otherCenter.y) ? (iy + 0.5) : -(iy + 0.5)

                    if ix < iy {
                        p.x += dx
                    } else {
                        p.y += dy
                    }
                    moved = true
                    break
                }
            }
        }

        if !moved { break }
    }

    return p
}

// MARK: - Dragging

private func nodeDragGesture(tileId: UUID) -> some Gesture {
    // Use GraphSpace so drag math stays consistent with our stored graph positions.
    // 4pt so click jitter doesn't move the node and dirty the document.
    DragGesture(minimumDistance: 4, coordinateSpace: .named("GraphSceneSpace"))
        .onChanged { value in
            #if os(macOS)
            if NSEvent.modifierFlags.contains(.option) { return }
            #endif
            if linkingFromNodeId != nil { return }
            if !isNodeDragging {
                isNodeDragging = true
                if isMarqueeSelecting {
                    clearMarquee()
                }
            }
            // If the previous marquee somehow got stuck, reset it.
            if isMarqueeSelecting && marqueeStart == nil {
                clearMarquee()
            }
            // Base position in graph-space
            let start = dragStartByTileId[tileId] ?? nodePosition(for: tileId)
            if dragStartByTileId[tileId] == nil {
                dragStartByTileId[tileId] = start
                // Dragging a node that's part of a multi-selection moves the whole selection.
                if selectedGraphNodeIds.count > 1, selectedGraphNodeIds.contains(tileId) {
                    let hidden = hiddenGraphNodeIds
                    var companions: [UUID: CGPoint] = [:]
                    for id in selectedGraphNodeIds where id != tileId && !hidden.contains(id) {
                        companions[id] = nodePosition(for: id)
                    }
                    dragCompanionStartsByTileId = companions
                } else {
                    dragCompanionStartsByTileId = [:]
                }
                wireInsertDragNodeId = dragCompanionStartsByTileId.isEmpty && !graphNodeHasLinks(tileId) ? tileId : nil
            }

            let safeZoom = max(0.0001, zoom)
            let startViewPoint = CGPoint(
                x: (start.x * safeZoom) + pan.width,
                y: (start.y * safeZoom) + pan.height
            )

            if dragGrabOffsetByTileId[tileId] == nil {
                dragGrabOffsetByTileId[tileId] = CGPoint(
                    x: value.startLocation.x - startViewPoint.x,
                    y: value.startLocation.y - startViewPoint.y
                )
            }

            let grab = dragGrabOffsetByTileId[tileId] ?? .zero
            let desiredViewPoint = CGPoint(
                x: value.location.x - grab.x,
                y: value.location.y - grab.y
            )
            let newPos = graphPoint(fromViewPoint: desiredViewPoint)

            var updates: [UUID: CGPoint] = [tileId: newPos]
            let dx = newPos.x - start.x
            let dy = newPos.y - start.y
            for (id, companionStart) in dragCompanionStartsByTileId {
                updates[id] = CGPoint(x: companionStart.x + dx, y: companionStart.y + dy)
            }
            interaction.setDragPositions(updates)

            // Light up the wire the node would be inserted into on release.
            if wireInsertDragNodeId == tileId {
                interaction.setHoveredLinkId(wireInsertCandidate(nodeId: tileId, dropViewPoint: value.location))
            }
        }
        .onEnded { value in
            if isNodeDragging {
                isNodeDragging = false
            }
            let movedIds = [tileId] + Array(dragCompanionStartsByTileId.keys)
            var finalPositions: [UUID: CGPoint] = [:]
            for id in movedIds {
                finalPositions[id] = nodePosition(for: id)
            }
            let moved = finalPositions.contains { id, position in
                !graphCGPointApproximatelyEqual(persistedNodePosition(for: id), position)
            }
            let insertLinkId = wireInsertDragNodeId == tileId
                ? wireInsertCandidate(nodeId: tileId, dropViewPoint: value.location)
                : nil
            if wireInsertDragNodeId == tileId {
                interaction.setHoveredLinkId(nil)
            }
            if moved {
                // One undo step per drag, the insert included.
                finalizePendingGraphEditUndo()
                let before = snapshotGraphForUndo()
                setNodePositions(finalPositions)
                if let insertLinkId, insertNode(tileId, intoLink: insertLinkId) {
                    registerGraphUndo(actionName: "Insert Node", before: before)
                } else {
                    registerGraphUndo(actionName: movedIds.count == 1 ? "Move Node" : "Move Nodes", before: before)
                }
            } else {
                interaction.clearDragPositions(movedIds)
            }

            dragStartByTileId[tileId] = nil
            dragGrabOffsetByTileId[tileId] = nil
            dragCompanionStartsByTileId = [:]
            wireInsertDragNodeId = nil
        }
}

// MARK: - Insert a node into a wire

private func graphNodeHasLinks(_ nodeId: UUID) -> Bool {
    (tab.graph?.links ?? []).contains { link in
        (nodeIdFromPortId(link.fromPortId) ?? link.fromTileId) == nodeId
            || (nodeIdFromPortId(link.toPortId) ?? link.toTileId) == nodeId
    }
}

/// The wire under the pointer (else under the dragged node's centre) that `nodeId` could
/// sit in: a link from A to B where A may feed the node and the node may feed B.
private func wireInsertCandidate(nodeId: UUID, dropViewPoint: CGPoint) -> UUID? {
    let center = nodePosition(for: nodeId)
    let centerInView = CGPoint(x: center.x * zoom + pan.width, y: center.y * zoom + pan.height)
    guard let linkId = graphLinkHit(atViewPoint: dropViewPoint) ?? graphLinkHit(atViewPoint: centerInView),
          let link = tab.graph?.links.first(where: { $0.id == linkId }) else { return nil }
    let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
    let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
    guard fromId != nodeId, toId != nodeId,
          linkValidation(fromNodeId: fromId, toReceiverNodeId: nodeId).isAllowed else { return nil }
    return linkId
}

/// Replaces link A→B with A→node (keeping A's output, e.g. a condition's branch) and
/// node→B. Leaves the graph as it was and returns false if node→B isn't allowed. The
/// caller records the undo step.
private func insertNode(_ nodeId: UUID, intoLink linkId: UUID) -> Bool {
    guard let graphBefore = tab.graph,
          let index = graphBefore.links.firstIndex(where: { $0.id == linkId }) else { return false }
    let link = graphBefore.links[index]
    let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId

    let nodePort = GraphAutomationTraversal.defaultPortId(for: nodeId)
    tab.graph?.links[index] = GraphLink(
        fromTileId: link.fromTileId,
        fromPortId: link.fromPortId,
        toTileId: nodeId,
        toPortId: nodePort,
        kind: link.kind,
        isEnabled: link.isEnabled,
        label: link.label
    )
    tab.graph?.nodeIdByPortId[nodePort] = nodeId

    // The node's default output (the `current*` port choices are at their defaults here).
    isLinkingAddedNode = true
    let linked = addOrReplaceLink(fromNodeId: nodeId, toReceiverNodeId: toId)
    isLinkingAddedNode = false
    guard linked else {
        tab.graph = graphBefore
        return false
    }
    syncAutomationRuntimeActiveTab()
    return true
}

// MARK: - Viewport transforms

private func graphPoint(fromViewPoint viewPoint: CGPoint) -> CGPoint {
    let safeZoom = zoom == 0 ? 1.0 : zoom
    return CGPoint(
        x: (viewPoint.x - pan.width) / safeZoom,
        y: (viewPoint.y - pan.height) / safeZoom
    )
}

private func visibleGraphRect(viewSize: CGSize) -> CGRect {
    let safeZoom = max(0.0001, zoom)
    // Convert the on-screen view rect into graph-space by reversing the current pan/zoom.
    let x0 = (0 - pan.width) / safeZoom
    let y0 = (0 - pan.height) / safeZoom
    let x1 = (viewSize.width - pan.width) / safeZoom
    let y1 = (viewSize.height - pan.height) / safeZoom
    return CGRect(
        x: min(x0, x1),
        y: min(y0, y1),
        width: abs(x1 - x0),
        height: abs(y1 - y0)
    )
}

private func clampZoom(_ z: CGFloat) -> CGFloat {
    // Keep conservative bounds; tweak to match your gesture limits if different.
    min(max(z, 0.25), 2.5)
}

/// Menu zoom: steps about the viewport centre like the zoom buttons; Actual Size matches
/// the zoom controls' Actual Size (100%, graph centred).
private func applyGraphZoomCommand(_ command: ViewportZoomCommand, viewSize: CGSize) {
    switch command {
    case .actualSize:
        centerGraphBounds(in: viewSize, zoomLevel: 1.0)
    case .zoomIn, .zoomOut:
        guard let target = command.applied(
            zoom: zoom,
            pan: pan,
            contentSize: .zero,
            viewportSize: viewSize,
            range: 0.25...2.5
        ) else { return }
        zoom = target.zoom
        pan = target.pan
    }
}

private func graphContentBounds() -> CGRect? {
    let nodeRects = allVisibleGraphNodeIds.map { nodeId in
        nodeRect(center: nodePosition(for: nodeId), size: nodeHitTestSize(for: nodeId))
    }

    guard let firstRect = nodeRects.first else { return nil }

    return nodeRects.dropFirst().reduce(firstRect) { partialResult, rect in
        partialResult.union(rect)
    }
}

private func centerGraphBounds(in viewSize: CGSize, zoomLevel: CGFloat) {
    let targetZoom = clampZoom(zoomLevel)

    guard let bounds = graphContentBounds(),
          viewSize.width > 0,
          viewSize.height > 0
    else {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
            zoom = targetZoom
            pan = .zero
        }
        return
    }

    let screenCenter = CGPoint(x: viewSize.width / 2.0, y: viewSize.height / 2.0)
    let graphCenter = CGPoint(x: bounds.midX, y: bounds.midY)
    let targetPan = CGSize(
        width: screenCenter.x - (graphCenter.x * targetZoom),
        height: screenCenter.y - (graphCenter.y * targetZoom)
    )

    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
        zoom = targetZoom
        pan = targetPan
    }
}

private func fitGraphToViewport(_ viewSize: CGSize) {
    guard let bounds = graphContentBounds(),
          bounds.width > 0,
          bounds.height > 0,
          viewSize.width > 0,
          viewSize.height > 0
    else {
        centerGraphBounds(in: viewSize, zoomLevel: 1.0)
        return
    }

    let paddedBounds = bounds.insetBy(dx: -48, dy: -48)
    let scaleX = viewSize.width / max(1, paddedBounds.width)
    let scaleY = viewSize.height / max(1, paddedBounds.height)
    let targetZoom = clampZoom(min(scaleX, scaleY))
    let screenCenter = CGPoint(x: viewSize.width / 2.0, y: viewSize.height / 2.0)
    let graphCenter = CGPoint(x: paddedBounds.midX, y: paddedBounds.midY)
    let targetPan = CGSize(
        width: screenCenter.x - (graphCenter.x * targetZoom),
        height: screenCenter.y - (graphCenter.y * targetZoom)
    )

    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
        zoom = targetZoom
        pan = targetPan
    }
}

private func revealNodeIfNeeded(nodeId: UUID, viewSize: CGSize) {
    let nodeCenter = nodePosition(for: nodeId)
    let size = nodeHitTestSize(for: nodeId)

    // Give the node a little breathing room so it isn't edge-clipped.
    let nodeRect = nodeRect(center: nodeCenter, size: size).insetBy(dx: -24, dy: -24)

    let visible = visibleGraphRect(viewSize: viewSize)

    // Already visible? nothing to do.
    if visible.contains(nodeRect) { return }

    // Target is union of current view + new node.
    let target = visible.union(nodeRect)

    let scaleX = viewSize.width / max(1, target.width)
    let scaleY = viewSize.height / max(1, target.height)
    let targetZoom = clampZoom(min(scaleX, scaleY) * 0.95) // margin

    let targetCenter = CGPoint(x: target.midX, y: target.midY)
    let screenCenter = CGPoint(x: viewSize.width / 2.0, y: viewSize.height / 2.0)

    // pan is applied after scale: screen = graph*zoom + pan
    let newPan = CGSize(
        width: screenCenter.x - (targetCenter.x * targetZoom),
        height: screenCenter.y - (targetCenter.y * targetZoom)
    )

    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
        zoom = targetZoom
        pan = newPan
    }
}
private func pruneGraphStateForRemovedCanvasNodes(currentGroups: [ModuleGroup]) {
    guard tab.graph != nil else { return }

    // During Graph <-> Canvas transitions, group building can be transiently empty.
    // Never treat empty as "everything removed" or we'll wipe links/layouts.
    guard !currentGroups.isEmpty else { return }

    // Only prune canvas-backed nodes.
    let visibleCanvasKeys = Set(currentGroups.filter { $0.isCanvasBacked }.map { $0.key })
    guard !visibleCanvasKeys.isEmpty else { return }

    // Candidate keys: visible keys + known addable keys
    let candidateKeys = Set(currentGroups.map { $0.key }).union(Set(addableGroups.map { $0.id }))

    for key in candidateKeys {
        if visibleCanvasKeys.contains(key) { continue }

        let nodeId = groupNodeId(for: key)
        let port = "node:\(nodeId.uuidString)"

        let hasLayout = tab.graph?.tileLayouts[nodeId] != nil
        let hasLinks = tab.graph?.links.contains(where: { link in
            link.fromTileId == nodeId || link.toTileId == nodeId ||
            link.fromPortId == port || link.toPortId == port
        }) ?? false

        guard hasLayout || hasLinks else { continue }

        tab.graph?.tileLayouts.removeValue(forKey: nodeId)
        tab.graph?.links.removeAll(where: { link in
            link.fromTileId == nodeId || link.toTileId == nodeId ||
            link.fromPortId == port || link.toPortId == port
        })

        if linkingFromNodeId == nodeId {
            linkingFromNodeId = nil
            linkingFromPoint = nil
            linkingCurrentPoint = nil
            clearLinkHoverState()
        }
    }
}

private func isPeopleLinked(toConsoleNodeId consoleNodeId: UUID) -> Bool {
    guard let graph = tab.graph else { return false }
    let toPort = "node:\(consoleNodeId.uuidString)"

    // Canvas-backed People node
    let canvasId = groupNodeId(for: "moduleGroup.person")
    let canvasFrom = "node:\(canvasId.uuidString)"
    if graph.links.contains(where: { link in
        link.isEnabled &&
        (link.fromPortId == canvasFrom || link.fromTileId == canvasId) &&
        (link.toPortId == toPort || link.toTileId == consoleNodeId)
    }) {
        return true
    }

    // Graph-only People instances
    for inst in graph.moduleGroupNodeInstances where inst.groupKey == "moduleGroup.person" {
        let from = "node:\(inst.id.uuidString)"
        if graph.links.contains(where: { link in
            link.isEnabled &&
            (link.fromPortId == from || link.fromTileId == inst.id) &&
            (link.toPortId == toPort || link.toTileId == consoleNodeId)
        }) {
            return true
        }
    }
    return false
}

/// Convert a console graph nodeId back to the underlying ExternalDeviceConfig.id
private func externalDeviceId(forConsoleNodeId nodeId: UUID) -> UUID? {
    // New nodes: look up via the explicit mapping stored in the graph.
    if let deviceId = tab.graph?.consoleDeviceIdByNodeId[nodeId.uuidString] {
        return deviceId
    }
    // Backward compat: nodes created before consoleDeviceIdByNodeId existed have
    // SHA-256-derived UUIDs. Recover the device by reversing the hash.
    let consoles = externalDevicesSnapshot.filter { $0.kind == .audioConsole }
    return consoles.first(where: { graphNodeId(forExternalDeviceId: $0.id) == nodeId })?.id
}

/// Returns the first graph node instance (in insertion order) for the given console device.
/// Used by send-all paths that need a representative node position or rundown link status.
private func firstConsoleNodeId(forDeviceId deviceId: UUID) -> UUID? {
    (tab.graph?.moduleGroupNodeInstances ?? [])
        .filter { $0.groupKey == "destination.console" }
        .first { externalDeviceId(forConsoleNodeId: $0.id) == deviceId }
        .map { $0.id }
}

private func vistaDevice(forNodeId nodeId: UUID) -> ExternalDeviceConfig? {
    guard let deviceId = externalDeviceId(forVistaNodeId: nodeId) else { return nil }
    return externalDevicesSnapshot.first(where: { $0.id == deviceId })
}

private func externalDeviceId(forVistaNodeId nodeId: UUID) -> UUID? {
    let devices = externalDevicesSnapshot.filter { $0.kind == .vistaConsole }
    return devices.first(where: { graphNodeId(forExternalDeviceId: $0.id) == nodeId })?.id
}
// MARK: - Graph: Send All to Consoles (ordering + stagger)

private func orderedConsoleExternalDeviceIdsForSendAll() -> [UUID] {
    let mapped: [(id: UUID, p: CGPoint)] = consoleExternalDeviceIds.map { deviceId in
        let nodeId = firstConsoleNodeId(forDeviceId: deviceId)
            ?? graphNodeId(forExternalDeviceId: deviceId)
        let p = nodePosition(for: nodeId)
        return (deviceId, p)
    }

    let sorted = mapped.sorted { a, b in
        if a.p.y != b.p.y { return a.p.y < b.p.y }     // top -> bottom
        if a.p.x != b.p.x { return a.p.x < b.p.x }     // left -> right
        return a.id.uuidString < b.id.uuidString       // stable tie-break
    }

    return sorted.map { $0.id }
}
// MARK: - Send All Availability

private func computeSendAllAvailability() -> Bool {
    // If no console nodes exist, Send All should be disabled
    return !consoleExternalDeviceIds.isEmpty
}

/// True if at least one target console has any channel assignments/defaults configured.
private func hasAnyAssignmentsToSend(consoleIds: [UUID]) -> Bool {
    guard !consoleIds.isEmpty else { return false }
    let snapshot = ExternalDevicesStore.shared.currentSnapshot()

    for dev in snapshot.devices {
        guard let id = GraphReflectionAdapter.extractId(from: dev), consoleIds.contains(id) else { continue }
        if GraphReflectionAdapter.extractAssignmentsCount(from: dev) > 0 { return true }
    }
    return false
}

/// True if we have any Planning Center rundown snapshot titles available to send.
private func hasAnySnapshotsToSend() -> Bool {
    let titles = tab.pcoRundownSnapshotTitles
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    return !titles.isEmpty
}
// MARK: - Graph: Send All to Consoles

private func fireSendAllToConsoles(
    staggerMs: Double = 180,
    includeAssignments: Bool = true,
    includeSnapshots: Bool = true
) {
    // If there are no console nodes, there's nothing to do.
    let orderedIds = orderedConsoleExternalDeviceIdsForSendAll()
    guard !orderedIds.isEmpty else { return }

    // If the caller disabled both categories, do nothing.
    guard includeAssignments || includeSnapshots else { return }

    // Only send what actually exists.
    let willSendAssignments = includeAssignments && hasAnyAssignmentsToSend(consoleIds: orderedIds)
    let willSendSnapshots = includeSnapshots && hasAnySnapshotsToSend()

    // Guard against "fake" sends (nothing configured, no rundown titles, etc.)
    guard willSendAssignments || willSendSnapshots else { return }

    NotificationCenter.default.post(
        name: .prodlinkGraphSendAllToConsoles,
        object: orderedIds,
        userInfo: [
            "delayMs": max(0, staggerMs),
            "includeAssignments": willSendAssignments,
            "includeSnapshots": willSendSnapshots
        ]
    )
}
// MARK: - Live Mode guard

private var isLiveModeActive: Bool {
    isLiveMode || liveModeFromStorage
}

/// Runs `action` now, or asks first while Live Mode is on (Test/Run writes to real hardware).
private func confirmIfLive(title: String, message: String, confirmLabel: String = "Run", action: @escaping () -> Void) {
    guard isLiveModeActive else {
        action()
        return
    }
    pendingLiveConfirmation = GraphLiveConfirmation(
        title: title,
        message: message,
        confirmLabel: confirmLabel,
        action: action
    )
}

/// Action kinds whose Run writes to hardware or another app, so Live Mode asks first.
private static let liveGuardedActionKeys: Set<String> = [
    "action.oscSend", "action.httpRequest", "action.midiSend", "action.shureSend",
    "action.sennheiserSend", "action.sendAllConsoles", "action.proPresenterTrigger",
    "action.resolumeTrigger", "action.smartLightControl", "action.klang", "action.musicPlayer",
    "action.companion"
]

/// What a Run of this action node would write to, for the Live Mode confirmation.
private func liveRunTargetDescription(nodeId: UUID, key: String) -> String {
    let id = nodeId.uuidString
    let graph = tab.graph
    func deviceName(_ deviceId: UUID?) -> String? {
        guard let deviceId else { return nil }
        return externalDevicesSnapshot.first(where: { $0.id == deviceId })?.name
            ?? ExternalDevicesStore.shared.devices.first(where: { $0.id == deviceId })?.name
    }
    switch key {
    case "action.oscSend":
        if let cfg = graph?.oscSendActionConfigByNodeId[id] {
            return "OSC \(cfg.address) to \(cfg.targetIP):\(cfg.targetPort)"
        }
    case "action.httpRequest":
        if let cfg = graph?.httpRequestActionConfigByNodeId[id] {
            return "\(cfg.method.rawValue) \(cfg.urlString)"
        }
    case "action.shureSend":
        if let name = deviceName(graph?.shureSendActionConfigByNodeId[id]?.deviceId) {
            return "Shure \u{201C}\(name)\u{201D}"
        }
    case "action.sennheiserSend":
        if let name = deviceName(graph?.sennheiserSendActionConfigByNodeId[id]?.deviceId) {
            return "Sennheiser \u{201C}\(name)\u{201D}"
        }
    case "action.klang":
        if let cfg = graph?.klangActionConfigByNodeId[id], let name = deviceName(cfg.deviceId) {
            return "KLANG \u{201C}\(name)\u{201D} (\(cfg.kind.title))"
        }
    case "action.musicPlayer":
        let cfg = graph?.musicActionConfigByNodeId[id] ?? MusicActionConfig()
        return "\(cfg.app.title) (\(cfg.kind.title))"
    case "action.companion":
        let cfg = graph?.companionActionConfigByNodeId[id] ?? CompanionActionConfig()
        if let profile = CompanionProfilesStore.shared.profile(for: cfg.profileId) {
            return "Companion \u{201C}\(profile.displayName)\u{201D} (\(cfg.summary))"
        }
    case "action.midiSend":
        return "the node\u{2019}s MIDI destination"
    case "action.sendAllConsoles":
        return "every linked console"
    case "action.proPresenterTrigger":
        if let cfg = graph?.proPresenterTriggerActionConfigByNodeId[id] {
            return "ProPresenter \(cfg.triggerPath)"
        }
    case "action.resolumeTrigger":
        if let cfg = graph?.resolumeTriggerActionConfigByNodeId[id] {
            return "Resolume \(ResolumeTriggerResolver.label(for: cfg))"
        }
    case "action.smartLightControl":
        return "the selected smart lights"
    default:
        break
    }
    return DashboardActionDescriptor.title(for: key)
}

/// Titles of the actions a utility node's Run would fire, for the Live Mode confirmation.
private func liveDownstreamActionsMessage(_ actions: [(nodeId: UUID, key: String)]) -> String {
    let titles = Array(NSOrderedSet(array: actions.map { DashboardActionDescriptor.title(for: $0.key) })) as? [String] ?? []
    guard !titles.isEmpty else { return "Live Mode is on. Connected actions run now." }
    return "Live Mode is on. These connected actions run now: \(titles.joined(separator: ", "))."
}

/// Drops "Sending…" entries: while the graph is hidden it stops hearing results, so a
/// run that finishes then would otherwise show "Sending…" forever.
private func dropRunningActionStatuses() {
    let running = actionRunStatuses.filter { $0.value.isRunning }.map(\.key)
    guard !running.isEmpty else { return }
    for id in running {
        actionRunStatuses.removeValue(forKey: id)
    }
}

private func handleActionRunStatus(_ note: Notification) {
    let ui = note.userInfo ?? [:]
    guard let id = ui[ActionNodeUserInfoKeys.nodeId] as? UUID,
          let status = ui[ActionNodeUserInfoKeys.runStatus] as? GraphActionRunStatus else { return }
    if actionRunStatuses[id] != status {
        actionRunStatuses[id] = status
    }
    // A console's Test button in sandbox mode: held is all it will say.
    if status.isHeld { consoleActionRunningNodeIds.remove(id) }
    // A result that never arrives (graph hidden mid-run, a hung request) mustn't leave
    // "Sending…" up for good.
    if status == .running {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
            if actionRunStatuses[id] == .running {
                actionRunStatuses.removeValue(forKey: id)
            }
        }
    }
    // A success or a held send fades after a few seconds; a failure stays until dismissed or
    // the next run.
    if status.isHeld || { if case .succeeded = status { return true }; return false }() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            if actionRunStatuses[id] == status {
                actionRunStatuses.removeValue(forKey: id)
            }
        }
    }
}

// MARK: - Trigger -> Action execution (executor wired)

private func runActionNode(nodeId: UUID, key: String) {
    guard let graph = tab.graph else { return }

    // Build an execution context from current graph/tab state.
    // This allows background/Canvas-triggered runs to execute consistently.
    let snapshotDevices = ExternalDevicesStore.shared.currentSnapshot().devices

    let ctx = GraphActionExecutor.ExecutionContext(
        consoleExternalDeviceIds: consoleExternalDeviceIds,
        consolePosition: { consoleId in
            let consoleNodeId = firstConsoleNodeId(forDeviceId: consoleId)
                ?? graphNodeId(forExternalDeviceId: consoleId)
            return nodePosition(for: consoleNodeId)
        },
        pcoRundownSnapshotTitles: { tab.pcoRundownSnapshotTitles },
        externalSnapshotDevices: snapshotDevices,
        linkedSourceTextForDestinationNode: { destinationNodeId, graph in
            for link in graph.links where link.isEnabled && link.kind == .patch {
                let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
                guard toId == destinationNodeId else { continue }
                let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
                if let value = GraphRuntime.resolveTextValue(nodeId: fromId, portId: link.fromPortId, tab: tab)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    return value
                }
            }
            return nil
        },
        linkedSourceTextsForDestinationNode: { destinationNodeId, graph in
            for link in graph.links where link.isEnabled && link.kind == .patch {
                let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
                guard toId == destinationNodeId else { continue }
                let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
                return GraphRuntime.resolveTextValues(nodeId: fromId, portId: link.fromPortId, tab: tab)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            return []
        },
        renderVariableText: { GraphRuntime.interpolateSharedValues(in: $0) },
        renderVariableJSON: { GraphRuntime.interpolateSharedValuesInJSON($0) },
        log: { _ in }
    )


    GraphActionExecutor.execute(actionKey: key, nodeId: nodeId, graph: graph, context: ctx)
}

private func actionsDownstream(ofRepeater repeaterNodeId: UUID, graph: DashboardGraph) -> [(nodeId: UUID, key: String)] {
    let actionInstances = graph.moduleGroupNodeInstances.filter { $0.groupKey.hasPrefix("action.") }
    guard !actionInstances.isEmpty else { return [] }

    var actionById: [UUID: String] = [:]
    actionById.reserveCapacity(actionInstances.count)
    for inst in actionInstances {
        actionById[inst.id] = inst.groupKey
    }

    var results: [(UUID, String)] = []
    for link in graph.links where link.isEnabled {
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        guard fromId == repeaterNodeId else { continue }
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        if let key = actionById[toId] {
            results.append((toId, key))
        }
    }
    return results
}

private func actionsDownstream(ofDelay delayNodeId: UUID, graph: DashboardGraph) -> [(nodeId: UUID, key: String)] {
    let actionInstances = graph.moduleGroupNodeInstances.filter { $0.groupKey.hasPrefix("action.") }
    guard !actionInstances.isEmpty else { return [] }

    var actionById: [UUID: String] = [:]
    actionById.reserveCapacity(actionInstances.count)
    for inst in actionInstances {
        actionById[inst.id] = inst.groupKey
    }

    var results: [(UUID, String)] = []
    for link in graph.links where link.isEnabled {
        let fromId = nodeIdFromPortId(link.fromPortId) ?? link.fromTileId
        guard fromId == delayNodeId else { continue }
        let toId = nodeIdFromPortId(link.toPortId) ?? link.toTileId
        if let key = actionById[toId] {
            results.append((toId, key))
        }
    }
    return results
}

private func runRepeaterNode(nodeId: UUID) {
    guard let graph = tab.graph else { return }

    let cfg = graph.repeaterActionConfigByNodeId[nodeId.uuidString]
        ?? DashboardGraph.RepeaterActionConfig()

    let actions = actionsDownstream(ofRepeater: nodeId, graph: graph)
    guard !actions.isEmpty else { return }

    let repeatCount = max(1, cfg.repeatCount)
    let delayMs = max(0, cfg.delayMs)
    let delaySeconds = Double(delayMs) / 1000.0

    var offset: Double = 0
    for _ in 0..<repeatCount {
        for action in actions {
            let run = { runActionNode(nodeId: action.nodeId, key: action.key) }
            if offset <= 0 {
                run()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + offset, execute: run)
            }
            offset += delaySeconds
        }
    }
}

private func runDelayNode(nodeId: UUID) {
    guard let graph = tab.graph else { return }

    let cfg = graph.delayActionConfigByNodeId[nodeId.uuidString]
        ?? DashboardGraph.DelayActionConfig()

    let actions = actionsDownstream(ofDelay: nodeId, graph: graph)
    guard !actions.isEmpty else { return }

    let delayMs = max(0, cfg.delayMs)
    let delaySeconds = Double(delayMs) / 1000.0

    for action in actions {
        let run = { runActionNode(nodeId: action.nodeId, key: action.key) }
        if delaySeconds <= 0 {
            run()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delaySeconds, execute: run)
        }
    }
}
}

#if os(iOS)
extension UIResponder {
    private static weak var capturedFirstResponder: UIResponder?

    /// The view that has the keyboard, if any (UIKit has no public getter for it).
    static var relayFirstResponder: UIResponder? {
        capturedFirstResponder = nil
        UIApplication.shared.sendAction(#selector(relayCaptureFirstResponder), to: nil, from: nil, for: nil)
        return capturedFirstResponder
    }

    @objc private func relayCaptureFirstResponder() {
        UIResponder.capturedFirstResponder = self
    }
}
#endif

// MARK: - Overview panel bridge

/// Problems the graph shows on its nodes, as one value so a change to any of them
/// rebuilds the overview panel's list.
private struct GraphOverviewIssueKey: Equatable {
    var proPresenter: [UUID: String]
    var appControl: [UUID: String]
    var smartLight: [UUID: String]
    var condition: [UUID: String]
    var console: [UUID: String]
    var failedRuns: [UUID: String]
}

extension GraphDashboardView {
    fileprivate var overviewIssueKey: GraphOverviewIssueKey {
        GraphOverviewIssueKey(
            proPresenter: proPresenterTriggerErrors,
            appControl: appControlErrors,
            smartLight: smartLightErrors,
            condition: conditionMismatchErrors,
            console: consoleActionErrors,
            failedRuns: actionRunStatuses.compactMapValues { status in
                if case .failed(let message) = status { return message }
                return nil
            }
        )
    }

    fileprivate func applyOverviewBridge<Content: View>(to content: Content, geoSize: CGSize) -> some View {
        let visibility: AnyPublisher<Bool, Never> = overviewStore?.$isNodeListVisible
            .removeDuplicates()
            .eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        let commands: AnyPublisher<GraphOverviewCommand, Never> = overviewStore?.commands
            .eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher()
        return content
            .onChange(of: selectedGraphNodeIds, initial: true) { _, newValue in
                overviewStore?.publishSelection(newValue)
            }
            .onChange(of: cachedModuleGroups, initial: false) { _, _ in
                scheduleOverviewPublish()
            }
            .onChange(of: overviewIssueKey, initial: false) { _, _ in
                scheduleOverviewPublish()
            }
            .onChange(of: externalDevicesSnapshot.map(\.id), initial: false) { _, _ in
                scheduleOverviewPublish()
            }
            .onReceive(visibility) { isVisible in
                if isVisible { scheduleOverviewPublish() }
            }
            .onReceive(commands) { command in
                handleOverviewCommand(command, viewSize: geoSize)
            }
            .onDisappear {
                // The graph unmounts when Canvas view takes over; its list goes with it.
                // A tab switch mounts the next tab's graph first, so leave its list alone.
                guard let store = overviewStore, store.snapshot?.tabId == tab.id else { return }
                store.publish(nil)
            }
    }

    /// Rebuilds the panel's node list on the next run loop, once for any burst of changes.
    fileprivate func scheduleOverviewPublish() {
        guard let store = overviewStore, store.isNodeListVisible, !isOverviewPublishScheduled else { return }
        isOverviewPublishScheduled = true
        DispatchQueue.main.async {
            isOverviewPublishScheduled = false
            guard store.isNodeListVisible else { return }
            store.publish(buildOverviewSnapshot())
        }
    }

    fileprivate func buildOverviewSnapshot() -> GraphNodeOverview.Snapshot {
        guard tab.graph != nil else { return .empty(tabId: tab.id) }
        let groups = allModuleGroups()
        let hidden = hiddenGraphNodeIds

        // Same nodes as `allVisibleGraphNodeIds`, hidden ones included.
        var keyById: [UUID: String] = [:]
        var groupById: [UUID: ModuleGroup] = [:]
        var orderedIds: [UUID] = []
        for group in groups {
            let id = boardNodeId(for: group)
            keyById[id] = group.key
            groupById[id] = group
            orderedIds.append(id)
        }
        for instance in tab.graph?.moduleGroupNodeInstances ?? []
        where isVistaIntegrationEnabled || instance.groupKey != "destination.vista" {
            if keyById[instance.id] == nil { keyById[instance.id] = instance.groupKey }
            orderedIds.append(instance.id)
        }

        // Canvas-backed groups and mirrored canvas Button triggers belong to the canvas,
        // as in `deleteSelectedGraphNodes`.
        let canvasBackedIds = Set(groups.filter(\.isCanvasBacked).map { boardNodeId(for: $0) })
        let protectedIds = canvasBackedIds.union(
            (tab.graph?.moduleGroupNodeInstances ?? [])
                .filter { $0.groupKey == DashboardGraph.buttonTriggerGroupKey }
                .map(\.id)
        )

        let nodes: [GraphNodeOverview.NodeInput] = orderedIds.map { id in
            let key = keyById[id] ?? ""
            let group = groupById[id]
            let displayName = graphNodeDisplayName(id)
            // A canvas-backed node's card shows its group's title unless the tile is named,
            // as in the command palette's "go to node" items.
            let name: String = {
                guard let group, group.isCanvasBacked,
                      canvasTriggerTileName(for: group) == nil else { return displayName }
                return group.title
            }()
            let kindTitle: String = {
                if let group { return group.title }
                if key.hasPrefix("action.") { return DashboardActionDescriptor.title(for: key) }
                return groupTitle(for: key)
            }()
            return GraphNodeOverview.NodeInput(
                id: id,
                name: name,
                kindTitle: kindTitle,
                category: GraphNodeCategory(nodeKey: key),
                role: linkNodeRole(for: id),
                isHidden: hidden.contains(id),
                isDeletable: !protectedIds.contains(id)
            )
        }

        let links: [GraphNodeOverview.LinkInput] = (tab.graph?.links ?? []).map { link in
            GraphNodeOverview.LinkInput(
                id: link.id,
                fromNodeId: nodeIdFromPortId(link.fromPortId) ?? link.fromTileId,
                toNodeId: nodeIdFromPortId(link.toPortId) ?? link.toTileId,
                isEnabled: link.isEnabled
            )
        }

        return GraphNodeOverview.build(
            tabId: tab.id,
            nodes: nodes,
            links: links,
            errors: overviewNodeErrors(keyById: keyById)
        )
    }

    /// The text each node's warning banner shows, in the same order of precedence.
    fileprivate func overviewNodeErrors(keyById: [UUID: String]) -> [UUID: String] {
        var errors: [UUID: String] = [:]
        let issues = overviewIssueKey
        for source in [issues.console, issues.condition, issues.failedRuns,
                       issues.smartLight, issues.proPresenter, issues.appControl] {
            // Later sources win, so App Control's error beats a failed run, as on the node.
            errors.merge(source) { _, new in new }
        }

        let smartLightHasProfiles = !smartLightProfilesStore.enabledProfiles.isEmpty
        lazy var proPresenterConfigured = !ProPresenterProfilesStore.loadProfilesCached().isEmpty
            || ProPresenterGlobalConnectionSettings.hasValidHostAndPort()
        for (id, key) in keyById where errors[id] == nil {
            switch key {
            case "action.proPresenterTrigger" where !proPresenterConfigured:
                errors[id] = "No ProPresenter connections configured"
            case "action.resolumeTrigger" where ResolumeProfilesStore.shared.profiles.isEmpty:
                errors[id] = "No Resolume connections configured"
            case "action.smartLightControl" where !smartLightHasProfiles:
                errors[id] = "No Smart Light connections configured"
            case "action.shureSend" where availableShureDestinationDevices.isEmpty:
                errors[id] = "No Shure devices with control support configured"
            case "action.sennheiserSend" where availableSennheiserDestinationDevices.isEmpty:
                errors[id] = "No Sennheiser devices with control support configured"
            case "action.klang":
                if let warning = klangActionWarning(forNodeId: id) { errors[id] = warning }
            case "action.musicPlayer":
                if let warning = musicActionWarning(forNodeId: id) { errors[id] = warning }
            case "action.companion":
                if let warning = companionActionWarning(forNodeId: id) { errors[id] = warning }
            default:
                break
            }
        }
        return errors
    }

    fileprivate func handleOverviewCommand(_ command: GraphOverviewCommand, viewSize: CGSize) {
        guard command.tabId == tab.id, isWorkEnabled else { return }
        switch command {
        case .select(let nodeIds, let reveal, _):
            interaction.setSelectedLinkId(nil)
            selectedGraphNodeIds = nodeIds
            guard reveal, nodeIds.count == 1, let nodeId = nodeIds.first,
                  !hiddenGraphNodeIds.contains(nodeId) else { return }
            // Centre on the node at the current zoom. Focus stays in the panel, so the
            // arrow keys keep moving through its list.
            let position = persistedNodePosition(for: nodeId)
            let safeZoom = max(0.0001, zoom)
            let target = CGSize(
                width: viewSize.width / 2 - position.x * safeZoom,
                height: viewSize.height / 2 - position.y * safeZoom
            )
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) {
                pan = target
            }
        case .setHidden(let nodeIds, let hidden, _):
            guard !nodeIds.isEmpty else { return }
            if tab.graph == nil { tab.graph = DashboardGraph() }
            var updated = hiddenGraphNodeIds
            if hidden {
                guard !nodeIds.isSubset(of: updated) else { return }
                updated.formUnion(nodeIds)
            } else {
                guard !updated.isDisjoint(with: nodeIds) else { return }
                updated.subtract(nodeIds)
            }
            registerGraphUndo(
                actionName: hidden ? (nodeIds.count == 1 ? "Hide Node" : "Hide Nodes")
                                   : (nodeIds.count == 1 ? "Show Node" : "Show Nodes"),
                before: snapshotGraphForUndo()
            )
            if hidden { selectedGraphNodeIds.subtract(nodeIds) }
            tab.graph?.hiddenNodeIds = Array(updated)
            updateHiddenNodesFlag()
        case .delete(let nodeIds, _):
            guard !nodeIds.isEmpty, !isLiveMode else { return }
            // The graph's own Delete path: it skips canvas-owned nodes and registers Undo.
            selectedGraphNodeIds = nodeIds
            deleteSelectedGraphNodes()
        }
    }
}
