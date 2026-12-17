//
//  AIFactsBuilder.swift
//  Relay
//
//  Copies the open dashboard for AI Access, one named field at a time. A Relay model is never
//  encoded or described whole, because tabs, graphs and devices hold passwords and names. A kind
//  of tile, step or variable that isn't named here is left out until someone adds it.
//
//  It only reads what Relay already holds. Nothing here may create a device service or open a
//  connection: one unread connection can freeze a wireless receiver.
//

import CryptoKit
import Foundation

@MainActor
protocol AIFactsSource {
    func facts(policy: AIAccessPolicy, parts: Set<AIFactsPart>) -> AIFacts
}

@MainActor
struct LiveAIFactsSource: AIFactsSource {
    func facts(policy: AIAccessPolicy, parts: Set<AIFactsPart>) -> AIFacts {
        let open = SharedValueSourceCoordinator.shared
        // Reads memory only.
        ConnectionHealthCenter.shared.refresh()
        return AIFactsBuilder.build(
            tabs: open.openTabs, graph: open.openUniversalGraph, devices: ExternalDevicesStore.shared.devices,
            values: SharedValueStore.shared.snapshot.values, health: ConnectionHealthCenter.shared.entries,
            app: Self.app(dashboardID: AutomationDashboardIdentity.dashboardID(
                of: AutomationDashboardIdentity.parts(tabs: open.openTabs, universalGraph: open.openUniversalGraph)
            )), policy: policy, parts: parts,
            lookup: Self.lookup()
        )
    }

    private static func app(dashboardID: String?) -> AIFacts.App {
        let coordinator = AutomationRunnerCoordinator.shared
        var app = AIFacts.App(
            version: LANSharedTabsService.appVersion,
            isLive: UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled"),
            holdsWhenNotLive: OutsideActionPolicy.current() == .holdOutsideLiveMode,
            isHeld: coordinator.isHeld, dashboardID: dashboardID
        )
        switch coordinator.decision {
        case .runs: app.runner = .thisComputer
        case .heldBy(let name): (app.runner, app.runnerName) = (.anotherComputer, name)
        case .looking: app.runner = .findingOut
        }
        return app
    }

    /// The same as the Tile Overview's. Rosters are left unknown, so none is called missing.
    private static func lookup() -> TileOverviewLookup {
        var lookup = TileOverviewLookup(
            devices: ExternalDevicesStore.shared.devices, proPresenterProfiles: ProPresenterProfilesStore.loadProfilesCached()
        )
        lookup.audioInputIDs = Set(AudioInputsConfigStore.shared.inputs.map(\.id))
        lookup.pcoSignedIn = UserDefaults.standard.bool(forKey: "dashboard_pco_connected")
        return lookup
    }
}

@MainActor
enum AIFactsBuilder {
    static func build(
        tabs: [DashboardTab], graph: DashboardGraph?, devices: [ExternalDeviceConfig], values: [SharedValue],
        health: [ConnectionHealthEntry], app: AIFacts.App, policy: AIAccessPolicy, parts: Set<AIFactsPart>,
        lookup: TileOverviewLookup? = nil
    ) -> AIFacts {
        var copy = Copy(tabs: tabs, devices: devices, values: values, policy: policy,
                        lookup: lookup ?? TileOverviewLookup(devices: devices))
        copy.facts.policy = policy
        if parts.contains(.app) {
            copy.facts.app = app
            copy.facts.app.runnerName = policy.showsPeople ? app.runnerName.map(AIFacts.clean) : nil
        }
        if parts.contains(.tabs) { copy.addTabs() }
        if parts.contains(.automations) { copy.addAutomations(shared: graph) }
        if parts.contains(.devices) { copy.addDevices(health: health) }
        if parts.contains(.variables) { copy.addVariables() }
        return copy.facts
    }

    /// What a step does in an automation. The Automation view's rule, except that a step listed
    /// under Triggers is always a trigger, and an action never is.
    static func role(of key: String) -> GraphLinkNodeRole {
        if GraphNodeCategory(nodeKey: key) == .triggers { return .trigger }
        switch key {
        case "destination.console": return .consoleDestination
        case "destination.vista": return .vistaDestination
        case "utility.repeater", "utility.toggle", "utility.counter", "utility.sequence", "utility.latch": return .repeater
        case "utility.delay": return .delay
        case "utility.condition": return .condition
        case "utility.variable": return .variable
        case "utility.merge": return .merge
        case "action.smartLightControl": return .actionWithResults
        case "action.shureSend", "action.sennheiserSend", "action.proPresenterTrigger", "action.resolumeTrigger":
            return .destinationAction
        default:
            if key.hasPrefix("action.") { return .action }
            return key.hasPrefix("moduleGroup.") || key.hasPrefix("source.") ? .source : .unknown
        }
    }

    /// What the step is called in the Add Node list.
    static func title(of key: String) -> String {
        switch key {
        case "action.httpRequest": return "HTTP Request"
        case "action.setVariable": return "Set Variable"
        case "destination.console": return "Console"
        case "destination.vista": return "Vista"
        case "utility.repeater": return "Repeater"
        case "utility.delay": return "Delay"
        case "utility.merge": return "Merge"
        case "utility.toggle": return "Toggle"
        case "utility.counter": return "Counter"
        case "utility.sequence": return "Sequence"
        case "utility.latch": return "Latch / Gate"
        case "utility.condition": return "If / Else"
        case "utility.variable": return "Variable"
        case "source.roster": return "Roster"
        case "source.consoleImport": return "Console Labels"
        case "source.wirelessImport": return "Wireless Labels"
        case "source.staticLabel": return "Static Label"
        case "source.currentTime": return "Current Time"
        case "moduleGroup.person": return "People"
        case "moduleGroup.pco", "moduleGroup.pcoItemChanged": return "Planning Center"
        case "moduleGroup.youtube": return "YouTube"
        case "moduleGroup.resolume": return "Resolume"
        case "moduleGroup.time": return "Time"
        case "moduleGroup.shure": return "Shure"
        case "moduleGroup.sennheiser": return "Sennheiser"
        case "moduleGroup.oscReceive": return "OSC Receive"
        case "moduleGroup.midiReceive": return "MIDI Receive"
        case "moduleGroup.transcription", "moduleGroup.wordTrigger": return "Word Trigger"
        case "moduleGroup.dbThreshold": return "dB Threshold"
        case "moduleGroup.manualTrigger": return "Manual Trigger"
        case "moduleGroup.keystrokeTrigger": return "Keystroke"
        case "moduleGroup.musicPlayer": return "Music Player"
        case "moduleGroup.appState": return "App State"
        case "moduleGroup.proPresenterTrigger": return "ProPresenter State"
        case DashboardGraph.buttonTriggerGroupKey: return "Canvas Button"
        case DashboardGraph.timecodeTriggerGroupKey: return "Timecode"
        case DashboardGraph.valueTriggerGroupKey: return "Value"
        case DashboardGraph.dawTransportTriggerGroupKey: return "DAW Transport"
        default: return DashboardActionDescriptor.kind(for: key)?.title ?? "Step"
        }
    }

    /// Never changes, unlike the title. A new kind of module has to be named here to build.
    static func name(of kind: DashboardModuleKind) -> String {
        switch kind {
        case .person: return "person"
        case .pcoRundown: return "pcoRundown"
        case .pcoTeamAssignments: return "pcoTeamAssignments"
        case .rosterTeamAssignments: return "rosterTeamAssignments"
        case .shureWireless: return "shureWireless"
        case .shureOverview: return "wirelessOverview"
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
}

// MARK: - Copying

@MainActor
private struct Copy {
    var facts = AIFacts()
    let tabs: [DashboardTab]
    let devices: [ExternalDeviceConfig]
    let values: [SharedValue]
    let policy: AIAccessPolicy
    let lookup: TileOverviewLookup

    init(tabs: [DashboardTab], devices: [ExternalDeviceConfig], values: [SharedValue], policy: AIAccessPolicy, lookup: TileOverviewLookup) {
        self.tabs = tabs
        self.devices = devices
        self.values = values
        self.policy = policy
        self.lookup = lookup
    }

    /// A name someone typed. An address in it goes unless addresses are shown.
    private func label(_ text: String) -> String {
        let text = AIFacts.clean(text)
        guard !policy.showsAddresses, text.utf8.lazy.filter({ $0 == UInt8(ascii: ".") }).count >= 3 else { return text }
        return text.replacingOccurrences(of: #"\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b"#, with: "[address]", options: .regularExpression)
    }

    private func typed(_ text: String) -> String { policy.showsText ? AIFacts.clean(text) : AIFacts.hidden }

    private func isSynced(_ tab: DashboardTab) -> Bool {
        tab.lanMirrorShareId != nil || (tab.syncGroupID != nil && !tab.syncIsOwner)
    }

    // MARK: Tabs

    mutating func addTabs() {
        facts.tabs = tabs.enumerated().map { index, tab in
            let sharer = tab.syncOwnerDeviceName.isEmpty ? tab.lanMirrorDeviceName : tab.syncOwnerDeviceName
            return AIFacts.Tab(
                id: tab.id, name: label(tab.name), position: index + 1, isSynced: isSynced(tab),
                syncedFrom: isSynced(tab) && policy.showsPeople ? sharer.map(AIFacts.clean) : nil,
                tiles: tiles(of: tab)
            )
        }
    }

    private func tiles(of tab: DashboardTab) -> [AIFacts.Tile] {
        var lookup = lookup
        lookup.tabHasRosterColumns = !tab.rosterColumns.isEmpty
        return tab.tiles.enumerated().map { index, tile in
            AIFacts.Tile(
                id: tile.id, name: name(of: tile, at: index), isHidden: tile.isHidden,
                modules: (tile.modules ?? []).sorted { $0.order < $1.order }.map { module(of: $0, in: tile, lookup: lookup) }
            )
        }
    }

    /// A Person tile is often named after the person on it.
    private func name(of tile: DashboardTileModel, at index: Int) -> String {
        if !policy.showsPeople {
            var people = (tile.modules ?? []).compactMap { module -> String? in
                if case .person(let person) = module.kind { return person.name }
                return nil
            }
            if case .person(let person) = tile.kind { people.append(person.name) }
            let parts = people.flatMap { $0.split(separator: " ") }.filter { $0.count > 1 }
            if parts.contains(where: { tile.name.localizedCaseInsensitiveContains($0) }) { return "Tile \(index + 1)" }
        }
        return label(TileEditorCopy.displayName(tileName: tile.name, index: index))
    }

    private func module(of module: DashboardModuleModel, in tile: DashboardTileModel, lookup: TileOverviewLookup) -> AIFacts.Module {
        var copy = AIFacts.Module(
            kind: AIFactsBuilder.name(of: module.kind), title: TileOverviewModules.title(for: module.kind),
            problem: TileOverviewIssues.problem(for: module, in: tile, lookup: lookup)
        )
        switch module.kind {
        case .shureWireless:
            let selected = module.shureConfig?.selectedChannel ?? tile.shureSelectedChannel
            (copy.deviceID, copy.channel) = (selected?.deviceID, selected?.channelIndex)
        case .sennheiserWireless:
            (copy.deviceID, copy.channel) = (module.sennheiserConfig?.externalDeviceID, module.sennheiserConfig?.channelIndex)
        case .shureOverview:
            copy.alerts = alerts(of: module.shureOverviewConfig ?? ShureOverviewModuleConfig())
        case .consoleMeters(let model):
            copy.deviceID = model.resolvedDeviceID(in: devices) ?? model.deviceID
        case .klangCue(let model):
            copy.deviceID = model.resolvedDeviceID(in: devices) ?? model.deviceID
        case .text(let model):
            copy.text = typed([model.header ?? "", String(model.content.characters)].filter { !$0.isEmpty }.joined(separator: "\n"))
        default:
            break
        }
        return copy
    }

    private func alerts(of config: ShureOverviewModuleConfig) -> AIFacts.OverviewAlerts {
        let kinds = [(config.alertOnBattery, "battery"), (config.alertOnRF, "rf"), (config.alertOnConnectionLost, "connectionLost"),
                     (config.alertOnServiceShortfall, "batteryWontLastTheService")]
        return AIFacts.OverviewAlerts(
            isOn: config.alertsEnabled, kinds: kinds.filter(\.0).map(\.1),
            lowBatteryPercent: config.lowBatteryWarningPercent, criticalBatteryPercent: config.criticalBatteryPercent,
            deviceIDs: config.deviceScope == .selectedDevices ? config.selectedDeviceIDs.sorted { $0.uuidString < $1.uuidString } : nil
        )
    }

    // MARK: Automations

    /// Steps a tile brings with it, whose ids come from the tab and the key.
    private static let tileStepKeys = [
        "moduleGroup.person", "moduleGroup.shure", "moduleGroup.sennheiser", "moduleGroup.pco", "moduleGroup.time",
        "moduleGroup.dbThreshold", "moduleGroup.transcription", "moduleGroup.youtube", "moduleGroup.resolume"
    ]

    mutating func addAutomations(shared: DashboardGraph?) {
        if let shared { add(shared, board: tabs.filter(GraphBoardTabs.isOnSharedBoard), tabID: nil) }
        for tab in tabs where tab.automationMode == .perTab && !isSynced(tab) {
            if let own = tab.graph { add(own, board: [tab], tabID: tab.id) }
        }
    }

    private mutating func add(_ graph: DashboardGraph, board: [DashboardTab], tabID: UUID?) {
        let links = graph.links.filter { $0.kind != .identity }.map { link in
            AIFacts.Link(
                id: link.id, from: Self.step(at: link.fromPortId, in: graph) ?? link.fromTileId,
                to: Self.step(at: link.toPortId, in: graph) ?? link.toTileId, isOn: link.isEnabled
            )
        }
        facts.links += links

        let linked = Set(links.flatMap { [$0.from, $0.to] }), hidden = Set(graph.hiddenNodeIds)
        var seen = Set<UUID>()
        func add(_ id: UUID, _ key: String, isAutomatic: Bool, tab: DashboardTab?) {
            guard !ModuleGraphNodeCatalog.retiredCanvasNodeKeys.contains(key), seen.insert(id).inserted else { return }
            var node = step(id, key: key, in: graph, board: board)
            (node.isAutomatic, node.isHidden, node.tabID) = (isAutomatic, hidden.contains(id), tab?.id ?? tabID)
            facts.nodes.append(node)
        }
        for instance in graph.moduleGroupNodeInstances { add(instance.id, instance.groupKey, isAutomatic: false, tab: nil) }
        for tab in board {
            let present = Set(tab.tiles.flatMap { $0.modules ?? [] }.compactMap { ModuleGraphNodeCatalog.nodeKey(for: $0.kind) })
            for key in Self.tileStepKeys {
                let id = ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tab.id, groupKey: key)
                // A linked one whose tile was removed is still part of the automation.
                if present.contains(key) || linked.contains(id) { add(id, key, isAutomatic: true, tab: tab) }
            }
        }
    }

    /// Which step a link's end belongs to. Must match the runtime's `resolveNodeId(fromPortId:graph:)`.
    private static func step(at port: String, in graph: DashboardGraph) -> UUID? {
        if let id = graph.nodeIdByPortId[port] { return id }
        let parts = port.split(separator: ":")
        let prefixes: Set<Substring> = ["node", "tile", "repeater", "condition", "toggle", "sequence", "smartlight", "currentTime"]
        guard parts.count >= 2, prefixes.contains(parts[0]) else { return nil }
        return UUID(uuidString: String(parts[1]))
    }

    private func step(_ id: UUID, key: String, in graph: DashboardGraph, board: [DashboardTab]) -> AIFacts.Node {
        let role = AIFactsBuilder.role(of: key), title = AIFactsBuilder.title(of: key)
        var node = AIFacts.Node(
            id: id, key: key, name: title, kind: title, role: role.rawValue, needsInput: GraphNodeOverview.needsInput(role),
            isHidden: false, isAutomatic: false
        )
        configure(&node, in: graph, board: board)
        // "Rack A" says more than "Console". The kind is still there.
        if key.hasPrefix("destination."), let id = node.deviceID, let name = lookup.deviceName(id) { node.name = label(name) }
        return node
    }

    private func configure(_ node: inout AIFacts.Node, in graph: DashboardGraph, board: [DashboardTab]) {
        let id = node.id.uuidString
        func set(_ name: String, _ value: String?) {
            if let value, !value.isEmpty { node.settings.append(.init(name: name, value: AIFacts.clean(value))) }
        }
        func cooldown(_ seconds: Double) { if seconds > 0 { set("cooldown", "\(Self.number(seconds)) s") } }

        switch node.key {
        // Triggers
        case "moduleGroup.shure", "moduleGroup.sennheiser":
            let isShure = node.key == "moduleGroup.shure"
            guard let config = isShure ? graph.shureTriggerConfigByNodeId[id] : graph.sennheiserTriggerConfigByNodeId[id] else { return }
            (node.deviceID, node.channel) = (config.deviceID, config.channelIndex)
            node.watch = .init(
                kind: config.triggerKind.rawValue,
                limit: [.batteryBelow, .rfBelow, .audioClip].contains(config.triggerKind) ? config.effectiveThreshold(isShure: isShure) : nil,
                anyChannel: config.watchesAnyChannel, watchesReceiver: config.triggerKind.watchesReceiver,
                cooldownSeconds: config.cooldownSeconds
            )
        case "moduleGroup.dbThreshold":
            let config = graph.dbThresholdConfigByNodeId[id] ?? .init()
            set("fires when", "\(config.metric.rawValue) is \(config.comparison.rawValue) \(Self.number(config.threshold)) dB")
            cooldown(config.cooldownSeconds)
        case "moduleGroup.transcription", "moduleGroup.wordTrigger":
            // Word Trigger tiles on the shared board all use one tab's phrases.
            let shared = graph.wordTriggerConfigTabId.map {
                ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: $0, groupKey: "moduleGroup.transcription").uuidString
            }
            let config = graph.wordTriggerConfigByNodeId[id]
                ?? (node.key == "moduleGroup.transcription" ? shared.flatMap { graph.wordTriggerConfigByNodeId[$0] } : nil)
            let rules = config?.rules ?? []
            set("phrases", "\(rules.count)")
            for rule in rules where policy.showsText { set("phrase", rule.phrase) }
        case "moduleGroup.time":
            guard let config = graph.timeTriggerConfigByNodeId[id] else { return }
            set("fires", config.mode == .interval ? "every \(Self.number(config.intervalSeconds)) s" : "at \(config.timeOfDay)")
            cooldown(config.cooldownSeconds)
        case DashboardGraph.valueTriggerGroupKey:
            guard let config = graph.valueTriggerConfigByNodeId[id] else { return }
            set("variable", config.valueName.map(shownName(ofVariable:)))
            set("rule", config.rule.displayName)
            if config.rule != .changes {
                set("compared with", Double(config.comparison.trimmingCharacters(in: .whitespaces)) != nil ? config.comparison : typed(config.comparison))
            }
            if config.holdSeconds > 0 { set("must hold for", "\(Self.number(config.holdSeconds)) s") }
            cooldown(config.cooldownSeconds)
        case DashboardGraph.timecodeTriggerGroupKey:
            guard let config = graph.timecodeTriggerConfigByNodeId[id] else { return }
            set("event", config.event.displayName)
            if config.event == .atTimecode { set("timecode", config.timecode) }
            cooldown(config.cooldownSeconds)
        case DashboardGraph.dawTransportTriggerGroupKey:
            guard let config = graph.dawTransportTriggerConfigByNodeId[id] else { return }
            set("event", config.event.displayName)
            cooldown(config.cooldownSeconds)
        case "moduleGroup.proPresenterTrigger":
            guard let config = graph.proPresenterTriggerConfigByNodeId[id] else { return }
            set("event", config.event.displayName)
            if !config.filter.isEmpty { set("only when it matches", typed(config.filter)) }
            cooldown(config.cooldownSeconds)
        case "moduleGroup.pcoItemChanged":
            guard let config = graph.pcoItemChangedConfigByNodeId[id] else { return }
            set("event", config.event.title)
            if !config.titleFilter.isEmpty { set("only when the title matches", typed(config.titleFilter)) }
            cooldown(config.cooldownSeconds)
        case "moduleGroup.appState":
            guard let config = graph.appStateTriggerConfigByNodeId[id] else { return }
            set("event", config.eventKind.displayName)
            cooldown(config.cooldownSeconds)
        case "moduleGroup.musicPlayer":
            guard let config = graph.musicTriggerConfigByNodeId[id] else { return }
            set("player", config.app.title)
            set("event", config.event.title)
            cooldown(config.cooldownSeconds)
        case "moduleGroup.keystrokeTrigger":
            guard let config = graph.keystrokeTriggerConfigByNodeId[id] else { return }
            let modifiers = [(config.requiresControl, "Control"), (config.requiresOption, "Option"), (config.requiresShift, "Shift"), (config.requiresCommand, "Command")]
            set("keys", (modifiers.filter(\.0).map(\.1) + [config.keyEquivalent]).joined(separator: "-"))
            cooldown(config.cooldownSeconds)
        case "moduleGroup.oscReceive":
            guard let config = graph.oscReceiveConfigByNodeId[id] else { return }
            set("OSC address", config.addressFilter ?? "any")
        case "moduleGroup.midiReceive":
            guard let config = graph.midiReceiveConfigByNodeId[id] else { return }
            set("MIDI message", config.messageType.rawValue)
            set("MIDI channel", config.channelFilter.map(String.init) ?? "any")
        case DashboardGraph.buttonTriggerGroupKey:
            nameButton(&node, board: board)

        // Sources
        case "moduleGroup.person":
            let people = graph.customPeopleByNodeId[id] ?? []
            set("people", "\(people.count)")
            if policy.showsPeople { for person in people { set("person", person.name) } }
        case "source.consoleImport":
            let config = graph.consoleLabelSourceConfigByNodeId[id]
            node.deviceID = config?.deviceId
            if config?.mode == .singleChannel { node.channel = config?.channelIndex }
        case "source.wirelessImport":
            let config = graph.wirelessLabelSourceConfigByNodeId[id]
            node.deviceID = config?.deviceId
            if config?.mode == .singleChannel { node.channel = config?.channelIndex }
        case "source.staticLabel":
            if let label = graph.staticLabelSourceConfigByNodeId[id]?.label, !label.isEmpty { set("label", typed(label)) }

        // Steps in between
        case "utility.delay":
            set("delay", graph.delayActionConfigByNodeId[id].map { "\($0.delayMs) ms" })
        case "utility.repeater":
            guard let config = graph.repeaterActionConfigByNodeId[id] else { return }
            set("outputs", "\(config.outputCount)")
            set("repeats", "\(config.repeatCount)")
            set("delay", "\(config.delayMs) ms")
        case "utility.counter":
            set("fires after", graph.counterNodeConfigByNodeId[id].map { "\($0.threshold)" })
        case "utility.sequence":
            set("steps", graph.sequenceNodeConfigByNodeId[id].map { "\($0.stepCount)" })
        case "utility.variable":
            if let name = graph.variableNodeConfigByNodeId[id]?.name, !name.isEmpty { node.name = label(name) }
        case "utility.condition":
            guard let config = graph.conditionNodeConfigByNodeId[id] else { return }
            set("checks", config.sourceKind.displayName)
            set("rule", config.operator.displayName)
            if [.equals, .notEquals, .contains].contains(config.operator), config.sourceKind != .payloadNumber, !config.comparisonText.isEmpty {
                set("compared with", typed(config.comparisonText))
            } else if [.equals, .notEquals, .greaterThan, .lessThan].contains(config.operator) {
                set("compared with", Self.number(config.comparisonNumber))
            }

        // Actions
        case "destination.console":
            node.deviceID = graph.consoleDeviceIdByNodeId[id] ?? devices.first { Self.oldStepID(for: $0.id) == node.id }?.id
        case "destination.vista":
            let config = graph.vistaNodeConfigByNodeId[id]
            node.deviceID = config?.selectedDeviceID ?? devices.first { Self.oldStepID(for: $0.id) == node.id }?.id
            set("command", config?.commandKind.displayName)
        case "action.httpRequest":
            guard let config = graph.httpRequestActionConfigByNodeId[id] else { return }
            set("method", config.method.rawValue)
            // The path, query, headers and body can all hold a sign-in, so they're never shown.
            if policy.showsAddresses { set("host", URLComponents(string: config.urlString)?.host) }
        case "action.oscSend":
            guard let config = graph.oscSendActionConfigByNodeId[id] else { return }
            set("OSC address", config.address)
            if policy.showsAddresses, !config.targetIP.isEmpty { set("target", "\(config.targetIP):\(config.targetPort)") }
            set("arguments", "\(config.arguments.count)")
            if policy.showsText { for argument in config.arguments { set("argument", Self.text(of: argument.value)) } }
        case "action.midiSend":
            guard let config = graph.midiSendActionConfigByNodeId[id] else { return }
            set("MIDI message", config.messageKind.rawValue)
            if config.messageKind != .sysex { set("MIDI channel", "\(config.channel)") }
        case "action.notify":
            guard let config = graph.notifyActionConfigByNodeId[id] else { return }
            set("title", config.title.isEmpty ? nil : typed(config.title))
            set("message", config.message.isEmpty ? nil : typed(config.message))
        case "action.lanNotify":
            guard let config = graph.lanNotifyActionConfigByNodeId[id] else { return }
            set("sent to", config.targetMode.rawValue)
            set("title", config.title.isEmpty ? nil : typed(config.title))
            set("message", config.message.isEmpty ? nil : typed(config.message))
        case "action.appControl":
            set("command", graph.appControlActionConfigByNodeId[id]?.actionKind.displayName)
        case "action.setVariable":
            guard let config = graph.setVariableActionConfigByNodeId[id] else { return }
            let target = config.targetVariableNodeId.flatMap { graph.variableNodeConfigByNodeId[$0.uuidString]?.name }
            set("variable", target.map(label))
            switch config.valueType {
            case .text: if !config.textValue.isEmpty { set("value", typed(config.textValue)) }
            case .number, .float: set("value", Self.number(config.numberValue))
            case .boolean: set("value", config.booleanValue ? "true" : "false")
            }
        case "action.shureSend":
            guard let config = graph.shureSendActionConfigByNodeId[id] else { return }
            (node.deviceID, node.channel) = (config.deviceId, config.channelIndex)
            set("command", config.commandKind.rawValue)
        case "action.sennheiserSend":
            guard let config = graph.sennheiserSendActionConfigByNodeId[id] else { return }
            (node.deviceID, node.channel) = (config.deviceId, config.channelIndex)
            set("command", config.commandKind.rawValue)
        case "action.klang":
            guard let config = graph.klangActionConfigByNodeId[id] else { return }
            node.deviceID = config.deviceId
            set("command", config.kind.title)
            if config.kind.needsMix { set("mix", "\(config.mix)") }
            if config.kind.needsInput { set("input", "\(config.input)") }
        case "action.musicPlayer":
            guard let config = graph.musicActionConfigByNodeId[id] else { return }
            set("player", config.app.title)
            set("command", config.kind.title)
        case "action.companion":
            guard let config = graph.companionActionConfigByNodeId[id] else { return }
            set("command", config.kind.title)
            if config.kind == .setVariable {
                set("variable", config.variableName)
                if !config.variableValue.isEmpty { set("value", typed(config.variableValue)) }
            } else {
                set("button", config.button.isEmpty ? "none" : config.button)
            }
        case "action.resolumeTrigger":
            guard let config = graph.resolumeTriggerActionConfigByNodeId[id] else { return }
            set("target", config.target.rawValue)
            set("layer", config.layerIndex.map(String.init))
            set("clip", config.clipIndex.map(String.init))
            set("column", config.columnIndex.map(String.init))
        case "action.smartLightControl":
            set("command", graph.smartLightActionConfigByNodeId[id]?.action.kind.displayName)
        case "action.sendAllConsoles":
            guard let config = graph.sendAllConsolesActionConfigByNodeId[id] else { return }
            set("sends names", config.includeAssignments ? "yes" : "no")
            set("sends snapshots", config.includeSnapshots ? "yes" : "no")
        default:
            break
        }
    }

    /// A button's step has the id of its module.
    private func nameButton(_ node: inout AIFacts.Node, board: [DashboardTab]) {
        for tab in board {
            for (index, tile) in tab.tiles.enumerated() {
                for module in tile.modules ?? [] {
                    guard case .button(let model) = module.kind, model.id == node.id || module.id == node.id else { continue }
                    let titles = model.buttons.map(\.title).filter { !$0.isEmpty }
                    node.name = titles.isEmpty ? name(of: tile, at: index) : label(titles.joined(separator: ", "))
                    node.settings.append(.init(name: "tile", value: name(of: tile, at: index)))
                    return
                }
            }
        }
    }

    /// Steps made before devices were saved with them took their id from the device's.
    private static func oldStepID(for device: UUID) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(device.uuidString.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private static func number(_ value: Double) -> String {
        value == value.rounded() && abs(value) < 1e15 ? String(Int(value)) : String(format: "%g", value)
    }

    private static func text(of value: DashboardGraph.OSCSendActionArgument.Value) -> String {
        switch value {
        case .int32(let number): return "\(number)"
        case .float32(let number): return "\(number)"
        case .string(let text): return text
        case .true: return "true"
        case .false: return "false"
        case .blobBase64, .null, .impulse, .timetag: return AIFacts.hidden
        }
    }

    // MARK: Devices

    mutating func addDevices(health: [ConnectionHealthEntry]) {
        var entries: [UUID: ConnectionHealthEntry] = [:], others: [ConnectionHealthEntry] = []
        let known = Set(devices.map(\.id))
        for entry in health {
            if let id = entry.id.split(separator: ".", maxSplits: 1).last.flatMap({ UUID(uuidString: String($0)) }), known.contains(id) {
                entries[id] = entry
            } else {
                others.append(entry)
            }
        }
        facts.devices = devices.map { device in
            let entry = entries[device.id]
            return AIFacts.Device(
                id: device.id.uuidString, deviceID: device.id, name: label(device.name), kind: device.kind.rawValue,
                kindTitle: device.kind.displayName,
                model: device.consoleModelIdentifier ?? device.shureModelIdentifier ?? device.sennheiserModelIdentifier,
                isEnabled: device.isEnabled, health: device.isEnabled ? Self.health(entry?.state) : .switchedOff,
                since: entry?.since, reason: reason(entry?.detail),
                host: policy.showsAddresses ? device.host : nil, port: policy.showsAddresses ? Int(device.port) : nil
            )
        }
        facts.devices += others.map { entry in
            AIFacts.Device(
                // An unsaved connection's id can be its address.
                id: policy.showsAddresses ? entry.id : AutomationHistoryScrubber.scrub(entry.id) ?? entry.kind,
                deviceID: nil, name: label(entry.name), kind: entry.kind, kindTitle: entry.kind, model: nil, isEnabled: true,
                health: Self.health(entry.state), since: entry.since, reason: reason(entry.detail), host: nil, port: nil
            )
        }
    }

    private static func health(_ state: ConnectionHealthState?) -> AIFacts.Device.Health {
        switch state {
        case .online: return .online
        case .connecting: return .connecting
        case .stale: return .notHeardFrom
        case .offline: return .offline
        case nil: return .notBeingRead
        }
    }

    private func reason(_ detail: String?) -> String? {
        detail.flatMap { AutomationHistoryScrubber.scrub($0) }.map(AIFacts.clean)
    }

    // MARK: Variables

    private enum Privacy {
        case shown
        /// Only numbers, true/false, times and dates are shown.
        case textHidden
        /// Counted, never listed, unless the named switches are on.
        case people(String), peopleAndText(String)
    }

    private static let shownFamilies: Set<Substring> = ["clock", "timecode"]
    private static let textHiddenFamilies: Set<Substring> = [
        "console", "integration", "propresenter", "daw", "klang", "music", "companion"
    ]
    private static let privateFamilies: Set<Substring> = ["roster", "planningcenter", "transcription", "rundown", "assignment"]
    private static let personPrefixes = ["person", "linked", "computer"]
    private static let privateNamePrefixes = ["roster_": "roster", "planning_center_": "planningcenter", "transcription_": "transcription"]

    private static func privacy(of value: SharedValue) -> Privacy {
        for prefix in personPrefixes where value.name.hasPrefix(prefix + "_") {
            return prefix == "computer" ? .people(prefix) : .peopleAndText(prefix)
        }
        for (prefix, family) in privateNamePrefixes where value.name.hasPrefix(prefix) { return .peopleAndText(family) }
        guard case .system(let key) = value.binding else { return .textHidden }
        let family = key.prefix { $0 != ":" }
        if shownFamilies.contains(family) { return .shown }
        if textHiddenFamilies.contains(family) { return .textHidden }
        if family == "computer" { return .people("computer") }
        return .peopleAndText(privateFamilies.contains(family) ? String(family) : "other")
    }

    mutating func addVariables() {
        facts.variables.reserveCapacity(values.count)
        for value in values {
            let shown: AIFacts.Variable?
            switch Self.privacy(of: value) {
            case .shown:
                shown = variable(value, showsText: true)
            case .textHidden:
                shown = variable(value, showsText: policy.showsText)
            case .people(let family):
                shown = policy.showsPeople ? variable(value, showsText: policy.showsText) : nil
                if shown == nil { facts.hiddenVariables[family, default: 0] += 1 }
            case .peopleAndText(let family):
                shown = policy.showsPeople && policy.showsText ? variable(value, showsText: true) : nil
                if shown == nil { facts.hiddenVariables[family, default: 0] += 1 }
            }
            if let shown { facts.variables.append(shown) }
        }
    }

    private func variable(_ value: SharedValue, showsText: Bool) -> AIFacts.Variable {
        let name = shownName(of: value)
        let type: String?, text: String?
        switch value.payload {
        case .number(let number): (type, text) = ("number", Self.number(number))
        case .boolean(let flag): (type, text) = ("boolean", flag ? "true" : "false")
        case .text, .payload: (type, text) = ("text", showsText ? AIFacts.clean(value.displayValue) : AIFacts.hidden)
        case nil: (type, text) = (nil, nil)
        }
        return AIFacts.Variable(name: name, isNameReplaced: name != value.name, type: type, value: text,
                                status: value.status.rawValue, updated: value.lastUpdatedAt)
    }

    /// Relay names a wireless variable after the receiver's channel, which is usually whoever
    /// wears the mic. The channel's number says which one it is without saying who.
    private func shownName(of value: SharedValue) -> String {
        guard value.isSuggested, !policy.showsPeople else { return label(value.name) }
        let device: UUID, channel: Int, field: WirelessSharedValueField
        switch value.binding {
        case .shure(let id, let number, let reading), .sennheiser(let id, let number, let reading):
            (device, channel, field) = (id, number, reading)
        default:
            return label(value.name)
        }
        return normalizeSharedValueName("\(label(lookup.deviceName(device) ?? "removed"))_ch_\(channel)_\(field.variableName)")
    }

    /// For a variable a step mentions by name. One that's kept private, or isn't there, isn't named.
    private func shownName(ofVariable name: String) -> String {
        guard let value = values.first(where: { $0.name == normalizeSharedValueName(name) }) else { return AIFacts.hidden }
        switch Self.privacy(of: value) {
        case .shown, .textHidden: return shownName(of: value)
        case .people: return policy.showsPeople ? value.name : AIFacts.hidden
        case .peopleAndText: return policy.showsPeople && policy.showsText ? value.name : AIFacts.hidden
        }
    }
}
