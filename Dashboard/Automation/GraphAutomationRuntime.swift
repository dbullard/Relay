//
//  GraphAutomationRuntime.swift
//  Relay
//
//  Created by David Bullard on 1/18/26.
//

import Foundation
import Combine
import CoreGraphics
import CryptoKit
#if os(macOS)
import AppKit
#endif

final class GraphAutomationRuntime: ObservableObject {
    static let shared = GraphAutomationRuntime()

    #if DEBUG
    static func makeForTesting() -> GraphAutomationRuntime {
        GraphAutomationRuntime()
    }

    /// Waits until the runtime has handled what's been posted so far (it listens on its own queue).
    func drainQueueForTesting() {
        queue.sync {}
    }
    #endif

    private var cancellables: Set<AnyCancellable> = []
    private let queue = DispatchQueue(label: "prodlink.automation.runtime")
    /// Checks Timecode triggers 25 times a second, on `queue`, while any graph has one.
    private var timecodeTimer: DispatchSourceTimer?
    /// Read on `queue`; set on the main thread when the first Timecode trigger appears.
    private var timecodeRouter: TimecodeSourceRouter?
    private var hasStarted: Bool = false
    #if os(macOS)
    private var localKeyMonitor: Any?
    #endif

    // Provide access to the currently-active tab graphs.
    // You can inject from DashboardRootView (recommended),
    // or fetch via some shared store if you have one.
    ///
    /// Deliberately not `@Published`: no view reads this, but the Automation view and
    /// DashboardRootView both observe the runtime, so publishing re-rendered the whole
    /// app on every graph edit, key press (keystroke trigger path) and runtime writeback.
    var activeTabs: [DashboardTab] = []
    /// When false, the runtime will not synthesize OSC->trigger fires or execute downstream actions.
    @Published var isEnabled: Bool = true

    // Prefer pulling the live selected tab from the owning view (avoids stale copies of DashboardTab/graph).
    private var activeTabProvider: (() -> DashboardTab?)?
    private var activeTabGraphUpdater: ((UUID, DashboardGraph) -> Void)?
    private let tabSnapshotLock = NSLock()
    private var cachedActiveTabs: [DashboardTab] = []
    private var cachedSelectedTabId: UUID?

    /// Fallback cache: if a SwiftUI-captured provider temporarily returns nil, keep the last known tab.
    private var lastKnownActiveTab: DashboardTab?

    private var cachedUniversalGraph: DashboardGraph? = nil

    /// Whether Live mode is on: the saved state at launch (Relay can reopen in Live mode
    /// without a change being posted), then `.relayLiveModeDidChange` and the dashboard's
    /// snapshots. Read under `tabSnapshotLock`.
    private var isLiveModeOn = UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled")

    /// The "Actions" Live Mode setting. Replaceable so tests don't read the app's defaults.
    var outsideActionPolicy: () -> OutsideActionPolicy = { OutsideActionPolicy.current() }

    /// Leaving Live mode also stops automations still waiting in a Delay or between repeats:
    /// whether a flow may send is decided when it starts, so one left waiting would send after
    /// the service. Not when "When Not Live" is set to Send Anyway.
    func setLiveMode(_ isLive: Bool) {
        let stopsWaitingFlows = !isLive && outsideActionPolicy() == .holdOutsideLiveMode
        tabSnapshotLock.lock()
        // Taken out together with the state change, so a flow an Exit Live Mode trigger starts
        // right after it is never among them.
        let flowsToStop = stopsWaitingFlows && isLiveModeOn ? takeRunningFlows() : []
        isLiveModeOn = isLive
        tabSnapshotLock.unlock()
        history?.liveModeChanged(isOn: isLive)
        flowsToStop.forEach { $0.cancel() }
    }

    /// Hold Automations is on: nothing an automation does by itself leaves this computer until
    /// someone resumes. Never saved, so Relay always starts with it off. Read under
    /// `tabSnapshotLock`.
    private var automationsHeld = false

    /// Turning it on also stops automations waiting in a Delay or between repeats. Turning it
    /// off doesn't bring them back.
    func setAutomationsHeld(_ isHeld: Bool) {
        tabSnapshotLock.lock()
        let flowsToStop = isHeld && !automationsHeld ? takeRunningFlows() : []
        automationsHeld = isHeld
        tabSnapshotLock.unlock()
        history?.automationsHeldChanged(isHeld: isHeld)
        flowsToStop.forEach { $0.cancel() }
    }

    /// Sandbox mode is on: automations run whether or not Live mode is on, and what they would
    /// send is logged instead. Never saved. Read under `tabSnapshotLock`.
    private var isSandboxed = false
    /// Each tab's graph as it was when sandbox mode was turned on.
    private var graphsBeforeSandbox: [UUID: DashboardGraph] = [:]

    private var isSandboxedNow: Bool {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return isSandboxed
    }

    /// Either way, automations waiting in a Delay or between repeats stop. Turning it off also
    /// puts Toggles, Counters, Sequences and Latches back: the gear never got what moved them,
    /// so the first real press would otherwise send the wrong step.
    @MainActor
    func setSandboxed(_ on: Bool) {
        tabSnapshotLock.lock()
        let isChange = isSandboxed != on
        let flowsToStop = isChange ? takeRunningFlows() : []
        isSandboxed = on
        tabSnapshotLock.unlock()
        guard isChange else { return }
        flowsToStop.forEach { $0.cancel() }
        history?.sandboxChanged(isOn: on)
        if on {
            // Every tab, not just the one showing: a tile can trigger its own tab's automation.
            for tab in readActiveTabs() + tabsToProcess() {
                graphsBeforeSandbox[tab.id] = effectiveGraph(for: latestTabSnapshot(for: tab.id) ?? tab)
            }
        } else {
            for (tabId, before) in graphsBeforeSandbox { putBackUtilityNodes(from: before, tabId: tabId) }
            graphsBeforeSandbox.removeAll()
        }
    }

    /// A node with no settings yet is off, at zero, on its first step, or open.
    @MainActor
    private func putBackUtilityNodes(from before: DashboardGraph, tabId: UUID) {
        guard let tab = latestTabSnapshot(for: tabId), let current = effectiveGraph(for: tab) else { return }
        var graph = current
        for id in current.toggleNodeConfigByNodeId.keys {
            graph.toggleNodeConfigByNodeId[id]?.currentState = before.toggleNodeConfigByNodeId[id]?.currentState ?? false
        }
        for id in current.counterNodeConfigByNodeId.keys {
            graph.counterNodeConfigByNodeId[id]?.currentCount = before.counterNodeConfigByNodeId[id]?.currentCount ?? 0
        }
        for id in current.sequenceNodeConfigByNodeId.keys {
            graph.sequenceNodeConfigByNodeId[id]?.currentStep = before.sequenceNodeConfigByNodeId[id]?.currentStep ?? 0
        }
        for id in current.latchNodeConfigByNodeId.keys {
            graph.latchNodeConfigByNodeId[id]?.isEnabled = before.latchNodeConfigByNodeId[id]?.isEnabled ?? true
        }
        guard graph != current else { return }
        persistUpdatedGraph(graph, changedFrom: current, for: tabId)
    }

    /// Flows that haven't finished, so leaving Live mode or Hold Automations can stop the ones
    /// still waiting. Read under `tabSnapshotLock`.
    private var runningFlows: [UUID: Task<Void, Never>] = [:]
    /// How often the running flows were stopped. A flow remembers the number it started with,
    /// so one that was just starting stops too. Read under `tabSnapshotLock`.
    private var flowStops = 0

    /// Call with `tabSnapshotLock` held.
    private func takeRunningFlows() -> [Task<Void, Never>] {
        flowStops += 1
        defer { runningFlows.removeAll() }
        return Array(runningFlows.values)
    }

    private func currentFlowStops() -> Int {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return flowStops
    }

    private func trackFlow(_ flow: Task<Void, Never>, startedAtStop stops: Int) {
        let id = UUID()
        tabSnapshotLock.lock()
        let wasStopped = flowStops != stops
        if !wasStopped { runningFlows[id] = flow }
        tabSnapshotLock.unlock()
        guard !wasStopped else {
            flow.cancel()
            return
        }
        Task { [weak self] in
            await flow.value
            self?.forgetFlow(id)
        }
    }

    private func forgetFlow(_ id: UUID) {
        tabSnapshotLock.lock()
        runningFlows[id] = nil
        tabSnapshotLock.unlock()
    }

    /// Why this computer isn't running this dashboard's automations right now, such as another
    /// computer running them (`AutomationRunnerCoordinator`). Read under `tabSnapshotLock`.
    private var runnerHold: String?

    /// Why this computer isn't running automations right now, or nil when it is.
    var currentRunnerHold: String? {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return runnerHold
    }

    func setRunnerHold(_ reason: String?) {
        tabSnapshotLock.lock()
        runnerHold = reason
        tabSnapshotLock.unlock()
        history?.holdChanged(isHeld: reason != nil)
    }

    /// Whether a trigger fire with this `userInfo` may send outside this computer.
    func allowsOutsideSends(userInfo: [AnyHashable: Any]) -> Bool {
        outsideSendHold(userInfo: userInfo) == nil
    }

    /// Why a trigger fire with this `userInfo` may not send outside this computer, shown on
    /// the nodes it holds; nil when it may. Fire and Button presses always send.
    func outsideSendHold(userInfo: [AnyHashable: Any]) -> GraphActionRunStatus? {
        flowStart(userInfo: userInfo).hold
    }

    /// What a trigger fire may do, decided once when it starts.
    private struct FlowStart {
        /// Why it may not send outside this computer; nil when it may.
        var hold: GraphActionRunStatus?
        /// Held only by Hold Automations: an App Control node may still resume, so a Stream
        /// Deck that held the automations can let them go again.
        var runsHoldCommands = false
        /// Sandbox mode is on: it runs, but what it would send is logged.
        var isSandboxed = false
        var stops: Int

        func apply(to context: inout GraphActionExecutor.ExecutionContext) {
            context.sendsOutside = hold == nil
            if let hold { context.holdStatus = hold }
            context.runsHoldCommands = runsHoldCommands
            context.isSandboxed = isSandboxed
        }
    }

    private func flowStart(userInfo: [AnyHashable: Any]) -> FlowStart {
        let isDeliberate = OutsideActionPolicy.isDeliberate(userInfo: userInfo)
        tabSnapshotLock.lock()
        let isLive = isLiveModeOn
        let runnerHold = runnerHold
        let automationsHeld = automationsHeld
        var start = FlowStart(hold: nil, isSandboxed: isSandboxed, stops: flowStops)
        tabSnapshotLock.unlock()
        // Nothing leaves in sandbox mode, so there's no reason to wait for Live mode or for the
        // computer that runs the automations.
        if !isDeliberate, !start.isSandboxed {
            if let runnerHold {
                start.hold = .held(runnerHold)
            } else if !outsideActionPolicy().sendsOutside(isLiveMode: isLive, isDeliberate: false) {
                start.hold = .heldOutsideLiveMode
            }
        }
        if automationsHeld, !OutsideActionPolicy.isPress(userInfo: userInfo) {
            start.runsHoldCommands = start.hold == nil
            start.hold = .automationsHeld
        }
        return start
    }

    /// Whether a flow on `tab` runs on this computer. A tab joined from another computer that
    /// keeps its own automation runs it there; only presses here (Fire, Button tiles) run it
    /// here, since a press happens on one computer and can't run twice.
    static func runsHere(_ tab: DashboardTab, isDeliberate: Bool) -> Bool {
        guard tab.automationMode == .perTab, tab.syncGroupID != nil, !tab.syncIsOwner else { return true }
        return isDeliberate
    }

    func setUniversalGraph(_ graph: DashboardGraph?) {
        tabSnapshotLock.lock()
        cachedUniversalGraph = graph
        tabSnapshotLock.unlock()
        if Thread.isMainThread {
            MainActor.assumeIsolated { reconcilePCOLiveTriggerSubscriptions() }
        } else {
            Task { @MainActor [weak self] in self?.reconcilePCOLiveTriggerSubscriptions() }
        }
    }

    func effectiveGraph(for tab: DashboardTab) -> DashboardGraph? {
        switch tab.automationMode {
        case .universal:
            tabSnapshotLock.lock()
            defer { tabSnapshotLock.unlock() }
            return cachedUniversalGraph
        case .perTab:
            return tab.graph
        }
    }

    private func readLastKnownActiveTab() -> DashboardTab? {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return lastKnownActiveTab
    }

    private func readActiveTabs() -> [DashboardTab] {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return cachedActiveTabs
    }

    private func readSelectedTabId() -> UUID? {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return cachedSelectedTabId
    }

    @MainActor
    func setActiveTabsSnapshot(_ tabs: [DashboardTab], selectedTabId: UUID?) {
        activeTabs = tabs
        let selectedTab = selectedTabId.flatMap { id in
            tabs.first(where: { $0.id == id })
        }
        tabSnapshotLock.lock()
        cachedActiveTabs = tabs
        cachedSelectedTabId = selectedTabId
        if let selectedTab {
            lastKnownActiveTab = selectedTab
        } else if let lastKnownActiveTab,
                  tabs.contains(where: { $0.id == lastKnownActiveTab.id }) {
            self.lastKnownActiveTab = lastKnownActiveTab
        } else {
            lastKnownActiveTab = nil
        }
        tabSnapshotLock.unlock()
        reconcilePCOLiveTriggerSubscriptions()
    }

    /// Explicitly set the current active tab value (recommended from owning views).
    @MainActor
    func setActiveTabSnapshot(_ tab: DashboardTab) {
        if let tabIndex = activeTabs.firstIndex(where: { $0.id == tab.id }) {
            activeTabs[tabIndex] = tab
        }
        tabSnapshotLock.lock()
        if let tabIndex = cachedActiveTabs.firstIndex(where: { $0.id == tab.id }) {
            cachedActiveTabs[tabIndex] = tab
        }
        cachedSelectedTabId = tab.id
        lastKnownActiveTab = tab
        tabSnapshotLock.unlock()
    }

    func setActiveTabProvider(_ provider: @escaping () -> DashboardTab?) {
        // Set from UI on main; runtime reads from a background queue.
        DispatchQueue.main.async {
            self.activeTabProvider = provider
            // Prime/update fallback cache if the provider can resolve a tab right now.
            if let t = provider() {
                self.setActiveTabSnapshot(t)
            }
        }
    }

    func setActiveTabGraphUpdater(_ updater: @escaping (UUID, DashboardGraph) -> Void) {
        DispatchQueue.main.async {
            self.activeTabGraphUpdater = updater
        }
    }

    private func currentTabFromProvider() -> DashboardTab? {
        if Thread.isMainThread {
            let tab = activeTabProvider?()
            if let tab {
                setActiveTabSnapshot(tab)
            }
            return tab
        }
        return nil
    }

    /// The showing tab, whose graph is the shared graph that runs every tab. A tab synced from
    /// an older Relay may still bring its own automation, which runs while it is showing; the
    /// shared graph keeps running then too. Internal (not private) so tests can check it.
    func tabsToProcess() -> [DashboardTab] {
        let showing = showingTabs()
        guard !showing.contains(where: { $0.automationMode == .universal }),
              let sharedTab = readActiveTabs().first(where: { $0.automationMode == .universal }) else {
            return showing
        }
        return showing + [sharedTab]
    }

    private func showingTabs() -> [DashboardTab] {
        if Thread.isMainThread, let tab = currentTabFromProvider() {
            return [tab]
        }
        let activeTabs = readActiveTabs()
        if let selectedTabId = readSelectedTabId(),
           let selectedTab = activeTabs.first(where: { $0.id == selectedTabId }) {
            return [selectedTab]
        }
        if let cached = readLastKnownActiveTab() {
            return [cached]
        }
        return activeTabs
    }

    /// The tabs a tile's event is evaluated on: the tab that holds the tile, so a tile-backed
    /// trigger works whichever tab is showing. Falls back to the showing tab while the tabs
    /// snapshot doesn't know the tile yet.
    private func tabsToProcess(forTile tileId: UUID) -> [DashboardTab] {
        if let holder = readActiveTabs().first(where: { tab in tab.tiles.contains { $0.id == tileId } }) {
            return [holder]
        }
        return tabsToProcess()
    }

    /// Canvas-backed node ids for `groupKey` on every tab except `tab`. A tab's tile-backed
    /// node hears only that tab's tiles.
    private func otherTabsCanvasNodeIds(groupKey: String, except tab: DashboardTab) -> Set<UUID> {
        Set(readActiveTabs().filter { $0.id != tab.id }.map { groupNodeId(for: $0.id, groupKey: groupKey) })
    }

    /// The tab a graph node reads its values from: the tab holding the tile, or the tab whose
    /// canvas-backed node it is. Nil for graph-only nodes.
    static func tab(owningNode nodeId: UUID, in tabs: [DashboardTab]) -> DashboardTab? {
        if let holder = tabs.first(where: { tab in tab.tiles.contains { $0.id == nodeId } }) {
            return holder
        }
        let canvasKeys = ModuleGraphNodeCatalog.automatedNodeKeys
            .union(ModuleGraphNodeCatalog.keptForPlannedAutomationNodeKeys)
        return tabs.first { tab in
            canvasKeys.contains { ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tab.id, groupKey: $0) == nodeId }
        }
    }

    /// Nil once the tab is gone.
    private func latestTabSnapshot(for tabId: UUID) -> DashboardTab? {
        if Thread.isMainThread, let provided = currentTabFromProvider(), provided.id == tabId {
            return provided
        }
        if let active = readActiveTabs().first(where: { $0.id == tabId }) {
            return active
        }
        if let cached = readLastKnownActiveTab(), cached.id == tabId {
            return cached
        }
        return nil
    }

    /// The current graph with the results that changed between `baseline` and `runtimeGraph`.
    /// Only those: another automation may have changed the others in the meantime.
    private func mergedGraphPreservingEditorState(
        _ runtimeGraph: DashboardGraph, changedFrom baseline: DashboardGraph, for tabId: UUID
    ) -> DashboardGraph {
        let currentGraph: DashboardGraph? = {
            if let providedTab = activeTabProvider?(), providedTab.id == tabId {
                return effectiveGraph(for: providedTab)
            }
            if let activeTab = activeTabs.first(where: { $0.id == tabId }) {
                return effectiveGraph(for: activeTab)
            }
            if let cachedTab = lastKnownActiveTab, cachedTab.id == tabId {
                return effectiveGraph(for: cachedTab)
            }
            return nil
        }()

        guard var mergedGraph = currentGraph else {
            return runtimeGraph
        }

        for (nodeId, runtimeConfig) in runtimeGraph.variableNodeConfigByNodeId
        where baseline.variableNodeConfigByNodeId[nodeId] != runtimeConfig {
            guard let currentConfig = mergedGraph.variableNodeConfigByNodeId[nodeId] else {
                mergedGraph.variableNodeConfigByNodeId[nodeId] = runtimeConfig
                continue
            }

            var mergedConfig = currentConfig
            mergedConfig.currentTextValue = runtimeConfig.currentTextValue
            mergedConfig.currentNumberValue = runtimeConfig.currentNumberValue
            mergedConfig.currentBooleanValue = runtimeConfig.currentBooleanValue
            mergedConfig.lastUpdatedAt = runtimeConfig.lastUpdatedAt
            mergedConfig.sourceNodeId = runtimeConfig.sourceNodeId
            mergedGraph.variableNodeConfigByNodeId[nodeId] = mergedConfig
        }

        for (nodeId, runtimeConfig) in runtimeGraph.conditionNodeConfigByNodeId
        where baseline.conditionNodeConfigByNodeId[nodeId] != runtimeConfig {
            guard let currentConfig = mergedGraph.conditionNodeConfigByNodeId[nodeId] else {
                mergedGraph.conditionNodeConfigByNodeId[nodeId] = runtimeConfig
                continue
            }

            var mergedConfig = currentConfig
            mergedConfig.lastPayloadText = runtimeConfig.lastPayloadText
            mergedConfig.lastPayloadNumber = runtimeConfig.lastPayloadNumber
            mergedConfig.lastPayloadBoolean = runtimeConfig.lastPayloadBoolean
            mergedConfig.lastResolvedValueSummary = runtimeConfig.lastResolvedValueSummary
            mergedConfig.lastEvaluationDebugSummary = runtimeConfig.lastEvaluationDebugSummary
            mergedConfig.lastEvaluationResult = runtimeConfig.lastEvaluationResult
            mergedConfig.lastEvaluatedAt = runtimeConfig.lastEvaluatedAt
            mergedGraph.conditionNodeConfigByNodeId[nodeId] = mergedConfig
        }

        // Runtime-owned state of stateful utility nodes. Without these, each persist reset the
        // nodes to the editor's copy: a Toggle always took the same branch, a Counter never
        // reached its threshold, a Sequence stayed on step 1 and a Latch never stayed off.
        // Editor-owned settings (threshold, step count, reset flags, latch triggers) are kept.
        // Nodes deleted in the editor while a flow ran are skipped, not resurrected.
        let liveNodeIds = Set(mergedGraph.moduleGroupNodeInstances.map(\.id.uuidString))
        for (nodeId, runtimeConfig) in runtimeGraph.toggleNodeConfigByNodeId
        where liveNodeIds.contains(nodeId) && baseline.toggleNodeConfigByNodeId[nodeId] != runtimeConfig {
            var mergedConfig = mergedGraph.toggleNodeConfigByNodeId[nodeId] ?? runtimeConfig
            mergedConfig.currentState = runtimeConfig.currentState
            mergedGraph.toggleNodeConfigByNodeId[nodeId] = mergedConfig
        }
        for (nodeId, runtimeConfig) in runtimeGraph.counterNodeConfigByNodeId
        where liveNodeIds.contains(nodeId) && baseline.counterNodeConfigByNodeId[nodeId] != runtimeConfig {
            var mergedConfig = mergedGraph.counterNodeConfigByNodeId[nodeId] ?? runtimeConfig
            mergedConfig.currentCount = runtimeConfig.currentCount
            mergedGraph.counterNodeConfigByNodeId[nodeId] = mergedConfig
        }
        for (nodeId, runtimeConfig) in runtimeGraph.sequenceNodeConfigByNodeId
        where liveNodeIds.contains(nodeId) && baseline.sequenceNodeConfigByNodeId[nodeId] != runtimeConfig {
            var mergedConfig = mergedGraph.sequenceNodeConfigByNodeId[nodeId] ?? runtimeConfig
            mergedConfig.currentStep = runtimeConfig.currentStep
            mergedGraph.sequenceNodeConfigByNodeId[nodeId] = mergedConfig
        }
        for (nodeId, runtimeConfig) in runtimeGraph.latchNodeConfigByNodeId
        where liveNodeIds.contains(nodeId) && baseline.latchNodeConfigByNodeId[nodeId] != runtimeConfig {
            var mergedConfig = mergedGraph.latchNodeConfigByNodeId[nodeId] ?? runtimeConfig
            mergedConfig.isEnabled = runtimeConfig.isEnabled
            mergedGraph.latchNodeConfigByNodeId[nodeId] = mergedConfig
        }

        return mergedGraph
    }

    /// Saves the results in `graph` that differ from `baseline`, the graph it started as.
    private func persistUpdatedGraph(_ graph: DashboardGraph, changedFrom baseline: DashboardGraph, for tabId: UUID) {
        let applyUpdate = {
            let mergedGraph = self.mergedGraphPreservingEditorState(graph, changedFrom: baseline, for: tabId)
            self.activeTabGraphUpdater?(tabId, mergedGraph)
            if let tabIndex = self.activeTabs.firstIndex(where: { $0.id == tabId }) {
                self.activeTabs[tabIndex].graph = mergedGraph
            }
            // The dashboard hands its graph back when it next redraws. An automation that runs
            // before then must already see this result.
            self.tabSnapshotLock.lock()
            if self.lastKnownActiveTab?.id == tabId {
                self.lastKnownActiveTab?.graph = mergedGraph
            }
            if let index = self.cachedActiveTabs.firstIndex(where: { $0.id == tabId }) {
                if self.cachedActiveTabs[index].automationMode == .universal {
                    self.cachedUniversalGraph = mergedGraph
                } else {
                    self.cachedActiveTabs[index].graph = mergedGraph
                }
            }
            self.tabSnapshotLock.unlock()
        }

        if Thread.isMainThread {
            applyUpdate()
        } else {
            DispatchQueue.main.async(execute: applyUpdate)
        }
    }

    /// `isEnabled` is published, so writing even the same value redraws every view that
    /// observes the runtime, the dashboard root included. The Automation view enables it each
    /// time it appears, which cost about 55 ms per switch on a big board.
    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
    }

    func debugRunConditionNode(nodeId: UUID) {
        guard let tab = tabsToProcess().first, let graph = effectiveGraph(for: tab) else { return }
        let stops = currentFlowStops()
        let flow = Task { @MainActor in
            let baselineGraph = effectiveGraph(for: tab) ?? graph
            var liveGraph = baselineGraph
            let context = makeExecutionContext(tab: tab, graph: liveGraph)
            let payload = GraphTriggerPayload(sourceNodeId: nodeId, eventKind: "condition.debug")
            let branch = evaluateCondition(nodeId: nodeId, payload: payload, graph: &liveGraph, tab: tab)
                ? GraphAutomationTraversal.UtilityBranch.`true`
                : GraphAutomationTraversal.UtilityBranch.`false`
            await executeGraphFlow(
                from: nodeId,
                sourcePortId: GraphAutomationTraversal.conditionOutputPortId(nodeId: nodeId, branch: branch),
                payload: payload,
                graph: &liveGraph,
                tab: tab,
                context: context,
                visited: [],
                savingChangesFrom: baselineGraph
            )
        }
        trackFlow(flow, startedAtStop: stops)
    }

    // De-dupe synthesized trigger fires (e.g., when multiple OSC packets arrive quickly or both view+runtime fire).
    private var lastSynthesizedFireByTriggerId: [UUID: TimeInterval] = [:]
    private let synthFireMinInterval: TimeInterval = 0.20

    // De-dupe *all* trigger-fired events (covers view-posted + runtime-posted duplicates).
    private var lastTriggerFireById: [UUID: TimeInterval] = [:]
    // Per-rule dedup key: "nodeId:ruleId" — prevents node-level dedup from blocking independent rules.
    private var lastTriggerFireByRuleKey: [String: TimeInterval] = [:]
    private let triggerFireMinInterval: TimeInterval = 0.20
    private var lastDebugBannerTime: TimeInterval = 0
    private var lastWordTriggerFireByRuleId: [UUID: TimeInterval] = [:]
    private var lastWordTriggerMatchByRuleId: [UUID: TimeInterval] = [:]
    private var lastWordTriggerEntryIdByRuleId: [UUID: UUID] = [:]
    private var lastWordTriggerMatchCountByRuleId: [UUID: Int] = [:]
    /// When a word passed from a holding computer last fired each rule here.
    private var lastForwardedWordTriggerByRuleId: [UUID: TimeInterval] = [:]
    /// When each rule last fired from a word this computer heard itself.
    private var lastLocalWordTriggerByRuleId: [UUID: TimeInterval] = [:]
    /// Two computers transcribing the same voice finish the line at different moments, so a
    /// word heard here and the same word passed from another computer count as one this long.
    static let forwardedWordDedupeSeconds: TimeInterval = 3
    /// The time trigger cooldowns and duplicate checks are measured against. Replaceable so
    /// tests control time.
    var triggerClock: () -> Date = { Date() }

    /// Called with each fire of a trigger only this computer receives (OSC, MIDI, a dB level, a
    /// keystroke) while another computer runs the automations, so `AutomationRunnerCoordinator`
    /// can pass it to that computer. Called on the runtime's queue.
    var onHeldTriggerFire: ((ForwardedTriggerFire) -> Void)?
    /// When a trigger passed from a holding computer last fired each node here.
    private var lastForwardedFireByNodeId: [UUID: TimeInterval] = [:]
    /// When each node last fired from something this computer received itself (not passed on).
    private var lastLocalFireByNodeId: [UUID: TimeInterval] = [:]
    /// The same OSC message or MIDI note reaching two computers arrives within this of itself, so
    /// a fire received here and the same fire passed from another computer count as one.
    static let forwardedFireDedupeSeconds: TimeInterval = 1

    /// Called with each trigger word heard while another computer runs the automations, so
    /// `AutomationRunnerCoordinator` can pass it to that computer.
    var onHeldWordTrigger: ((ForwardedWordTrigger) -> Void)?
    private var lastDbThresholdFireByNodeId: [UUID: TimeInterval] = [:]
    private var wordTriggerRegexCache: [UUID: (pattern: String, regex: NSRegularExpression)] = [:]
    private var recentMidiSendBySignature: [String: TimeInterval] = [:]
    private let midiEchoSuppressWindow: TimeInterval = 2.0

    private init() {
        #if DEBUG
        print("[AutomationRuntime] init")
        #endif
        // Ensure the automation runtime is always listening, regardless of whether Graph or Canvas UI is mounted.
        start()
    }

    private func recordRuntimeCounter(_ key: String, by amount: Int = 1) {
        Task { @MainActor in
            RelayDiagnosticsStore.shared.incrementCounter(key, by: amount)
        }
    }

    private func recordRuntimePerf(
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

    private func postDebugBanner(title: String, message: String) {
        let now = Date().timeIntervalSince1970
        if (now - lastDebugBannerTime) < 0.8 { return }
        lastDebugBannerTime = now
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: ActionNodeNotifications.notify,
                object: nil,
                userInfo: [
                    ActionNodeUserInfoKeys.title: title,
                    ActionNodeUserInfoKeys.message: message,
                    ActionNodeUserInfoKeys.durationSeconds: 3.0
                ]
            )
        }
    }

    // MARK: - Send-All toggle resolution (separate from Direct-to-Console)

    /// Resolve the Send-All action node's toggles from the graph model.
    /// IMPORTANT: This must NOT read any OSC Receive (direct-to-console) toggle state.
    private func resolvedSendAllFlags(actionNodeId: UUID, graph: DashboardGraph) -> (includeAssignments: Bool, includeSnapshots: Bool, delayMs: Double) {
        // Defaults match historical behavior.
        var includeAssignments: Bool = true
        var includeSnapshots: Bool = true
        var delayMs: Double = 0

        let gm = Mirror(reflecting: graph)
        let possibleKeys = [
            "sendAllActionConfigByNodeId",
            "sendAllConsolesActionConfigByNodeId",
            "sendAllToConsolesActionConfigByNodeId"
        ]

        for dictKey in possibleKeys {
            guard let child = gm.children.first(where: { $0.label == dictKey }) else { continue }

            // UUID-keyed dictionary
            if let dict = child.value as? [UUID: Any], let cfg = dict[actionNodeId] {
                let cm = Mirror(reflecting: cfg)
                if let a = cm.children.first(where: { $0.label == "includeAssignments" })?.value as? Bool { includeAssignments = a }
                if let s = cm.children.first(where: { $0.label == "includeSnapshots" })?.value as? Bool { includeSnapshots = s }

                if let d = cm.children.first(where: { $0.label == "delayMs" })?.value as? Double { delayMs = d }
                if let d = cm.children.first(where: { $0.label == "staggerMs" })?.value as? Double { delayMs = d }
                if let i = cm.children.first(where: { $0.label == "delayMs" })?.value as? Int { delayMs = Double(i) }
                if let i = cm.children.first(where: { $0.label == "staggerMs" })?.value as? Int { delayMs = Double(i) }

                return (includeAssignments, includeSnapshots, max(0, delayMs))
            }

            // String-keyed dictionary
            if let dict = child.value as? [String: Any], let cfg = dict[actionNodeId.uuidString] {
                let cm = Mirror(reflecting: cfg)
                if let a = cm.children.first(where: { $0.label == "includeAssignments" })?.value as? Bool { includeAssignments = a }
                if let s = cm.children.first(where: { $0.label == "includeSnapshots" })?.value as? Bool { includeSnapshots = s }

                if let d = cm.children.first(where: { $0.label == "delayMs" })?.value as? Double { delayMs = d }
                if let d = cm.children.first(where: { $0.label == "staggerMs" })?.value as? Double { delayMs = d }
                if let i = cm.children.first(where: { $0.label == "delayMs" })?.value as? Int { delayMs = Double(i) }
                if let i = cm.children.first(where: { $0.label == "staggerMs" })?.value as? Int { delayMs = Double(i) }

                return (includeAssignments, includeSnapshots, max(0, delayMs))
            }
        }

        return (includeAssignments, includeSnapshots, max(0, delayMs))
    }

    func start(center: NotificationCenter = .default) {
        // Idempotent: avoid double subscriptions (prevents duplicate sends).
        if hasStarted {
            #if DEBUG
            print("[AutomationRuntime] start: already started")
            #endif
            return
        }
        #if DEBUG
        print("[AutomationRuntime] start: installing observers")
        #endif
        hasStarted = true
#if os(macOS)
        installLocalKeyMonitorIfNeeded()
#endif

        // Raw OSC packet stream (used to raise trigger fires when trigger node views are not mounted).
        center.publisher(for: .oscReceivePacketDidArrive)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.oscPacket.received")
                #if DEBUG
                print("[AutomationRuntime] received .oscReceivePacketDidArrive")
                #endif
                self?.handleOSCPacket(note)
            }
            .store(in: &cancellables)

        // Raw MIDI message stream (used to raise trigger fires when trigger node views are not mounted).
        center.publisher(for: .midiReceiveMessageDidArrive)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.midiMessage.received")
                #if DEBUG
                print("[AutomationRuntime] received .midiReceiveMessageDidArrive")
                #endif
                self?.handleMIDIMessage(note)
            }
            .store(in: &cancellables)

        center.publisher(for: ActionNodeNotifications.midiSend)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleMIDISendEchoGuard(note)
            }
            .store(in: &cancellables)

        center.publisher(for: ActionNodeNotifications.smartLightSucceeded)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleSmartLightCompletion(note, outcome: "success")
                self?.handleSmartLightCompletion(note, outcome: "currentState")
            }
            .store(in: &cancellables)

        center.publisher(for: ActionNodeNotifications.smartLightFailed)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleSmartLightCompletion(note, outcome: "failure")
            }
            .store(in: &cancellables)

        // Back-compat: program change only.
        center.publisher(for: .midiReceiveProgramChangeDidArrive)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.midiProgramChange.received")
                #if DEBUG
                print("[AutomationRuntime] received .midiReceiveProgramChangeDidArrive")
                #endif
                self?.handleMIDIPacket(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .liveTranscriptionDidPublish)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.transcription.received")
                self?.handleLiveTranscriptionPublish(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .dbReaderDidPublish)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.dbReader.received")
                self?.handleDbReaderPublish(note)
            }
            .store(in: &cancellables)

        // Wireless + time trigger polling. Not paused with the view ticks.
        SharedSecondTicker.shared.automationPublisher
            .receive(on: queue)
            .sink { [weak self] now in
                self?.recordRuntimeCounter("runtime.event.secondTicker.received")
                self?.handleTriggerPoll(now)
            }
            .store(in: &cancellables)

        center.publisher(for: .relayPCOItemDidChange)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handlePCOItemChanged(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .relayMusicPlayerEvent)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleMusicPlayerEvent(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .pcoLiveItemChanged)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handlePCOLiveEvent(note, event: .liveItemChanged)
            }
            .store(in: &cancellables)

        center.publisher(for: .pcoLiveItemOverran)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handlePCOLiveEvent(note, event: .liveItemOverran)
            }
            .store(in: &cancellables)

        center.publisher(for: DAWTransportEvents.phaseChanged)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleDAWTransportPhaseChanged(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .relayProPresenterStateDidChange)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.handleProPresenterStateChanged(note)
            }
            .store(in: &cancellables)

        center.publisher(for: .relayLiveModeDidChange)
            .receive(on: queue)
            .sink { [weak self] note in
                // One notification covers both directions; route it to the matching trigger
                // kind (always passing .enterLiveMode meant Exit Live Mode triggers never fired).
                let isLive = (note.userInfo?["isLiveMode"] as? Bool) ?? false
                // Before the Enter/Exit Live Mode triggers run, so their flows see the new state.
                self?.setLiveMode(isLive)
                self?.handleAppStateEvent(isLive ? .enterLiveMode : .exitLiveMode, note: note)
            }
            .store(in: &cancellables)

        center.publisher(for: .relayTabDidChange)
            .receive(on: queue)
            .sink { [weak self] note in self?.handleAppStateEvent(.tabSwitch, note: note) }
            .store(in: &cancellables)

        center.publisher(for: .relayAutomationDidLaunch)
            .receive(on: queue)
            .sink { [weak self] note in self?.handleAppStateEvent(.appLaunch, note: note) }
            .store(in: &cancellables)

        center.publisher(for: .relayAutomationDidLaunch)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.resetLaunchResetNodes() }
            .store(in: &cancellables)

        center.publisher(for: Notification.Name("Relay.SetVariableActionFired"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] note in
                self?.handleSetVariableActionFired(note)
            }
            .store(in: &cancellables)

        // Unified trigger bus (preferred) -> run downstream actions.
        center.publisher(for: TriggerNodeNotifications.fired)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.triggerFired.received")
                self?.handleTriggerFired(note)
            }
            .store(in: &cancellables)

        // Back-compat trigger bus.
        center.publisher(for: .triggerNodeDidFire)
            .receive(on: queue)
            .sink { [weak self] note in
                self?.recordRuntimeCounter("runtime.event.triggerLegacy.received")
                self?.handleTriggerFiredLegacy(note)
            }
            .store(in: &cancellables)

        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .relayAutomationDidLaunch, object: nil)
        }
    }

    #if os(macOS)
    private func installLocalKeyMonitorIfNeeded() {
        DispatchQueue.main.async {
            guard self.localKeyMonitor == nil else { return }
            self.localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleLocalKeyEvent(event)
                return event
            }
        }
    }

    private func handleLocalKeyEvent(_ event: NSEvent) {
        guard isEnabled else { return }
        guard NSApp.isActive else { return }

        let tabs = tabsToProcess()
        guard !tabs.isEmpty else { return }
        // A text field being edited (tile name, rule phrase, inspector field) has the window's
        // field editor as first responder; keys that type text there aren't shortcuts.
        let isTyping = NSApp.keyWindow?.firstResponder is NSText

        // Match against the NSEvent here on the main thread, then do the cooldown bookkeeping on
        // `queue`: `lastSynthesizedFireByTriggerId` is also written there by the OSC/MIDI/PCO
        // handlers, and mutating the dictionary from two threads at once can crash.
        var matches: [(nodeId: UUID, cfg: DashboardGraph.KeystrokeTriggerConfig)] = []
        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (nodeKey, cfg) in graph.keystrokeTriggerConfigByNodeId {
                guard !isTyping || cfg.firesWhileTyping else { continue }
                guard keystrokeConfigMatches(cfg, event: event) else { continue }
                guard let nodeId = UUID(uuidString: nodeKey) else { continue }
                matches.append((nodeId, cfg))
            }
        }
        guard !matches.isEmpty else { return }

        queue.async { [weak self] in
            guard let self else { return }
            for (nodeId, cfg) in matches {
                let now = Date()
                let last = self.lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard now.timeIntervalSince1970 - last >= max(self.synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                self.lastSynthesizedFireByTriggerId[nodeId] = now.timeIntervalSince1970

                let userInfo: [AnyHashable: Any] = [
                    TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                    TriggerNodeUserInfoKeys.payloadText: self.formattedShortcutLabel(cfg),
                    TriggerNodeUserInfoKeys.payloadBoolean: true,
                    "source": "runtime.keystroke",
                    "timestamp": now,
                    "eventKind": "keystroke.trigger"
                ]
                // Keystroke triggers have always been posted on the main thread; keep that for
                // the SwiftUI listeners.
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: userInfo)
                }
            }
        }
    }

    private func keystrokeConfigMatches(_ cfg: DashboardGraph.KeystrokeTriggerConfig, event: NSEvent) -> Bool {
        let key = cfg.keyEquivalent.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return false }
        guard cfg.allowsRepeat || !event.isARepeat else { return false }
        guard event.modifierFlags.contains(.command) == cfg.requiresCommand else { return false }
        guard event.modifierFlags.contains(.shift) == cfg.requiresShift else { return false }
        guard event.modifierFlags.contains(.option) == cfg.requiresOption else { return false }
        guard event.modifierFlags.contains(.control) == cfg.requiresControl else { return false }
        let characters = (event.charactersIgnoringModifiers ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return characters == key
    }

    private func formattedShortcutLabel(_ cfg: DashboardGraph.KeystrokeTriggerConfig) -> String {
        var parts: [String] = []
        if cfg.requiresCommand { parts.append("Cmd") }
        if cfg.requiresShift { parts.append("Shift") }
        if cfg.requiresOption { parts.append("Option") }
        if cfg.requiresControl { parts.append("Control") }
        let key = cfg.keyEquivalent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !key.isEmpty { parts.append(key.uppercased()) }
        return parts.joined(separator: "+")
    }
    #endif

    private func handleOSCPacket(_ note: Notification) {
        guard isEnabled else {
            #if DEBUG
            print("[AutomationRuntime] handleOSCPacket: ignored because isEnabled=false")
            #endif
            return
        }
        let ui = note.userInfo ?? [:]
        #if DEBUG
        print("[AutomationRuntime] handleOSCPacket: userInfo keys=\(Array(ui.keys))")
        #endif

        // Best-effort extraction: support multiple key spellings.
        let port: Int? =
            (ui["port"] as? Int)
            ?? (ui["localPort"] as? Int)
            ?? (ui["listenPort"] as? Int)
            ?? (ui["udpPort"] as? Int)
            ?? ((ui["port"] as? NSNumber)?.intValue)
            ?? ((ui["localPort"] as? NSNumber)?.intValue)

        let address: String? =
            (ui["address"] as? String)
            ?? (ui["oscAddress"] as? String)
            ?? (ui["path"] as? String)
        let payloadText = ui[TriggerNodeUserInfoKeys.payloadText] as? String
        let payloadNumber = ui[TriggerNodeUserInfoKeys.payloadNumber] as? Double
        let payloadBoolean = ui[TriggerNodeUserInfoKeys.payloadBoolean] as? Bool

        guard let port = port, let address = address, !address.isEmpty else {
            #if DEBUG
            print("[AutomationRuntime] handleOSCPacket: missing fields port=\(String(describing: port)) address=\(String(describing: address))")
            #endif
            return
        }

        #if DEBUG
        print("[AutomationRuntime] OSC packet observed port=\(port) address=\(address)")
        #endif

        // When graph trigger views are not mounted (Canvas mode), raise trigger fires here.
        let tabs = tabsToProcess()
        #if DEBUG
        let providerState = (activeTabProvider == nil) ? "nil" : "set"
        let providerReturned = (currentTabFromProvider() == nil) ? "nil" : "value"
        let cachedState = (readLastKnownActiveTab() == nil) ? "nil" : "value"
        print("[AutomationRuntime] tabsToProcess=\(tabs.count) activeTabProvider=\(providerState) providerReturned=\(providerReturned) cachedTab=\(cachedState) activeTabs=\(readActiveTabs().count)")
        #endif
        guard !tabs.isEmpty else {
            #if DEBUG
            print("[AutomationRuntime] OSC received but no tabs to process (provider returned nil and activeTabs empty).")
            #endif
            return
        }

        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else {
                #if DEBUG
                print("[AutomationRuntime] tab=\(tab.name) has no graph; skipping")
                #endif
                continue
            }

            var matchedCount = 0
            for (key, cfg) in graph.oscReceiveConfigByNodeId {
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)
                guard oscReceiveConfigMatches(cfg: cfg, port: port, address: address) else { continue }
                guard shouldEmitOSCTrigger(nodeId: nodeId, graph: graph) else { continue }

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= synthFireMinInterval else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                matchedCount += 1
                postMatchedOSCTrigger(
                    nodeId: nodeId,
                    address: address,
                    port: port,
                    payloadText: payloadText,
                    payloadNumber: payloadNumber,
                    payloadBoolean: payloadBoolean
                )
            }

            #if DEBUG
            print("[AutomationRuntime] OSC matched \(matchedCount) trigger(s) on tab=\(tab.name) port=\(port) address=\(address)")
            #endif
        }
    }

    private func handleMIDIMessage(_ note: Notification) {
        guard isEnabled else { return }
        let ui = note.userInfo ?? [:]

        let kindRaw = (ui["kind"] as? String) ?? "programChange"
        let kind = MIDIMessageKind(rawValue: kindRaw) ?? .programChange

        let channel: Int? =
            (ui["channel"] as? Int)
            ?? ((ui["channel"] as? NSNumber)?.intValue)

        let program: Int? =
            (ui["program"] as? Int)
            ?? ((ui["program"] as? NSNumber)?.intValue)

        let noteNumber: Int? =
            (ui["note"] as? Int)
            ?? ((ui["note"] as? NSNumber)?.intValue)

        let velocity: Int? =
            (ui["velocity"] as? Int)
            ?? ((ui["velocity"] as? NSNumber)?.intValue)

        let control: Int? =
            (ui["control"] as? Int)
            ?? ((ui["control"] as? NSNumber)?.intValue)

        let value: Int? =
            (ui["value"] as? Int)
            ?? ((ui["value"] as? NSNumber)?.intValue)

        let sysex: [UInt8]? = ui["sysex"] as? [UInt8]

        let now = Date().timeIntervalSince1970
        var signature: String? = nil

        if let rawBytes = ui["rawBytes"] as? [UInt8] {
            signature = midiSignature(rawBytes)
        } else {
            signature = midiSignature(
                kind: kind,
                channel: channel,
                program: program,
                note: noteNumber,
                velocity: velocity,
                control: control,
                value: value,
                sysex: sysex
            )
        }

        if let signature {
            if let last = recentMidiSendBySignature[signature], (now - last) <= midiEchoSuppressWindow {
                return
            }
            pruneRecentMidiSends(now: now)
        }

        let tabs = tabsToProcess()
        guard !tabs.isEmpty else { return }

        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }

            var matchedCount = 0
            let mirror = Mirror(reflecting: graph)
            guard let dictChild = mirror.children.first(where: { $0.label == "midiReceiveConfigByNodeId" }) else {
                continue
            }
            let hasMidiReceiveNodes: Bool = {
                if let dict = dictChild.value as? [String: DashboardGraph.MIDIReceiveConfig] {
                    return !dict.isEmpty
                }
                if let dict = dictChild.value as? [UUID: DashboardGraph.MIDIReceiveConfig] {
                    return !dict.isEmpty
                }
                return !graph.moduleGroupNodeInstances.filter { $0.groupKey.contains("midiReceive") }.isEmpty
            }()
            guard hasMidiReceiveNodes else { continue }

            if let dict = dictChild.value as? [String: DashboardGraph.MIDIReceiveConfig] {
                for (k, cfg) in dict {
                    let nodeId = resolveTriggerNodeId(key: k, cfgAny: cfg, graph: graph)
                    if midiReceiveConfigMatches(
                        cfgAny: cfg,
                        kind: kind,
                        program: program,
                        channel: channel,
                        note: noteNumber,
                        control: control,
                        value: value,
                        sysex: sysex
                    ) {
                        let directConsoleIds = directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId)
                        guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId) || !directConsoleIds.isEmpty else { continue }

                        let now = Date().timeIntervalSince1970
                        let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                        guard (now - last) >= synthFireMinInterval else { continue }
                        lastSynthesizedFireByTriggerId[nodeId] = now

                        matchedCount += 1
                        NotificationCenter.default.post(
                            name: TriggerNodeNotifications.fired,
                            object: nil,
                            userInfo: [
                                TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                                "source": "runtime.midi",
                                "timestamp": Date()
                            ]
                        )
                    }
                }
            }

            if let dict = dictChild.value as? [UUID: DashboardGraph.MIDIReceiveConfig] {
                for (k, cfg) in dict {
                    let nodeId = resolveTriggerNodeId(key: k.uuidString, cfgAny: cfg, graph: graph)
                    if midiReceiveConfigMatches(
                        cfgAny: cfg,
                        kind: kind,
                        program: program,
                        channel: channel,
                        note: noteNumber,
                        control: control,
                        value: value,
                        sysex: sysex
                    ) {
                        let directConsoleIds = directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId)
                        guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId) || !directConsoleIds.isEmpty else { continue }

                        let now = Date().timeIntervalSince1970
                        let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                        guard (now - last) >= synthFireMinInterval else { continue }
                        lastSynthesizedFireByTriggerId[nodeId] = now

                        matchedCount += 1
                        NotificationCenter.default.post(
                            name: TriggerNodeNotifications.fired,
                            object: nil,
                            userInfo: [
                                TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                                "source": "runtime.midi",
                                "timestamp": Date()
                            ]
                        )
                    }
                }
            }

            #if DEBUG
            print("[AutomationRuntime] MIDI matched \(matchedCount) trigger(s) on tab=\(tab.name) kind=\(kind.rawValue)")
            #endif

        }
    }

    private func handleMIDIPacket(_ note: Notification) {
        var info = note.userInfo ?? [:]
        info["kind"] = "programChange"
        let wrapped = Notification(
            name: .midiReceiveMessageDidArrive,
            object: note.object,
            userInfo: info
        )
        handleMIDIMessage(wrapped)
    }

    private func handleMIDISendEchoGuard(_ note: Notification) {
        let ui = note.userInfo ?? [:]
        guard let rawBytes = ui[ActionNodeUserInfoKeys.midiBytes] as? [UInt8] else { return }
        let signature = midiSignature(rawBytes)
        recentMidiSendBySignature[signature] = Date().timeIntervalSince1970
    }

    private func midiSignature(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    private func midiSignature(
        kind: MIDIMessageKind,
        channel: Int?,
        program: Int?,
        note: Int?,
        velocity: Int?,
        control: Int?,
        value: Int?,
        sysex: [UInt8]?
    ) -> String {
        switch kind {
        case .noteOn:
            return "noteOn:\(channel ?? -1):\(note ?? -1):\(velocity ?? -1)"
        case .noteOff:
            return "noteOff:\(channel ?? -1):\(note ?? -1):\(velocity ?? -1)"
        case .programChange:
            return "program:\(channel ?? -1):\(program ?? -1)"
        case .controlChange:
            return "cc:\(channel ?? -1):\(control ?? -1):\(value ?? -1)"
        case .sysex:
            if let sysex {
                return "sysex:\(midiSignature(sysex))"
            }
            return "sysex:"
        }
    }

    private func pruneRecentMidiSends(now: TimeInterval) {
        recentMidiSendBySignature = recentMidiSendBySignature.filter { (_, ts) in
            (now - ts) <= midiEchoSuppressWindow
        }
    }

    /// Internal (not private) so tests can drive it.
    func handleLiveTranscriptionPublish(_ note: Notification) {
        guard isEnabled else { return }
        guard let ui = note.userInfo,
              let tileId = ui["tileId"] as? UUID,
              let payload = ui["payload"] as? TranscriptOutputPayload else { return }
        // Evaluate the entries this publish actually added or updated. `latestEntry` is the
        // newest by timestamp, which with several sources is often not the line that just
        // finalized, so its triggers were silently skipped. Re-filter/trim publishes carry no
        // changed entries and never re-fire triggers.
        let changedEntries = payload.changedEntries
        guard !changedEntries.isEmpty else { return }

        let tabs = tabsToProcess(forTile: tileId)
        guard !tabs.isEmpty else { return }

        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            let eligibleNodeIds = wordTriggerNodeIds(heardBy: tileId, on: tab, graph: graph)
            guard !eligibleNodeIds.isEmpty else { continue }
            for entry in changedEntries {
                // Per-entry phrase dedup: prevents two configs with the same phrase (e.g. a
                // standalone word trigger node + the canvas transcription node both having "hello")
                // from firing the same action twice for a single transcript entry.
                var firedPhrases: Set<String> = []
                for nodeId in eligibleNodeIds {
                    let cfg = graph.wordTriggerConfigByNodeId[nodeId.uuidString] ?? DashboardGraph.WordTriggerConfig()
                    for rule in cfg.rules {
                        guard shouldFireWordRule(rule, entry: entry) else { continue }
                        let phraseKey = rule.phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        guard firedPhrases.insert(phraseKey).inserted else { continue }
                        postWordTrigger(nodeId: nodeId, rule: rule, entry: entry)
                    }
                }
            }
        }
    }

    /// The Word Trigger nodes that hear `tileId` (a Live Transcription tile on `tab`) in `graph`.
    private func wordTriggerNodeIds(heardBy tileId: UUID, on tab: DashboardTab, graph: DashboardGraph) -> [UUID] {
        var candidateNodeIds: [UUID] = graph.wordTriggerConfigByNodeId.keys.compactMap(UUID.init(uuidString:))

        // Include canvas-backed transcription node (if present on this tab)
        let transcriptionNodeId: UUID? = tab.tiles.contains(where: { tile in
            (tile.modules ?? []).contains { module in
                if case .liveTranscription = module.kind { return true }
                return false
            }
        }) ? groupNodeId(for: tab.id, groupKey: "moduleGroup.transcription") : nil
        if let transcriptionNodeId {
            candidateNodeIds.append(transcriptionNodeId)
        }

        let otherTabsTranscriptionNodeIds = otherTabsCanvasNodeIds(groupKey: "moduleGroup.transcription", except: tab)
        candidateNodeIds = Array(Set(candidateNodeIds).subtracting(otherTabsTranscriptionNodeIds))
        guard !candidateNodeIds.isEmpty else { return [] }

        var sourceNodeIds: [UUID] = [tileId]
        if let transcriptionNodeId { sourceNodeIds.append(transcriptionNodeId) }

        let isUniversal = (tab.automationMode == .universal)
        return candidateNodeIds.filter { nodeId in
            // Per-tab graphs keep the explicit tile-link requirement.
            nodeId == transcriptionNodeId || isUniversal
                || isLinked(fromNodeIds: sourceNodeIds, toNodeId: nodeId, graph: graph)
        }
    }

    /// The rules a Live Transcription tile can fire, which it underlines: read from the graph
    /// that runs (the shared graph under shared automation), not from the tab's own graph.
    func wordTriggerRules(heardBy tileId: UUID, on tab: DashboardTab) -> [DashboardGraph.WordTriggerRule] {
        guard let graph = effectiveGraph(for: tab) else { return [] }
        return wordTriggerNodeIds(heardBy: tileId, on: tab, graph: graph)
            .sorted { $0.uuidString < $1.uuidString }
            .flatMap { graph.wordTriggerConfigByNodeId[$0.uuidString]?.rules ?? [] }
            .filter { !$0.phrase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// A trigger word another computer heard while this one runs the automations: fire it here,
    /// unless this computer heard the same word itself a moment ago. Returns false when the
    /// rule isn't on this dashboard.
    func receiveForwardedWordTrigger(_ trigger: ForwardedWordTrigger) -> Bool {
        guard isEnabled else { return false }
        let graphs = [cachedUniversalGraphSnapshot()] + tabsToProcess().map { effectiveGraph(for: $0) }
        guard let rule = graphs.lazy.compactMap({ graph in
            graph?.wordTriggerConfigByNodeId[trigger.nodeId.uuidString]?.rules.first { $0.id == trigger.ruleId }
        }).first else { return false }

        let now = triggerClock().timeIntervalSince1970
        let window = max(rule.cooldownSeconds + 0.5, Self.forwardedWordDedupeSeconds)
        // The runtime's queue owns these records (`handleLiveTranscriptionPublish` writes them).
        let heardHereAlready: Bool = queue.sync {
            // The same word, heard here too.
            if let last = lastLocalWordTriggerByRuleId[rule.id], (now - last) < window { return true }
            // The rule's own cooldown, as for words heard here.
            if let last = lastWordTriggerFireByRuleId[rule.id], (now - last) < rule.cooldownSeconds + 0.5 { return true }
            lastWordTriggerFireByRuleId[rule.id] = now
            lastForwardedWordTriggerByRuleId[rule.id] = now
            return false
        }
        if heardHereAlready { return true }

        let info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: trigger.nodeId,
            "matchPhrase": rule.phrase,
            "matchedRuleId": rule.id,
            "sourceId": trigger.sourceId,
            "sourceName": trigger.sourceName,
            "matchedText": trigger.matchedText,
            "timestamp": trigger.timestamp,
            "forwardedFrom": trigger.fromDeviceName
        ]
        NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
        return true
    }

    private func cachedUniversalGraphSnapshot() -> DashboardGraph? {
        tabSnapshotLock.lock()
        defer { tabSnapshotLock.unlock() }
        return cachedUniversalGraph
    }

    /// What kind of trigger `nodeId` is when only the computer it happens on receives it ("osc",
    /// "midi", "dbLevel", "keystroke"); nil for triggers every computer gets itself.
    func localInputKind(of nodeId: UUID, source: String? = nil) -> String? {
        switch source {
        case "runtime.osc": return "osc"
        case "runtime.midi": return "midi"
        case "runtime.dbReader": return "dbLevel"
        case "runtime.keystroke": return "keystroke"
        case "runtime.timecode": return "timecode"
        case "runtime.dawTransport": return "dawTransport"
        default: break
        }
        let graphs = ([cachedUniversalGraphSnapshot()] + tabsToProcess().map { effectiveGraph(for: $0) }).compactMap { $0 }
        for graph in graphs {
            func has<C>(_ configs: [String: C]) -> Bool {
                configs[nodeId.uuidString] != nil
                    || configs.contains { resolveTriggerNodeId(key: $0.key, cfgAny: $0.value, graph: graph) == nodeId }
            }
            if has(graph.oscReceiveConfigByNodeId) { return "osc" }
            if has(graph.midiReceiveConfigByNodeId) { return "midi" }
            if has(graph.dbThresholdConfigByNodeId) { return "dbLevel" }
            if has(graph.keystrokeTriggerConfigByNodeId) { return "keystroke" }
            if has(graph.timecodeTriggerConfigByNodeId) { return "timecode" }
            if has(graph.dawTransportTriggerConfigByNodeId) { return "dawTransport" }
        }
        return nil
    }

    /// A trigger another computer received while this one runs the automations: fire it here,
    /// unless this computer received the same one itself a moment ago. Returns false when the
    /// node isn't such a trigger on this dashboard.
    func receiveForwardedTriggerFire(_ fire: ForwardedTriggerFire) -> Bool {
        guard isEnabled, localInputKind(of: fire.nodeId) != nil else { return false }
        let now = triggerClock().timeIntervalSince1970
        // The runtime's queue owns these records (`handleTriggerFired` writes them).
        let gotItHereAlready: Bool = queue.sync {
            if let last = lastLocalFireByNodeId[fire.nodeId], (now - last) < Self.forwardedFireDedupeSeconds { return true }
            lastForwardedFireByNodeId[fire.nodeId] = now
            return false
        }
        if gotItHereAlready { return true }

        var info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: fire.nodeId,
            "source": "forwarded.\(fire.kind)",
            "timestamp": fire.timestamp,
            "forwardedFrom": fire.fromDeviceName
        ]
        if let eventKind = fire.eventKind { info["eventKind"] = eventKind }
        if let text = fire.text { info[TriggerNodeUserInfoKeys.payloadText] = text }
        if let number = fire.number { info[TriggerNodeUserInfoKeys.payloadNumber] = number }
        if let boolean = fire.boolean { info[TriggerNodeUserInfoKeys.payloadBoolean] = boolean }
        if let address = fire.address { info[TriggerNodeUserInfoKeys.address] = address }
        if let localPort = fire.localPort { info[TriggerNodeUserInfoKeys.localPort] = localPort }
        NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
        return true
    }

    /// Whether an automation here starts from this button on `tab`.
    func hasAutomation(fromButton buttonID: UUID, module moduleID: UUID, on tab: DashboardTab) -> Bool {
        guard let graph = effectiveGraph(for: tab),
              let module = Self.buttonModule(moduleID, on: tab),
              module.buttons.contains(where: { $0.id == buttonID }) else { return false }
        return !GraphAutomationTraversal.downstreamConnections(
            graph: graph,
            sourceNodeId: moduleID,
            sourcePortId: Self.outputPortID(ofButton: buttonID, in: module, moduleID: moduleID),
            resolveNodeIdFromPortId: { self.resolveNodeId(fromPortId: $0, graph: graph) }
        ).isEmpty
    }

    private static func buttonModule(_ moduleID: UUID, on tab: DashboardTab) -> ButtonModuleModel? {
        for module in tab.tiles.flatMap({ $0.modules ?? [] }) where module.id == moduleID {
            if case .button(let model) = module.kind { return model }
        }
        return nil
    }

    /// A tile with one button starts its automation from the tile itself, so nil.
    private static func outputPortID(ofButton buttonID: UUID, in module: ButtonModuleModel, moduleID: UUID) -> String? {
        module.buttons.count > 1 ? GraphAutomationTraversal.buttonOutputPortId(nodeId: moduleID, buttonConfigId: buttonID) : nil
    }

    /// The tab this computer shares as `groupID`, when its automations are on the shared board. A
    /// tab with a board of its own takes it along to the other computers.
    private func sharedTabWithAutomationHere(_ groupID: String) -> DashboardTab? {
        readActiveTabs().first { $0.syncGroupID == groupID && $0.syncIsOwner && $0.automationMode == .universal }
    }

    /// The buttons on a tab this computer shares that start an automation here.
    func automatedButtonIDs(onSharedTab groupID: String) -> Set<UUID> {
        guard isEnabled, let tab = sharedTabWithAutomationHere(groupID) else { return [] }
        var ids: Set<UUID> = []
        for module in tab.tiles.flatMap({ $0.modules ?? [] }) {
            guard case .button(let model) = module.kind else { continue }
            ids.formUnion(model.buttons.map(\.id).filter { hasAutomation(fromButton: $0, module: module.id, on: tab) })
        }
        return ids
    }

    /// Runs what a button starts, for a linked computer that has the tab open.
    func receiveForwardedButtonPress(_ press: ForwardedButtonPress) -> ButtonPressAnswer {
        guard isEnabled, let tab = sharedTabWithAutomationHere(press.groupID),
              let module = Self.buttonModule(press.moduleID, on: tab),
              module.buttons.contains(where: { $0.id == press.buttonID }) else { return .refused }
        guard hasAutomation(fromButton: press.buttonID, module: press.moduleID, on: tab) else { return .nothingLinked }
        // What the tile posts when it's pressed here (`ButtonItemView.emitPressEvent`).
        var info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: press.moduleID,
            TriggerNodeUserInfoKeys.source: "canvas.button",
            TriggerNodeUserInfoKeys.timestamp: Date(),
            "eventKind": "button.press",
            "forwardedFrom": press.fromDeviceName
        ]
        if module.buttons.count > 1 { info["buttonConfigId"] = press.buttonID }
        NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
        return .ran
    }

    /// Passes a fire held here to the computer that runs the automations, when only this
    /// computer received it.
    private func passOnIfHeld(_ id: UUID, userInfo ui: [AnyHashable: Any]) {
        // In sandbox mode it would really be sent from there.
        guard !isSandboxedNow, ui["forwardedFrom"] == nil, let onHeldTriggerFire,
              case .held? = outsideSendHold(userInfo: ui), currentRunnerHold != nil,
              let kind = localInputKind(of: id, source: ui["source"] as? String) else { return }
        onHeldTriggerFire(ForwardedTriggerFire(
            dashboardID: "",
            nodeId: id,
            kind: kind,
            eventKind: ui["eventKind"] as? String,
            text: ui[TriggerNodeUserInfoKeys.payloadText] as? String,
            number: ui[TriggerNodeUserInfoKeys.payloadNumber] as? Double,
            boolean: ui[TriggerNodeUserInfoKeys.payloadBoolean] as? Bool,
            address: ui[TriggerNodeUserInfoKeys.address] as? String,
            localPort: ui[TriggerNodeUserInfoKeys.localPort] as? Int,
            timestamp: (ui["timestamp"] as? Date) ?? triggerClock(),
            fromDeviceName: ""
        ))
    }

    /// Internal (not private) so tests can drive it.
    func handleDbReaderPublish(_ note: Notification) {
        guard isEnabled else { return }
        guard let ui = note.userInfo,
              let tileId = ui["tileId"] as? UUID,
              let payload = ui["payload"] as? DbReaderOutputPayload else { return }

        if payload.isStale { return }

        let tabs = tabsToProcess(forTile: tileId)
        guard !tabs.isEmpty else { return }

        func value(for metric: DashboardGraph.DbThresholdMetric, payload: DbReaderOutputPayload) -> Double {
            switch metric {
            case .spl:
                return payload.spl
            case .peak:
                return payload.peak
            case .rawDbFS:
                return payload.rawDbFS
            case .rawPeakDbFS:
                return payload.rawPeakDbFS
            }
        }

        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            let dbNodes = graph.moduleGroupNodeInstances.filter { $0.groupKey.contains("dbThreshold") }
            var candidateNodeIds: [UUID] = dbNodes.map { $0.id }

            let dbReaderTileIds: [UUID] = tab.tiles.compactMap { tile in
                let hasDbReader = (tile.modules ?? []).contains { module in
                    if case .dbReader = module.kind { return true }
                    return false
                }
                return hasDbReader ? tile.id : nil
            }
            let hasDbReader = !dbReaderTileIds.isEmpty
            let hasSingleDbReader = dbReaderTileIds.count == 1

            if hasDbReader {
                candidateNodeIds.append(groupNodeId(for: tab.id, groupKey: "moduleGroup.dbThreshold"))
            }

            let otherTabsDbNodeIds = otherTabsCanvasNodeIds(groupKey: "moduleGroup.dbThreshold", except: tab)
            candidateNodeIds = Array(Set(candidateNodeIds).subtracting(otherTabsDbNodeIds))
            guard !candidateNodeIds.isEmpty else { continue }

            let sourceNodeIds: [UUID] = [tileId]

            let isUniversal = (tab.automationMode == .universal)
            for nodeId in candidateNodeIds {
                let isExplicitlyLinked = isLinked(fromNodeIds: sourceNodeIds, toNodeId: nodeId, graph: graph)
                if !isUniversal && !isExplicitlyLinked && !hasSingleDbReader { continue }

                let cfg = graph.dbThresholdConfigByNodeId[nodeId.uuidString] ?? DashboardGraph.DbThresholdTriggerConfig()
                let metricValue = value(for: cfg.metric, payload: payload)
                let shouldFire: Bool = {
                    switch cfg.comparison {
                    case .above:
                        return metricValue >= cfg.threshold
                    case .below:
                        return metricValue <= cfg.threshold
                    }
                }()

                guard shouldFire else { continue }

                let now = Date().timeIntervalSince1970
                let cooldown = max(0, cfg.cooldownSeconds)
                if let last = lastDbThresholdFireByNodeId[nodeId], (now - last) < cooldown { continue }
                lastDbThresholdFireByNodeId[nodeId] = now

                let info: [AnyHashable: Any] = [
                    TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                    "source": "runtime.dbReader",
                    "timestamp": Date(),
                    "metric": cfg.metric.rawValue,
                    "comparison": cfg.comparison.rawValue,
                    "threshold": cfg.threshold,
                    "value": metricValue,
                    "tileId": tileId
                ]

                NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
            }
        }
    }

    /// "Plan updated": fires when `pcoRundownSnapshotTitles` changes (plan loaded/refreshed).
    /// LIVE events come through `handlePCOLiveEvent`.
    private func handlePCOItemChanged(_ note: Notification) {
        guard isEnabled else { return }
        let titles = (note.userInfo?["titles"] as? [String]) ?? []
        let cleanTitles = titles.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let firstTitle = cleanTitles.first ?? ""

        let tabs = tabsToProcess()
        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.pcoItemChangedConfigByNodeId where cfg.event == .planUpdated {
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)

                let filter = cfg.titleFilter.trimmingCharacters(in: .whitespacesAndNewlines)
                if !filter.isEmpty {
                    // Exact match against any item in the new titles list (case-insensitive).
                    // The UI picker sets the filter to a full title string, so use equality not contains.
                    let matched = cleanTitles.contains { $0.caseInsensitiveCompare(filter) == .orderedSame }
                    guard matched else { continue }
                }

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        TriggerNodeUserInfoKeys.payloadText: firstTitle,
                        "source": "runtime.pcoItemChanged",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    /// Planning Center LIVE moved on or an item ran over (`PCOLiveStatusService`). Fires the
    /// Planning Center triggers set to that event, on the graphs that run now, when the plan
    /// is one of this dashboard's tabs' plans.
    private func handlePCOLiveEvent(_ note: Notification, event: DashboardGraph.PCOItemChangedTriggerConfig.Event) {
        guard isEnabled else { return }
        let info = note.userInfo ?? [:]
        let planID = info[PCOLiveStatusService.UserInfoKey.planID] as? String ?? ""
        let title = (info[PCOLiveStatusService.UserInfoKey.title] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !planID.isEmpty, readActiveTabs().contains(where: { $0.planID == planID }) else { return }

        for tab in tabsToProcess() {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.pcoItemChangedConfigByNodeId where cfg.event == event {
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)
                guard Self.pcoLiveTriggerMatches(filter: cfg.titleFilter, title: title) else { continue }

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        TriggerNodeUserInfoKeys.payloadText: title,
                        "source": event == .liveItemChanged ? "runtime.pcoLiveItemChanged" : "runtime.pcoLiveItemOverran",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    /// Fires Music Player triggers for a play, pause, track change or quit that
    /// `MusicPlayerHub` saw. The text passed on is "Title — Artist".
    private func handleMusicPlayerEvent(_ note: Notification) {
        guard isEnabled else { return }
        guard let raw = note.userInfo?["event"] as? String, let event = MusicPlayerEvent(rawValue: raw) else { return }
        let app = (note.userInfo?["app"] as? String).flatMap(MusicPlayerApp.init(rawValue:)) ?? .spotify
        let summary = (note.userInfo?["summary"] as? String) ?? ""

        for tab in tabsToProcess() {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.musicTriggerConfigByNodeId where cfg.event == event && cfg.app == app {
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        TriggerNodeUserInfoKeys.payloadText: summary,
                        "source": "runtime.musicPlayer",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    /// A DAW Transport tile's DAW started or stopped playing or recording
    /// (`DAWTransportEvents.phaseChanged`). Fires the DAW Transport triggers set to that event
    /// for that tile, or for any tile.
    private func handleDAWTransportPhaseChanged(_ note: Notification) {
        guard isEnabled else { return }
        let info = note.userInfo ?? [:]
        guard let moduleId = info["moduleId"] as? UUID,
              let from = (info["from"] as? String).flatMap(DAWTransportPhase.init(rawValue:)),
              let to = (info["to"] as? String).flatMap(DAWTransportPhase.init(rawValue:))
        else { return }
        let events = DAWTransportPhase.events(from: from, to: to)
        guard !events.isEmpty else { return }

        for tab in tabsToProcess() {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.dawTransportTriggerConfigByNodeId where events.contains(cfg.event) {
                guard Self.dawTransportTriggerMatches(cfg, moduleId: moduleId) else { continue }
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        TriggerNodeUserInfoKeys.payloadText: to.rawValue,
                        "source": "runtime.dawTransport",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    /// Music triggers need `MusicPlayerHub` watching the player even with no Music Player
    /// tile on screen. Checked on the trigger poll; starting it twice does nothing.
    private var musicAppsMonitored: Set<MusicPlayerApp> = []

    private func startMusicMonitoringIfNeeded(graph: DashboardGraph) {
        let apps = Set(graph.musicTriggerConfigByNodeId.values.map(\.app)).subtracting(musicAppsMonitored)
        guard !apps.isEmpty else { return }
        musicAppsMonitored.formUnion(apps)
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                for app in apps { MusicPlayerHub.hub(for: app).startMonitoring() }
            }
        }
    }

    /// No tile chosen matches every DAW Transport tile.
    nonisolated static func dawTransportTriggerMatches(_ cfg: DashboardGraph.DAWTransportTriggerConfig, moduleId: UUID) -> Bool {
        cfg.moduleID == nil || cfg.moduleID == moduleId
    }

    /// An empty filter matches any item; otherwise the exact title, ignoring case.
    nonisolated static func pcoLiveTriggerMatches(filter: String, title: String) -> Bool {
        let filter = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { return true }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(filter) == .orderedSame
    }

    // MARK: Following LIVE for triggers

    /// Plans followed for LIVE triggers: plan key -> subscription token.
    @MainActor private var pcoLiveTriggerTokens: [String: UUID] = [:]

    /// The plans to follow so LIVE triggers can fire: every tab's plan, when any graph has a
    /// Planning Center trigger set to a LIVE event; none otherwise.
    nonisolated static func pcoLivePlanKeys(tabs: [DashboardTab], universalGraph: DashboardGraph?) -> Set<String> {
        let graphs = tabs.compactMap(\.graph) + [universalGraph].compactMap { $0 }
        let wantsLive = graphs.contains { graph in
            graph.pcoItemChangedConfigByNodeId.values.contains { $0.event.isLive }
        }
        guard wantsLive else { return [] }
        var keys: Set<String> = []
        for tab in tabs {
            let serviceTypeID = (tab.serviceTypeID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let planID = (tab.planID ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !serviceTypeID.isEmpty, !planID.isEmpty else { continue }
            keys.insert(PCOLiveStatusService.key(serviceTypeID: serviceTypeID, planID: planID))
        }
        return keys
    }

    @MainActor
    private func reconcilePCOLiveTriggerSubscriptions() {
        let universal: DashboardGraph? = {
            tabSnapshotLock.lock()
            defer { tabSnapshotLock.unlock() }
            return cachedUniversalGraph
        }()
        let wanted = UserDefaults.standard.bool(forKey: "dashboard_pco_connected")
            ? Self.pcoLivePlanKeys(tabs: activeTabs, universalGraph: universal)
            : []
        let service = PCOLiveStatusService.shared
        for (key, token) in pcoLiveTriggerTokens where !wanted.contains(key) {
            service.unsubscribe(token)
            pcoLiveTriggerTokens[key] = nil
        }
        for key in wanted where pcoLiveTriggerTokens[key] == nil {
            guard let parts = PCOLiveStatusService.parts(of: key) else { continue }
            pcoLiveTriggerTokens[key] = service.subscribe(serviceTypeID: parts.serviceTypeID, planID: parts.planID)
        }
    }

    private func handleProPresenterStateChanged(_ note: Notification) {
        guard isEnabled else { return }
        guard let eventRaw = note.userInfo?["event"] as? String,
              let event = DashboardGraph.ProPresenterTriggerEvent(rawValue: eventRaw) else { return }
        let notificationResolvedProfileId = note.userInfo?["resolvedProfileId"] as? UUID
        let value = note.userInfo?["value"] as? String
        let numberValue = note.userInfo?["numberValue"] as? Double

        let tabs = tabsToProcess()
        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.proPresenterTriggerConfigByNodeId {
                let cfgResolvedProfileId = ProPresenterProfilesStore.resolvedProfileIdentity(configuredProfileId: cfg.profileId)

                guard proPresenterTriggerShouldFire(
                    cfg: cfg,
                    cfgResolvedProfileId: cfgResolvedProfileId,
                    notificationResolvedProfileId: notificationResolvedProfileId,
                    notificationEvent: event,
                    notificationValue: value
                ) else { continue }

                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)

                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        TriggerNodeUserInfoKeys.payloadText: value ?? "",
                        TriggerNodeUserInfoKeys.payloadNumber: numberValue as Any,
                        "source": "runtime.proPresenterStateChanged",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    private func handleAppStateEvent(
        _ eventKind: DashboardGraph.AppStateTriggerConfig.EventKind,
        note: Notification
    ) {
        guard isEnabled else { return }

        if eventKind == .enterLiveMode || eventKind == .exitLiveMode {
            let isLive = (note.userInfo?["isLiveMode"] as? Bool) ?? false
            let wantEnter = (eventKind == .enterLiveMode)
            guard isLive == wantEnter else { return }
        }

        let tabs = tabsToProcess()
        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            for (key, cfg) in graph.appStateTriggerConfigByNodeId where cfg.eventKind == eventKind {
                let nodeId = resolveTriggerNodeId(key: key, cfgAny: cfg, graph: graph)
                let now = Date().timeIntervalSince1970
                let last = lastSynthesizedFireByTriggerId[nodeId] ?? 0
                guard (now - last) >= max(synthFireMinInterval, cfg.cooldownSeconds) else { continue }
                lastSynthesizedFireByTriggerId[nodeId] = now

                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId)
                      || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId).isEmpty
                else { continue }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                        "source": "runtime.appState.\(eventKind.rawValue)",
                        "timestamp": Date()
                    ]
                )
            }
        }
    }

    @MainActor
    private func handleSetVariableActionFired(_ note: Notification) {
        guard let cfg = note.userInfo?["config"] as? DashboardGraph.SetVariableActionConfig,
              let targetId = cfg.targetVariableNodeId else { return }

        let tabs = tabsToProcess()
        for tab in tabs {
            guard let baseline = effectiveGraph(for: tab),
                  var varCfg = baseline.variableNodeConfigByNodeId[targetId.uuidString]
            else { continue }

            var graph = baseline
            GraphRuntime.applySetVariableAction(cfg, to: &varCfg)
            graph.variableNodeConfigByNodeId[targetId.uuidString] = varCfg
            persistUpdatedGraph(graph, changedFrom: baseline, for: tab.id)
        }
    }

    private func resetLaunchResetNodes() {
        let tabs = tabsToProcess()
        for tab in tabs {
            guard let baseline = effectiveGraph(for: tab) else { continue }
            var graph = baseline
            var mutated = false

            for (key, var cfg) in graph.toggleNodeConfigByNodeId where cfg.resetOnLaunch {
                cfg.currentState = false
                graph.toggleNodeConfigByNodeId[key] = cfg
                mutated = true
            }
            for (key, var cfg) in graph.counterNodeConfigByNodeId where cfg.resetOnLaunch {
                cfg.currentCount = 0
                graph.counterNodeConfigByNodeId[key] = cfg
                mutated = true
            }
            for (key, var cfg) in graph.sequenceNodeConfigByNodeId where cfg.resetOnLaunch {
                cfg.currentStep = 0
                graph.sequenceNodeConfigByNodeId[key] = cfg
                mutated = true
            }
            for (key, var cfg) in graph.latchNodeConfigByNodeId where cfg.resetOnLaunch {
                cfg.isEnabled = true
                graph.latchNodeConfigByNodeId[key] = cfg
                mutated = true
            }

            if mutated {
                persistUpdatedGraph(graph, changedFrom: baseline, for: tab.id)
            }
        }
    }

    private func groupNodeId(for tabId: UUID, groupKey: String) -> UUID {
        let data = Data((tabId.uuidString + "|" + groupKey).utf8)
        let digest = SHA256.hash(data: data)
        let byteArray = Array(digest.prefix(16))
        var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        withUnsafeMutableBytes(of: &uuidBytes) { buf in
            buf.copyBytes(from: byteArray)
        }
        return UUID(uuid: uuidBytes)
    }

    private func shouldFireWordRule(_ rule: DashboardGraph.WordTriggerRule, entry: TranscriptEntry) -> Bool {
        let now = triggerClock().timeIntervalSince1970

        if rule.finalOnly && !entry.isFinal { return false }
        if let minConfidence = rule.minimumConfidence, let confidence = entry.confidence, confidence < minConfidence { return false }
        if !rule.sourceIds.isEmpty && !rule.sourceIds.contains(entry.sourceId) { return false }

        // Always add 0.5s to the user-configured cooldown so that interim (non-final)
        // transcript results don't double-fire when the confirmed final result arrives
        // shortly after. A user setting of 0 gives an effective cooldown of 0.5s.
        let cooldown = rule.cooldownSeconds + 0.5
        if let last = lastWordTriggerFireByRuleId[rule.id], (now - last) < cooldown { return false }
        // Already sent for a holding computer that heard it first.
        if let passed = lastForwardedWordTriggerByRuleId[rule.id],
           (now - passed) < max(cooldown, Self.forwardedWordDedupeSeconds) { return false }

        let debounce = max(0, rule.debounceSeconds)
        if debounce > 0 {
            if let lastMatch = lastWordTriggerMatchByRuleId[rule.id], (now - lastMatch) < debounce { return false }
        }

        // Not trimmed: in contains mode, padding a phrase with spaces is a deliberate boundary.
        let needle = rule.phrase.lowercased()
        guard !needle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        // Match both what was heard and what is displayed: raw text keeps triggers on words the
        // profanity filter masks, and display text lets triggers use word-filter corrections
        // ("rely" → "Relay"), matching what the tile underlines.
        func count(in text: String) -> Int {
            let lowered = text.lowercased()
            switch rule.matchMode {
            case .contains:
                return countOccurrences(of: needle, in: lowered)
            case .wholeWord:
                return matchWholeWordCount(needle: needle, in: lowered, ruleId: rule.id)
            }
        }
        let matchCount = max(count(in: entry.rawText), count(in: entry.displayText))

        guard matchCount > 0 else { return false }

        if let lastEntryId = lastWordTriggerEntryIdByRuleId[rule.id], lastEntryId == entry.id {
            let previousCount = lastWordTriggerMatchCountByRuleId[rule.id] ?? 0
            guard matchCount > previousCount else { return false }
        }

        lastWordTriggerMatchByRuleId[rule.id] = now
        lastWordTriggerFireByRuleId[rule.id] = now
        lastLocalWordTriggerByRuleId[rule.id] = now
        lastWordTriggerEntryIdByRuleId[rule.id] = entry.id
        lastWordTriggerMatchCountByRuleId[rule.id] = matchCount
        return true
    }

    private func countOccurrences(of needle: String, in text: String) -> Int {
        guard !needle.isEmpty, !text.isEmpty else { return 0 }
        var count = 0
        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: needle, range: searchStart..<text.endIndex) {
            count += 1
            searchStart = range.upperBound
        }
        return count
    }

    private func matchWholeWordCount(needle: String, in text: String, ruleId: UUID) -> Int {
        matchRegexCount(pattern: TranscriptPhraseMatcher.wholeWordPattern(for: needle), in: text, ruleId: ruleId)
    }

    private func matchRegexCount(pattern: String, in text: String, ruleId: UUID) -> Int {
        let regex: NSRegularExpression
        if let cached = wordTriggerRegexCache[ruleId], cached.pattern == pattern {
            regex = cached.regex
        } else {
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: []) else { return 0 }
            wordTriggerRegexCache[ruleId] = (pattern: pattern, regex: compiled)
            regex = compiled
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.numberOfMatches(in: text, range: range)
    }

    private func matchWholeWord(needle: String, in text: String, ruleId: UUID) -> Bool {
        matchWholeWordCount(needle: needle, in: text, ruleId: ruleId) > 0
    }

    private func matchRegex(pattern: String, in text: String, ruleId: UUID) -> Bool {
        matchRegexCount(pattern: pattern, in: text, ruleId: ruleId) > 0
    }

    private func postWordTrigger(nodeId: UUID, rule: DashboardGraph.WordTriggerRule, entry: TranscriptEntry) {
        let info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
            "matchPhrase": rule.phrase,
            "matchedRuleId": rule.id,
            "sourceId": entry.sourceId.uuidString,
            "sourceName": entry.sourceDisplayName,
            "matchedText": entry.displayText,
            "timestamp": entry.timestamp
        ]
        NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
        // Held here because another computer runs the automations: that computer sends it. Not in
        // sandbox mode, where it would really be sent from there.
        if !isSandboxedNow, currentRunnerHold != nil, let onHeldWordTrigger {
            onHeldWordTrigger(ForwardedWordTrigger(
                dashboardID: "",
                nodeId: nodeId,
                ruleId: rule.id,
                phrase: rule.phrase,
                sourceId: entry.sourceId.uuidString,
                sourceName: entry.sourceDisplayName,
                matchedText: entry.displayText,
                timestamp: entry.timestamp,
                fromDeviceName: ""
            ))
        }
    }

    private func isLinked(fromNodeIds: [UUID], toNodeId: UUID, graph: DashboardGraph) -> Bool {
        let sourceIds = Set(fromNodeIds)
        for link in graph.links where link.isEnabled {
            if !sourceIds.contains(link.fromTileId) {
                if let resolvedFrom = resolveNodeId(fromPortId: link.fromPortId, graph: graph),
                   sourceIds.contains(resolvedFrom) {
                    // ok
                } else {
                    continue
                }
            }
            let resolved = graph.nodeIdByPortId[link.toPortId] ?? link.toTileId
            if resolved == toNodeId { return true }
        }
        return false
    }

    /// Pure decision: should a ProPresenterTriggerConfig fire, given the resolved profile
    /// identities of both the trigger's configuration and the poll that produced this
    /// notification, plus what actually changed. No NotificationCenter/cooldown/graph
    /// lookup involved -- those are handleProPresenterStateChanged's job below.
    func proPresenterTriggerShouldFire(
        cfg: DashboardGraph.ProPresenterTriggerConfig,
        cfgResolvedProfileId: UUID?,
        notificationResolvedProfileId: UUID?,
        notificationEvent: DashboardGraph.ProPresenterTriggerEvent,
        notificationValue: String?
    ) -> Bool {
        guard cfg.event == notificationEvent else { return false }
        guard cfgResolvedProfileId == notificationResolvedProfileId else { return false }

        let filter = cfg.filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !filter.isEmpty else { return true }

        guard let value = notificationValue else { return false }
        return value.caseInsensitiveCompare(filter) == .orderedSame
    }

    private func resolveTriggerNodeId(key: String, cfgAny: Any, graph: DashboardGraph) -> UUID {
        // Prefer the dictionary key if it is a UUID AND exists as a node instance.
        if let kId = UUID(uuidString: key), graph.moduleGroupNodeInstances.contains(where: { $0.id == kId }) {
            return kId
        }

        // If the config has an explicit nodeId, prefer it.
        let m = Mirror(reflecting: cfgAny)
        if let nodeId = m.children.first(where: { $0.label == "nodeId" })?.value as? UUID {
            return nodeId
        }

        // Many configs store their own id. Use it if it exists as a node instance.
        if let cfgId = m.children.first(where: { $0.label == "id" })?.value as? UUID,
           graph.moduleGroupNodeInstances.contains(where: { $0.id == cfgId }) {
            return cfgId
        }

        // Fallback to UUID(key) or cfg.id.
        if let kId = UUID(uuidString: key) { return kId }
        if let cfgId = m.children.first(where: { $0.label == "id" })?.value as? UUID { return cfgId }
        return UUID()
    }

    // MARK: - Trigger -> Action execution

    /// What the automations do is remembered here. Nil where no history is kept. Replaceable so
    /// tests can read their own.
    var history: AutomationHistory? = AutomationHistory.shared

    private let wirelessTriggers = WirelessTriggerMonitor()
    private let valueTriggers = ValueTriggerMonitor()
    /// Whether the last check had any of these triggers, so one more runs to let receivers go
    /// and forget what the values were.
    private var hadLiveWatches = false

    /// The graph's wireless triggers that are set up and linked to something.
    private func wirelessWatches(in graph: DashboardGraph) -> [WirelessTriggerWatch] {
        func watches(_ configs: [String: DashboardGraph.WirelessTriggerConfig], isShure: Bool) -> [WirelessTriggerWatch] {
            configs.compactMap { key, config in
                guard let id = UUID(uuidString: key), config.deviceID != nil,
                      config.watchesAnyChannel || config.channelIndex != nil || config.triggerKind.watchesReceiver,
                      hasExecutableDownstreamNodes(graph: graph, triggerNodeId: id)
                        || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: id).isEmpty
                else { return nil }
                return WirelessTriggerWatch(nodeID: id, isShure: isShure, config: config)
            }
        }
        return watches(graph.shureTriggerConfigByNodeId, isShure: true)
            + watches(graph.sennheiserTriggerConfigByNodeId, isShure: false)
    }

    /// Linked wireless triggers with no receiver or channel chosen. They're never checked, but
    /// the history should say why they didn't fire.
    private func unfinishedWirelessTriggers(in graph: DashboardGraph) -> [GraphTriggerCheck] {
        guard history != nil else { return [] }
        func checks(_ configs: [String: DashboardGraph.WirelessTriggerConfig], groupKey: String) -> [GraphTriggerCheck] {
            configs.compactMap { key, config in
                guard let id = UUID(uuidString: key),
                      config.deviceID == nil
                        || !(config.watchesAnyChannel || config.channelIndex != nil || config.triggerKind.watchesReceiver),
                      hasExecutableDownstreamNodes(graph: graph, triggerNodeId: id)
                        || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: id).isEmpty
                else { return nil }
                return GraphTriggerCheck(nodeId: id, groupKey: groupKey, state: .notSetUp)
            }
        }
        return checks(graph.shureTriggerConfigByNodeId, groupKey: "moduleGroup.shure")
            + checks(graph.sennheiserTriggerConfigByNodeId, groupKey: "moduleGroup.sennheiser")
    }

    /// The graph's Value triggers that are set up and linked to something.
    private func valueWatches(in graph: DashboardGraph) -> [ValueTriggerWatch] {
        graph.valueTriggerConfigByNodeId.compactMap { key, config in
            guard let id = UUID(uuidString: key), config.isComplete,
                  hasExecutableDownstreamNodes(graph: graph, triggerNodeId: id)
                    || !directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: id).isEmpty
            else { return nil }
            return ValueTriggerWatch(nodeID: id, config: config)
        }
    }

    /// The triggers that read live state on the main thread: wireless receivers and values.
    /// `unfinished` triggers aren't checked, only written to the history.
    private func checkLiveTriggers(
        wireless: [WirelessTriggerWatch] = [], values: [ValueTriggerWatch] = [],
        unfinished: [GraphTriggerCheck] = [], now: Date
    ) {
        let hasWatches = !wireless.isEmpty || !values.isEmpty || !unfinished.isEmpty
        guard hasWatches || hadLiveWatches else { return }
        hadLiveWatches = hasWatches
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                for fire in self.wirelessTriggers.check(wireless, now: now) {
                    Self.postLiveFire(fire.nodeID, text: fire.text, number: fire.number, source: "runtime.wireless", now: now)
                }
                self.history?.noteChecks(self.wirelessTriggers.checks + unfinished, at: now)
                for fire in self.valueTriggers.check(values, now: now) {
                    Self.postLiveFire(fire.nodeID, text: fire.payload.displayValue, number: fire.number,
                                      boolean: fire.boolean, source: "runtime.value", now: now)
                }
            }
        }
    }

    private static func postLiveFire(_ nodeID: UUID, text: String, number: Double?, boolean: Bool? = nil, source: String, now: Date) {
        var info: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: nodeID,
            TriggerNodeUserInfoKeys.payloadText: text,
            "source": source,
            "timestamp": now
        ]
        if let number { info[TriggerNodeUserInfoKeys.payloadNumber] = number }
        if let boolean { info[TriggerNodeUserInfoKeys.payloadBoolean] = boolean }
        NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
    }

    /// The once-a-second check. Internal so tests can drive it.
    func handleTriggerPoll(_ now: Date) {
        guard isEnabled else {
            checkLiveTriggers(now: now)
            return
        }

        let startedAt = CFAbsoluteTimeGetCurrent()
        let tabs = tabsToProcess()
        guard !tabs.isEmpty else {
            updateTimecodeTimer(tabs: [])
            checkLiveTriggers(now: now)
            return
        }

        var emittedEvents = 0
        var wireless: [WirelessTriggerWatch] = []
        var values: [ValueTriggerWatch] = []
        var unfinished: [GraphTriggerCheck] = []
        for tab in tabs {
            guard let graph = effectiveGraph(for: tab) else { continue }
            startMusicMonitoringIfNeeded(graph: graph)
            wireless += wirelessWatches(in: graph)
            values += valueWatches(in: graph)
            unfinished += unfinishedWirelessTriggers(in: graph)
            let pollResult = GraphTriggerPoller.poll(graph: graph, now: now)
            let events = pollResult.events
            for metric in pollResult.familyMetrics where metric.configCount > 0 {
                let details = "tabs=\(tabs.count) configs=\(metric.configCount) events=\(metric.emittedCount)"
                recordRuntimePerf(
                    "runtime.triggerPoll.\(metric.name)",
                    duration: metric.duration,
                    details: details,
                    slowThreshold: 0.010
                )
            }
            guard !events.isEmpty else { continue }
            emittedEvents += events.count

            for event in events {
                let triggerId = event.sourceNodeId
                let directConsoleIds = directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: triggerId)
                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: triggerId) || !directConsoleIds.isEmpty else {
                    history?.firedNothingLinked(nodeID: triggerId)
                    continue
                }

                NotificationCenter.default.post(
                    name: TriggerNodeNotifications.fired,
                    object: nil,
                    userInfo: [
                        TriggerNodeUserInfoKeys.triggerNodeId: triggerId,
                        "source": "runtime.time",
                        "timestamp": now
                    ]
                )
            }
        }
        checkLiveTriggers(wireless: wireless, values: values, unfinished: unfinished, now: now)
        let duration = CFAbsoluteTimeGetCurrent() - startedAt
        let details = "tabs=\(tabs.count) events=\(emittedEvents)"
        recordRuntimePerf(
            "runtime.triggerPoll",
            duration: duration,
            details: details,
            slowThreshold: 0.020
        )
        if emittedEvents > 0 {
            recordRuntimeCounter("runtime.triggerPoll.eventsEmitted", by: emittedEvents)
        }
        updateTimecodeTimer(tabs: tabs)

        // Update Current Time source node values every tick.
        for tab in tabs {
            guard let baseline = effectiveGraph(for: tab) else { continue }
            var graph = baseline
            var timeMutated = false
            for (key, cfg) in graph.currentTimeSourceConfigByNodeId {
                guard UUID(uuidString: key) != nil else { continue }
                let value = currentTimeValue(format: cfg.format, date: now)
                // Most formats only change once a minute; writing back an unchanged value
                // every second re-rendered the app and scheduled an autosave each tick.
                if var varCfg = graph.variableNodeConfigByNodeId[key], varCfg.currentTextValue != value {
                    varCfg.currentTextValue = value
                    graph.variableNodeConfigByNodeId[key] = varCfg
                    timeMutated = true
                }
            }
            if timeMutated {
                persistUpdatedGraph(graph, changedFrom: baseline, for: tab.id)
            }
        }
    }

    /// Starts the Timecode trigger check when a graph has a Timecode trigger and stops it
    /// when none is left. Runs on `queue` with the once-a-second poll.
    private func updateTimecodeTimer(tabs: [DashboardTab]) {
        var keys = Set<String>()
        for tab in tabs {
            if let graph = effectiveGraph(for: tab) { keys.formUnion(graph.timecodeTriggerConfigByNodeId.keys) }
        }
        GraphTriggerPoller.forgetTimecodeTriggers(except: keys)
        if keys.isEmpty {
            timecodeTimer?.cancel()
            timecodeTimer = nil
            return
        }
        guard timecodeTimer == nil else { return }
        if timecodeRouter == nil {
            // The timecode service listens to MIDI from the main thread; make it there, then
            // come back. The timer starts on the next poll.
            DispatchQueue.main.async { [weak self] in
                let router = TimecodeService.shared.router
                self?.queue.async { self?.timecodeRouter = router }
            }
            return
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(40), leeway: .milliseconds(5))
        timer.setEventHandler { [weak self] in self?.handleTimecodeTick() }
        timer.resume()
        timecodeTimer = timer
    }

    private func handleTimecodeTick() {
        guard isEnabled, let router = timecodeRouter else { return }
        let now = Date()
        let nowNs = TimecodeHostClock.nowNs()
        for tab in tabsToProcess() {
            guard let graph = effectiveGraph(for: tab), !graph.timecodeTriggerConfigByNodeId.isEmpty else { continue }
            let events = GraphTriggerPoller.pollTimecode(graph: graph, now: now) { sourceID in
                router.reading(forSourceID: sourceID == -1 ? nil : Int32(exactly: sourceID), nowNs: nowNs)
            }
            for event in events {
                let triggerId = event.sourceNodeId
                let directConsoleIds = directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: triggerId)
                guard hasExecutableDownstreamNodes(graph: graph, triggerNodeId: triggerId) || !directConsoleIds.isEmpty else { continue }
                var info: [AnyHashable: Any] = [
                    TriggerNodeUserInfoKeys.triggerNodeId: triggerId,
                    "source": "runtime.timecode",
                    "timestamp": now
                ]
                if case .string(let label)? = event.fields["timecode"], !label.isEmpty {
                    info[TriggerNodeUserInfoKeys.payloadText] = label
                }
                NotificationCenter.default.post(name: TriggerNodeNotifications.fired, object: nil, userInfo: info)
            }
        }
    }

    private func currentTimeValue(format: DashboardGraph.CurrentTimeSourceConfig.Format, date: Date) -> String {
        let cal = Calendar.current
        let h = cal.component(.hour, from: date)
        let m = cal.component(.minute, from: date)
        let s = cal.component(.second, from: date)
        switch format {
        case .timeOfDay:
            return String(format: "%02d:%02d:%02d", h, m, s)
        case .timeOfDayShort:
            return String(format: "%02d:%02d", h, m)
        case .secondsSinceMidnight:
            return String(h * 3600 + m * 60 + s)
        case .unixTimestamp:
            return String(Int(date.timeIntervalSince1970))
        }
    }

    /// Runs the flow a trigger fire starts; returns whether it did. Internal so tests can drive it.
    @discardableResult
    func handleTriggerFired(_ note: Notification) -> Bool {
        guard isEnabled else { return false }
        let ui = note.userInfo ?? [:]

        let triggerId: UUID? =
            (ui[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID)
            ?? ({
                if let s = ui[TriggerNodeUserInfoKeys.triggerNodeId] as? String { return UUID(uuidString: s) }
                return nil
            })()
            ?? (note.object as? UUID)
            ?? ({
                if let s = note.object as? String { return UUID(uuidString: s) }
                return nil
            })()

        guard let id = triggerId else { return false }

        let now = triggerClock().timeIntervalSince1970

        // Route via rule-scoped port when available; fall back to legacy node port.
        if let ruleId = ui["matchedRuleId"] as? UUID {
            // Per-rule dedup: allows independent rules on the same node to fire concurrently.
            let ruleKey = "\(id.uuidString):\(ruleId.uuidString)"
            let lastRule = lastTriggerFireByRuleKey[ruleKey] ?? 0
            if (now - lastRule) < triggerFireMinInterval {
                #if DEBUG
                print("[AutomationRuntime] Word trigger rule duplicate ignored nodeId=\(id) ruleId=\(ruleId)")
                #endif
                return false
            }
            lastTriggerFireByRuleKey[ruleKey] = now

            #if DEBUG
            print("[AutomationRuntime] Word trigger rule fired nodeId=\(id) ruleId=\(ruleId)")
            #endif

            let rulePortId = GraphAutomationTraversal.wordTriggerRulePortId(nodeId: id, ruleId: ruleId)
            let tabs = tabsToProcess()
            let hasRuleLinks = tabs.contains { tab in
                (effectiveGraph(for: tab)?.links ?? []).contains {
                    $0.isEnabled && $0.fromPortId == rulePortId
                }
            }
            if hasRuleLinks {
                runDownstreamActions(from: id, sourcePortId: rulePortId, userInfo: ui)
            } else {
                // Legacy back-compat: fall through to node-level dedup and dispatch.
                let last = lastTriggerFireById[id] ?? 0
                if (now - last) < triggerFireMinInterval { return false }
                lastTriggerFireById[id] = now
                runDownstreamActions(from: id, userInfo: ui)
            }
            return true
        }

        // Global de-dupe for non-rule triggers: if both Trigger view and runtime post fired, execute once.
        let last = lastTriggerFireById[id] ?? 0
        if (now - last) < triggerFireMinInterval {
            #if DEBUG
            print("[AutomationRuntime] Trigger fired duplicate ignored id=\(id)")
            #endif
            return false
        }
        // Already sent for a holding computer that got the same trigger first.
        if ui["forwardedFrom"] == nil {
            if let passed = lastForwardedFireByNodeId[id], (now - passed) < Self.forwardedFireDedupeSeconds {
                return false
            }
            lastLocalFireByNodeId[id] = now
        }
        lastTriggerFireById[id] = now

        #if DEBUG
        print("[AutomationRuntime] Trigger fired id=\(id)")
        #endif

        // Multi-button: route to specific output port
        if let buttonConfigId = ui["buttonConfigId"] as? UUID {
            let portId = GraphAutomationTraversal.buttonOutputPortId(nodeId: id, buttonConfigId: buttonConfigId)
            runDownstreamActions(from: id, sourcePortId: portId, userInfo: ui)
            return true
        }

        // Held here because another computer runs the automations: that computer sends it.
        passOnIfHeld(id, userInfo: ui)
        runDownstreamActions(from: id, userInfo: ui)
        return true
    }

    private func handleTriggerFiredLegacy(_ note: Notification) {
        guard isEnabled else { return }
        let ui = note.userInfo ?? [:]
        func accept(_ id: UUID) -> Bool {
            let now = Date().timeIntervalSince1970
            let last = lastTriggerFireById[id] ?? 0
            if (now - last) < triggerFireMinInterval {
                #if DEBUG
                print("[AutomationRuntime] Legacy trigger duplicate ignored id=\(id)")
                #endif
                return false
            }
            lastTriggerFireById[id] = now
            return true
        }
        if let id = ui["nodeId"] as? UUID {
            guard accept(id) else { return }
            runDownstreamActions(from: id, userInfo: ui)
            return
        }
        if let s = ui["nodeId"] as? String, let id = UUID(uuidString: s) {
            guard accept(id) else { return }
            runDownstreamActions(from: id, userInfo: ui)
            return
        }
        if let s = ui["nodeIdString"] as? String, let id = UUID(uuidString: s) {
            guard accept(id) else { return }
            runDownstreamActions(from: id, userInfo: ui)
            return
        }
    }

    private func runDownstreamActions(from triggerNodeId: UUID, userInfo: [AnyHashable: Any]) {
        recordRuntimeCounter("runtime.downstreamActions.started")
        let tabs = tabsToProcess()
        guard !tabs.isEmpty else { return }
        let start = flowStart(userInfo: userInfo)
        let isDeliberate = OutsideActionPolicy.isDeliberate(userInfo: userInfo)
        let runID = history?.fired(nodeID: triggerNodeId)
        for tab in tabs where Self.runsHere(tab, isDeliberate: isDeliberate) {
            guard let graph = effectiveGraph(for: tab) else { continue }
            let payload = graphTriggerPayload(from: userInfo, sourceNodeId: triggerNodeId)

            let flow = Task { @MainActor in
                guard self.currentFlowStops() == start.stops else {
                    self.history?.stoppedWaiting(runID: runID)
                    return
                }
                let startedAt = CFAbsoluteTimeGetCurrent()
                let latestTab = latestTabSnapshot(for: tab.id) ?? tab
                let baselineGraph = effectiveGraph(for: latestTab) ?? graph
                var liveGraph = baselineGraph
                var context = makeExecutionContext(tab: latestTab, graph: liveGraph)
                start.apply(to: &context)
                context.runID = runID
                if start.isSandboxed, isLinkedFrom(triggerNodeId, graph: liveGraph) {
                    logSandboxTrigger(triggerNodeId, userInfo: userInfo, graph: liveGraph)
                }
                await executeGraphFlow(
                    from: triggerNodeId,
                    payload: payload,
                    graph: &liveGraph,
                    tab: latestTab,
                    context: context,
                    visited: [],
                    savingChangesFrom: baselineGraph
                )
                let duration = CFAbsoluteTimeGetCurrent() - startedAt
                let details = "tab=\(latestTab.id.uuidString.prefix(6)) links=\(liveGraph.links.count) mutated=\(liveGraph != baselineGraph)"
                self.recordRuntimePerf(
                    "runtime.downstreamActions.executeGraphFlow",
                    duration: duration,
                    details: details,
                    slowThreshold: 0.020
                )
            }
            trackFlow(flow, startedAtStop: start.stops)
        }
    }

    private func graphTriggerPayload(from userInfo: [AnyHashable: Any], sourceNodeId: UUID) -> GraphTriggerPayload {
        GraphTriggerPayload(
            sourceNodeId: sourceNodeId,
            eventKind: userInfo["eventKind"] as? String,
            text: (userInfo[TriggerNodeUserInfoKeys.payloadText] as? String) ?? (userInfo[SmartLightActionUserInfoKeys.message] as? String),
            number: userInfo[TriggerNodeUserInfoKeys.payloadNumber] as? Double,
            boolean: userInfo[TriggerNodeUserInfoKeys.payloadBoolean] as? Bool,
            address: userInfo[TriggerNodeUserInfoKeys.address] as? String,
            localPort: userInfo[TriggerNodeUserInfoKeys.localPort] as? Int,
            dataJSON: userInfo[SmartLightActionUserInfoKeys.stateJSON] as? String
        )
    }

    /// Internal so tests can drive it.
    func handleSmartLightCompletion(_ note: Notification, outcome: String) {
        guard let nodeId = note.userInfo?[SmartLightActionUserInfoKeys.nodeId] as? UUID else { return }
        let userInfo = note.userInfo ?? [:]
        let portId = GraphAutomationTraversal.smartLightOutputPortId(nodeId: nodeId, kind: outcome)
        runDownstreamActions(from: nodeId, sourcePortId: portId, userInfo: userInfo, isContinuation: true)
    }

    private func isLinkedFrom(_ nodeId: UUID, graph: DashboardGraph) -> Bool {
        graph.links.contains { link in
            link.isEnabled && (link.fromTileId == nodeId || resolveNodeId(fromPortId: link.fromPortId, graph: graph) == nodeId)
        }
    }

    /// Starts an automation's lines in the sandbox log.
    @MainActor
    private func logSandboxTrigger(_ nodeId: UUID, userInfo: [AnyHashable: Any], graph: DashboardGraph) {
        let key = graph.moduleGroupNodeInstances.first { $0.id == nodeId }?.groupKey
        let isButton = (userInfo[TriggerNodeUserInfoKeys.source] as? String) == "canvas.button"
        let detail = (userInfo["matchPhrase"] as? String) ?? (userInfo[TriggerNodeUserInfoKeys.payloadText] as? String)
        AutomationSandbox.shared.log(
            .trigger, title: isButton ? "Button tile" : key.map(GraphNodeTitle.title(of:)) ?? "Trigger", detail: detail ?? "")
    }

    /// Marks a node as held, and remembers why.
    private func hold(_ nodeId: UUID, key: String, context: GraphActionExecutor.ExecutionContext) {
        GraphActionExecutor.reportRunStatus(context.holdStatus, nodeId: nodeId)
        let outcome: AutomationActionOutcome
        switch context.holdStatus {
        case .heldOutsideLiveMode: outcome = .heldLiveModeOff
        case .automationsHeld: outcome = .heldAutomations
        default: outcome = .heldOtherComputer
        }
        history?.action(runID: context.runID, nodeID: nodeId, nodeKey: key, outcome: outcome)
    }

    /// `isContinuation`: a smart light's result going on with the automation that switched it,
    /// not a new fire.
    private func runDownstreamActions(
        from triggerNodeId: UUID, sourcePortId: String, userInfo: [AnyHashable: Any], isContinuation: Bool = false
    ) {
        recordRuntimeCounter("runtime.downstreamActions.started")
        let tabs = tabsToProcess()
        guard !tabs.isEmpty else { return }
        let start = flowStart(userInfo: userInfo)
        let isDeliberate = OutsideActionPolicy.isDeliberate(userInfo: userInfo)
        let runID = isContinuation ? history?.runID(of: triggerNodeId) : history?.fired(nodeID: triggerNodeId)
        for tab in tabs where Self.runsHere(tab, isDeliberate: isDeliberate) {
            guard let graph = effectiveGraph(for: tab) else { continue }
            let payload = graphTriggerPayload(from: userInfo, sourceNodeId: triggerNodeId)
            let flow = Task { @MainActor in
                guard self.currentFlowStops() == start.stops else {
                    self.history?.stoppedWaiting(runID: runID)
                    return
                }
                let latestTab = latestTabSnapshot(for: tab.id) ?? tab
                let baselineGraph = effectiveGraph(for: latestTab) ?? graph
                var liveGraph = baselineGraph
                var context = makeExecutionContext(tab: latestTab, graph: liveGraph)
                start.apply(to: &context)
                context.runID = runID
                if start.isSandboxed, !isContinuation, isLinkedFrom(triggerNodeId, graph: liveGraph) {
                    logSandboxTrigger(triggerNodeId, userInfo: userInfo, graph: liveGraph)
                }
                await executeGraphFlow(
                    from: triggerNodeId,
                    sourcePortId: sourcePortId,
                    payload: payload,
                    graph: &liveGraph,
                    tab: latestTab,
                    context: context,
                    visited: [],
                    savingChangesFrom: baselineGraph
                )
            }
            trackFlow(flow, startedAtStop: start.stops)
        }
    }

    /// `tab` with `graph` in place of its own graph. Value lookups read source nodes from
    /// `tab.graph`; under shared automation the running graph is the shared one.
    static func tab(_ tab: DashboardTab, running graph: DashboardGraph) -> DashboardTab {
        var resolved = tab
        resolved.graph = graph
        return resolved
    }

    /// The tab a linked value is read from: the tab holding the source tile, or `fallback`
    /// (the showing tab) for graph-only sources.
    private func sourceTab(for nodeId: UUID, fallback: DashboardTab) -> DashboardTab {
        Self.tab(owningNode: nodeId, in: readActiveTabs()) ?? fallback
    }

    /// Internal (not private) so tests can build a context for `executeGraphFlow`.
    @MainActor
    func makeExecutionContext(tab: DashboardTab, graph: DashboardGraph) -> GraphActionExecutor.ExecutionContext {
        let snapshotDevices = ExternalDevicesStore.shared.currentSnapshot().devices
        let allIds = extractExternalDeviceIds(from: snapshotDevices)

        return GraphActionExecutor.ExecutionContext(
            consoleExternalDeviceIds: allIds,
            consolePosition: nil,
            pcoRundownSnapshotTitles: { tab.pcoRundownSnapshotTitles },
            externalSnapshotDevices: snapshotDevices,
            linkedSourceTextForDestinationNode: { destinationNodeId, graph in
                // Values come from the graph this flow is running (the shared graph), as it
                // stands now, and from the tab the source tile is on, whichever tab is showing.
                for link in graph.links where link.isEnabled && link.kind == .patch {
                    let toId = self.resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
                    guard toId == destinationNodeId else { continue }
                    let fromId = self.resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
                    let runningTab = Self.tab(self.sourceTab(for: fromId, fallback: tab), running: graph)
                    if let value = GraphRuntime.resolveTextValue(nodeId: fromId, portId: link.fromPortId, tab: runningTab)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                       !value.isEmpty {
                        return value
                    }
                }
                return nil
            },
            linkedSourceTextsForDestinationNode: { destinationNodeId, graph in
                for link in graph.links where link.isEnabled && link.kind == .patch {
                    let toId = self.resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
                    guard toId == destinationNodeId else { continue }
                    let fromId = self.resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
                    let runningTab = Self.tab(self.sourceTab(for: fromId, fallback: tab), running: graph)
                    return GraphRuntime.resolveTextValues(nodeId: fromId, portId: link.fromPortId, tab: runningTab)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }
                return []
            },
            renderVariableText: { GraphRuntime.interpolateSharedValues(in: $0) },
            renderVariableJSON: { GraphRuntime.interpolateSharedValuesInJSON($0) },
            log: { _ in }
        )
    }

    /// Runs a flow to its end, waits included. Internal (not private) so tests can run a flow
    /// directly. `baseline` is the graph it starts from; its results are then saved as they
    /// happen. Nil saves nothing.
    @MainActor
    func executeGraphFlow(
        from sourceNodeId: UUID,
        sourcePortId: String? = nil,
        payload: GraphTriggerPayload,
        graph: inout DashboardGraph,
        tab: DashboardTab,
        context: GraphActionExecutor.ExecutionContext,
        visited: Set<String>,
        savingChangesFrom baseline: DashboardGraph? = nil
    ) async {
        let run = FlowRun(payload: payload, board: FlowBoard(graph, saved: baseline), tab: tab, context: context)
        let waits = runBranches(from: sourceNodeId, sourcePortId: sourcePortId, visited: visited, in: run)
        saveSharedResults(of: run)
        await finish(waits, in: run)
        graph = run.board.graph
        if let saved = run.board.saved, saved != graph {
            persistUpdatedGraph(graph, changedFrom: saved, for: tab.id)
        }
    }

    /// The graph a flow is running, shared by branches that wait at the same time so each sees
    /// what the others changed.
    @MainActor
    private final class FlowBoard {
        var graph: DashboardGraph
        /// As last saved. Nil when the flow isn't saved.
        var saved: DashboardGraph?
        init(_ graph: DashboardGraph, saved: DashboardGraph?) { (self.graph, self.saved) = (graph, saved) }
    }

    private struct FlowRun {
        let payload: GraphTriggerPayload
        let board: FlowBoard
        let tab: DashboardTab
        let context: GraphActionExecutor.ExecutionContext
    }

    /// Where a Repeater is: `next` counts each output of each repeat.
    private struct FlowRepeat {
        let nodeId: UUID
        let outputPortIds: [String]
        let stepCount: Int
        let delayNanoseconds: UInt64
        let visited: Set<String>
        var next = 0
    }

    /// A branch that can't go on yet.
    private enum FlowWait {
        /// Goes on from a Delay node after its time.
        case delay(nodeId: UUID, nanoseconds: UInt64, visited: Set<String>)
        /// Goes on with a Repeater once `after`, the waits inside the step it just ran, are done.
        case repeater(after: [FlowWait], FlowRepeat)
    }

    /// Goes on after a wait. Other automations may have run meanwhile, so it starts from the
    /// Toggles, Counters, Sequences and Latches as they are now and saves what it changes
    /// before anything else runs. Variables stay as this flow knew them: a Delay after a
    /// message still sends that message.
    @MainActor
    private func goOn<Result>(_ run: FlowRun, _ step: () -> Result) -> Result {
        if run.board.saved != nil, let tab = latestTabSnapshot(for: run.tab.id), let latest = effectiveGraph(for: tab) {
            func takeResults(_ graph: inout DashboardGraph) {
                graph.toggleNodeConfigByNodeId.merge(latest.toggleNodeConfigByNodeId) { $1 }
                graph.counterNodeConfigByNodeId.merge(latest.counterNodeConfigByNodeId) { $1 }
                graph.sequenceNodeConfigByNodeId.merge(latest.sequenceNodeConfigByNodeId) { $1 }
                graph.latchNodeConfigByNodeId.merge(latest.latchNodeConfigByNodeId) { $1 }
            }
            takeResults(&run.board.graph)
            if var saved = run.board.saved {
                takeResults(&saved)
                run.board.saved = saved
            }
        }
        let result = step()
        saveSharedResults(of: run)
        return result
    }

    /// Saves now if the flow changed something other automations use. What an If/Else last
    /// compared is only shown in the editor, so on its own it waits for the end of the flow:
    /// each save redraws the dashboard.
    @MainActor
    private func saveSharedResults(of run: FlowRun) {
        let graph = run.board.graph
        guard let saved = run.board.saved,
              graph.toggleNodeConfigByNodeId != saved.toggleNodeConfigByNodeId
                || graph.counterNodeConfigByNodeId != saved.counterNodeConfigByNodeId
                || graph.sequenceNodeConfigByNodeId != saved.sequenceNodeConfigByNodeId
                || graph.latchNodeConfigByNodeId != saved.latchNodeConfigByNodeId
                || graph.variableNodeConfigByNodeId != saved.variableNodeConfigByNodeId else { return }
        persistUpdatedGraph(graph, changedFrom: saved, for: run.tab.id)
        run.board.saved = graph
    }

    /// Waits for branches side by side, so one Delay doesn't hold up another.
    @MainActor
    private func finish(_ waits: [FlowWait], in run: FlowRun) async {
        guard waits.count > 1 else {
            if let wait = waits.first { await finish(wait, in: run) }
            return
        }
        await withTaskGroup(of: Void.self) { group in
            for wait in waits {
                group.addTask { @MainActor in await self.finish(wait, in: run) }
            }
        }
    }

    @MainActor
    private func finish(_ wait: FlowWait, in run: FlowRun) async {
        switch wait {
        case .delay(let nodeId, let nanoseconds, let visited):
            try? await Task.sleep(nanoseconds: nanoseconds)
            await finish(goOn(run) { runBranches(from: nodeId, visited: visited, in: run) }, in: run)
        case .repeater(let after, let position):
            var pending = after
            var next: FlowRepeat? = position
            while let position = next {
                await finish(pending, in: run)
                if position.delayNanoseconds > 0 {
                    try? await Task.sleep(nanoseconds: position.delayNanoseconds)
                }
                guard !Task.isCancelled else {
                    history?.stoppedWaiting(runID: run.context.runID)
                    return
                }
                (pending, next) = goOn(run) { runRepeats(position, in: run) }
            }
            await finish(pending, in: run)
        }
    }

    /// Runs a Repeater's steps until one has to wait: for the time between repeats, or for a
    /// Delay inside the step. Returns those waits and where to go on, nil after the last step.
    @MainActor
    private func runRepeats(_ position: FlowRepeat, in run: FlowRun) -> ([FlowWait], FlowRepeat?) {
        var position = position
        while position.next < position.stepCount {
            let portId = position.outputPortIds[position.next % position.outputPortIds.count]
            let waits = runBranches(from: position.nodeId, sourcePortId: portId, visited: position.visited, in: run)
            position.next += 1
            guard position.next < position.stepCount else { return (waits, nil) }
            if !waits.isEmpty || position.delayNanoseconds > 0 { return (waits, position) }
        }
        return ([], nil)
    }

    /// Runs everything after a node that doesn't have to wait, in link order, and returns the
    /// branches that do.
    @MainActor
    private func runBranches(
        from sourceNodeId: UUID,
        sourcePortId: String? = nil,
        visited: Set<String>,
        in run: FlowRun
    ) -> [FlowWait] {
        // Stopped while waiting (Live mode ended, or Hold Automations): nothing after it runs.
        guard !Task.isCancelled else {
            history?.stoppedWaiting(runID: run.context.runID)
            return []
        }
        let visitKey = "\(sourceNodeId.uuidString)|\(sourcePortId ?? "*")"
        guard !visited.contains(visitKey) else { return [] }
        let nextVisited = visited.union([visitKey])
        let board = run.board, payload = run.payload, tab = run.tab, context = run.context

        // Check each directly linked console node for a binding to this trigger.
        let linkedNodeIds = directLinkedConsoleNodeIds(graph: board.graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId)
        // Live mode is off: consoles wait. The rest of the flow (variables, utilities, actions
        // that stay on this computer) still runs below.
        if !context.sendsOutside {
            let consoleNodeIds = Set(board.graph.moduleGroupNodeInstances
                .filter { $0.groupKey == "destination.console" }
                .map(\.id))
            for nodeId in linkedNodeIds
            where consoleNodeIds.contains(nodeId) || externalDeviceIdForConsoleNode(graph: board.graph, nodeId: nodeId) != nil {
                hold(nodeId, key: "destination.console", context: context)
            }
        }
        if context.sendsOutside, context.isSandboxed {
            for nodeId in linkedNodeIds where externalDeviceIdForConsoleNode(graph: board.graph, nodeId: nodeId) != nil {
                history?.action(runID: context.runID, nodeID: nodeId, nodeKey: "destination.console", outcome: .sandboxed)
            }
        }
        for consoleNodeId in linkedNodeIds where context.sendsOutside {
            let config = board.graph.consoleTriggerSendConfigByNodeId[consoleNodeId.uuidString]
                ?? DashboardGraph.ConsoleTriggerSendConfig()
            let sendAssignments = config.assignmentsTriggerNodeId == sourceNodeId
            let sendSnapshots = config.snapshotsTriggerNodeId == sourceNodeId
            // The console actions below report their own start and result.
            if !context.isSandboxed {
                history?.willRun(nodeID: consoleNodeId, nodeKey: "destination.console", runID: context.runID)
            }
            guard sendAssignments || sendSnapshots else { continue }
            guard let deviceId = externalDeviceIdForConsoleNode(graph: board.graph, nodeId: consoleNodeId) else { continue }
            if !context.isSandboxed {
                history?.action(runID: context.runID, nodeID: consoleNodeId, nodeKey: "destination.console", outcome: .started)
            }
            NotificationCenter.default.post(
                name: .prodlinkGraphSendAllToConsoles,
                object: [deviceId],
                userInfo: [
                    GraphSendAllUserInfoKeys.delayMs: 0.0,
                    GraphSendAllUserInfoKeys.includeAssignments: sendAssignments,
                    GraphSendAllUserInfoKeys.includeSnapshots: sendSnapshots,
                    GraphSendAllUserInfoKeys.bypassPCOLinkFilter: true,
                    GraphSendAllUserInfoKeys.isSandboxed: context.isSandboxed
                ]
            )
        }

        // Only consoles on the output that fired: an If/Else's false branch, a Toggle's off
        // output or another Repeater output must not run this branch's consoles.
        if context.sendsOutside {
            runQuConsoleActionsIfConfigured(
                graph: board.graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId, isSandboxed: context.isSandboxed)
            runDigiCoConsoleActionsIfConfigured(
                graph: board.graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId, isSandboxed: context.isSandboxed)
            runStandardConsoleActionsIfConfigured(
                graph: board.graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId, isSandboxed: context.isSandboxed)
        }

        let downstream = GraphAutomationTraversal.downstreamConnections(
            graph: board.graph,
            sourceNodeId: sourceNodeId,
            sourcePortId: sourcePortId,
            resolveNodeIdFromPortId: { self.resolveNodeId(fromPortId: $0, graph: board.graph) }
        )
        guard !downstream.isEmpty else { return [] }
        var waits: [FlowWait] = []

        for connection in downstream where connection.targetGroupKey == "utility.variable" {
            GraphRuntime.updateVariableNodeValue(
                graph: &board.graph,
                nodeId: connection.targetNodeId,
                payloadText: payload.text,
                payloadNumber: payload.number,
                payloadBoolean: payload.boolean,
                sourceNodeId: payload.sourceNodeId
            )
        }

        for connection in downstream {
            // An earlier branch held the automations (App Control): the rest stops too.
            guard !Task.isCancelled else {
                history?.stoppedWaiting(runID: context.runID)
                return []
            }
            guard let key = connection.targetGroupKey else { continue }

            if key.hasPrefix("action.") {
                let isHoldCommand = key == "action.appControl"
                    && board.graph.appControlActionConfigByNodeId[connection.targetNodeId.uuidString]?.actionKind.holdsOrResumes == true
                if !context.sendsOutside, OutsideActionPolicy.leavesThisComputer(actionKey: key),
                   !(isHoldCommand && context.runsHoldCommands) {
                    hold(connection.targetNodeId, key: key, context: context)
                    continue
                }
                let isLogged = context.isSandboxed && OutsideActionPolicy.leavesThisComputer(actionKey: key)
                history?.action(runID: context.runID, nodeID: connection.targetNodeId, nodeKey: key,
                                outcome: isLogged ? .sandboxed : .started)
                executeActionNode(
                    nodeId: connection.targetNodeId,
                    key: key,
                    graph: board.graph,
                    context: context
                )
                if context.isSandboxed, key == "action.smartLightControl" {
                    // No light answers in sandbox mode: go on as if it did what it was told.
                    let config = board.graph.smartLightActionConfigByNodeId[connection.targetNodeId.uuidString]
                    let isSetUp = config?.profileID != nil && config?.effectiveDeviceIDs.isEmpty == false
                    for outcome in isSetUp ? ["success", "currentState"] : ["failure"] {
                        waits += runBranches(
                            from: connection.targetNodeId,
                            sourcePortId: GraphAutomationTraversal.smartLightOutputPortId(nodeId: connection.targetNodeId, kind: outcome),
                            visited: nextVisited,
                            in: run
                        )
                    }
                }
                continue
            }

            if key == "destination.vista" {
                guard context.sendsOutside else {
                    hold(connection.targetNodeId, key: key, context: context)
                    continue
                }
                history?.action(runID: context.runID, nodeID: connection.targetNodeId, nodeKey: key,
                                outcome: context.isSandboxed ? .sandboxed : .started)
                executeVistaDestinationNode(
                    nodeId: connection.targetNodeId,
                    payload: payload,
                    graph: board.graph,
                    context: context
                )
                continue
            }

            if key == "utility.delay" {
                let delayMs = max(0, board.graph.delayActionConfigByNodeId[connection.targetNodeId.uuidString]?.delayMs ?? 0)
                if delayMs > 0 {
                    waits.append(.delay(nodeId: connection.targetNodeId,
                                        nanoseconds: UInt64(delayMs) * 1_000_000, visited: nextVisited))
                } else {
                    waits += runBranches(from: connection.targetNodeId, visited: nextVisited, in: run)
                }
                continue
            }

            if key == "utility.repeater" {
                let cfg = board.graph.repeaterActionConfigByNodeId[connection.targetNodeId.uuidString] ?? DashboardGraph.RepeaterActionConfig()
                let repeaterDownstream = GraphAutomationTraversal.downstreamConnections(
                    graph: board.graph,
                    sourceNodeId: connection.targetNodeId,
                    resolveNodeIdFromPortId: { self.resolveNodeId(fromPortId: $0, graph: board.graph) }
                )
                var orderedOutputPortIds: [String] = []
                for portId in repeaterDownstream.map(\.sourcePortId) where !orderedOutputPortIds.contains(portId) {
                    orderedOutputPortIds.append(portId)
                }
                let (stepWaits, next) = runRepeats(FlowRepeat(
                    nodeId: connection.targetNodeId,
                    outputPortIds: orderedOutputPortIds,
                    stepCount: max(1, cfg.repeatCount) * orderedOutputPortIds.count,
                    delayNanoseconds: UInt64(max(0, cfg.delayMs)) * 1_000_000,
                    visited: nextVisited
                ), in: run)
                if let next {
                    waits.append(.repeater(after: stepWaits, next))
                } else {
                    waits += stepWaits
                }
                continue
            }

            if key == "utility.condition" {
                guard isGraphConditionalsFeatureEnabled else { continue }
                let result = evaluateCondition(nodeId: connection.targetNodeId, payload: payload, graph: &board.graph, tab: tab)
                let branch: GraphAutomationTraversal.UtilityBranch = result ? .`true` : .`false`
                if context.isSandboxed {
                    AutomationSandbox.shared.log(.done, title: GraphNodeTitle.title(of: key), detail: result ? "true" : "false")
                }
                waits += runBranches(
                    from: connection.targetNodeId,
                    sourcePortId: GraphAutomationTraversal.conditionOutputPortId(nodeId: connection.targetNodeId, branch: branch),
                    visited: nextVisited,
                    in: run
                )
                continue
            }

            if key == "utility.merge" {
                waits += runBranches(from: connection.targetNodeId, visited: nextVisited, in: run)
                continue
            }

            if key == "utility.toggle" {
                var cfg = board.graph.toggleNodeConfigByNodeId[connection.targetNodeId.uuidString]
                    ?? DashboardGraph.ToggleNodeConfig(id: connection.targetNodeId)
                cfg.currentState.toggle()
                board.graph.toggleNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg

                let activePortId = GraphAutomationTraversal.toggleOutputPortId(
                    nodeId: connection.targetNodeId,
                    isOn: cfg.currentState
                )
                waits += runBranches(from: connection.targetNodeId, sourcePortId: activePortId, visited: nextVisited, in: run)
                continue
            }

            if key == "utility.counter" {
                var cfg = board.graph.counterNodeConfigByNodeId[connection.targetNodeId.uuidString]
                    ?? DashboardGraph.CounterNodeConfig(id: connection.targetNodeId)
                cfg.currentCount += 1
                board.graph.counterNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg

                guard cfg.currentCount >= max(1, cfg.threshold) else { continue }

                if cfg.resetAfterFire {
                    cfg.currentCount = 0
                    board.graph.counterNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg
                }

                waits += runBranches(from: connection.targetNodeId, visited: nextVisited, in: run)
                continue
            }

            if key == "utility.sequence" {
                var cfg = board.graph.sequenceNodeConfigByNodeId[connection.targetNodeId.uuidString]
                    ?? DashboardGraph.SequenceNodeConfig(id: connection.targetNodeId)
                let step = cfg.currentStep
                cfg.currentStep = (step + 1) % max(1, cfg.stepCount)
                board.graph.sequenceNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg

                let stepPortId = GraphAutomationTraversal.sequenceOutputPortId(
                    nodeId: connection.targetNodeId, step: step
                )
                waits += runBranches(from: connection.targetNodeId, sourcePortId: stepPortId, visited: nextVisited, in: run)
                continue
            }

            if key == "utility.latch" {
                var cfg = board.graph.latchNodeConfigByNodeId[connection.targetNodeId.uuidString]
                    ?? DashboardGraph.LatchNodeConfig(id: connection.targetNodeId)

                let sourceId = connection.sourceNodeId
                if cfg.enableTriggerNodeId == sourceId {
                    cfg.isEnabled = true
                    board.graph.latchNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg
                    continue
                }
                if cfg.disableTriggerNodeId == sourceId {
                    cfg.isEnabled = false
                    board.graph.latchNodeConfigByNodeId[connection.targetNodeId.uuidString] = cfg
                    continue
                }

                guard cfg.isEnabled else { continue }

                waits += runBranches(from: connection.targetNodeId, visited: nextVisited, in: run)
                continue
            }
        }
        return waits
    }

    @MainActor
    private func executeActionNode(
        nodeId: UUID,
        key: String,
        graph: DashboardGraph,
        context: GraphActionExecutor.ExecutionContext
    ) {
        if key == "action.sendAllConsoles" || key.lowercased().contains("sendall") {
            let isSandboxed = context.isSandboxed || AutomationSandbox.shared.isOn
            if isSandboxed {
                GraphActionExecutor.holdBackInSandbox(actionKey: key, nodeId: nodeId, graph: graph, context: context)
            }
            let flags = resolvedSendAllFlags(actionNodeId: nodeId, graph: graph)
            guard flags.includeAssignments || flags.includeSnapshots else { return }
            let linkedConsoleIds = linkedConsoleExternalDeviceIdsForSendAll(graph: graph, actionNodeId: nodeId)
            guard !linkedConsoleIds.isEmpty else { return }
            NotificationCenter.default.post(
                name: .prodlinkGraphSendAllToConsoles,
                object: linkedConsoleIds,
                userInfo: [
                    GraphSendAllUserInfoKeys.delayMs: flags.delayMs,
                    GraphSendAllUserInfoKeys.includeAssignments: flags.includeAssignments,
                    GraphSendAllUserInfoKeys.includeSnapshots: flags.includeSnapshots,
                    GraphSendAllUserInfoKeys.isSandboxed: isSandboxed
                ]
            )
            return
        }

        GraphActionExecutor.execute(
            actionKey: key,
            nodeId: nodeId,
            graph: graph,
            context: context
        )
    }

    private func executeVistaDestinationNode(
        nodeId: UUID,
        payload: GraphTriggerPayload,
        graph: DashboardGraph,
        context: GraphActionExecutor.ExecutionContext
    ) {
        guard let cfg = graph.vistaNodeConfigByNodeId[nodeId.uuidString] else { return }
        context.log("[GraphAutomationRuntime] Vista send requested nodeId=\(nodeId) command=\(cfg.commandKind.rawValue)")
        Task { @MainActor in
            VistaOSCCommandSender.send(
                config: cfg,
                payload: payload,
                source: "runtime",
                nodeId: nodeId,
                isSandboxed: context.isSandboxed
            )
        }
    }

    func evaluateCondition(nodeId: UUID, payload: GraphTriggerPayload, graph: inout DashboardGraph, tab: DashboardTab) -> Bool {
        guard isGraphConditionalsFeatureEnabled else { return false }
        guard var cfg = graph.conditionNodeConfigByNodeId[nodeId.uuidString] else { return false }

        cfg.lastPayloadText = payload.text
        cfg.lastPayloadNumber = payload.number
        cfg.lastPayloadBoolean = payload.boolean
        cfg.lastEvaluatedAt = Date()
        var resolvedComparison = cfg
        resolvedComparison.comparisonText = GraphRuntime.interpolateSharedValues(in: cfg.comparisonText)

        let evaluationOutcome: Bool?
        let evaluatedValueKind: String
        let resolvedSummary: String

        switch cfg.sourceKind {
        case .payloadText:
            guard let value = payload.text else {
                cfg.lastResolvedValueSummary = "Payload text: <missing>"
                cfg.lastEvaluationDebugSummary = "lhs=<missing> op=\(cfg.operator.displayName) rhs=\(normalizedConditionText(resolvedComparison.comparisonText))"
                cfg.lastEvaluationResult = false
                graph.conditionNodeConfigByNodeId[nodeId.uuidString] = cfg
                postConditionEvaluationResolved(nodeId: nodeId)
                return false
            }
            resolvedSummary = "Payload text: \(value)"
            evaluatedValueKind = "text"
            evaluationOutcome = evaluateConditionText(value, config: resolvedComparison)
        case .payloadNumber:
            guard let value = payload.number else {
                cfg.lastResolvedValueSummary = "Payload number: <missing>"
                cfg.lastEvaluationDebugSummary = "lhs=<missing> op=\(cfg.operator.displayName) rhs=\(cfg.comparisonNumber)"
                cfg.lastEvaluationResult = false
                graph.conditionNodeConfigByNodeId[nodeId.uuidString] = cfg
                postConditionEvaluationResolved(nodeId: nodeId)
                return false
            }
            resolvedSummary = "Payload number: \(value)"
            evaluatedValueKind = "number"
            evaluationOutcome = evaluateConditionNumber(value, config: cfg)
        case .payloadBoolean:
            guard let value = payload.boolean else {
                cfg.lastResolvedValueSummary = "Payload boolean: <missing>"
                cfg.lastEvaluationDebugSummary = "lhs=<missing> op=\(cfg.operator.displayName) rhs=\(cfg.comparisonBoolean ? "true" : "false")"
                cfg.lastEvaluationResult = false
                graph.conditionNodeConfigByNodeId[nodeId.uuidString] = cfg
                postConditionEvaluationResolved(nodeId: nodeId)
                return false
            }
            resolvedSummary = "Payload boolean: \(value ? "true" : "false")"
            evaluatedValueKind = "boolean"
            evaluationOutcome = evaluateConditionBoolean(value, config: cfg)
        case .variable:
            guard let variableNodeId = cfg.variableNodeId,
                  let variable = graph.variableNodeConfigByNodeId[variableNodeId.uuidString] else {
                cfg.lastResolvedValueSummary = "Variable: <not selected>"
                cfg.lastEvaluationDebugSummary = "lhs=<missing> op=\(cfg.operator.displayName) rhs=\(normalizedConditionText(resolvedComparison.comparisonText))"
                cfg.lastEvaluationResult = false
                graph.conditionNodeConfigByNodeId[nodeId.uuidString] = cfg
                postConditionEvaluationResolved(nodeId: nodeId)
                return false
            }
            var resolvedTab = tab
            resolvedTab.graph = graph
            let resolvedValue = GraphRuntime.resolvedVariableCurrentValue(nodeId: variableNodeId, tab: resolvedTab)
            switch variable.valueType {
            case .text:
                let value = resolvedValue
                resolvedSummary = "Variable text: \(value)"
                evaluatedValueKind = "text"
                evaluationOutcome = evaluateConditionText(value, config: resolvedComparison)
            case .number, .float:
                let value = Double(resolvedValue) ?? variable.manualNumberValue
                resolvedSummary = "Variable number: \(value)"
                evaluatedValueKind = "number"
                evaluationOutcome = evaluateConditionNumber(value, config: cfg)
            case .boolean:
                let value = resolvedValue == "true"
                resolvedSummary = "Variable boolean: \(value ? "true" : "false")"
                evaluatedValueKind = "boolean"
                evaluationOutcome = evaluateConditionBoolean(value, config: cfg)
            }
        }

        let result: Bool
        if let evaluationOutcome {
            result = evaluationOutcome
            postConditionEvaluationResolved(nodeId: nodeId)
        } else {
            result = false
            postConditionEvaluationMismatch(
                nodeId: nodeId,
                message: "'\(cfg.operator.displayName)' doesn't apply to \(evaluatedValueKind) values"
            )
        }

        cfg.lastResolvedValueSummary = resolvedSummary
        cfg.lastEvaluationDebugSummary = conditionDebugSummary(for: resolvedComparison, resolvedSummary: resolvedSummary)
        cfg.lastEvaluationResult = result
        graph.conditionNodeConfigByNodeId[nodeId.uuidString] = cfg
        return result
    }

    func evaluateConditionText(_ value: String, config: DashboardGraph.ConditionNodeConfig) -> Bool? {
        let lhs = normalizedConditionText(value)
        let rhs = normalizedConditionText(config.comparisonText)
        switch config.operator {
        case .equals:
            return lhs == rhs
        case .notEquals:
            return lhs != rhs
        case .contains:
            return lhs.localizedCaseInsensitiveContains(rhs)
        case .isEmpty:
            return lhs.isEmpty
        case .isNotEmpty:
            return !lhs.isEmpty
        default:
            return nil
        }
    }

    private func normalizedConditionText(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = trimmed.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
        }
        return String(String.UnicodeScalarView(scalars))
    }

    private func conditionDebugSummary(for config: DashboardGraph.ConditionNodeConfig, resolvedSummary: String) -> String {
        let rhs: String
        switch config.sourceKind {
        case .payloadNumber:
            rhs = String(config.comparisonNumber)
        case .payloadBoolean:
            rhs = config.comparisonBoolean ? "true" : "false"
        case .payloadText, .variable:
            rhs = normalizedConditionText(config.comparisonText)
        }
        return "lhs=\(resolvedSummary) op=\(config.operator.displayName) rhs=\(rhs)"
    }

    func evaluateConditionNumber(_ value: Double, config: DashboardGraph.ConditionNodeConfig) -> Bool? {
        switch config.operator {
        case .equals:
            return value == config.comparisonNumber
        case .notEquals:
            return value != config.comparisonNumber
        case .greaterThan:
            return value > config.comparisonNumber
        case .lessThan:
            return value < config.comparisonNumber
        default:
            return nil
        }
    }

    func evaluateConditionBoolean(_ value: Bool, config: DashboardGraph.ConditionNodeConfig) -> Bool? {
        switch config.operator {
        case .equals:
            return value == config.comparisonBoolean
        case .notEquals:
            return value != config.comparisonBoolean
        case .isTrue:
            return value
        case .isFalse:
            return !value
        default:
            return nil
        }
    }

    /// If a trigger node is directly linked to one or more console nodes, return those console external device ids.
    /// This allows OSC Receive -> Console wiring without an intermediate action node.
    private func directLinkedConsoleExternalDeviceIds(graph: DashboardGraph, triggerNodeId: UUID) -> [UUID] {
        directLinkedConsoleExternalDeviceIds(graph: graph, sourceNodeId: triggerNodeId)
    }

    private func directLinkedConsoleExternalDeviceIds(graph: DashboardGraph, sourceNodeId: UUID) -> [UUID] {
        directLinkedConsoleExternalDeviceIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: nil)
    }

    private func directLinkedConsoleExternalDeviceIds(
        graph: DashboardGraph,
        sourceNodeId: UUID,
        sourcePortId: String?
    ) -> [UUID] {
        let neighborNodeIds = directLinkedConsoleNodeIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId)
        if neighborNodeIds.isEmpty { return [] }

        // Map neighbor node ids -> externalDeviceId (best-effort from graph config dictionaries).
        var out: [UUID] = []
        var seen = Set<UUID>()
        for nodeId in neighborNodeIds {
            if let ext = externalDeviceIdForConsoleNode(graph: graph, nodeId: nodeId), !seen.contains(ext) {
                seen.insert(ext)
                out.append(ext)
            }
        }

        return out
    }

    private func directLinkedConsoleNodeIds(graph: DashboardGraph, triggerNodeId: UUID) -> [UUID] {
        directLinkedConsoleNodeIds(graph: graph, sourceNodeId: triggerNodeId)
    }

    private func directLinkedConsoleNodeIds(graph: DashboardGraph, sourceNodeId: UUID) -> [UUID] {
        directLinkedConsoleNodeIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: nil)
    }

    /// Nodes that links *from* `sourceNodeId` lead to, limited to `sourcePortId` when given.
    /// Links only run forwards: a node linked into the source is upstream of it.
    private func directLinkedConsoleNodeIds(
        graph: DashboardGraph,
        sourceNodeId: UUID,
        sourcePortId: String?
    ) -> [UUID] {
        var seen = Set<UUID>()
        return GraphAutomationTraversal.downstreamConnections(
            graph: graph,
            sourceNodeId: sourceNodeId,
            sourcePortId: sourcePortId,
            resolveNodeIdFromPortId: { self.resolveNodeId(fromPortId: $0, graph: graph) }
        )
        .map(\.targetNodeId)
        .filter { seen.insert($0).inserted }
    }

    func postConsoleActionStarted(nodeId: UUID) {
        NotificationCenter.default.post(
            name: ActionNodeNotifications.consoleActionStarted,
            object: nil,
            userInfo: [ActionNodeUserInfoKeys.nodeId: nodeId]
        )
    }

    func postConsoleActionSucceeded(nodeId: UUID) {
        NotificationCenter.default.post(
            name: ActionNodeNotifications.consoleActionSucceeded,
            object: nil,
            userInfo: [ActionNodeUserInfoKeys.nodeId: nodeId]
        )
    }

    func postConsoleActionFailed(nodeId: UUID, message: String) {
        NotificationCenter.default.post(
            name: ActionNodeNotifications.consoleActionFailed,
            object: nil,
            userInfo: [
                ActionNodeUserInfoKeys.nodeId: nodeId,
                ActionNodeUserInfoKeys.errorMessage: message
            ]
        )
    }

    func postConditionEvaluationResolved(nodeId: UUID) {
        NotificationCenter.default.post(
            name: ActionNodeNotifications.conditionEvaluationResolved,
            object: nil,
            userInfo: [ActionNodeUserInfoKeys.nodeId: nodeId]
        )
    }

    func postConditionEvaluationMismatch(nodeId: UUID, message: String) {
        NotificationCenter.default.post(
            name: ActionNodeNotifications.conditionEvaluationMismatch,
            object: nil,
            userInfo: [
                ActionNodeUserInfoKeys.nodeId: nodeId,
                ActionNodeUserInfoKeys.errorMessage: message
            ]
        )
    }

    /// Posts success only when every configured action was built and the connector reports
    /// every command as sent; otherwise posts the first failure.
    private func postConsoleResult(_ result: ConsoleExecutionResult, skippedActions: Int, nodeId: UUID) {
        var result = result
        if skippedActions > 0 {
            result.fail(skippedActions == 1
                ? "1 action couldn't be built and was skipped"
                : "\(skippedActions) actions couldn't be built and were skipped")
        }
        if result.isSuccess {
            postConsoleActionSucceeded(nodeId: nodeId)
        } else {
            postConsoleActionFailed(nodeId: nodeId, message: result.summary)
        }
    }

    private func runQuConsoleActionsIfConfigured(graph: DashboardGraph, triggerNodeId: UUID) {
        runQuConsoleActionsIfConfigured(graph: graph, sourceNodeId: triggerNodeId)
    }

    private func runQuConsoleActionsIfConfigured(
        graph: DashboardGraph, sourceNodeId: UUID, sourcePortId: String? = nil, isSandboxed: Bool = false
    ) {
        let consoleNodeIds = directLinkedConsoleNodeIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId)
        guard !consoleNodeIds.isEmpty else { return }

        Task { @MainActor in
            let devices = ExternalDevicesStore.shared.devices
            for nodeId in consoleNodeIds {
                guard let actions = graph.quConsoleActionsByNodeId[nodeId.uuidString], !actions.isEmpty else { continue }
                guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: nodeId) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Not linked to a console device")
                    continue
                }
                guard let device = devices.first(where: { $0.id == externalId }) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Linked console device was removed")
                    continue
                }
                guard isQuConsole(device) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "This node's actions don't apply to the linked console")
                    continue
                }

                let commands = buildQuConsoleCommands(actions: actions, device: device)
                guard !commands.isEmpty else {
                    postConsoleActionFailed(nodeId: nodeId, message: "No valid commands could be built for the configured actions")
                    continue
                }
                if isSandboxed || AutomationSandbox.shared.isOn {
                    GraphActionExecutor.holdBackInSandbox(
                        consoleLines: commands.map(GraphActionExecutor.sandboxText(of:)), deviceId: device.id, nodeId: nodeId)
                    continue
                }
                let skipped = actions.filter(\.isEnabled).count - commands.count
                let result = await ConsoleConnectorRegistry.shared.execute(commands)
                postConsoleResult(result, skippedActions: skipped, nodeId: nodeId)
            }
        }
    }

    private func runDigiCoConsoleActionsIfConfigured(
        graph: DashboardGraph, sourceNodeId: UUID, sourcePortId: String? = nil, isSandboxed: Bool = false
    ) {
        let consoleNodeIds = directLinkedConsoleNodeIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId)
        guard !consoleNodeIds.isEmpty else { return }

        Task { @MainActor in
            let devices = ExternalDevicesStore.shared.devices
            for nodeId in consoleNodeIds {
                let actions = graph.digicoConsoleActionsByNodeId[nodeId.uuidString] ?? []
                let snapshotActions = (graph.digicoSnapshotMIDIActionsByNodeId[nodeId.uuidString] ?? []).filter(\.isEnabled)
                guard !actions.isEmpty || !snapshotActions.isEmpty else { continue }
                guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: nodeId) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Not linked to a console device")
                    continue
                }
                guard let device = devices.first(where: { $0.id == externalId }) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Linked console device was removed")
                    continue
                }
                guard isDigiCoConsole(device) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "This node's actions don't apply to the linked console")
                    continue
                }

                if isSandboxed || AutomationSandbox.shared.isOn {
                    holdBackDiGiCoInSandbox(actions: actions, snapshotActions: snapshotActions, device: device, nodeId: nodeId)
                    continue
                }
                let midiFailure = Self.sendDiGiCoSnapshotMIDI(snapshotActions)
                guard !actions.isEmpty else {
                    if let midiFailure { postConsoleActionFailed(nodeId: nodeId, message: midiFailure) }
                    else { postConsoleActionSucceeded(nodeId: nodeId) }
                    continue
                }
                let commands = buildDigiCoOSCCommands(actions: actions, device: device)
                guard !commands.isEmpty else {
                    postConsoleActionFailed(nodeId: nodeId, message: "No valid commands could be built for the configured actions")
                    continue
                }
                let skipped = actions.filter(\.isEnabled).count - commands.count
                var result = await ConsoleConnectorRegistry.shared.execute(commands)
                if let midiFailure { result.fail(midiFailure) }
                postConsoleResult(result, skippedActions: skipped, nodeId: nodeId)
            }
        }
    }

    func runQuConsoleActionsFromTrigger(graph: DashboardGraph, triggerNodeId: UUID) {
        runQuConsoleActionsIfConfigured(graph: graph, triggerNodeId: triggerNodeId)
    }

    func runDigiCoConsoleActionsFromTrigger(graph: DashboardGraph, triggerNodeId: UUID) {
        runDigiCoConsoleActionsIfConfigured(graph: graph, sourceNodeId: triggerNodeId)
    }

    func testQuConsoleActions(graph: DashboardGraph, consoleNodeId: UUID) {
        Task { @MainActor in
            postConsoleActionStarted(nodeId: consoleNodeId)
            guard let actions = graph.quConsoleActionsByNodeId[consoleNodeId.uuidString],
                  !actions.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No Qu actions configured on this node")
                return
            }
            guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: consoleNodeId) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Not linked to a console device")
                return
            }
            guard let device = ExternalDevicesStore.shared.devices.first(where: { $0.id == externalId }) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Linked console device was removed")
                return
            }
            guard isQuConsole(device) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "This node's actions don't apply to the linked console")
                return
            }

            let commands = buildQuConsoleCommands(actions: actions, device: device)
            guard !commands.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No valid commands could be built for the configured actions")
                return
            }
            if AutomationSandbox.shared.isOn {
                GraphActionExecutor.holdBackInSandbox(
                    consoleLines: commands.map(GraphActionExecutor.sandboxText(of:)), deviceId: device.id, nodeId: consoleNodeId)
                return
            }
            let skipped = actions.filter(\.isEnabled).count - commands.count
            let result = await ConsoleConnectorRegistry.shared.execute(commands)
            postConsoleResult(result, skippedActions: skipped, nodeId: consoleNodeId)
        }
    }

    func testDigiCoConsoleActions(graph: DashboardGraph, consoleNodeId: UUID) {
        Task { @MainActor in
            postConsoleActionStarted(nodeId: consoleNodeId)
            let actions = graph.digicoConsoleActionsByNodeId[consoleNodeId.uuidString] ?? []
            let snapshotActions = (graph.digicoSnapshotMIDIActionsByNodeId[consoleNodeId.uuidString] ?? []).filter(\.isEnabled)
            guard !actions.isEmpty || !snapshotActions.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No DiGiCo actions configured on this node")
                return
            }
            guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: consoleNodeId) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Not linked to a console device")
                return
            }
            guard let device = ExternalDevicesStore.shared.devices.first(where: { $0.id == externalId }) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Linked console device was removed")
                return
            }
            guard isDigiCoConsole(device) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "This node's actions don't apply to the linked console")
                return
            }

            if AutomationSandbox.shared.isOn {
                holdBackDiGiCoInSandbox(actions: actions, snapshotActions: snapshotActions, device: device, nodeId: consoleNodeId)
                return
            }
            let midiFailure = Self.sendDiGiCoSnapshotMIDI(snapshotActions)
            guard !actions.isEmpty else {
                if let midiFailure { postConsoleActionFailed(nodeId: consoleNodeId, message: midiFailure) }
                else { postConsoleActionSucceeded(nodeId: consoleNodeId) }
                return
            }
            let commands = buildDigiCoOSCCommands(actions: actions, device: device)
            guard !commands.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No valid commands could be built for the configured actions")
                return
            }
            let skipped = actions.filter(\.isEnabled).count - commands.count
            var result = await ConsoleConnectorRegistry.shared.execute(commands)
            if let midiFailure { result.fail(midiFailure) }
            postConsoleResult(result, skippedActions: skipped, nodeId: consoleNodeId)
        }
    }

    @MainActor
    private func holdBackDiGiCoInSandbox(
        actions: [DashboardGraph.DiGiCoConsoleAction], snapshotActions: [DashboardGraph.DiGiCoSnapshotMIDIAction],
        device: ExternalDeviceConfig, nodeId: UUID
    ) {
        let snapshots = snapshotActions.map { action in
            action.operation == .fire ? "\(action.operation.displayName) \(action.snapshotNumber)" : action.operation.displayName
        }
        let commands = buildDigiCoOSCCommands(actions: actions, device: device).map(GraphActionExecutor.sandboxText(of:))
        GraphActionExecutor.holdBackInSandbox(consoleLines: snapshots + commands, deviceId: device.id, nodeId: nodeId)
    }

    /// Sends DiGiCo snapshot actions as MIDI, in order. Returns why any failed, or nil.
    static func sendDiGiCoSnapshotMIDI(
        _ actions: [DashboardGraph.DiGiCoSnapshotMIDIAction],
        send: ([UInt8], Int32?) -> Bool = { MIDISendManager.shared.send(bytes: $0, to: $1) }
    ) -> String? {
        var problems: [String] = []
        for action in actions where action.isEnabled {
            guard let bytes = action.midiBytes else {
                problems.append("Snapshot \(action.snapshotNumber) is outside 1\u{2013}509")
                continue
            }
            if !send(bytes, action.destinationUniqueID) {
                problems.append("Couldn\u{2019}t send \(action.operation.displayName.lowercased()) over MIDI: check the MIDI output")
            }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "; ")
    }

    private func runStandardConsoleActionsIfConfigured(
        graph: DashboardGraph, sourceNodeId: UUID, sourcePortId: String? = nil, isSandboxed: Bool = false
    ) {
        let consoleNodeIds = directLinkedConsoleNodeIds(graph: graph, sourceNodeId: sourceNodeId, sourcePortId: sourcePortId)
        guard !consoleNodeIds.isEmpty else { return }

        Task { @MainActor in
            let devices = ExternalDevicesStore.shared.devices
            for nodeId in consoleNodeIds {
                guard let actions = graph.standardConsoleActionsByNodeId[nodeId.uuidString], !actions.isEmpty else { continue }
                guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: nodeId) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Not linked to a console device")
                    continue
                }
                guard let device = devices.first(where: { $0.id == externalId }) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "Linked console device was removed")
                    continue
                }
                guard isStandardActionConsole(device) else {
                    postConsoleActionFailed(nodeId: nodeId, message: "This node's actions don't apply to the linked console")
                    continue
                }

                let commands = buildStandardConsoleCommands(actions: actions, device: device)
                guard !commands.isEmpty else {
                    postConsoleActionFailed(nodeId: nodeId, message: "No valid commands could be built for the configured actions")
                    continue
                }
                if isSandboxed || AutomationSandbox.shared.isOn {
                    GraphActionExecutor.holdBackInSandbox(
                        consoleLines: commands.map(GraphActionExecutor.sandboxText(of:)), deviceId: device.id, nodeId: nodeId)
                    continue
                }
                let skipped = actions.filter(\.isEnabled).count - commands.count
                let result = await ConsoleConnectorRegistry.shared.execute(commands)
                postConsoleResult(result, skippedActions: skipped, nodeId: nodeId)
            }
        }
    }

    func runStandardConsoleActionsFromTrigger(graph: DashboardGraph, triggerNodeId: UUID) {
        runStandardConsoleActionsIfConfigured(graph: graph, sourceNodeId: triggerNodeId)
    }

    func testStandardConsoleActions(graph: DashboardGraph, consoleNodeId: UUID) {
        Task { @MainActor in
            postConsoleActionStarted(nodeId: consoleNodeId)
            guard let actions = graph.standardConsoleActionsByNodeId[consoleNodeId.uuidString],
                  !actions.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No actions configured on this node")
                return
            }
            guard let externalId = externalDeviceIdForConsoleNode(graph: graph, nodeId: consoleNodeId) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Not linked to a console device")
                return
            }
            guard let device = ExternalDevicesStore.shared.devices.first(where: { $0.id == externalId }) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "Linked console device was removed")
                return
            }
            guard isStandardActionConsole(device) else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "This node's actions don't apply to the linked console")
                return
            }

            let commands = buildStandardConsoleCommands(actions: actions, device: device)
            guard !commands.isEmpty else {
                postConsoleActionFailed(nodeId: consoleNodeId, message: "No valid commands could be built for the configured actions")
                return
            }
            if AutomationSandbox.shared.isOn {
                GraphActionExecutor.holdBackInSandbox(
                    consoleLines: commands.map(GraphActionExecutor.sandboxText(of:)), deviceId: device.id, nodeId: consoleNodeId)
                return
            }
            let skipped = actions.filter(\.isEnabled).count - commands.count
            let result = await ConsoleConnectorRegistry.shared.execute(commands)
            postConsoleResult(result, skippedActions: skipped, nodeId: consoleNodeId)
        }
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

    private func buildQuConsoleCommands(actions: [DashboardGraph.QuConsoleAction], device: ExternalDeviceConfig) -> [GraphCommand] {
        var out: [GraphCommand] = []
        for action in actions where action.isEnabled {
            if let bytes = buildQuMidiBytes(action: action, device: device), !bytes.isEmpty {
                out.append(.console(.sendMidi(externalDeviceId: device.id, bytes: bytes)))
            }
        }
        return out
    }

    private func buildDigiCoOSCCommands(actions: [DashboardGraph.DiGiCoConsoleAction], device: ExternalDeviceConfig) -> [GraphCommand] {
        actions.filter(\.isEnabled).compactMap { action in
            switch action.kind {
            case .macro:
                let index = max(0, action.channelIndex)
                let address = "/Macros/Recall_Macro/\(index)"
                return .console(.digicoOSCInt32(externalDeviceId: device.id, address: address, intValue: Int32(index)))
            case .mute, .solo, .fader:
                let address = "\(action.channelType.oscPrefix)/\(max(1, action.channelIndex))/\(action.kind.rawValue)"
                let value: Float = action.kind == .fader ? Float(action.faderDb) : (action.boolValue ? 1.0 : 0.0)
                return .console(.digicoOSC(externalDeviceId: device.id, address: address, floatValue: value))
            }
        }
    }

    private func buildStandardConsoleCommands(actions: [DashboardGraph.StandardConsoleAction], device: ExternalDeviceConfig) -> [GraphCommand] {
        actions.filter(\.isEnabled).compactMap { action in
            standardActionCommand(for: action, device: device)
        }
    }

    private func venueCommand(for action: DashboardGraph.StandardConsoleAction, device: ExternalDeviceConfig) -> GraphCommand? {
        switch action.kind {
        case .sceneRecall:
            let trimmedScene = action.sceneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedScene.isEmpty else { return nil }
            guard let template = device.venueSceneRecallAddressTemplate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !template.isEmpty else { return nil }
            let address = VenueConsoleService.filledAddress(template: template, scene: trimmedScene)
            return .console(.venueOSC(externalDeviceId: device.id, address: address, value: .bool(true)))

        case .mute:
            guard action.muteMode != .toggle else { return nil }
            guard let template = device.venueMuteAddressTemplate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !template.isEmpty else { return nil }
            let address = VenueConsoleService.filledAddress(template: template, channel: action.channelIndex)
            return .console(.venueOSC(externalDeviceId: device.id, address: address, value: .bool(action.muteMode == .on)))

        case .level:
            guard let template = device.venueLevelAddressTemplate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !template.isEmpty else { return nil }
            let address = VenueConsoleService.filledAddress(template: template, channel: action.channelIndex)
            return .console(.venueOSC(externalDeviceId: device.id, address: address,
                                      value: .int32(VenueConsoleService.levelTriggerValue(db: action.levelDb))))

        case .pan:
            guard let template = device.venuePanAddressTemplate?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !template.isEmpty else { return nil }
            let address = VenueConsoleService.filledAddress(template: template, channel: action.channelIndex)
            return .console(.venueOSC(externalDeviceId: device.id, address: address,
                                      value: .int32(VenueConsoleService.panTriggerValue(normalized: action.panValue))))
        }
    }

    private func standardActionCommand(for action: DashboardGraph.StandardConsoleAction, device: ExternalDeviceConfig) -> GraphCommand? {
        if device.audioConsoleModel == .avidVenueS6L {
            return venueCommand(for: action, device: device)
        }

        switch action.kind {
        case .sceneRecall:
            guard device.consoleCapabilities.sceneRecall == .supported else { return nil }
            let trimmed = action.sceneNumber.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            return .console(.fireSnapshot(externalDeviceId: device.id, snapshot: .name(trimmed)))
        case .mute:
            guard device.consoleCapabilities.channelMute == .supported else { return nil }
            guard action.muteMode != .toggle else { return nil }
            let value = action.muteMode == .on ? 1.0 : 0.0
            return .console(.setChannelParameter(externalDeviceId: device.id, channel: action.channelIndex, parameter: .mute, value: value))
        case .level:
            guard device.consoleCapabilities.channelLevel == .supported else { return nil }
            return .console(.setChannelParameter(externalDeviceId: device.id, channel: action.channelIndex, parameter: .level, value: action.levelDb))
        case .pan:
            guard device.consoleCapabilities.channelPan == .supported else { return nil }
            return .console(.setChannelParameter(externalDeviceId: device.id, channel: action.channelIndex, parameter: .pan, value: action.panValue))
        }
    }

    private func buildQuMidiBytes(action: DashboardGraph.QuConsoleAction, device: ExternalDeviceConfig) -> [UInt8]? {
        QuMidiProtocol.midiBytes(for: action, channel: normalizedMidiChannel(action.midiChannel, device: device))
    }

    private func normalizedMidiChannel(_ raw: Int, device: ExternalDeviceConfig) -> Int {
        if let base = device.consoleBaseMidiChannel {
            return Int(base) + 1
        }
        if raw >= 1 && raw <= 16 { return raw }
        return 1
    }

    /// Best-effort lookup of a console node's external device id from the graph model.
    /// Supports common dictionary storage forms.
    private func externalDeviceIdForConsoleNode(graph: DashboardGraph, nodeId: UUID) -> UUID? {
        let gm = Mirror(reflecting: graph)
        let dictKeys = [
            "consoleDeviceIdByNodeId",
            "consoleExternalDeviceIdByNodeId",
            "consoleExternalDeviceIDByNodeId",
            "externalDeviceIdByNodeId",
            "externalDeviceIDByNodeId",
            "consoleNodeExternalDeviceIdByNodeId",
            "audioConsoleExternalDeviceIdByNodeId"
        ]

        for key in dictKeys {
            guard let child = gm.children.first(where: { $0.label == key }) else { continue }

            if let dict = child.value as? [UUID: UUID], let v = dict[nodeId] {
                return v
            }
            if let dict = child.value as? [String: UUID], let v = dict[nodeId.uuidString] {
                return v
            }
            if let dict = child.value as? [UUID: Any] {
                if let any = dict[nodeId] {
                    if let u = any as? UUID { return u }
                    if let s = any as? String, let u = UUID(uuidString: s) { return u }
                }
            }
            if let dict = child.value as? [String: Any] {
                if let any = dict[nodeId.uuidString] {
                    if let u = any as? UUID { return u }
                    if let s = any as? String, let u = UUID(uuidString: s) { return u }
                }
            }
        }

        // Fallback: try to find a console node instance with matching id that stores externalDeviceId.
        if let inst = graph.moduleGroupNodeInstances.first(where: { $0.id == nodeId }) {
            let im = Mirror(reflecting: inst)
            if let v = im.children.first(where: { $0.label == "externalDeviceId" || $0.label == "externalDeviceID" || $0.label == "deviceId" || $0.label == "deviceID" })?.value {
                if let u = v as? UUID { return u }
                let om = Mirror(reflecting: v)
                if om.displayStyle == .optional, let child = om.children.first {
                    if let u = child.value as? UUID { return u }
                    if let s = child.value as? String, let u = UUID(uuidString: s) { return u }
                }
            }
        }

        // Fallback: console nodes are auto-created and their nodeId is derived from the external device id.
        // If a neighbor nodeId matches a derived console nodeId, return the underlying externalDeviceId.
        let live = ExternalDevicesStore.shared.devices
        for dev in live {
            // Heuristic: only treat audio consoles as candidates.
            if !String(describing: dev.kind).lowercased().contains("console") { continue }
            if derivedGraphNodeId(forExternalDeviceId: dev.id) == nodeId {
                return dev.id
            }
        }

        return nil
    }

    /// One-hop traversal: trigger -> connected action nodes.
    private func downstreamActionInstances(graph: DashboardGraph, triggerNodeId: UUID) -> [(nodeId: UUID, key: String)] {
        let actionInstances = graph.moduleGroupNodeInstances.filter { $0.groupKey.hasPrefix("action.") }
        guard !actionInstances.isEmpty else { return [] }

        var actionById: [UUID: String] = [:]
        actionById.reserveCapacity(actionInstances.count)
        for inst in actionInstances {
            actionById[inst.id] = inst.groupKey
        }

        var results: [(UUID, String)] = []
        results.reserveCapacity(2)

        for link in graph.links where link.isEnabled {
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            guard fromId == triggerNodeId else { continue }

            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
            if let key = actionById[toId] {
                results.append((toId, key))
            }
        }

        return results
    }

    private func downstreamVariableNodeIds(graph: DashboardGraph, triggerNodeId: UUID) -> [UUID] {
        guard isGraphVariablesFeatureEnabled else { return [] }
        return GraphAutomationTraversal.downstreamNodeIds(
            graph: graph,
            triggerNodeId: triggerNodeId,
            matchingGroupKeys: ["utility.variable"],
            resolveNodeIdFromPortId: { resolveNodeId(fromPortId: $0, graph: graph) }
        )
    }

    private func downstreamRepeaterNodeIds(graph: DashboardGraph, triggerNodeId: UUID) -> [UUID] {
        let repeaterIds = Set(graph.moduleGroupNodeInstances
            .filter { $0.groupKey == "utility.repeater" }
            .map { $0.id }
        )
        guard !repeaterIds.isEmpty else { return [] }

        var results: [UUID] = []
        for link in graph.links where link.isEnabled {
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            guard fromId == triggerNodeId else { continue }
            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
            if repeaterIds.contains(toId) {
                results.append(toId)
            }
        }
        return results
    }

    private func downstreamDelayNodeIds(graph: DashboardGraph, triggerNodeId: UUID) -> [UUID] {
        let delayIds = Set(graph.moduleGroupNodeInstances
            .filter { $0.groupKey == "utility.delay" }
            .map { $0.id }
        )
        guard !delayIds.isEmpty else { return [] }

        var results: [UUID] = []
        for link in graph.links where link.isEnabled {
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            guard fromId == triggerNodeId else { continue }
            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
            if delayIds.contains(toId) {
                results.append(toId)
            }
        }
        return results
    }

    private func hasExecutableDownstreamNodes(graph: DashboardGraph, triggerNodeId: UUID) -> Bool {
        !GraphAutomationTraversal.downstreamConnections(
            graph: graph,
            sourceNodeId: triggerNodeId,
            resolveNodeIdFromPortId: { resolveNodeId(fromPortId: $0, graph: graph) }
        ).isEmpty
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
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            guard fromId == repeaterNodeId else { continue }
            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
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
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            guard fromId == delayNodeId else { continue }
            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId
            if let key = actionById[toId] {
                results.append((toId, key))
            }
        }
        return results
    }

    private func resolveNodeId(fromPortId portId: String, graph: DashboardGraph) -> UUID? {
        // Prefer persisted reverse index
        if let mapped = graph.nodeIdByPortId[portId] { return mapped }

        if portId.hasPrefix("node:") {
            return UUID(uuidString: String(portId.dropFirst(5)))
        }
        if portId.hasPrefix("tile:") {
            return UUID(uuidString: String(portId.dropFirst(5)))
        }
        if portId.hasPrefix("repeater:") || portId.hasPrefix("condition:") ||
           portId.hasPrefix("toggle:") || portId.hasPrefix("sequence:") ||
           portId.hasPrefix("smartlight:") ||
           portId.hasPrefix("currentTime:") {
            let parts = portId.split(separator: ":")
            guard parts.count >= 2 else { return nil }
            return UUID(uuidString: String(parts[1]))
        }
        return nil
    }

    /// Derive the same stable graph node id used by GraphDashboardView for an external device id.
    private func derivedGraphNodeId(forExternalDeviceId id: UUID) -> UUID {
        let data = Data(id.uuidString.utf8)
        let digest = SHA256.hash(data: data)
        let byteArray = Array(digest.prefix(16))
        var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)

        withUnsafeMutableBytes(of: &uuidBytes) { buf in
            buf.copyBytes(from: byteArray)
        }

        return UUID(uuid: uuidBytes)
    }

    private func extractExternalDeviceIds(from devices: [Any]) -> [UUID] {
        func extractId(_ dev: Any) -> UUID? {
            (Mirror(reflecting: dev).children.first { $0.label == "id" }?.value as? UUID)
        }

        var ids: [UUID] = []
        ids.reserveCapacity(devices.count)
        for dev in devices {
            if let id = extractId(dev) { ids.append(id) }
        }
        return ids
    }

    private func oscReceiveConfigMatches(cfg: DashboardGraph.OSCReceiveConfig, port: Int, address: String) -> Bool {
        let globalListenPort: Int = {
            let configured = UserDefaults.standard.integer(forKey: "osc.global.port")
            return max(1, min(65535, configured == 0 ? 8000 : configured))
        }()

        let effectivePort = cfg.useCustomPort ? Int(cfg.customListenPort) : globalListenPort
        if effectivePort != port {
            return false
        }

        let wantedAddress = (cfg.addressFilter ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !wantedAddress.isEmpty {
            return wantedAddress == address.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return true
    }

    private func shouldEmitOSCTrigger(nodeId: UUID, graph: DashboardGraph) -> Bool {
        let directConsoleIds = directLinkedConsoleExternalDeviceIds(graph: graph, triggerNodeId: nodeId)
        let isWired = hasExecutableDownstreamNodes(graph: graph, triggerNodeId: nodeId) || !directConsoleIds.isEmpty

        #if DEBUG
        if !isWired {
            print("[AutomationRuntime] OSC matched trigger=\(nodeId) but it is not wired (downstream=0 directConsoles=0); skipping")
        }
        #endif

        return isWired
    }

    private func postMatchedOSCTrigger(
        nodeId: UUID,
        address: String,
        port: Int,
        payloadText: String?,
        payloadNumber: Double?,
        payloadBoolean: Bool?
    ) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: TriggerNodeNotifications.fired,
                object: nil,
                userInfo: [
                    TriggerNodeUserInfoKeys.triggerNodeId: nodeId,
                    "source": "runtime.osc",
                    "timestamp": Date(),
                    TriggerNodeUserInfoKeys.address: address,
                    TriggerNodeUserInfoKeys.localPort: port,
                    TriggerNodeUserInfoKeys.payloadText: payloadText as Any,
                    TriggerNodeUserInfoKeys.payloadNumber: payloadNumber as Any,
                    TriggerNodeUserInfoKeys.payloadBoolean: payloadBoolean as Any
                ]
            )
        }
    }

    private func parseHexBytes(_ text: String) -> [UInt8]? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let tokens = trimmed
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .split { $0 == " " || $0 == "\t" || $0 == "," || $0 == "-" }

        var bytes: [UInt8] = []
        bytes.reserveCapacity(tokens.count)

        for t in tokens {
            let token = String(t)
            guard let v = UInt8(token, radix: 16) else { return nil }
            bytes.append(v)
        }

        return bytes.isEmpty ? nil : bytes
    }

    private func midiReceiveConfigMatches(
        cfgAny: Any,
        kind: MIDIMessageKind,
        program: Int?,
        channel: Int?,
        note: Int?,
        control: Int?,
        value: Int?,
        sysex: [UInt8]?
    ) -> Bool {
        let m = Mirror(reflecting: cfgAny)

        func intField(_ name: String) -> Int? {
            if let v = m.children.first(where: { $0.label == name })?.value as? Int { return v }
            return nil
        }

        func optionalIntField(_ name: String) -> Int? {
            guard let raw = m.children.first(where: { $0.label == name })?.value else { return nil }
            if let v = raw as? Int { return v }
            let om = Mirror(reflecting: raw)
            if om.displayStyle == .optional, let child = om.children.first {
                return child.value as? Int
            }
            return nil
        }

        func stringField(_ name: String) -> String? {
            if let v = m.children.first(where: { $0.label == name })?.value as? String { return v }
            return nil
        }

        func optionalStringField(_ name: String) -> String? {
            guard let raw = m.children.first(where: { $0.label == name })?.value else { return nil }
            if let v = raw as? String { return v }
            let om = Mirror(reflecting: raw)
            if om.displayStyle == .optional, let child = om.children.first {
                return child.value as? String
            }
            return nil
        }

        let messageType: DashboardGraph.MIDIMessageType = {
            if let v = m.children.first(where: { $0.label == "messageType" })?.value as? DashboardGraph.MIDIMessageType {
                return v
            }
            let raw = stringField("messageType") ?? stringField("type") ?? "programChange"
            return DashboardGraph.MIDIMessageType(rawValue: raw) ?? .programChange
        }()

        switch messageType {
        case .any:
            let channelFilter = optionalIntField("channelFilter") ?? intField("channel")
            if let c = channelFilter {
                guard let channel, c == channel else { return false }
            }
            let programFilter = optionalIntField("programFilter") ?? intField("program")
            if let p = programFilter {
                guard let program, p == program else { return false }
            }
            let noteFilter = optionalIntField("noteFilter")
            if let n = noteFilter {
                guard let note, n == note else { return false }
            }
            let ccNumber = optionalIntField("ccNumberFilter") ?? intField("ccNumber")
            if let n = ccNumber {
                guard let control, n == control else { return false }
            }
            let ccValue = optionalIntField("ccValueFilter") ?? intField("ccValue")
            if let v = ccValue {
                guard let value, v == value else { return false }
            }
            if let prefix = optionalStringField("sysexPrefixHex") ?? stringField("sysexPrefixHex") {
                if let prefixBytes = parseHexBytes(prefix) {
                    guard let sysex, sysex.starts(with: prefixBytes) else { return false }
                }
            }
            return true

        case .programChange:
            guard kind == .programChange else { return false }
            let programFilter = optionalIntField("programFilter") ?? intField("program")
            if let p = programFilter, p != program { return false }
            let channelFilter = optionalIntField("channelFilter") ?? intField("channel")
            if let c = channelFilter, c != channel { return false }
            return true

        case .noteOn:
            guard kind == .noteOn else { return false }
            let noteFilter = optionalIntField("noteFilter")
            if let n = noteFilter, n != note { return false }
            let channelFilter = optionalIntField("channelFilter") ?? intField("channel")
            if let c = channelFilter, c != channel { return false }
            return true

        case .noteOff:
            guard kind == .noteOff else { return false }
            let noteFilter = optionalIntField("noteFilter")
            if let n = noteFilter, n != note { return false }
            let channelFilter = optionalIntField("channelFilter") ?? intField("channel")
            if let c = channelFilter, c != channel { return false }
            return true

        case .controlChange:
            guard kind == .controlChange else { return false }
            let ccNumber = optionalIntField("ccNumberFilter") ?? intField("ccNumber")
            if let n = ccNumber, n != control { return false }
            let ccValue = optionalIntField("ccValueFilter") ?? intField("ccValue")
            if let v = ccValue, v != value { return false }
            let channelFilter = optionalIntField("channelFilter") ?? intField("channel")
            if let c = channelFilter, c != channel { return false }
            return true

        case .sysex:
            guard kind == .sysex else { return false }
            if let prefix = optionalStringField("sysexPrefixHex") ?? stringField("sysexPrefixHex") {
                if let prefixBytes = parseHexBytes(prefix) {
                    guard let sysex, sysex.starts(with: prefixBytes) else { return false }
                }
            }
            return true
        }
    }

    // MARK: - Send-All linked consoles

    /// If a Send-All action node is linked to one or more console nodes, return those console external device ids.
    /// This enforces "linked-only" send-all behavior.
    private func linkedConsoleExternalDeviceIdsForSendAll(graph: DashboardGraph, actionNodeId: UUID) -> [UUID] {
        var neighborNodeIds = Set<UUID>()
        for link in graph.links where link.isEnabled {
            let fromId = resolveNodeId(fromPortId: link.fromPortId, graph: graph) ?? link.fromTileId
            let toId = resolveNodeId(fromPortId: link.toPortId, graph: graph) ?? link.toTileId

            if fromId == actionNodeId { neighborNodeIds.insert(toId) }
        }

        if neighborNodeIds.isEmpty { return [] }

        var out: [UUID] = []
        out.reserveCapacity(neighborNodeIds.count)
        var seen = Set<UUID>()

        for nodeId in neighborNodeIds {
            guard let ext = externalDeviceIdForConsoleNode(graph: graph, nodeId: nodeId) else { continue }
            if !seen.contains(ext) {
                seen.insert(ext)
                out.append(ext)
            }
        }

        return out
    }
}

// MARK: - Qu-5/6/7 MIDI protocol

/// Builds the MIDI bytes for Qu console actions, following Allen & Heath's *Qu-5/6/7 MIDI
/// Protocol* (Issue 2, firmware V1.1+). The parameter numbers below are that document's
/// reference tables. Qu-16/24/32 use a different protocol (*Qu MIDI Protocol* V1.9: Note On
/// mutes, NRPN MSB = channel), so these tables don't apply to them.
enum QuMidiProtocol {
    /// Mono inputs Ip1-Ip32.
    static let inputCount = 32
    /// 300 scenes in banks 00-02.
    static let sceneCount = 300

    /// Scene 1-300 as bank 1-3 and program 1-128 (128 scenes per bank).
    static func bankAndProgram(forScene scene: Int) -> (bank: Int, program: Int) {
        let clamped = max(1, min(sceneCount, scene))
        return ((clamped - 1) / 128 + 1, (clamped - 1) % 128 + 1)
    }

    /// The scene a bank and program select, or nil if either is unset.
    static func scene(bank: Int?, program: Int?) -> Int? {
        guard let bank, let program else { return nil }
        return (bank - 1) * 128 + program
    }

    /// Pan centre, `3F 7F` ("Example Pan/Balance Values").
    static let panCentre = 8191

    /// Pan or balance from -100 (L100%) through 0 (centre) to 100 (R100%), as the 14-bit value.
    /// Matches every entry of the document's "Example Pan/Balance Values" table
    /// (L50% `1F 7F`, L10% `39 4B`, R15% `49 4B`, R100% `7F 7F`).
    static func panValue(percent: Int) -> Int {
        let p = max(-100, min(100, percent))
        return p <= 0 ? (100 + p) * panCentre / 100 : panCentre + p * 8192 / 100
    }

    /// The nearest whole percent for a 14-bit pan value: the inverse of `panValue(percent:)`.
    static func panPercent(value: Int) -> Int {
        let v = max(0, min(16383, value))
        if v <= panCentre {
            return Int((Double(v) * 100 / Double(panCentre)).rounded()) - 100
        }
        return Int((Double(v - panCentre) * 100 / 8192).rounded())
    }

    /// Why an action can't be sent as set up, or nil when it can.
    static func unsendableReason(for action: DashboardGraph.QuConsoleAction) -> String? {
        if action.useManualParameter { return nil }
        switch action.kind {
        case .sceneRecall:
            guard action.sceneRecallMode == .custom else { return nil }
            // An empty field sends scene 1, as `midiBytes(for:channel:)` does.
            let scene = (max(1, action.bank ?? 1) - 1) * 128 + max(1, action.program ?? 1)
            return (1...sceneCount).contains(scene) ? nil : "Qu scenes run from 1 to \(sceneCount)."
        case .softKey:
            return nil
        case .mixAssign:
            return "Mix Assign has no built-in mapping. Use Advanced (Raw) instead."
        case .channelMute, .groupMute:
            return parameterNumber(for: action) == nil
                ? "The Qu has no mute for \(sourceLabel(action))."
                : nil
        case .channelPan:
            return parameterNumber(for: action) == nil
                ? "The Qu has no pan from \(sourceLabel(action)) to \(destinationLabel(action))."
                : nil
        case .channelLevel, .sendLevel, .groupLevel, .fxSendLevel, .fxReturnLevel:
            return parameterNumber(for: action) == nil
                ? "The Qu has no send from \(sourceLabel(action)) to \(destinationLabel(action))."
                : nil
        }
    }

    private static func sourceLabel(_ action: DashboardGraph.QuConsoleAction) -> String {
        switch action.sourceKind {
        case .st1, .st2, .usb, .lr: return action.sourceKind.displayName
        default: return "\(action.sourceKind.displayName) \(action.sourceIndex)"
        }
    }

    private static func destinationLabel(_ action: DashboardGraph.QuConsoleAction) -> String {
        action.destinationKind == .lr
            ? action.destinationKind.displayName
            : "\(action.destinationKind.displayName) \(action.destinationIndex)"
    }

    /// `channel` is the MIDI channel 1...16.
    static func midiBytes(for action: DashboardGraph.QuConsoleAction, channel: Int) -> [UInt8]? {
        switch action.kind {
        case .sceneRecall:
            let bankValue = max(1, action.bank ?? 1)
            let baseProgram = max(1, action.program ?? 1)
            let programValue: Int
            switch action.sceneRecallMode {
            case .custom:
                programValue = baseProgram
            case .next:
                programValue = min(128, baseProgram + 1)
            case .previous:
                programValue = max(1, baseProgram - 1)
            }
            // Banks 1-3 (00-02 on the wire), and no scene past 300.
            guard bankValue <= 3, programValue <= 128,
                  (bankValue - 1) * 128 + programValue <= sceneCount else { return nil }
            return midiCC(channel: channel, controller: 0x00, value: bankValue - 1) +
                   midiProgramChange(channel: channel, program: programValue - 1)

        case .softKey:
            let key = max(1, min(16, action.softKey))
            let note = UInt8(0x30 + (key - 1))
            return midiNoteOn(channel: channel, note: note, velocity: 0x7F) +
                   midiNoteOff(channel: channel, note: note, velocity: 0x00)

        case .channelMute, .groupMute:
            guard let param = parameterNumber(for: action) else { return nil }
            switch action.muteMode {
            case .on:
                return nrpnSet(channel: channel, msb: param.msb, lsb: param.lsb, value: 1)
            case .off:
                return nrpnSet(channel: channel, msb: param.msb, lsb: param.lsb, value: 0)
            case .toggle:
                return nrpnIncrement(channel: channel, msb: param.msb, lsb: param.lsb)
            }

        case .mixAssign:
            guard let param = parameterNumber(for: action) else { return nil }
            return nrpnSet(channel: channel, msb: param.msb, lsb: param.lsb, value: action.boolValue ? 1 : 0)

        case .channelLevel, .sendLevel, .groupLevel, .fxSendLevel, .fxReturnLevel, .channelPan:
            guard let param = parameterNumber(for: action) else { return nil }
            let value = max(0, min(16383, action.value))
            return nrpnSet(channel: channel, msb: param.msb, lsb: param.lsb, value: value)
        }
    }

    static func parameterNumber(for action: DashboardGraph.QuConsoleAction) -> (msb: UInt8, lsb: UInt8)? {
        if action.useManualParameter {
            return (UInt8(clamp7(action.manualMSB)), UInt8(clamp7(action.manualLSB)))
        }

        switch action.kind {
        case .channelMute, .groupMute:
            return muteParameter(source: action.sourceKind, index: action.sourceIndex)
        case .channelLevel, .sendLevel, .groupLevel, .fxSendLevel, .fxReturnLevel:
            return levelParameter(source: action.sourceKind, sourceIndex: action.sourceIndex,
                                  destination: action.destinationKind, destinationIndex: action.destinationIndex)
        case .channelPan:
            return panParameter(source: action.sourceKind, sourceIndex: action.sourceIndex,
                                destination: action.destinationKind, destinationIndex: action.destinationIndex)
        case .mixAssign:
            // Assignment tables are extensive; allow manual parameter entry for now.
            return nil
        case .sceneRecall, .softKey:
            return nil
        }
    }

    /// "Mute Parameter Numbers" table.
    static func muteParameter(source: DashboardGraph.QuSourceKind, index: Int) -> (msb: UInt8, lsb: UInt8)? {
        switch source {
        case .input:
            guard (1...inputCount).contains(index) else { return nil }
            return (0x00, UInt8(index - 1))
        case .st1:
            return (0x00, 0x20)
        case .st2:
            return (0x00, 0x22)
        case .usb:
            return (0x00, 0x24)
        case .fxReturn:
            guard (1...6).contains(index) else { return nil }
            return (0x00, UInt8(0x3C + index - 1))
        case .lr:
            return (0x00, 0x44)
        case .mix:
            guard (1...12).contains(index) else { return nil }
            return (0x00, UInt8(0x45 + index - 1))
        case .dca:
            guard (1...8).contains(index) else { return nil }
            return (0x02, UInt8(index - 1))
        case .muteGroup:
            guard (1...8).contains(index) else { return nil }
            return (0x04, UInt8(index - 1))
        case .group:
            return nil
        }
    }

    /// The source's channel number in the Qu-5/6/7 parameter tables: Ip1-32 = 00-1F,
    /// ST1 = 20, ST2 = 22, USB = 24 (stereo sources use their left channel), Grp1-12 = 30-3B,
    /// FX1-6 returns = 3C-41. Every send parameter is built from this number.
    static func sourceChannel(_ source: DashboardGraph.QuSourceKind, index: Int) -> Int? {
        switch source {
        case .input:
            guard (1...inputCount).contains(index) else { return nil }
            return index - 1
        case .st1: return 0x20
        case .st2: return 0x22
        case .usb: return 0x24
        case .group:
            guard (1...12).contains(index) else { return nil }
            return 0x30 + index - 1
        case .fxReturn:
            guard (1...6).contains(index) else { return nil }
            return 0x3C + index - 1
        case .mix, .lr, .dca, .muteGroup:
            return nil
        }
    }

    /// A send from source channel `ch`: to LR `40 ch`; to Aux n `40 44` + ch x 12 + (n-1);
    /// to FX send n `4C 14` + ch x 4 + (n-1). These match every row of the "Level Parameter
    /// Numbers" tables (Ip1 to LR 40 00, USB to Aux5 43 78, Grp4 to Aux8 45 2F, FX1Rtn to
    /// Aux1 46 14, Ip30 to FX3 4D 0A, FX1Rtn to FX1 4E 04).
    static func sendParameter(channel ch: Int, destination: DashboardGraph.QuDestinationKind,
                              destinationIndex: Int) -> (msb: UInt8, lsb: UInt8)? {
        switch destination {
        case .lr:
            return (0x40, UInt8(ch))
        case .mix:
            guard (1...12).contains(destinationIndex) else { return nil }
            let raw = 0x44 + ch * 0x0C + (destinationIndex - 1)
            return (UInt8(0x40 + raw / 0x80), UInt8(raw % 0x80))
        case .fxSend:
            guard (1...4).contains(destinationIndex) else { return nil }
            let raw = 0x14 + ch * 0x04 + (destinationIndex - 1)
            return (UInt8(0x4C + raw / 0x80), UInt8(raw % 0x80))
        }
    }

    /// "Level Parameter Numbers" tables. A mix or LR source means that bus's master fader
    /// ("Mix Sends", Output column: LR 4F 00, MIX1-12 4F 01-0C); no mix-to-LR send exists.
    /// A group can't send to its own mix (Grp3 to Aux3 is "-" in the table).
    static func levelParameter(source: DashboardGraph.QuSourceKind, sourceIndex: Int,
                               destination: DashboardGraph.QuDestinationKind, destinationIndex: Int) -> (msb: UInt8, lsb: UInt8)? {
        switch source {
        case .mix:
            guard destination != .fxSend, (1...12).contains(sourceIndex) else { return nil }
            return (0x4F, UInt8(sourceIndex))
        case .lr:
            return (0x4F, 0x00)
        case .dca, .muteGroup:
            return nil
        case .group where destination == .mix && destinationIndex == sourceIndex:
            return nil
        case .input, .st1, .st2, .usb, .group, .fxReturn:
            guard let ch = sourceChannel(source, index: sourceIndex) else { return nil }
            return sendParameter(channel: ch, destination: destination, destinationIndex: destinationIndex)
        }
    }

    /// "Panning/Balance Parameter Numbers" tables. Each pan parameter is the matching send
    /// level parameter with 0x10 added to the MSB (Ip1 to LR: level 40 00, pan 50 00; Ip24
    /// to Aux5&6: level 42 5C, pan 52 5C). Aux 1-6 pan as stereo pairs, named by the odd aux
    /// ("use the MSB/LSB parameter number for the left/odd channel"), so Aux6 means Aux5&6.
    /// Masters, FX sends, and a group to its own mix or pair have no pan.
    static func panParameter(source: DashboardGraph.QuSourceKind, sourceIndex: Int,
                             destination: DashboardGraph.QuDestinationKind, destinationIndex: Int) -> (msb: UInt8, lsb: UInt8)? {
        guard destination != .fxSend else { return nil }
        switch source {
        case .mix, .lr, .dca, .muteGroup:
            return nil
        case .input, .st1, .st2, .usb, .group, .fxReturn:
            var target = destinationIndex
            if destination == .mix {
                guard (1...12).contains(destinationIndex) else { return nil }
                if destinationIndex <= 6, destinationIndex % 2 == 0 { target = destinationIndex - 1 }
                if source == .group {
                    let ownMix = target <= 6 ? [target, target + 1] : [target]
                    guard !ownMix.contains(sourceIndex) else { return nil }
                }
            }
            guard let ch = sourceChannel(source, index: sourceIndex),
                  let level = sendParameter(channel: ch, destination: destination, destinationIndex: target),
                  level.msb >= 0x40, level.msb < 0x4C else { return nil }
            return (level.msb + 0x10, level.lsb)
        }
    }

    // MARK: MIDI helpers

    static func nrpnSet(channel: Int, msb: UInt8, lsb: UInt8, value: Int) -> [UInt8] {
        let coarse = (value >> 7) & 0x7F
        let fine = value & 0x7F
        return midiCC(channel: channel, controller: 0x63, value: Int(msb)) +
               midiCC(channel: channel, controller: 0x62, value: Int(lsb)) +
               midiCC(channel: channel, controller: 0x06, value: coarse) +
               midiCC(channel: channel, controller: 0x26, value: fine)
    }

    static func nrpnIncrement(channel: Int, msb: UInt8, lsb: UInt8) -> [UInt8] {
        midiCC(channel: channel, controller: 0x63, value: Int(msb)) +
        midiCC(channel: channel, controller: 0x62, value: Int(lsb)) +
        midiCC(channel: channel, controller: 0x60, value: 0x00)
    }

    private static func clamp7(_ value: Int) -> Int {
        max(0, min(127, value))
    }

    private static func midiStatus(base: UInt8, channel: Int) -> UInt8 {
        base | UInt8(max(1, min(16, channel)) - 1)
    }

    private static func midiCC(channel: Int, controller: Int, value: Int) -> [UInt8] {
        [midiStatus(base: 0xB0, channel: channel), UInt8(clamp7(controller)), UInt8(clamp7(value))]
    }

    private static func midiProgramChange(channel: Int, program: Int) -> [UInt8] {
        [midiStatus(base: 0xC0, channel: channel), UInt8(clamp7(program))]
    }

    private static func midiNoteOn(channel: Int, note: UInt8, velocity: UInt8) -> [UInt8] {
        [midiStatus(base: 0x90, channel: channel), note, velocity]
    }

    private static func midiNoteOff(channel: Int, note: UInt8, velocity: UInt8) -> [UInt8] {
        [midiStatus(base: 0x80, channel: channel), note, velocity]
    }
}
