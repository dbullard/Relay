//
//  GraphTypes.swift
//  Relay Dashboard
//
//  A tile-backed patch/automation graph.
//  Nodes are existing Dashboard tiles; the graph stores only layout + links.
//

import CryptoKit
import Foundation
import SwiftUI

// MARK: - Codable geometry helpers

struct CGPointCodable: Codable, Equatable {
    var x: Double
    var y: Double

    init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    init(_ point: CGPoint) {
        self.x = Double(point.x)
        self.y = Double(point.y)
    }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }
}

struct GraphTriggerPayload: Codable, Equatable {
    var sourceNodeId: UUID
    var eventKind: String?
    var text: String?
    var number: Double?
    var boolean: Bool?
    var address: String?
    var localPort: Int?
    var dataJSON: String?

    init(
        sourceNodeId: UUID,
        eventKind: String? = nil,
        text: String? = nil,
        number: Double? = nil,
        boolean: Bool? = nil,
        address: String? = nil,
        localPort: Int? = nil,
        dataJSON: String? = nil
    ) {
        self.sourceNodeId = sourceNodeId
        self.eventKind = eventKind
        self.text = text
        self.number = number
        self.boolean = boolean
        self.address = address
        self.localPort = localPort
        self.dataJSON = dataJSON
    }
}

enum GraphVariableValueType: String, Codable, CaseIterable {
    case text
    case number
    case float
    case boolean

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let rawValue = try container.decode(String.self)
        self = GraphVariableValueType(rawValue: rawValue) ?? .text
    }

    var displayName: String {
        switch self {
        case .text: return "Text"
        case .number: return "Integer"
        case .float: return "Float"
        case .boolean: return "Boolean"
        }
    }
}

func normalizeGraphVariableName(_ raw: String) -> String {
    raw.trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
}

var isGraphVariablesFeatureEnabled: Bool {
    true
}

var isGraphConditionalsFeatureEnabled: Bool {
    true
}

var isProPresenterTriggerFeatureEnabled: Bool {
    RelayBuildConfig.isPreviewEnabled
}

var isVistaIntegrationEnabled: Bool {
    RelayBuildConfig.isVistaIntegrationEnabled
}

enum GraphNodeCategory: String, CaseIterable {
    case sources
    case triggers
    case actions
    case destinations
    case utility
    case unknown

    init(categoryLabel: String) {
        switch categoryLabel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "sources":
            self = .sources
        case "triggers":
            self = .triggers
        case "actions":
            self = .actions
        case "destinations":
            self = .destinations
        case "utility":
            self = .utility
        default:
            self = .unknown
        }
    }

    init(nodeKey: String) {
        switch nodeKey {
        case "utility.variable", "utility.repeater", "utility.delay", "utility.condition",
             "utility.toggle", "utility.counter", "utility.sequence", "utility.latch",
             "utility.merge":
            self = .utility
        case "destination.console",
             "destination.vista",
             "action.proPresenterTrigger",
             "action.resolumeTrigger",
             "action.shureSend",
             "action.sennheiserSend",
             "action.klang",
             "action.musicPlayer",
             "action.companion":
            self = .destinations
        case "moduleGroup.time",
             "moduleGroup.shure",
             "moduleGroup.sennheiser",
             "moduleGroup.oscReceive",
             "moduleGroup.midiReceive",
             "moduleGroup.keystrokeTrigger",
             "moduleGroup.wordTrigger",
             "moduleGroup.transcription",
             "moduleGroup.dbThreshold",
             "moduleGroup.manualTrigger",
             "moduleGroup.button",
             "moduleGroup.proPresenterTrigger",
             "moduleGroup.appState",
             "moduleGroup.pcoItemChanged",
             "moduleGroup.musicPlayer",
             DashboardGraph.timecodeTriggerGroupKey,
             DashboardGraph.valueTriggerGroupKey,
             DashboardGraph.dawTransportTriggerGroupKey:
            self = .triggers
        default:
            if nodeKey.hasPrefix("action.") {
                self = .actions
            } else if nodeKey.hasPrefix("source.") || nodeKey.hasPrefix("moduleGroup.") {
                self = .sources
            } else {
                self = .unknown
            }
        }
    }

    var accentColor: Color {
        switch self {
        case .sources:
            return .gray
        case .triggers:
            return .orange
        case .actions:
            return .green
        case .destinations:
            return .blue
        case .utility:
            return .purple
        case .unknown:
            return .white
        }
    }

    var menuColor: Color {
        accentColor.opacity(self == .unknown ? 0.4 : 0.9)
    }

    var badgeColor: Color {
        accentColor.opacity(self == .unknown ? 0.16 : 0.22)
    }

    var tintColor: Color {
        accentColor.opacity(self == .unknown ? 0.06 : 0.10)
    }

    var borderColor: Color {
        accentColor.opacity(self == .unknown ? 0.18 : 0.30)
    }
}

// MARK: - Module-backed nodes

/// Which canvas modules get a node in the Automation view.
///
/// All modules of one kind on a tab share one canvas-backed node. That node is only worth
/// showing when the graph can do something with it: the runtime fires it as a trigger,
/// reads a value from it, or a destination acts on its members. Modules that only display
/// something (Text, Image, Separator, …) get no node.
enum ModuleGraphNodeCatalog {

    /// Keys the runtime acts on: triggers, People/PCO sources for consoles, dB and
    /// transcription triggers.
    static let automatedNodeKeys: Set<String> = [
        "moduleGroup.person",
        "moduleGroup.shure",
        "moduleGroup.sennheiser",
        "moduleGroup.pco",
        "moduleGroup.time",
        "moduleGroup.dbThreshold",
        "moduleGroup.transcription"
    ]

    /// Keys that have no automation yet but are kept as a place for planned work
    /// (stream-health triggers, Resolume clip triggers and actions). Don't add to this
    /// list without a plan to give the node outputs or settings.
    static let keptForPlannedAutomationNodeKeys: Set<String> = [
        "moduleGroup.youtube",
        "moduleGroup.resolume"
    ]

    /// Keys that display-only modules used to produce. Those nodes had no ports, settings
    /// or runtime path, and links from them carried nothing. Saved graphs may still hold
    /// their layout, hidden flag or links: `DashboardGraph.removeRetiredCanvasNodes(tabIds:)`
    /// drops that state when a dashboard loads.
    static let retiredCanvasNodeKeys: Set<String> = [
        "moduleGroup.text",
        "moduleGroup.image",
        "moduleGroup.document",
        "moduleGroup.ndi",
        "moduleGroup.webpage",
        "moduleGroup.separator",
        "moduleGroup.roster",
        "moduleGroup.rosterPicker"
    ]

    /// The node key modules of this kind are grouped under, or nil when they get no
    /// canvas-backed node.
    static func nodeKey(for kind: DashboardModuleKind) -> String? {
        switch kind {
        case .person: return "moduleGroup.person"
        case .shureWireless, .shureOverview: return "moduleGroup.shure"
        case .sennheiserWireless: return "moduleGroup.sennheiser"
        case .pcoRundown, .pcoTeamAssignments: return "moduleGroup.pco"
        // LIVE events are on the Planning Center trigger (`moduleGroup.pcoItemChanged`).
        case .pcoLive: return nil
        case .time, .timecode: return "moduleGroup.time"
        case .dbReader: return "moduleGroup.dbThreshold"
        case .liveTranscription: return "moduleGroup.transcription"
        case .youtubeStreamMonitor: return "moduleGroup.youtube"
        case .resolume: return "moduleGroup.resolume"
        // Display only: nothing to automate.
        case .text, .image, .document, .ndi, .webpage, .separator,
             .rosterTeamAssignments, .rosterPicker:
            return nil
        // No automation surface yet.
        case .dawTransport, .proPresenter, .rta, .spectrograph, .consoleMeters, .klangCue, .musicPlayer:
            return nil
        // Unreadable here: kept for saving, nothing to automate.
        case .unsupported:
            return nil
        // Each Button module gets its own trigger node (`reconcileButtonTriggerNodes`).
        case .button:
            return nil
        }
    }

    /// The id of a tab's canvas-backed node for `groupKey`. Must match
    /// `GraphDashboardView.groupNodeId(for:)` and the runtime's copy.
    static func canvasGroupNodeId(tabId: UUID, groupKey: String) -> UUID {
        let digest = SHA256.hash(data: Data((tabId.uuidString + "|" + groupKey).utf8))
        let bytes = Array(digest.prefix(16))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

extension DashboardGraph {
    /// This graph for a duplicated tab: every node gets a new id, and every link, layout,
    /// hidden flag and per-node setting moves with it.
    ///
    /// - `tileIdMap`: original tile id → copied tile id.
    /// - `moduleIdMap`: original → copied ids from inside the copied modules (module ids, and a
    ///   Button module's model and button ids, which name its trigger node and output ports).
    ///
    /// Graph-only nodes get fresh ids, except Button trigger nodes, whose id is their Button
    /// module's. Canvas-backed nodes take the ids the new tab derives for them.
    func duplicatedForTab(
        oldTabId: UUID,
        newTabId: UUID,
        tileIdMap: [UUID: UUID],
        moduleIdMap: [UUID: UUID]
    ) -> DashboardGraph {
        var idMap = tileIdMap.merging(moduleIdMap) { tileId, _ in tileId }
        idMap[id] = UUID()
        for instance in moduleGroupNodeInstances where idMap[instance.id] == nil {
            idMap[instance.id] = UUID()
        }
        let canvasKeys = ModuleGraphNodeCatalog.automatedNodeKeys
            .union(ModuleGraphNodeCatalog.keptForPlannedAutomationNodeKeys)
        for key in canvasKeys {
            idMap[ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: oldTabId, groupKey: key)] =
                ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: newTabId, groupKey: key)
        }
        return replacingIds(idMap)
    }

    /// Replaces each id in `idMap` wherever the saved graph holds it: dictionary keys, link
    /// ends, port ids (`node:<id>`, `condition:<id>:true`, …), layouts and ids stored inside
    /// node settings. Working on the saved form means a new `…ByNodeId` property is covered
    /// without being listed here; `NodeFlowFixesTests` checks every stored property is saved.
    func replacingIds(_ idMap: [UUID: UUID]) -> DashboardGraph {
        guard !idMap.isEmpty,
              let data = try? JSONEncoder().encode(self),
              let text = String(data: data, encoding: .utf8) else { return self }
        let replacements = Dictionary(
            idMap.map { ($0.key.uuidString, $0.value.uuidString) },
            uniquingKeysWith: { first, _ in first }
        )
        let source = text as NSString
        var output = ""
        var copiedUpTo = 0
        for match in Self.uuidPattern.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let replacement = replacements[source.substring(with: match.range).uppercased()] else { continue }
            output += source.substring(with: NSRange(location: copiedUpTo, length: match.range.location - copiedUpTo))
            output += replacement
            copiedUpTo = match.range.location + match.range.length
        }
        output += source.substring(from: copiedUpTo)
        do {
            return try JSONDecoder().decode(DashboardGraph.self, from: Data(output.utf8))
        } catch {
            assertionFailure("Remapped graph failed to decode: \(error)")
            return self
        }
    }

    private static let uuidPattern = try! NSRegularExpression(
        pattern: "[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"
    )
}

extension DashboardGraph {
    /// Drops what a saved graph still holds for retired canvas-backed nodes (see
    /// `ModuleGraphNodeCatalog.retiredCanvasNodeKeys`): layouts, hidden flags, links that
    /// start or end at them, and any stray graph-only instance with a retired key. Links
    /// between other nodes are kept.
    ///
    /// Canvas-backed node ids depend on the tab, so pass every tab id the graph may have
    /// been edited under (one for a per-tab graph, all of them for the universal graph).
    /// Returns true if anything was removed.
    @discardableResult
    mutating func removeRetiredCanvasNodes(tabIds: [UUID]) -> Bool {
        let retiredKeys = ModuleGraphNodeCatalog.retiredCanvasNodeKeys
        var retiredIds = Set<UUID>()
        for tabId in tabIds {
            for key in retiredKeys {
                retiredIds.insert(ModuleGraphNodeCatalog.canvasGroupNodeId(tabId: tabId, groupKey: key))
            }
        }
        for instance in moduleGroupNodeInstances where retiredKeys.contains(instance.groupKey) {
            retiredIds.insert(instance.id)
        }

        func refersToRetired(_ portId: String, _ tileId: UUID) -> Bool {
            if retiredIds.contains(tileId) { return true }
            if portId.hasPrefix("node:"), let id = UUID(uuidString: String(portId.dropFirst(5))),
               retiredIds.contains(id) { return true }
            if let id = nodeIdByPortId[portId], retiredIds.contains(id) { return true }
            return false
        }

        var changed = false
        let linkCount = links.count
        links.removeAll { refersToRetired($0.fromPortId, $0.fromTileId) || refersToRetired($0.toPortId, $0.toTileId) }
        if links.count != linkCount { changed = true }

        let instanceCount = moduleGroupNodeInstances.count
        moduleGroupNodeInstances.removeAll { retiredIds.contains($0.id) }
        if moduleGroupNodeInstances.count != instanceCount { changed = true }

        for id in retiredIds where tileLayouts.removeValue(forKey: id) != nil { changed = true }

        let hiddenCount = hiddenNodeIds.count
        hiddenNodeIds.removeAll { retiredIds.contains($0) }
        if hiddenNodeIds.count != hiddenCount { changed = true }

        let portCount = nodeIdByPortId.count
        nodeIdByPortId = nodeIdByPortId.filter { !retiredIds.contains($0.value) }
        if nodeIdByPortId.count != portCount { changed = true }

        let enabledCount = enabledModuleGroupKeys.count
        enabledModuleGroupKeys.removeAll { retiredKeys.contains($0) }
        if enabledModuleGroupKeys.count != enabledCount { changed = true }

        return changed
    }
}

struct AppControlRefreshDeviceOptions: Codable, Equatable {
    enum TargetScope: String, Codable, CaseIterable {
        case allDevices
        case selectedDevices

        var displayName: String {
            switch self {
            case .allDevices: return "All Devices"
            case .selectedDevices: return "Selected Devices"
            }
        }
    }

    var targetScope: TargetScope
    var selectedDeviceIDs: [UUID]

    init(
        targetScope: TargetScope = .allDevices,
        selectedDeviceIDs: [UUID] = []
    ) {
        self.targetScope = targetScope
        self.selectedDeviceIDs = selectedDeviceIDs
    }

    enum CodingKeys: String, CodingKey {
        case targetScope
        case selectedDeviceIDs
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        targetScope = try container.decodeIfPresent(TargetScope.self, forKey: .targetScope) ?? .allDevices
        selectedDeviceIDs = try container.decodeIfPresent([UUID].self, forKey: .selectedDeviceIDs) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(targetScope, forKey: .targetScope)
        try container.encode(selectedDeviceIDs, forKey: .selectedDeviceIDs)
    }
}

// MARK: - Graph model

/// Layout state for a tile when rendered in Graph view.
/// Stored separately from the normal dashboard canvas/grid layout.
struct TileGraphLayout: Codable, Equatable {
    /// Node position in Graph-space.
    var position: CGPointCodable
    var pinned: Bool
    /// Primary collapse state (module group nodes: item list; console nodes: assignments section).
    var collapsed: Bool
    /// Secondary collapse state (console nodes: snapshots/cues section).
    var collapsedSnapshots: Bool

    init(position: CGPoint = .zero, pinned: Bool = false, collapsed: Bool = false, collapsedSnapshots: Bool = false) {
        self.position = CGPointCodable(position)
        self.pinned = pinned
        self.collapsed = collapsed
        self.collapsedSnapshots = collapsedSnapshots
    }

    // Custom decoder for backward compatibility: collapsedSnapshots was added after initial release.
    // Files saved before this field existed will decode with the default value of false.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        position = try c.decode(CGPointCodable.self, forKey: .position)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        collapsed = try c.decodeIfPresent(Bool.self, forKey: .collapsed) ?? false
        collapsedSnapshots = try c.decodeIfPresent(Bool.self, forKey: .collapsedSnapshots) ?? false
    }
}

/// The graph for a tab/dashboard.
/// Nodes are the tab's tiles; this holds only their graph layout + links.
struct DashboardGraph: Identifiable, Codable, Equatable {
    var id: UUID = UUID()

    /// A graph-only node instance created from the Add Node menu.
    /// Canvas-backed nodes (derived from tiles) are not stored here.
    struct ModuleGroupNodeInstance: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        /// Group key such as "moduleGroup.person" or "moduleGroup.pco".
        var groupKey: String

        init(id: UUID = UUID(), groupKey: String) {
            self.id = id
            self.groupKey = groupKey
        }
    }

    /// Custom people rows added to a manual People node.
    struct CustomPeopleEntry: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var position: String
        var name: String
        /// Optional team label (used later for filtering/grouping).
        var teamName: String? = nil

        init(id: UUID = UUID(), position: String, name: String, teamName: String? = nil) {
            self.id = id
            self.position = position
            self.name = name
            self.teamName = teamName
        }
    }

    // MARK: - Action node configs (graph-only nodes)

    struct SendAllConsolesActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var includeAssignments: Bool
        var includeSnapshots: Bool
        var staggerMs: Int

        init(id: UUID = UUID(), includeAssignments: Bool = true, includeSnapshots: Bool = true, staggerMs: Int = 0) {
            self.id = id
            self.includeAssignments = includeAssignments
            self.includeSnapshots = includeSnapshots
            self.staggerMs = staggerMs
        }
    }

    /// A typed OSC argument persisted by an OSC Send action node.
    struct OSCSendActionArgument: Identifiable, Codable, Equatable {
        enum Value: Codable, Equatable {
            case int32(Int32)
            case float32(Float)
            case string(String)
            case blobBase64(String)
            case `true`
            case `false`
            case null
            case impulse
            case timetag(UInt64)

            private enum CodingKeys: String, CodingKey { case type, int32, float32, string, blobBase64, timetag }
            private enum Kind: String, Codable { case int32, float32, string, blobBase64, `true`, `false`, null, impulse, timetag }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                switch try container.decode(Kind.self, forKey: .type) {
                case .int32: self = .int32(try container.decode(Int32.self, forKey: .int32))
                case .float32: self = .float32(try container.decode(Float.self, forKey: .float32))
                case .string: self = .string(try container.decode(String.self, forKey: .string))
                case .blobBase64: self = .blobBase64(try container.decode(String.self, forKey: .blobBase64))
                case .true: self = .true
                case .false: self = .false
                case .null: self = .null
                case .impulse: self = .impulse
                case .timetag: self = .timetag(try container.decode(UInt64.self, forKey: .timetag))
                }
            }

            func encode(to encoder: Encoder) throws {
                var container = encoder.container(keyedBy: CodingKeys.self)
                switch self {
                case .int32(let value):
                    try container.encode(Kind.int32, forKey: .type)
                    try container.encode(value, forKey: .int32)
                case .float32(let value):
                    try container.encode(Kind.float32, forKey: .type)
                    try container.encode(value, forKey: .float32)
                case .string(let value):
                    try container.encode(Kind.string, forKey: .type)
                    try container.encode(value, forKey: .string)
                case .blobBase64(let value):
                    try container.encode(Kind.blobBase64, forKey: .type)
                    try container.encode(value, forKey: .blobBase64)
                case .true: try container.encode(Kind.true, forKey: .type)
                case .false: try container.encode(Kind.false, forKey: .type)
                case .null: try container.encode(Kind.null, forKey: .type)
                case .impulse: try container.encode(Kind.impulse, forKey: .type)
                case .timetag(let value):
                    try container.encode(Kind.timetag, forKey: .type)
                    try container.encode(value, forKey: .timetag)
                }
            }
        }

        var id: UUID
        var value: Value

        init(id: UUID = UUID(), value: Value = .string("")) {
            self.id = id
            self.value = value
        }

        func resolvedValue() -> OSCValue? {
            switch value {
            case .int32(let value): return .int32(value)
            case .float32(let value): return .float32(value)
            case .string(let value): return .string(value)
            case .blobBase64(let value): return Data(base64Encoded: value).map(OSCValue.blob)
            case .true: return .bool(true)
            case .false: return .bool(false)
            case .null: return .null
            case .impulse: return .impulse
            case .timetag(let value): return .timetag(value)
            }
        }
    }

    /// Lightweight config for the OSC Send action node (separate from the richer OSCSendConfig templates).
    struct OSCSendActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var targetIP: String
        var targetPort: UInt16
        var address: String
        var arguments: [OSCSendActionArgument]

        private enum CodingKeys: String, CodingKey { case id, targetIP, targetPort, address, arguments }

        init(id: UUID = UUID(), targetIP: String = "127.0.0.1", targetPort: UInt16 = 9000, address: String = "/", arguments: [OSCSendActionArgument] = []) {
            self.id = id
            self.targetIP = targetIP
            self.targetPort = targetPort
            self.address = address
            self.arguments = arguments
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            targetIP = try container.decode(String.self, forKey: .targetIP)
            targetPort = try container.decode(UInt16.self, forKey: .targetPort)
            address = try container.decode(String.self, forKey: .address)
            arguments = try container.decodeIfPresent([OSCSendActionArgument].self, forKey: .arguments) ?? []
        }
    }

    struct NotifyActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var title: String
        var message: String
        var durationSeconds: Double

        init(id: UUID = UUID(), title: String = "Automation", message: String = "", durationSeconds: Double = 3.0) {
            self.id = id
            self.title = title
            self.message = message
            self.durationSeconds = durationSeconds
        }
    }

    struct LANNotifyActionConfig: Identifiable, Codable, Equatable {
        enum TargetMode: String, Codable, CaseIterable {
            case allPeers
            case specificPeer
            case allHTTPViewers
            case allPeersAndHTTPViewers

            var displayName: String {
                switch self {
                case .allPeers: return "All Peers"
                case .specificPeer: return "Specific Peer"
                case .allHTTPViewers: return "All HTTP Viewers"
                case .allPeersAndHTTPViewers: return "Peers + HTTP Viewers"
                }
            }
        }

        var id: UUID = UUID()
        var title: String
        var message: String
        var durationSeconds: Double
        var targetMode: TargetMode
        var peerDeviceId: String

        init(
            id: UUID = UUID(),
            title: String = "Automation",
            message: String = "",
            durationSeconds: Double = 3.0,
            targetMode: TargetMode = .allPeers,
            peerDeviceId: String = ""
        ) {
            self.id = id
            self.title = title
            self.message = message
            self.durationSeconds = durationSeconds
            self.targetMode = targetMode
            self.peerDeviceId = peerDeviceId
        }
    }

    struct AppControlActionConfig: Identifiable, Codable, Equatable {
        enum ActionKind: String, Codable, CaseIterable {
            case selectFirstTab
            case selectPreviousTab
            case selectNextTab
            case selectLastTab
            case refreshPCO
            case resyncDeviceNames
            case clearSplMeters
            case clearLiveTranscript
            case switchToCanvasView
            case switchToAutomationView
            case enterLiveMode
            case exitLiveMode
            case toggleLiveMode
            case holdAutomations
            case resumeAutomations
            case toggleHoldAutomations
            case saveDashboard
            case saveDashboardAs
            case startSplLogging
            case stopSplLogging
            case toggleSplLogging

            /// Hold Automations and its opposites, which work while automations are held.
            var holdsOrResumes: Bool {
                self == .holdAutomations || self == .resumeAutomations || self == .toggleHoldAutomations
            }

            var displayName: String {
                switch self {
                case .selectFirstTab: return "Select first tab"
                case .selectPreviousTab: return "Select previous tab"
                case .selectNextTab: return "Select next tab"
                case .selectLastTab: return "Select last tab"
                case .refreshPCO: return "Refresh Planning Center"
                case .resyncDeviceNames: return "Resync console and wireless names"
                case .clearSplMeters: return "Clear SPL meters"
                case .clearLiveTranscript: return "Clear live transcript"
                case .switchToCanvasView: return "Switch to Canvas View"
                case .switchToAutomationView: return "Switch to Automation View"
                case .enterLiveMode: return "Enter Live Mode"
                case .exitLiveMode: return "Exit Live Mode"
                case .toggleLiveMode: return "Toggle Live Mode"
                case .holdAutomations: return "Hold automations"
                case .resumeAutomations: return "Resume automations"
                case .toggleHoldAutomations: return "Toggle Hold Automations"
                case .saveDashboard: return "Save dashboard"
                case .saveDashboardAs: return "Save dashboard as"
                case .startSplLogging:  return "Start SPL logging"
                case .stopSplLogging:   return "Stop SPL logging"
                case .toggleSplLogging: return "Toggle SPL logging"
                }
            }
        }

        var id: UUID = UUID()
        var actionKind: ActionKind
        var refreshDeviceOptions: AppControlRefreshDeviceOptions

        init(
            id: UUID = UUID(),
            actionKind: ActionKind = .selectNextTab,
            refreshDeviceOptions: AppControlRefreshDeviceOptions = AppControlRefreshDeviceOptions()
        ) {
            self.id = id
            self.actionKind = actionKind
            self.refreshDeviceOptions = refreshDeviceOptions
        }

        enum CodingKeys: String, CodingKey {
            case id
            case actionKind
            case refreshDeviceOptions
            case holdCommand
        }

        /// Refreshes the names of no devices, so it does nothing but show a notice.
        private static let standInKind = ActionKind.resyncDeviceNames
        private static let standInOptions = AppControlRefreshDeviceOptions(targetScope: .selectedDevices)

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            if let hold = try? container.decodeIfPresent(ActionKind.self, forKey: .holdCommand), hold.holdsOrResumes {
                actionKind = hold
                refreshDeviceOptions = AppControlRefreshDeviceOptions()
                return
            }
            if let name = try container.decodeIfPresent(String.self, forKey: .actionKind), ActionKind(rawValue: name) == nil {
                // A command a newer Relay added: do nothing, rather than fail to open the dashboard.
                actionKind = Self.standInKind
                refreshDeviceOptions = Self.standInOptions
                return
            }
            actionKind = try container.decodeIfPresent(ActionKind.self, forKey: .actionKind) ?? .selectNextTab
            refreshDeviceOptions = try container.decodeIfPresent(AppControlRefreshDeviceOptions.self, forKey: .refreshDeviceOptions)
                ?? AppControlRefreshDeviceOptions()
        }

        /// 2.3.3 and earlier can't open a dashboard with a command they don't know, so a Hold
        /// command is written as the stand-in, with the real one in `holdCommand`.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            if actionKind.holdsOrResumes {
                try container.encode(Self.standInKind, forKey: .actionKind)
                try container.encode(Self.standInOptions, forKey: .refreshDeviceOptions)
                try container.encode(actionKind, forKey: .holdCommand)
                return
            }
            try container.encode(actionKind, forKey: .actionKind)
            try container.encode(refreshDeviceOptions, forKey: .refreshDeviceOptions)
        }
    }

    struct MIDISendActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var destinationUniqueID: Int32?
        var messageKind: MIDIMessageKind
        var channel: Int
        var note: Int
        var velocity: Int
        var program: Int
        var control: Int
        var value: Int
        var sysexHex: String

        init(
            id: UUID = UUID(),
            destinationUniqueID: Int32? = nil,
            messageKind: MIDIMessageKind = .noteOn,
            channel: Int = 1,
            note: Int = 60,
            velocity: Int = 100,
            program: Int = 0,
            control: Int = 1,
            value: Int = 0,
            sysexHex: String = ""
        ) {
            self.id = id
            self.destinationUniqueID = destinationUniqueID
            self.messageKind = messageKind
            self.channel = channel
            self.note = note
            self.velocity = velocity
            self.program = program
            self.control = control
            self.value = value
            self.sysexHex = sysexHex
        }
    }

    struct ProPresenterTriggerActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var profileId: UUID?
        /// The API route, e.g. "/v1/trigger/next" (see `ProPresenterControlCommand`).
        var triggerPath: String
        /// nil is GET. Set for messages (POST) and the stage message (PUT, DELETE).
        var method: String?
        /// The stage message text.
        var bodyText: String?
        /// The chosen macro's, look's, timer's, message's or clear group's name, shown while
        /// ProPresenter can't be reached.
        var targetName: String?

        init(id: UUID = UUID(), profileId: UUID? = nil, triggerPath: String = "/v1/trigger/next") {
            self.id = id
            self.profileId = profileId
            self.triggerPath = triggerPath
        }
    }

    /// Fires one Resolume clip or column. The name is saved with the position so the node can
    /// still find the clip after it moves in the deck.
    struct ResolumeTriggerActionConfig: Identifiable, Codable, Equatable {
        enum Target: String, Codable, CaseIterable {
            case clip
            case column
        }

        var id: UUID = UUID()
        var profileId: UUID?
        var target: Target = .clip
        /// 1-based, as Resolume numbers them.
        var layerIndex: Int?
        var clipIndex: Int?
        var columnIndex: Int?
        /// The clip's or column's name when it was chosen.
        var targetName: String = ""
        var layerName: String = ""

        init(
            id: UUID = UUID(),
            profileId: UUID? = nil,
            target: Target = .clip,
            layerIndex: Int? = nil,
            clipIndex: Int? = nil,
            columnIndex: Int? = nil,
            targetName: String = "",
            layerName: String = ""
        ) {
            self.id = id
            self.profileId = profileId
            self.target = target
            self.layerIndex = layerIndex
            self.clipIndex = clipIndex
            self.columnIndex = columnIndex
            self.targetName = targetName
            self.layerName = layerName
        }

        enum CodingKeys: String, CodingKey {
            case id, profileId, target, layerIndex, clipIndex, columnIndex, targetName, layerName
        }

        /// Every field is optional so a node saved by another version still loads.
        init(from decoder: Decoder) throws {
            self.init()
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? id
            profileId = try c.decodeIfPresent(UUID.self, forKey: .profileId)
            target = (try? c.decodeIfPresent(String.self, forKey: .target)).flatMap { $0.flatMap(Target.init(rawValue:)) } ?? .clip
            layerIndex = try c.decodeIfPresent(Int.self, forKey: .layerIndex)
            clipIndex = try c.decodeIfPresent(Int.self, forKey: .clipIndex)
            columnIndex = try c.decodeIfPresent(Int.self, forKey: .columnIndex)
            targetName = try c.decodeIfPresent(String.self, forKey: .targetName) ?? ""
            layerName = try c.decodeIfPresent(String.self, forKey: .layerName) ?? ""
        }
    }

    struct ShureSendActionConfig: Identifiable, Codable, Equatable {
        enum CommandKind: String, Codable, CaseIterable {
            case setChannelName
            case rawCommand
        }

        var id: UUID = UUID()
        var deviceId: UUID?
        var commandKind: CommandKind
        var channelIndex: Int
        var additionalChannelIndices: [Int]
        var channelAssignments: [String: Int]
        var channelName: String
        var channelNameSource: String
        var nameFormat: String
        var nameCasing: String
        var rawCommand: String

        init(
            id: UUID = UUID(),
            deviceId: UUID? = nil,
            commandKind: CommandKind = .setChannelName,
            channelIndex: Int = 1,
            additionalChannelIndices: [Int] = [],
            channelAssignments: [String: Int] = [:],
            channelName: String = "",
            channelNameSource: String = "manual",
            nameFormat: String = "first",
            nameCasing: String = "upper",
            rawCommand: String = ""
        ) {
            self.id = id
            self.deviceId = deviceId
            self.commandKind = commandKind
            self.channelIndex = channelIndex
            self.additionalChannelIndices = additionalChannelIndices
            self.channelAssignments = channelAssignments
            self.channelName = channelName
            self.channelNameSource = channelNameSource
            self.nameFormat = nameFormat
            self.nameCasing = nameCasing
            self.rawCommand = rawCommand
        }

        enum CodingKeys: String, CodingKey {
            case id
            case deviceId
            case commandKind
            case channelIndex
            case additionalChannelIndices
            case channelAssignments
            case channelName
            case channelNameSource
            case nameFormat
            case nameCasing
            case rawCommand
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            deviceId = try c.decodeIfPresent(UUID.self, forKey: .deviceId)
            commandKind = try c.decodeIfPresent(CommandKind.self, forKey: .commandKind) ?? .setChannelName
            channelIndex = try c.decodeIfPresent(Int.self, forKey: .channelIndex) ?? 1
            additionalChannelIndices = try c.decodeIfPresent([Int].self, forKey: .additionalChannelIndices) ?? []
            channelAssignments = try c.decodeIfPresent([String: Int].self, forKey: .channelAssignments) ?? [:]
            channelName = try c.decodeIfPresent(String.self, forKey: .channelName) ?? ""
            channelNameSource = try c.decodeIfPresent(String.self, forKey: .channelNameSource) ?? "manual"
            nameFormat = try c.decodeIfPresent(String.self, forKey: .nameFormat) ?? "first"
            nameCasing = try c.decodeIfPresent(String.self, forKey: .nameCasing) ?? "upper"
            rawCommand = try c.decodeIfPresent(String.self, forKey: .rawCommand) ?? ""
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(deviceId, forKey: .deviceId)
            try c.encode(commandKind, forKey: .commandKind)
            try c.encode(channelIndex, forKey: .channelIndex)
            try c.encode(additionalChannelIndices, forKey: .additionalChannelIndices)
            try c.encode(channelAssignments, forKey: .channelAssignments)
            try c.encode(channelName, forKey: .channelName)
            try c.encode(channelNameSource, forKey: .channelNameSource)
            try c.encode(nameFormat, forKey: .nameFormat)
            try c.encode(nameCasing, forKey: .nameCasing)
            try c.encode(rawCommand, forKey: .rawCommand)
        }
    }

    struct SennheiserSendActionConfig: Identifiable, Codable, Equatable {
        enum CommandKind: String, Codable, CaseIterable {
            case setChannelName
            case setMute
            case setGain
            case setRfMute
            case advanced
        }

        enum HTTPMethod: String, Codable, CaseIterable {
            case get = "GET"
            case post = "POST"
            case put = "PUT"
            case patch = "PATCH"
        }

        var id: UUID = UUID()
        var deviceId: UUID?
        var commandKind: CommandKind
        var channelIndex: Int
        var additionalChannelIndices: [Int]
        var channelAssignments: [String: Int]
        var channelName: String
        var channelNameSource: String
        var nameFormat: String
        var nameCasing: String
        var muteEnabled: Bool
        var gainDb: Double
        var rfMuteEnabled: Bool
        var scheme: String
        var method: HTTPMethod
        var path: String
        var jsonBody: String

        init(
            id: UUID = UUID(),
            deviceId: UUID? = nil,
            commandKind: CommandKind = .setChannelName,
            channelIndex: Int = 1,
            additionalChannelIndices: [Int] = [],
            channelAssignments: [String: Int] = [:],
            channelName: String = "",
            channelNameSource: String = "manual",
            nameFormat: String = "first",
            nameCasing: String = "upper",
            muteEnabled: Bool = false,
            gainDb: Double = 0,
            rfMuteEnabled: Bool = false,
            scheme: String = "http",
            method: HTTPMethod = .post,
            path: String = "/",
            jsonBody: String = ""
        ) {
            self.id = id
            self.deviceId = deviceId
            self.commandKind = commandKind
            self.channelIndex = channelIndex
            self.additionalChannelIndices = additionalChannelIndices
            self.channelAssignments = channelAssignments
            self.channelName = channelName
            self.channelNameSource = channelNameSource
            self.nameFormat = nameFormat
            self.nameCasing = nameCasing
            self.muteEnabled = muteEnabled
            self.gainDb = gainDb
            self.rfMuteEnabled = rfMuteEnabled
            self.scheme = scheme
            self.method = method
            self.path = path
            self.jsonBody = jsonBody
        }

        enum CodingKeys: String, CodingKey {
            case id
            case deviceId
            case commandKind
            case channelIndex
            case additionalChannelIndices
            case channelAssignments
            case channelName
            case channelNameSource
            case nameFormat
            case nameCasing
            case muteEnabled
            case gainDb
            case rfMuteEnabled
            case scheme
            case method
            case path
            case jsonBody
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            deviceId = try c.decodeIfPresent(UUID.self, forKey: .deviceId)
            channelIndex = try c.decodeIfPresent(Int.self, forKey: .channelIndex) ?? 1
            additionalChannelIndices = try c.decodeIfPresent([Int].self, forKey: .additionalChannelIndices) ?? []
            channelAssignments = try c.decodeIfPresent([String: Int].self, forKey: .channelAssignments) ?? [:]
            channelName = try c.decodeIfPresent(String.self, forKey: .channelName) ?? ""
            channelNameSource = try c.decodeIfPresent(String.self, forKey: .channelNameSource) ?? "manual"
            nameFormat = try c.decodeIfPresent(String.self, forKey: .nameFormat) ?? "first"
            nameCasing = try c.decodeIfPresent(String.self, forKey: .nameCasing) ?? "upper"
            muteEnabled = try c.decodeIfPresent(Bool.self, forKey: .muteEnabled) ?? false
            gainDb = try c.decodeIfPresent(Double.self, forKey: .gainDb) ?? 0
            rfMuteEnabled = try c.decodeIfPresent(Bool.self, forKey: .rfMuteEnabled) ?? false
            scheme = try c.decodeIfPresent(String.self, forKey: .scheme) ?? "http"
            method = try c.decodeIfPresent(HTTPMethod.self, forKey: .method) ?? .post
            path = try c.decodeIfPresent(String.self, forKey: .path) ?? "/"
            jsonBody = try c.decodeIfPresent(String.self, forKey: .jsonBody) ?? ""

            if let decoded = try c.decodeIfPresent(CommandKind.self, forKey: .commandKind) {
                commandKind = decoded
            } else {
                let advancedConfigured = scheme != "http"
                    || method != .post
                    || path != "/"
                    || !jsonBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                commandKind = advancedConfigured ? .advanced : .setChannelName
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(deviceId, forKey: .deviceId)
            try c.encode(commandKind, forKey: .commandKind)
            try c.encode(channelIndex, forKey: .channelIndex)
            try c.encode(additionalChannelIndices, forKey: .additionalChannelIndices)
            try c.encode(channelAssignments, forKey: .channelAssignments)
            try c.encode(channelName, forKey: .channelName)
            try c.encode(channelNameSource, forKey: .channelNameSource)
            try c.encode(nameFormat, forKey: .nameFormat)
            try c.encode(nameCasing, forKey: .nameCasing)
            try c.encode(muteEnabled, forKey: .muteEnabled)
            try c.encode(gainDb, forKey: .gainDb)
            try c.encode(rfMuteEnabled, forKey: .rfMuteEnabled)
            try c.encode(scheme, forKey: .scheme)
            try c.encode(method, forKey: .method)
            try c.encode(path, forKey: .path)
            try c.encode(jsonBody, forKey: .jsonBody)
        }
    }

    struct RepeaterActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var outputCount: Int
        var repeatCount: Int
        var delayMs: Int

        init(id: UUID = UUID(), outputCount: Int = 2, repeatCount: Int = 1, delayMs: Int = 250) {
            self.id = id
            self.outputCount = outputCount
            self.repeatCount = repeatCount
            self.delayMs = delayMs
        }
    }

    struct DelayActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var delayMs: Int

        init(id: UUID = UUID(), delayMs: Int = 500) {
            self.id = id
            self.delayMs = delayMs
        }
    }

    // MARK: - Qu console action config

    enum QuActionKind: String, Codable, CaseIterable {
        case sceneRecall
        case softKey
        case channelMute
        case channelLevel
        case channelPan
        case mixAssign
        case sendLevel
        case groupLevel
        case groupMute
        case fxSendLevel
        case fxReturnLevel

        var displayName: String {
            switch self {
            case .sceneRecall: return "Scene Recall"
            case .softKey: return "Soft Key"
            case .channelMute: return "Channel Mute"
            case .channelLevel: return "Channel Level"
            case .channelPan: return "Channel Pan"
            case .mixAssign: return "Mix Assign"
            case .sendLevel: return "Send Level"
            case .groupLevel: return "Group Level"
            case .groupMute: return "Group Mute"
            case .fxSendLevel: return "FX Send Level"
            case .fxReturnLevel: return "FX Return Level"
            }
        }
    }

    enum QuSceneRecallMode: String, Codable, CaseIterable {
        case custom
        case next
        case previous

        var displayName: String {
            switch self {
            case .custom: return "Custom"
            case .next: return "Next"
            case .previous: return "Previous"
            }
        }
    }

    enum QuMuteMode: String, Codable, CaseIterable {
        case on
        case off
        case toggle

        var displayName: String {
            switch self {
            case .on: return "On"
            case .off: return "Off"
            case .toggle: return "Toggle"
            }
        }
    }

    enum QuSourceKind: String, Codable, CaseIterable {
        case input
        case st1
        case st2
        case usb
        case fxReturn
        case group
        case mix
        case lr
        case dca
        case muteGroup

        var displayName: String {
            switch self {
            case .input: return "Input"
            case .st1: return "ST1"
            case .st2: return "ST2"
            case .usb: return "USB"
            case .fxReturn: return "FX Return"
            case .group: return "Group"
            case .mix: return "Mix"
            case .lr: return "LR"
            case .dca: return "DCA"
            case .muteGroup: return "Mute Group"
            }
        }
    }

    enum QuDestinationKind: String, Codable, CaseIterable {
        case lr
        case mix
        case fxSend

        var displayName: String {
            switch self {
            case .lr: return "Main"
            case .mix: return "Mix"
            case .fxSend: return "FX Send"
            }
        }
    }

    struct QuConsoleAction: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var kind: QuActionKind = .sceneRecall
        var isEnabled: Bool = true
        var midiChannel: Int = 1

        // Scene recall
        var bank: Int? = nil
        var program: Int? = nil
        var sceneRecallMode: QuSceneRecallMode = .custom

        // Soft key
        var softKey: Int = 1

        // NRPN target routing
        var sourceKind: QuSourceKind = .input
        var sourceIndex: Int = 1
        var destinationKind: QuDestinationKind = .lr
        var destinationIndex: Int = 1

        // NRPN value / toggle
        var value: Int = 0
        var boolValue: Bool = true
        var muteMode: QuMuteMode = .on

        // Manual override for MSB/LSB
        var useManualParameter: Bool = false
        var manualMSB: Int = 0
        var manualLSB: Int = 0
    }

    enum DiGiCoChannelType: String, Codable, CaseIterable {
        case inputChannel
        case controlGroup
        case groupOutput
        case auxOutput
        case matrixOutput

        var displayName: String {
            switch self {
            case .inputChannel: return "Input Channel"
            case .controlGroup: return "Control Group"
            case .groupOutput: return "Group Output"
            case .auxOutput: return "Aux Output"
            case .matrixOutput: return "Matrix Output"
            }
        }

        var oscPrefix: String {
            switch self {
            case .inputChannel: return "/Input_Channels"
            case .controlGroup: return "/Control_Groups"
            case .groupOutput: return "/Group_Outputs"
            case .auxOutput: return "/Aux_Outputs"
            case .matrixOutput: return "/Matrix_Outputs"
            }
        }

        var defaultMaxScanCount: Int {
            switch self {
            case .inputChannel:  return 256
            case .auxOutput:     return 128
            case .groupOutput:   return 128
            case .matrixOutput:  return 64
            case .controlGroup:  return 64
            }
        }
    }

    enum DiGiCoActionKind: String, Codable, CaseIterable {
        case mute
        case solo
        case fader
        case macro

        var displayName: String {
            switch self {
            case .mute: return "Mute"
            case .solo: return "Solo"
            case .fader: return "Fader"
            case .macro: return "Recall Macro"
            }
        }
    }

    struct DiGiCoConsoleAction: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var isEnabled: Bool = true
        var kind: DiGiCoActionKind = .mute
        var channelType: DiGiCoChannelType = .inputChannel
        var channelIndex: Int = 1
        var boolValue: Bool = true    // mute/solo: true = 1.0 (on), false = 0.0 (off)
        var faderDb: Double = 0.0     // fader level in dB; 0.0 = unity
    }

    /// A DiGiCo snapshot action sent as MIDI (Preview, not yet tried on a console). SD-series
    /// consoles with "MIDI Received Fires Snapshots" on listen on MIDI channel 16 for General
    /// Purpose Controllers 16–19 (SD manual 2.4.15). Kept in its own list,
    /// `digicoSnapshotMIDIActionsByNodeId`, so an older Relay skips it instead of reading an
    /// action kind it doesn't know.
    struct DiGiCoSnapshotMIDIAction: Identifiable, Codable, Equatable {
        enum Operation: String, Codable, CaseIterable {
            case next
            case previous
            case fire

            var displayName: String {
                switch self {
                case .next: return "Next snapshot"
                case .previous: return "Previous snapshot"
                case .fire: return "Fire snapshot"
                }
            }
        }

        var id: UUID = UUID()
        var isEnabled: Bool = true
        var operation: Operation = .next
        /// For `.fire`: the snapshot's number in the console's list, 1–509.
        var snapshotNumber: Int = 1
        /// The MIDI output wired to the console, or nil for Relay's default MIDI output.
        var destinationUniqueID: Int32?

        init(id: UUID = UUID(), isEnabled: Bool = true, operation: Operation = .next,
             snapshotNumber: Int = 1, destinationUniqueID: Int32? = nil) {
            self.id = id
            self.isEnabled = isEnabled
            self.operation = operation
            self.snapshotNumber = snapshotNumber
            self.destinationUniqueID = destinationUniqueID
        }

        private enum CodingKeys: String, CodingKey { case id, isEnabled, operation, snapshotNumber, destinationUniqueID }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
            isEnabled = (try? c.decode(Bool.self, forKey: .isEnabled)) ?? true
            // An operation a newer Relay added is skipped (disabled) rather than guessed.
            if let op = try? c.decode(Operation.self, forKey: .operation) {
                operation = op
            } else {
                operation = .next
                isEnabled = false
            }
            snapshotNumber = (try? c.decode(Int.self, forKey: .snapshotNumber)) ?? 1
            destinationUniqueID = try? c.decodeIfPresent(Int32.self, forKey: .destinationUniqueID)
        }

        /// The MIDI message for this action, or nil if the snapshot number is out of range.
        /// Channel 16; CC16 fires 1–127, CC17 128–255, CC18 256–383, CC19 384–509;
        /// CC19 value 126 is Previous and 127 is Next.
        nonisolated var midiBytes: [UInt8]? {
            Self.midiBytes(operation: operation, snapshotNumber: snapshotNumber)
        }

        nonisolated static func midiBytes(operation: Operation, snapshotNumber: Int) -> [UInt8]? {
            let status: UInt8 = 0xBF  // Control Change, channel 16
            switch operation {
            case .next: return [status, 19, 127]
            case .previous: return [status, 19, 126]
            case .fire:
                switch snapshotNumber {
                case 1...127: return [status, 16, UInt8(snapshotNumber)]
                case 128...255: return [status, 17, UInt8(snapshotNumber - 128)]
                case 256...383: return [status, 18, UInt8(snapshotNumber - 256)]
                case 384...509: return [status, 19, UInt8(snapshotNumber - 384)]
                default: return nil
                }
            }
        }
    }

    // MARK: - Standard console action config (X32/M32, Yamaha DM7/Rivage, Allen & Heath)

    enum StandardActionKind: String, Codable, CaseIterable {
        case sceneRecall
        case mute
        case level
        case pan

        var displayName: String {
            switch self {
            case .sceneRecall: return "Scene Recall"
            case .mute: return "Mute"
            case .level: return "Level"
            case .pan: return "Pan"
            }
        }
    }

    enum StandardMuteMode: String, Codable, CaseIterable {
        case on
        case off
        case toggle

        var displayName: String {
            switch self {
            case .on: return "On"
            case .off: return "Off"
            case .toggle: return "Toggle"
            }
        }
    }

    struct StandardConsoleAction: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var isEnabled: Bool = true
        var kind: StandardActionKind = .sceneRecall
        var channelIndex: Int = 1

        // Scene recall
        var sceneNumber: String = "1.00"

        // Mute
        var muteMode: StandardMuteMode = .on

        // Level (dB, -90...+10; -90 or below is sent as -inf where the protocol supports it)
        var levelDb: Double = 0.0

        // Pan (-1.0 full left ... 0.0 center ... 1.0 full right)
        var panValue: Double = 0.0
    }

    /// Per-console-node trigger binding for auto-send on trigger fire.
    struct ConsoleTriggerSendConfig: Codable, Equatable {
        /// The trigger node whose firing auto-sends channel assignments for this console. nil = no binding.
        var assignmentsTriggerNodeId: UUID?
        /// The trigger node whose firing auto-sends snapshots for this console. nil = no binding.
        var snapshotsTriggerNodeId: UUID?
    }

    // MARK: - New node configs (2026-06-03)

    /// The DAW Transport trigger: fires when a DAW Transport tile's DAW starts or stops playing,
    /// or starts or stops recording. Read from the tile's HUI/MCU transport lights.
    struct DAWTransportTriggerConfig: Identifiable, Codable, Equatable {
        enum Event: String, Codable, CaseIterable {
            case playStarted
            case stopped
            case recordStarted
            case recordStopped

            var displayName: String {
                switch self {
                case .playStarted:   return "Starts playing"
                case .stopped:       return "Stops"
                case .recordStarted: return "Starts recording"
                case .recordStopped: return "Stops recording"
                }
            }

            var shortName: String {
                switch self {
                case .playStarted:   return "Play"
                case .stopped:       return "Stop"
                case .recordStarted: return "Record"
                case .recordStopped: return "Record off"
                }
            }
        }

        var id: UUID = UUID()
        var event: Event = .playStarted
        /// The DAW Transport tile's module ID, or nil for any DAW Transport tile.
        var moduleID: UUID? = nil
        var cooldownSeconds: Double = 0

        init(id: UUID = UUID(), event: Event = .playStarted, moduleID: UUID? = nil, cooldownSeconds: Double = 0) {
            self.id = id
            self.event = event
            self.moduleID = moduleID
            self.cooldownSeconds = cooldownSeconds
        }

        private enum CodingKeys: String, CodingKey { case id, event, moduleID, cooldownSeconds }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
            // An event a newer Relay added reads as "Starts playing" rather than failing.
            event = (try? c.decode(Event.self, forKey: .event)) ?? .playStarted
            moduleID = try? c.decodeIfPresent(UUID.self, forKey: .moduleID)
            cooldownSeconds = (try? c.decode(Double.self, forKey: .cooldownSeconds)) ?? 0
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(event, forKey: .event)
            try c.encodeIfPresent(moduleID, forKey: .moduleID)
            try c.encode(cooldownSeconds, forKey: .cooldownSeconds)
        }
    }

    /// The Planning Center trigger. Its key is still "pcoItemChanged" for saved graphs; it
    /// fires on a plan reload (the original behaviour, kept for older graphs) or on
    /// Planning Center LIVE events.
    struct PCOItemChangedTriggerConfig: Identifiable, Codable, Equatable {
        enum Event: String, Codable, CaseIterable, Identifiable {
            /// The plan was loaded or refreshed in Relay.
            case planUpdated
            /// Planning Center LIVE moved to another item.
            case liveItemChanged
            /// The LIVE item reached the end of its planned length.
            case liveItemOverran

            var id: String { rawValue }
            var isLive: Bool { self != .planUpdated }

            var title: String {
                switch self {
                case .planUpdated: return "Plan updated"
                case .liveItemChanged: return "LIVE item changed"
                case .liveItemOverran: return "LIVE item ran over"
                }
            }

            init(from decoder: Decoder) throws {
                let raw = try decoder.singleValueContainer().decode(String.self)
                self = Event(rawValue: raw) ?? .planUpdated
            }
        }

        var id: UUID = UUID()
        var cooldownSeconds: Double = 2.0
        var titleFilter: String = ""
        var event: Event = .planUpdated

        init(id: UUID = UUID(), cooldownSeconds: Double = 2.0, titleFilter: String = "", event: Event = .planUpdated) {
            self.id = id
            self.cooldownSeconds = cooldownSeconds
            self.titleFilter = titleFilter
            self.event = event
        }

        private enum CodingKeys: String, CodingKey { case id, cooldownSeconds, titleFilter, event }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
            cooldownSeconds = (try? c.decodeIfPresent(Double.self, forKey: .cooldownSeconds)) ?? 2.0
            titleFilter = (try? c.decodeIfPresent(String.self, forKey: .titleFilter)) ?? ""
            // Graphs saved before LIVE events keep firing on plan updates.
            event = (try? c.decodeIfPresent(Event.self, forKey: .event)) ?? .planUpdated
        }
    }

    enum ProPresenterTriggerEvent: String, Codable, CaseIterable {
        case slideChanged
        case presentationChanged
        case messageChanged
        case timerChanged

        var displayName: String {
            switch self {
            case .slideChanged: return "Slide Changed"
            case .presentationChanged: return "Presentation Changed"
            case .messageChanged: return "Message Changed"
            case .timerChanged: return "Timer Changed"
            }
        }
    }

    struct ProPresenterTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var profileId: UUID? = nil
        var event: ProPresenterTriggerEvent = .slideChanged
        var filter: String = ""
        var cooldownSeconds: Double = 0.5
    }

    struct AppStateTriggerConfig: Identifiable, Codable, Equatable {
        enum EventKind: String, Codable, CaseIterable {
            case enterLiveMode
            case exitLiveMode
            case tabSwitch
            case appLaunch

            var displayName: String {
                switch self {
                case .enterLiveMode:  return "Enter Live Mode"
                case .exitLiveMode:   return "Exit Live Mode"
                case .tabSwitch:      return "Tab switch"
                case .appLaunch:      return "App launch"
                }
            }
        }
        var id: UUID = UUID()
        var eventKind: EventKind = .enterLiveMode
        var cooldownSeconds: Double = 0
    }

    /// The Timecode trigger: fires when incoming MIDI timecode passes a set time, starts or
    /// stops. Kept apart from `TimeTriggerConfig` so an older Relay that reads a graph with
    /// this trigger skips it instead of failing on a mode it doesn't know.
    struct TimecodeTriggerConfig: Identifiable, Codable, Equatable {
        enum Event: String, Codable, CaseIterable {
            case atTimecode
            case started
            case stopped

            var displayName: String {
                switch self {
                case .atTimecode: return "Reaches a timecode"
                case .started:    return "Timecode starts"
                case .stopped:    return "Timecode stops"
                }
            }
        }

        var id: UUID = UUID()
        var event: Event = .atTimecode
        /// "HH:MM:SS:FF" (";" before the frames is accepted for drop-frame). Used by `.atTimecode`.
        var timecode: String = "01:00:00:00"
        /// The MIDI source's CoreMIDI unique ID, or -1 for Automatic (every MIDI source), the
        /// same values a Timecode tile stores.
        var sourceID: Int = -1
        var cooldownSeconds: Double = 0

        init(id: UUID = UUID(), event: Event = .atTimecode, timecode: String = "01:00:00:00",
             sourceID: Int = -1, cooldownSeconds: Double = 0) {
            self.id = id
            self.event = event
            self.timecode = timecode
            self.sourceID = sourceID
            self.cooldownSeconds = cooldownSeconds
        }

        private enum CodingKeys: String, CodingKey { case id, event, timecode, sourceID, cooldownSeconds }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
            // An event a newer Relay added reads as "Reaches a timecode" rather than failing.
            event = (try? c.decode(Event.self, forKey: .event)) ?? .atTimecode
            timecode = (try? c.decode(String.self, forKey: .timecode)) ?? "01:00:00:00"
            sourceID = (try? c.decode(Int.self, forKey: .sourceID)) ?? -1
            cooldownSeconds = (try? c.decode(Double.self, forKey: .cooldownSeconds)) ?? 0
        }

        /// The timecode as hours, minutes, seconds and frames, or nil if it doesn't read as one.
        nonisolated var parsedTimecode: TimecodeValue? { Self.parse(timecode) }

        nonisolated static func parse(_ text: String) -> TimecodeValue? {
            let parts = text.trimmingCharacters(in: .whitespaces)
                .split(whereSeparator: { $0 == ":" || $0 == ";" || $0 == "." })
                .map { Int($0) }
            guard parts.count == 4, parts.allSatisfy({ $0 != nil }) else { return nil }
            let v = parts.map { $0! }
            guard (0..<24).contains(v[0]), (0..<60).contains(v[1]), (0..<60).contains(v[2]),
                  (0..<60).contains(v[3]) else { return nil }
            return TimecodeValue(hours: v[0], minutes: v[1], seconds: v[2], frames: v[3])
        }
    }

    /// The Value trigger: fires when a live value changes, or starts to match a rule.
    struct ValueTriggerConfig: Identifiable, Codable, Equatable {
        enum Rule: String, Codable, CaseIterable {
            case changes
            case equals
            case notEquals
            case above
            case below

            var displayName: String {
                switch self {
                case .changes:   return "Changes"
                case .equals:    return "Is"
                case .notEquals: return "Is not"
                case .above:     return "Goes above"
                case .below:     return "Goes below"
                }
            }
        }

        static let defaultCooldownSeconds: Double = 5

        var id: UUID = UUID()
        /// "#{name}", the way text fields write a value, so it counts as used (its receiver
        /// stays connected) and travels with a synced tab. Empty until one is picked.
        var token: String = ""
        var rule: Rule = .changes
        /// What the value is compared with. Unused by `.changes`.
        var comparison: String = ""
        /// How long the value must stay that way first.
        var holdSeconds: Double = 0
        /// On from the start, so an automation that sets the value it watches can't run away.
        var cooldownSeconds: Double = defaultCooldownSeconds

        init(id: UUID = UUID(), token: String = "", rule: Rule = .changes, comparison: String = "",
             holdSeconds: Double = 0, cooldownSeconds: Double = defaultCooldownSeconds) {
            self.id = id
            self.token = token
            self.rule = rule
            self.comparison = comparison
            self.holdSeconds = holdSeconds
            self.cooldownSeconds = cooldownSeconds
        }

        private enum CodingKeys: String, CodingKey { case id, token, rule, comparison, holdSeconds, cooldownSeconds }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decode(UUID.self, forKey: .id)) ?? UUID()
            token = (try? c.decode(String.self, forKey: .token)) ?? ""
            comparison = (try? c.decode(String.self, forKey: .comparison)) ?? ""
            holdSeconds = (try? c.decode(Double.self, forKey: .holdSeconds)) ?? 0
            cooldownSeconds = (try? c.decode(Double.self, forKey: .cooldownSeconds)) ?? Self.defaultCooldownSeconds
            if let known = try? c.decode(Rule.self, forKey: .rule) {
                rule = known
            } else {
                // A rule a newer Relay added: never fire, rather than fire on the wrong thing.
                rule = .changes
                token = ""
            }
        }

        /// The field holds one value: picking another replaces the one that was there.
        static func keepingOneToken(in text: String, replacing old: String) -> String {
            guard let regex = try? NSRegularExpression(pattern: #"#\{[^}]+\}"#) else { return text }
            let tokens = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
                .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
            return tokens.first { $0 != old } ?? tokens.first ?? text
        }

        /// The value's name without "#{}" and "shared:", or nil until one is picked.
        var valueName: String? {
            let name = token.trimmingCharacters(in: CharacterSet(charactersIn: "#{} "))
                .replacingOccurrences(of: "^shared:", with: "", options: .regularExpression)
            return name.isEmpty ? nil : name
        }

        /// Whether there's enough here to watch.
        var isComplete: Bool {
            guard valueName != nil else { return false }
            switch rule {
            case .changes: return true
            case .equals, .notEquals: return !comparison.trimmingCharacters(in: .whitespaces).isEmpty
            case .above, .below: return Double(comparison.trimmingCharacters(in: .whitespaces)) != nil
            }
        }
    }

    struct HTTPRequestActionConfig: Identifiable, Codable, Equatable {
        enum Method: String, Codable, CaseIterable {
            case get = "GET"
            case post = "POST"
            case put = "PUT"
            case patch = "PATCH"
            case delete = "DELETE"
        }
        var id: UUID = UUID()
        var urlString: String = ""
        var method: Method = .post
        var headersJSON: String = ""
        var body: String = ""
        var timeoutSeconds: Double = 10.0
    }

    struct SetVariableActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var targetVariableNodeId: UUID? = nil
        var valueType: GraphVariableValueType = .text
        var textValue: String = ""
        var numberValue: Double = 0
        var booleanValue: Bool = false
    }

    struct SmartLightActionConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var profileID: UUID? = nil
        var providerType: SmartLightProviderType = .philipsHue
        /// Legacy single-device field kept for backward compatibility. Prefer `deviceIDs`.
        var deviceID: String = ""
        /// Ordered list of device IDs to control with this node. When non-empty, takes precedence over `deviceID`.
        var deviceIDs: [String] = []
        var action: SmartLightAction = SmartLightAction(kind: .turnOn)
        var brightnessInputOverridesConfig: Bool = true
        var colorInputOverridesConfig: Bool = true
        var powerInputOverridesConfig: Bool = true
        var sceneName: String = ""
        var showOutputPorts: Bool = false

        /// Effective device list: `deviceIDs` when populated, falls back to `deviceID`.
        var effectiveDeviceIDs: [String] {
            if !deviceIDs.isEmpty { return deviceIDs }
            if !deviceID.isEmpty { return [deviceID] }
            return []
        }

        init(
            id: UUID = UUID(),
            profileID: UUID? = nil,
            providerType: SmartLightProviderType = .philipsHue,
            deviceID: String = "",
            deviceIDs: [String] = [],
            action: SmartLightAction = SmartLightAction(kind: .turnOn),
            brightnessInputOverridesConfig: Bool = true,
            colorInputOverridesConfig: Bool = true,
            powerInputOverridesConfig: Bool = true,
            sceneName: String = "",
            showOutputPorts: Bool = false
        ) {
            self.id = id
            self.profileID = profileID
            self.providerType = providerType
            self.deviceID = deviceID
            self.deviceIDs = deviceIDs
            self.action = action
            self.brightnessInputOverridesConfig = brightnessInputOverridesConfig
            self.colorInputOverridesConfig = colorInputOverridesConfig
            self.powerInputOverridesConfig = powerInputOverridesConfig
            self.sceneName = sceneName
            self.showOutputPorts = showOutputPorts
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            profileID = try c.decodeIfPresent(UUID.self, forKey: .profileID)
            providerType = try c.decodeIfPresent(SmartLightProviderType.self, forKey: .providerType) ?? .philipsHue
            deviceID = try c.decodeIfPresent(String.self, forKey: .deviceID) ?? ""
            deviceIDs = try c.decodeIfPresent([String].self, forKey: .deviceIDs) ?? []
            action = try c.decodeIfPresent(SmartLightAction.self, forKey: .action) ?? SmartLightAction(kind: .turnOn)
            brightnessInputOverridesConfig = try c.decodeIfPresent(Bool.self, forKey: .brightnessInputOverridesConfig) ?? true
            colorInputOverridesConfig = try c.decodeIfPresent(Bool.self, forKey: .colorInputOverridesConfig) ?? true
            powerInputOverridesConfig = try c.decodeIfPresent(Bool.self, forKey: .powerInputOverridesConfig) ?? true
            sceneName = try c.decodeIfPresent(String.self, forKey: .sceneName) ?? ""
            showOutputPorts = try c.decodeIfPresent(Bool.self, forKey: .showOutputPorts) ?? false
        }
    }

    struct ToggleNodeConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var currentState: Bool = false
        var resetOnLaunch: Bool = false
    }

    struct CounterNodeConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var threshold: Int = 3
        var currentCount: Int = 0
        var resetAfterFire: Bool = true
        var resetOnLaunch: Bool = false
    }

    struct SequenceNodeConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var stepCount: Int = 3
        var currentStep: Int = 0
        var resetOnLaunch: Bool = false
    }

    struct LatchNodeConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var isEnabled: Bool = true
        var resetOnLaunch: Bool = false
        var enableTriggerNodeId: UUID? = nil
        var disableTriggerNodeId: UUID? = nil
    }

    struct CurrentTimeSourceConfig: Identifiable, Codable, Equatable {
        enum Format: String, Codable, CaseIterable {
            case timeOfDay
            case timeOfDayShort
            case secondsSinceMidnight
            case unixTimestamp

            var displayName: String {
                switch self {
                case .timeOfDay:             return "HH:mm:ss"
                case .timeOfDayShort:        return "HH:mm"
                case .secondsSinceMidnight:  return "Seconds since midnight"
                case .unixTimestamp:         return "Unix timestamp"
                }
            }
        }
        var id: UUID = UUID()
        var format: Format = .timeOfDay
    }

    // MARK: - Trigger/Sender node configs (graph-only nodes)

    struct OSCEndpointConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var host: String
        var port: UInt16

        init(id: UUID = UUID(), host: String, port: UInt16) {
            self.id = id
            self.host = host
            self.port = port
        }
    }

    enum OSCArgTemplate: Codable, Equatable {
        case int(Int)
        case float(Double)
        case string(String)
        case bool(Bool)
        case token(String)

        private enum CodingKeys: String, CodingKey { case type, int, float, string, bool, token }
        private enum Kind: String, Codable { case int, float, string, bool, token }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind = try c.decode(Kind.self, forKey: .type)
            switch kind {
            case .int: self = .int(try c.decode(Int.self, forKey: .int))
            case .float: self = .float(try c.decode(Double.self, forKey: .float))
            case .string: self = .string(try c.decode(String.self, forKey: .string))
            case .bool: self = .bool(try c.decode(Bool.self, forKey: .bool))
            case .token: self = .token(try c.decode(String.self, forKey: .token))
            }
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .int(let v):
                try c.encode(Kind.int, forKey: .type)
                try c.encode(v, forKey: .int)
            case .float(let v):
                try c.encode(Kind.float, forKey: .type)
                try c.encode(v, forKey: .float)
            case .string(let v):
                try c.encode(Kind.string, forKey: .type)
                try c.encode(v, forKey: .string)
            case .bool(let v):
                try c.encode(Kind.bool, forKey: .type)
                try c.encode(v, forKey: .bool)
            case .token(let v):
                try c.encode(Kind.token, forKey: .type)
                try c.encode(v, forKey: .token)
            }
        }
    }

    struct OSCMessageTemplate: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var address: String
        var args: [OSCArgTemplate]

        init(id: UUID = UUID(), address: String, args: [OSCArgTemplate] = []) {
            self.id = id
            self.address = address
            self.args = args
        }
    }

    struct OSCSendConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var endpoint: OSCEndpointConfig
        var templates: [OSCMessageTemplate]

        init(id: UUID = UUID(), endpoint: OSCEndpointConfig, templates: [OSCMessageTemplate] = []) {
            self.id = id
            self.endpoint = endpoint
            self.templates = templates
        }
    }

    struct OSCReceiveConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()

        /// Legacy per-node port value used by older builds. Kept for backward compatibility.
        /// New builds should prefer `customListenPort` when `useCustomPort` is enabled.
        var listenPort: UInt16

        /// If true, this node uses `customListenPort` instead of the app's global OSC port.
        var useCustomPort: Bool

        /// Per-node override listen port (only used when `useCustomPort == true`).
        var customListenPort: UInt16

        /// Optional exact-match address filter (e.g. "/prodlink/apply").
        var addressFilter: String?

        /// If set, emit this automation event kind when a matching message arrives.
        var emitEventKind: String

        init(
            id: UUID = UUID(),
            listenPort: UInt16 = 9000,
            useCustomPort: Bool = false,
            customListenPort: UInt16 = 9000,
            addressFilter: String? = nil,
            emitEventKind: String = "osc.received"
        ) {
            self.id = id
            self.listenPort = listenPort
            self.useCustomPort = useCustomPort
            self.customListenPort = customListenPort
            self.addressFilter = addressFilter
            self.emitEventKind = emitEventKind
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case listenPort
            case useCustomPort
            case customListenPort
            case addressFilter
            case emitEventKind
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()

            let legacyPort = try c.decodeIfPresent(UInt16.self, forKey: .listenPort) ?? 9000
            self.listenPort = legacyPort

            self.useCustomPort = try c.decodeIfPresent(Bool.self, forKey: .useCustomPort) ?? false

            // Migration: if `customListenPort` wasn't present in older files, seed it from legacy listenPort.
            if c.contains(.customListenPort) {
                self.customListenPort = try c.decodeIfPresent(UInt16.self, forKey: .customListenPort) ?? legacyPort
            } else {
                self.customListenPort = legacyPort
            }

            self.addressFilter = try c.decodeIfPresent(String.self, forKey: .addressFilter)
            self.emitEventKind = try c.decodeIfPresent(String.self, forKey: .emitEventKind) ?? "osc.received"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(listenPort, forKey: .listenPort)
            try c.encode(useCustomPort, forKey: .useCustomPort)
            try c.encode(customListenPort, forKey: .customListenPort)
            try c.encodeIfPresent(addressFilter, forKey: .addressFilter)
            try c.encode(emitEventKind, forKey: .emitEventKind)
        }
    }

    enum MIDIMessageType: String, Codable, CaseIterable {
        case any
        case programChange
        case noteOn
        case noteOff
        case controlChange
        case sysex
    }

    struct MIDIReceiveConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var messageType: MIDIMessageType
        var programFilter: Int?
        var channelFilter: Int?
        var noteFilter: Int?
        var ccNumberFilter: Int?
        var ccValueFilter: Int?
        var sysexPrefixHex: String?
        var emitEventKind: String

        init(
            id: UUID = UUID(),
            messageType: MIDIMessageType = .programChange,
            programFilter: Int? = nil,
            channelFilter: Int? = nil,
            noteFilter: Int? = nil,
            ccNumberFilter: Int? = nil,
            ccValueFilter: Int? = nil,
            sysexPrefixHex: String? = nil,
            emitEventKind: String = "midi.programChange"
        ) {
            self.id = id
            self.messageType = messageType
            self.programFilter = programFilter
            self.channelFilter = channelFilter
            self.noteFilter = noteFilter
            self.ccNumberFilter = ccNumberFilter
            self.ccValueFilter = ccValueFilter
            self.sysexPrefixHex = sysexPrefixHex
            self.emitEventKind = emitEventKind
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case messageType
            case programFilter
            case channelFilter
            case noteFilter
            case ccNumberFilter
            case ccValueFilter
            case sysexPrefixHex
            case emitEventKind
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            self.messageType = try c.decodeIfPresent(MIDIMessageType.self, forKey: .messageType) ?? .programChange
            self.programFilter = try c.decodeIfPresent(Int.self, forKey: .programFilter)
            self.channelFilter = try c.decodeIfPresent(Int.self, forKey: .channelFilter)
            self.noteFilter = try c.decodeIfPresent(Int.self, forKey: .noteFilter)
            self.ccNumberFilter = try c.decodeIfPresent(Int.self, forKey: .ccNumberFilter)
            self.ccValueFilter = try c.decodeIfPresent(Int.self, forKey: .ccValueFilter)
            self.sysexPrefixHex = try c.decodeIfPresent(String.self, forKey: .sysexPrefixHex)
            self.emitEventKind = try c.decodeIfPresent(String.self, forKey: .emitEventKind) ?? "midi.programChange"
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(messageType, forKey: .messageType)
            try c.encodeIfPresent(programFilter, forKey: .programFilter)
            try c.encodeIfPresent(channelFilter, forKey: .channelFilter)
            try c.encodeIfPresent(noteFilter, forKey: .noteFilter)
            try c.encodeIfPresent(ccNumberFilter, forKey: .ccNumberFilter)
            try c.encodeIfPresent(ccValueFilter, forKey: .ccValueFilter)
            try c.encodeIfPresent(sysexPrefixHex, forKey: .sysexPrefixHex)
            try c.encode(emitEventKind, forKey: .emitEventKind)
        }
    }

    struct TimeTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()

        enum Mode: String, Codable, CaseIterable {
            case interval
            case atTime
        }

        var mode: Mode
        /// Used when mode == interval
        var intervalSeconds: Double
        /// Used when mode == atTime (local time, "HH:mm")
        var timeOfDay: String
        /// Optional debounce/cooldown to prevent repeated firing
        var cooldownSeconds: Double

        init(id: UUID = UUID(), mode: Mode = .interval, intervalSeconds: Double = 60, timeOfDay: String = "09:00", cooldownSeconds: Double = 0) {
            self.id = id
            self.mode = mode
            self.intervalSeconds = intervalSeconds
            self.timeOfDay = timeOfDay
            self.cooldownSeconds = cooldownSeconds
        }
    }

    enum DbThresholdComparison: String, Codable, CaseIterable {
        case above
        case below
    }

    enum DbThresholdMetric: String, Codable, CaseIterable {
        case spl
        case peak
        case rawDbFS
        case rawPeakDbFS
    }

    struct DbThresholdTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var metric: DbThresholdMetric
        var comparison: DbThresholdComparison
        var threshold: Double
        var cooldownSeconds: Double

        init(
            id: UUID = UUID(),
            metric: DbThresholdMetric = .spl,
            comparison: DbThresholdComparison = .above,
            threshold: Double = 70,
            cooldownSeconds: Double = 2
        ) {
            self.id = id
            self.metric = metric
            self.comparison = comparison
            self.threshold = threshold
            self.cooldownSeconds = cooldownSeconds
        }
    }

    struct WirelessTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()

        enum TriggerKind: String, Codable, CaseIterable {
            case batteryBelow
            case rfBelow
            case audioClip
            case disconnected
            /// Shure only (Preview): the receiver reports interference on the channel
            /// (`RF_INT_DET` / `INTERFERENCE_STATUS`).
            case interference
            /// Shure only (Preview): the receiver reports an encryption mismatch with the
            /// transmitter (`ENCRYPTION_WARNING` / `ENCRYPTION_STATUS`).
            case encryptionWarning
            /// The receiver answers again after `disconnected`.
            case reconnected

            /// Kinds every Relay understands. Newer kinds are saved as one of these (see
            /// `WirelessTriggerConfig.encode`), so an older Relay still reads the graph.
            var isLegacy: Bool {
                switch self {
                case .batteryBelow, .rfBelow, .audioClip, .disconnected: return true
                case .interference, .encryptionWarning, .reconnected: return false
                }
            }

            /// About the receiver itself, so the channel doesn't matter.
            var watchesReceiver: Bool { self == .disconnected || self == .reconnected }

            /// Fires once when the condition starts, not on every poll while it holds.
            var firesOnEdge: Bool {
                switch self {
                case .disconnected, .interference, .encryptionWarning, .reconnected: return true
                case .batteryBelow, .rfBelow, .audioClip: return false
                }
            }

            /// Where a new trigger of this kind starts. RF is 0–5 bars on Shure, 0–1 on Sennheiser.
            func defaultThreshold(isShure: Bool) -> Double {
                switch self {
                case .batteryBelow: return 25
                case .rfBelow: return isShure ? 2 : 0.3
                case .audioClip: return 0.95
                case .disconnected, .interference, .encryptionWarning, .reconnected: return 0
                }
            }

            /// Kinds Sennheiser receivers can be watched for.
            static let sennheiserKinds: [TriggerKind] = [.batteryBelow, .rfBelow, .audioClip, .disconnected, .reconnected]
        }

        /// Selected wireless device to watch.
        var deviceID: UUID?
        /// Selected channel index on the device.
        var channelIndex: Int?
        /// Watch every channel on the device. `channelIndex` is nil then, so an older Relay
        /// sees a trigger that isn't set up and leaves it alone.
        var watchesAnyChannel: Bool

        var triggerKind: TriggerKind
        /// Optional threshold value, meaning depends on triggerKind.
        var threshold: Double
        /// Cooldown to prevent spam.
        var cooldownSeconds: Double

        init(
            id: UUID = UUID(),
            deviceID: UUID? = nil,
            channelIndex: Int? = nil,
            watchesAnyChannel: Bool = false,
            triggerKind: TriggerKind = .batteryBelow,
            threshold: Double = 25,
            cooldownSeconds: Double = 60
        ) {
            self.id = id
            self.deviceID = deviceID
            self.channelIndex = channelIndex
            self.watchesAnyChannel = watchesAnyChannel
            self.triggerKind = triggerKind
            self.threshold = threshold
            self.cooldownSeconds = cooldownSeconds
        }

        /// The threshold to compare with. One left over from another kind can be off the scale
        /// (25 from a battery trigger, on RF that ends at 5), which made it fire always or never.
        func effectiveThreshold(isShure: Bool) -> Double {
            switch triggerKind {
            case .rfBelow:
                let top = isShure ? 5.0 : 1.0
                return (0...top).contains(threshold) ? threshold : triggerKind.defaultThreshold(isShure: isShure)
            case .audioClip:
                return (0...1).contains(threshold) ? threshold : triggerKind.defaultThreshold(isShure: isShure)
            default:
                return threshold
            }
        }

        private enum CodingKeys: String, CodingKey {
            case id, deviceID, channelIndex, triggerKind, threshold, cooldownSeconds, warningKind, anyChannel
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            deviceID = try c.decodeIfPresent(UUID.self, forKey: .deviceID)
            channelIndex = try c.decodeIfPresent(Int.self, forKey: .channelIndex)
            watchesAnyChannel = try c.decodeIfPresent(Bool.self, forKey: .anyChannel) ?? false
            triggerKind = try c.decode(TriggerKind.self, forKey: .triggerKind)
            threshold = try c.decode(Double.self, forKey: .threshold)
            cooldownSeconds = try c.decode(Double.self, forKey: .cooldownSeconds)
            if let warning = try? c.decodeIfPresent(TriggerKind.self, forKey: .warningKind), !warning.isLegacy {
                triggerKind = warning
                threshold = 0
            }
        }

        /// A newer kind is written as "Battery below -1%", which can never fire, with the real
        /// kind in `warningKind`: an older Relay reads a trigger that stays quiet instead of
        /// failing on a kind it doesn't know.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encodeIfPresent(deviceID, forKey: .deviceID)
            try c.encodeIfPresent(channelIndex, forKey: .channelIndex)
            if watchesAnyChannel { try c.encode(true, forKey: .anyChannel) }
            if triggerKind.isLegacy {
                try c.encode(triggerKind, forKey: .triggerKind)
                try c.encode(threshold, forKey: .threshold)
            } else {
                try c.encode(TriggerKind.batteryBelow, forKey: .triggerKind)
                try c.encode(-1.0, forKey: .threshold)
                try c.encode(triggerKind, forKey: .warningKind)
            }
            try c.encode(cooldownSeconds, forKey: .cooldownSeconds)
        }
    }

    struct WordTriggerRule: Identifiable, Codable, Equatable {
        enum MatchMode: String, Codable, CaseIterable {
            case contains
            case wholeWord
        }

        var id: UUID = UUID()
        var phrase: String
        var matchMode: MatchMode
        var sourceIds: [UUID]
        var minimumConfidence: Double?
        var finalOnly: Bool
        var cooldownSeconds: Double
        var debounceSeconds: Double

        init(
            id: UUID = UUID(),
            phrase: String = "",
            matchMode: MatchMode = .contains,
            sourceIds: [UUID] = [],
            minimumConfidence: Double? = nil,
            finalOnly: Bool = true,
            cooldownSeconds: Double = 2,
            debounceSeconds: Double = 0
        ) {
            self.id = id
            self.phrase = phrase
            self.matchMode = matchMode
            self.sourceIds = sourceIds
            self.minimumConfidence = minimumConfidence
            self.finalOnly = finalOnly
            self.cooldownSeconds = cooldownSeconds
            self.debounceSeconds = debounceSeconds
        }
    }

    struct WordTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var rules: [WordTriggerRule]

        init(id: UUID = UUID(), rules: [WordTriggerRule] = [WordTriggerRule()]) {
            self.id = id
            self.rules = rules
        }
    }

    struct RosterSourceConfig: Identifiable, Codable, Equatable {
        enum Mode: String, Codable, CaseIterable {
            case singleValue
            case wholeColumn
        }

        var id: UUID = UUID()
        var mode: Mode
        var selectedColumnID: String?
        var selectedRowID: UUID?

        init(
            id: UUID = UUID(),
            mode: Mode = .singleValue,
            selectedColumnID: String? = nil,
            selectedRowID: UUID? = nil
        ) {
            self.id = id
            self.mode = mode
            self.selectedColumnID = selectedColumnID
            self.selectedRowID = selectedRowID
        }
    }

    struct ConsoleLabelSourceConfig: Identifiable, Codable, Equatable {
        enum Mode: String, Codable, CaseIterable {
            case singleChannel
            case allChannels
        }

        var id: UUID = UUID()
        var mode: Mode
        var deviceId: UUID?
        var channelIndex: Int

        init(
            id: UUID = UUID(),
            mode: Mode = .allChannels,
            deviceId: UUID? = nil,
            channelIndex: Int = 1
        ) {
            self.id = id
            self.mode = mode
            self.deviceId = deviceId
            self.channelIndex = channelIndex
        }
    }

    struct WirelessLabelSourceConfig: Identifiable, Codable, Equatable {
        enum DeviceKind: String, Codable, CaseIterable {
            case shure
            case sennheiser
        }

        enum Mode: String, Codable, CaseIterable {
            case singleChannel
            case allChannels
        }

        var id: UUID = UUID()
        var mode: Mode
        var deviceKind: DeviceKind
        var deviceId: UUID?
        var channelIndex: Int

        init(
            id: UUID = UUID(),
            mode: Mode = .allChannels,
            deviceKind: DeviceKind = .shure,
            deviceId: UUID? = nil,
            channelIndex: Int = 1
        ) {
            self.id = id
            self.mode = mode
            self.deviceKind = deviceKind
            self.deviceId = deviceId
            self.channelIndex = channelIndex
        }
    }

    struct StaticLabelSourceConfig: Identifiable, Codable, Equatable {
        enum Mode: String, Codable, CaseIterable {
            case singleValue
            case labelList
        }

        var id: UUID = UUID()
        var mode: Mode
        var label: String

        init(id: UUID = UUID(), mode: Mode = .singleValue, label: String = "") {
            self.id = id
            self.mode = mode
            self.label = label
        }
    }

    struct VariableNodeConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var name: String
        var valueType: GraphVariableValueType
        var manualTextValue: String
        var manualNumberValue: Double
        var manualBooleanValue: Bool
        /// A selected universal variable. Nil preserves the legacy manual/graph-input behavior.
        var sharedValueToken: String? = nil
        var currentTextValue: String?
        var currentNumberValue: Double?
        var currentBooleanValue: Bool?
        var lastUpdatedAt: Date?
        var sourceNodeId: UUID?

        init(
            id: UUID = UUID(),
            name: String = "",
            valueType: GraphVariableValueType = .text,
            manualTextValue: String = "",
            manualNumberValue: Double = 0,
            manualBooleanValue: Bool = false,
            sharedValueToken: String? = nil,
            currentTextValue: String? = nil,
            currentNumberValue: Double? = nil,
            currentBooleanValue: Bool? = nil,
            lastUpdatedAt: Date? = nil,
            sourceNodeId: UUID? = nil
        ) {
            self.id = id
            self.name = name
            self.valueType = valueType
            self.manualTextValue = manualTextValue
            self.manualNumberValue = manualNumberValue
            self.manualBooleanValue = manualBooleanValue
            self.sharedValueToken = sharedValueToken
            self.currentTextValue = currentTextValue
            self.currentNumberValue = currentNumberValue
            self.currentBooleanValue = currentBooleanValue
            self.lastUpdatedAt = lastUpdatedAt
            self.sourceNodeId = sourceNodeId
        }
    }

    struct ConditionNodeConfig: Identifiable, Codable, Equatable {
        enum SourceKind: String, Codable, CaseIterable {
            case payloadText
            case payloadNumber
            case payloadBoolean
            case variable

            var displayName: String {
                switch self {
                case .payloadText: return "Payload Text"
                case .payloadNumber: return "Payload Number"
                case .payloadBoolean: return "Payload Boolean"
                case .variable: return "Variable"
                }
            }
        }

        enum Operator: String, Codable, CaseIterable {
            case equals
            case notEquals
            case contains
            case greaterThan
            case lessThan
            case isTrue
            case isFalse
            case isEmpty
            case isNotEmpty

            var displayName: String {
                switch self {
                case .equals: return "Equals"
                case .notEquals: return "Does Not Equal"
                case .contains: return "Contains"
                case .greaterThan: return "Greater Than"
                case .lessThan: return "Less Than"
                case .isTrue: return "Is True"
                case .isFalse: return "Is False"
                case .isEmpty: return "Is Empty"
                case .isNotEmpty: return "Is Not Empty"
                }
            }
        }

        var id: UUID = UUID()
        var sourceKind: SourceKind
        var `operator`: Operator
        var variableNodeId: UUID?
        var comparisonText: String
        var comparisonNumber: Double
        var comparisonBoolean: Bool
        var lastPayloadText: String?
        var lastPayloadNumber: Double?
        var lastPayloadBoolean: Bool?
        var lastResolvedValueSummary: String?
        var lastEvaluationDebugSummary: String?
        var lastEvaluationResult: Bool?
        var lastEvaluatedAt: Date?

        init(
            id: UUID = UUID(),
            sourceKind: SourceKind = .payloadBoolean,
            operator: Operator = .isTrue,
            variableNodeId: UUID? = nil,
            comparisonText: String = "",
            comparisonNumber: Double = 0,
            comparisonBoolean: Bool = true,
            lastPayloadText: String? = nil,
            lastPayloadNumber: Double? = nil,
            lastPayloadBoolean: Bool? = nil,
            lastResolvedValueSummary: String? = nil,
            lastEvaluationDebugSummary: String? = nil,
            lastEvaluationResult: Bool? = nil,
            lastEvaluatedAt: Date? = nil
        ) {
            self.id = id
            self.sourceKind = sourceKind
            self.operator = `operator`
            self.variableNodeId = variableNodeId
            self.comparisonText = comparisonText
            self.comparisonNumber = comparisonNumber
            self.comparisonBoolean = comparisonBoolean
            self.lastPayloadText = lastPayloadText
            self.lastPayloadNumber = lastPayloadNumber
            self.lastPayloadBoolean = lastPayloadBoolean
            self.lastResolvedValueSummary = lastResolvedValueSummary
            self.lastEvaluationDebugSummary = lastEvaluationDebugSummary
            self.lastEvaluationResult = lastEvaluationResult
            self.lastEvaluatedAt = lastEvaluatedAt
        }
    }

    struct VistaExternalDeviceConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var displayName: String
        var host: String
        var oscPort: UInt16
        var consoleTarget: String
        var isEnabled: Bool

        init(
            id: UUID = UUID(),
            displayName: String = "Vista 3",
            host: String = "127.0.0.1",
            oscPort: UInt16 = 8000,
            consoleTarget: String = "EX1",
            isEnabled: Bool = false
        ) {
            self.id = id
            self.displayName = displayName
            self.host = host
            self.oscPort = oscPort
            self.consoleTarget = consoleTarget
            self.isEnabled = isEnabled
        }
    }

    struct VistaNodeConfig: Identifiable, Codable, Equatable {
        enum CommandKind: String, Codable, CaseIterable {
            case play
            case back
            case skipForward
            case skipBack
            case gmFader

            var displayName: String {
                switch self {
                case .play:
                    return "Play"
                case .back:
                    return "Pause/Back"
                case .skipForward:
                    return "Skip Forward"
                case .skipBack:
                    return "Skip Back"
                case .gmFader:
                    return "GM Fader"
                }
            }
        }

        var id: UUID = UUID()
        var cuelistID: String
        var cuelistLabel: String
        var lastAutoGeneratedCuelistLabel: String
        var selectedDeviceID: UUID?
        var commandKind: CommandKind
        var gmFaderValue: Double
        var externalDeviceConfig: VistaExternalDeviceConfig

        init(
            id: UUID = UUID(),
            cuelistID: String = "900",
            cuelistLabel: String = "",
            lastAutoGeneratedCuelistLabel: String = "",
            selectedDeviceID: UUID? = nil,
            commandKind: CommandKind = .play,
            gmFaderValue: Double = 1.0,
            externalDeviceConfig: VistaExternalDeviceConfig = VistaExternalDeviceConfig()
        ) {
            self.id = id
            self.cuelistID = cuelistID
            self.cuelistLabel = cuelistLabel
            self.lastAutoGeneratedCuelistLabel = lastAutoGeneratedCuelistLabel
            self.selectedDeviceID = selectedDeviceID
            self.commandKind = commandKind
            self.gmFaderValue = gmFaderValue
            self.externalDeviceConfig = externalDeviceConfig
        }
    }

    struct KeystrokeTriggerConfig: Identifiable, Codable, Equatable {
        var id: UUID = UUID()
        var keyEquivalent: String
        var requiresCommand: Bool
        var requiresShift: Bool
        var requiresOption: Bool
        var requiresControl: Bool
        var allowsRepeat: Bool
        var cooldownSeconds: Double

        init(
            id: UUID = UUID(),
            keyEquivalent: String = "",
            requiresCommand: Bool = true,
            requiresShift: Bool = false,
            requiresOption: Bool = false,
            requiresControl: Bool = false,
            allowsRepeat: Bool = false,
            cooldownSeconds: Double = 0
        ) {
            self.id = id
            self.keyEquivalent = keyEquivalent
            self.requiresCommand = requiresCommand
            self.requiresShift = requiresShift
            self.requiresOption = requiresOption
            self.requiresControl = requiresControl
            self.allowsRepeat = allowsRepeat
            self.cooldownSeconds = cooldownSeconds
        }

        /// Whether the shortcut fires while a text field is being edited. Keys alone, or with
        /// only Shift or Option, type text there, so they'd fire on every keystroke.
        var firesWhileTyping: Bool { requiresCommand || requiresControl }
    }

    /// Per-tile graph layout, keyed by tileID.
    /// Per-node Send-All-Consoles action configuration, keyed by node UUID string.
    var sendAllConsolesActionConfigByNodeId: [String: SendAllConsolesActionConfig] = [:]

    /// Per-node OSC Send action configuration, keyed by node UUID string.
    var oscSendActionConfigByNodeId: [String: OSCSendActionConfig] = [:]

    /// Per-node Notify action configuration, keyed by node UUID string.
    var notifyActionConfigByNodeId: [String: NotifyActionConfig] = [:]

    /// Per-node LAN Notify action configuration, keyed by node UUID string.
    var lanNotifyActionConfigByNodeId: [String: LANNotifyActionConfig] = [:]

    /// Per-node in-app control action configuration, keyed by node UUID string.
    var appControlActionConfigByNodeId: [String: AppControlActionConfig] = [:]

    /// Per-node MIDI Send action configuration, keyed by node UUID string.
    var midiSendActionConfigByNodeId: [String: MIDISendActionConfig] = [:]

    /// Per-node ProPresenter trigger action configuration, keyed by node UUID string.
    var proPresenterTriggerActionConfigByNodeId: [String: ProPresenterTriggerActionConfig] = [:]
    var resolumeTriggerActionConfigByNodeId: [String: ResolumeTriggerActionConfig] = [:]
    var klangActionConfigByNodeId: [String: KLANGActionConfig] = [:]
    var musicActionConfigByNodeId: [String: MusicActionConfig] = [:]
    var companionActionConfigByNodeId: [String: CompanionActionConfig] = [:]
    var musicTriggerConfigByNodeId: [String: MusicPlayerTriggerConfig] = [:]

    /// Per-node Repeater configuration, keyed by node UUID string.
    var repeaterActionConfigByNodeId: [String: RepeaterActionConfig] = [:]

    /// Per-node Delay configuration, keyed by node UUID string.
    var delayActionConfigByNodeId: [String: DelayActionConfig] = [:]

    /// Per-console Qu action list, keyed by console node UUID string.
    var quConsoleActionsByNodeId: [String: [QuConsoleAction]] = [:]
    var standardConsoleActionsByNodeId: [String: [StandardConsoleAction]] = [:]

    /// Per-console DiGiCo action list, keyed by console node UUID string.
    var digicoConsoleActionsByNodeId: [String: [DiGiCoConsoleAction]] = [:]
    var digicoSnapshotMIDIActionsByNodeId: [String: [DiGiCoSnapshotMIDIAction]] = [:]

    /// Per-console-node trigger send bindings. Keyed by console node UUID string.
    var consoleTriggerSendConfigByNodeId: [String: ConsoleTriggerSendConfig] = [:]

    /// Per-console-node device association. Keyed by node UUID string.
    /// Maps a console graph node instance ID -> ExternalDeviceConfig.id.
    /// Absent entries (nodes created before this field existed) are resolved at the call site
    /// via SHA-256 derivation from the device UUID.
    var consoleDeviceIdByNodeId: [String: UUID] = [:]

    var tileLayouts: [UUID: TileGraphLayout] = [:]
    var hiddenNodeIds: [UUID] = []
    /// Manual People node source mode by nodeId ("pco" or "custom"). Default "pco".
    var peopleSourceByNodeId: [String: String] = [:]
    /// Deprecated: older files used a single on/off key list for module-group nodes.
    /// Keep for backward compatibility; new builds should prefer `moduleGroupNodeInstances`.
    var enabledModuleGroupKeys: [String] = []

    /// Graph-only module-group nodes that the user explicitly added in Graph view.
    /// Allows multiple instances of the same group (e.g. multiple People nodes).
    var moduleGroupNodeInstances: [ModuleGroupNodeInstance] = []

    /// Per-People-node team filter. Keyed by node UUID string for JSON compatibility.
    /// Missing/empty array means "All teams".
    var peopleTeamFiltersByNodeId: [String: [String]] = [:]

    /// Per-node custom people list for manual People nodes, keyed by node UUID string.
    var customPeopleByNodeId: [String: [CustomPeopleEntry]] = [:]

    /// Per-node roster source configuration, keyed by node UUID string.
    var rosterSourceConfigByNodeId: [String: RosterSourceConfig] = [:]

    /// Per-node console label source configuration, keyed by node UUID string.
    var consoleLabelSourceConfigByNodeId: [String: ConsoleLabelSourceConfig] = [:]

    /// Per-node wireless label source configuration, keyed by node UUID string.
    var wirelessLabelSourceConfigByNodeId: [String: WirelessLabelSourceConfig] = [:]

    /// Per-node static label source configuration, keyed by node UUID string.
    var staticLabelSourceConfigByNodeId: [String: StaticLabelSourceConfig] = [:]

    /// Per-node variable configuration, keyed by node UUID string.
    var variableNodeConfigByNodeId: [String: VariableNodeConfig] = [:]

    /// Per-node conditional branching configuration, keyed by node UUID string.
    var conditionNodeConfigByNodeId: [String: ConditionNodeConfig] = [:]

    /// Per-node Vista export configuration, keyed by node UUID string.
    var vistaNodeConfigByNodeId: [String: VistaNodeConfig] = [:]

    /// Per-node OSC Receive configuration, keyed by node UUID string.
    var oscReceiveConfigByNodeId: [String: OSCReceiveConfig] = [:]

    /// Per-node MIDI Receive configuration, keyed by node UUID string.
    var midiReceiveConfigByNodeId: [String: MIDIReceiveConfig] = [:]

    /// Per-node Keystroke trigger configuration, keyed by node UUID string.
    var keystrokeTriggerConfigByNodeId: [String: KeystrokeTriggerConfig] = [:]

    /// Per-node Time trigger configuration, keyed by node UUID string.
    var timeTriggerConfigByNodeId: [String: TimeTriggerConfig] = [:]

    /// Per-node dB Threshold trigger configuration, keyed by node UUID string.
    var dbThresholdConfigByNodeId: [String: DbThresholdTriggerConfig] = [:]

    /// Per-node Shure trigger configuration, keyed by node UUID string.
    var shureTriggerConfigByNodeId: [String: WirelessTriggerConfig] = [:]

    /// Per-node Sennheiser trigger configuration, keyed by node UUID string.
    var sennheiserTriggerConfigByNodeId: [String: WirelessTriggerConfig] = [:]

    /// Per-node Shure destination configuration, keyed by node UUID string.
    var shureSendActionConfigByNodeId: [String: ShureSendActionConfig] = [:]

    /// Per-node Sennheiser destination configuration, keyed by node UUID string.
    var sennheiserSendActionConfigByNodeId: [String: SennheiserSendActionConfig] = [:]

    /// Per-node Word Trigger configuration, keyed by node UUID string.
    var wordTriggerConfigByNodeId: [String: WordTriggerConfig] = [:]
    var pcoItemChangedConfigByNodeId: [String: PCOItemChangedTriggerConfig] = [:]
    var dawTransportTriggerConfigByNodeId: [String: DAWTransportTriggerConfig] = [:]
    var proPresenterTriggerConfigByNodeId: [String: ProPresenterTriggerConfig] = [:]
    var appStateTriggerConfigByNodeId: [String: AppStateTriggerConfig] = [:]
    var timecodeTriggerConfigByNodeId: [String: TimecodeTriggerConfig] = [:]
    var valueTriggerConfigByNodeId: [String: ValueTriggerConfig] = [:]
    var httpRequestActionConfigByNodeId: [String: HTTPRequestActionConfig] = [:]
    var setVariableActionConfigByNodeId: [String: SetVariableActionConfig] = [:]
    var smartLightActionConfigByNodeId: [String: SmartLightActionConfig] = [:]
    var toggleNodeConfigByNodeId: [String: ToggleNodeConfig] = [:]
    var counterNodeConfigByNodeId: [String: CounterNodeConfig] = [:]
    var sequenceNodeConfigByNodeId: [String: SequenceNodeConfig] = [:]
    var latchNodeConfigByNodeId: [String: LatchNodeConfig] = [:]
    var currentTimeSourceConfigByNodeId: [String: CurrentTimeSourceConfig] = [:]

    /// Stable mapping from a port identifier string -> owning node (tile or module-group node) UUID.
    ///
    /// Our `GraphLink` stores `fromPortId`/`toPortId` as `String` identifiers. To reliably determine which
    /// node a port belongs to (for things like "OSC Receive directly linked to a Console"), we persist
    /// this reverse index in the graph model.
    ///
    /// This is populated by the Graph UI when nodes/ports are rendered and updated whenever nodes are
    /// added/removed.
    var nodeIdByPortId: [String: UUID] = [:]

    /// Links between tile ports.
    var links: [GraphLink] = []

    /// Optional: user-visible name for multiple graphs per tab (future).
    var name: String? = nil

    /// The shared graph only: the tab whose Live Transcription node holds the rules that
    /// standalone Word Trigger nodes share (`GraphBoardTabs.wordTriggerConfigTabId`). Kept
    /// so reordering tabs doesn't change which rules those nodes show.
    var wordTriggerConfigTabId: UUID? = nil

    /// One entry of a saved list. Nil when this Relay can't read it, such as an action a newer
    /// Relay added, so that entry is dropped instead of the whole list.
    private struct Readable<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case tileLayouts
        case hiddenNodeIds
        case peopleSourceByNodeId
        case enabledModuleGroupKeys
        case moduleGroupNodeInstances
        case peopleTeamFiltersByNodeId
        case customPeopleByNodeId
        case rosterSourceConfigByNodeId
        case consoleLabelSourceConfigByNodeId
        case wirelessLabelSourceConfigByNodeId
        case staticLabelSourceConfigByNodeId
        case variableNodeConfigByNodeId
        case conditionNodeConfigByNodeId
        case vistaNodeConfigByNodeId
        case oscReceiveConfigByNodeId
        case midiReceiveConfigByNodeId
        case keystrokeTriggerConfigByNodeId
        case timeTriggerConfigByNodeId
        case dbThresholdConfigByNodeId
        case shureTriggerConfigByNodeId
        case sennheiserTriggerConfigByNodeId
        case shureSendActionConfigByNodeId
        case sennheiserSendActionConfigByNodeId
        case wordTriggerConfigByNodeId
        case pcoItemChangedConfigByNodeId
        case dawTransportTriggerConfigByNodeId
        case proPresenterTriggerConfigByNodeId
        case appStateTriggerConfigByNodeId
        case timecodeTriggerConfigByNodeId
        case valueTriggerConfigByNodeId
        case httpRequestActionConfigByNodeId
        case setVariableActionConfigByNodeId
        case smartLightActionConfigByNodeId
        case toggleNodeConfigByNodeId
        case counterNodeConfigByNodeId
        case sequenceNodeConfigByNodeId
        case latchNodeConfigByNodeId
        case currentTimeSourceConfigByNodeId
        case sendAllConsolesActionConfigByNodeId
        case oscSendActionConfigByNodeId
        case notifyActionConfigByNodeId
        case lanNotifyActionConfigByNodeId
        case appControlActionConfigByNodeId
        case midiSendActionConfigByNodeId
        case proPresenterTriggerActionConfigByNodeId
        case resolumeTriggerActionConfigByNodeId
        case klangActionConfigByNodeId
        case musicActionConfigByNodeId
        case companionActionConfigByNodeId
        case musicTriggerConfigByNodeId
        case repeaterActionConfigByNodeId
        case delayActionConfigByNodeId
        case quConsoleActionsByNodeId
        case standardConsoleActionsByNodeId
        case digicoConsoleActionsByNodeId
        case digicoSnapshotMIDIActionsByNodeId
        case consoleTriggerSendConfigByNodeId
        case consoleDeviceIdByNodeId
        case nodeIdByPortId
        case links
        case name
        case wordTriggerConfigTabId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.tileLayouts = try c.decodeIfPresent([UUID: TileGraphLayout].self, forKey: .tileLayouts) ?? [:]
        self.hiddenNodeIds = try c.decodeIfPresent([UUID].self, forKey: .hiddenNodeIds) ?? []
        self.peopleSourceByNodeId = try c.decodeIfPresent([String: String].self, forKey: .peopleSourceByNodeId) ?? [:]
        self.enabledModuleGroupKeys = try c.decodeIfPresent([String].self, forKey: .enabledModuleGroupKeys) ?? []
        self.moduleGroupNodeInstances = try c.decodeIfPresent([ModuleGroupNodeInstance].self, forKey: .moduleGroupNodeInstances) ?? []
        self.peopleTeamFiltersByNodeId = try c.decodeIfPresent([String: [String]].self, forKey: .peopleTeamFiltersByNodeId) ?? [:]
        self.customPeopleByNodeId = try c.decodeIfPresent([String: [CustomPeopleEntry]].self, forKey: .customPeopleByNodeId) ?? [:]
        self.rosterSourceConfigByNodeId = try c.decodeIfPresent([String: RosterSourceConfig].self, forKey: .rosterSourceConfigByNodeId) ?? [:]
        self.consoleLabelSourceConfigByNodeId = try c.decodeIfPresent([String: ConsoleLabelSourceConfig].self, forKey: .consoleLabelSourceConfigByNodeId) ?? [:]
        self.wirelessLabelSourceConfigByNodeId = try c.decodeIfPresent([String: WirelessLabelSourceConfig].self, forKey: .wirelessLabelSourceConfigByNodeId) ?? [:]
        self.staticLabelSourceConfigByNodeId = try c.decodeIfPresent([String: StaticLabelSourceConfig].self, forKey: .staticLabelSourceConfigByNodeId) ?? [:]
        self.variableNodeConfigByNodeId = try c.decodeIfPresent([String: VariableNodeConfig].self, forKey: .variableNodeConfigByNodeId) ?? [:]
        self.conditionNodeConfigByNodeId = try c.decodeIfPresent([String: ConditionNodeConfig].self, forKey: .conditionNodeConfigByNodeId) ?? [:]
        self.vistaNodeConfigByNodeId = try c.decodeIfPresent([String: VistaNodeConfig].self, forKey: .vistaNodeConfigByNodeId) ?? [:]
        self.oscReceiveConfigByNodeId = try c.decodeIfPresent([String: OSCReceiveConfig].self, forKey: .oscReceiveConfigByNodeId) ?? [:]
        self.midiReceiveConfigByNodeId = try c.decodeIfPresent([String: MIDIReceiveConfig].self, forKey: .midiReceiveConfigByNodeId) ?? [:]
        self.keystrokeTriggerConfigByNodeId = try c.decodeIfPresent([String: KeystrokeTriggerConfig].self, forKey: .keystrokeTriggerConfigByNodeId) ?? [:]
        self.timeTriggerConfigByNodeId = try c.decodeIfPresent([String: TimeTriggerConfig].self, forKey: .timeTriggerConfigByNodeId) ?? [:]
        self.dbThresholdConfigByNodeId = try c.decodeIfPresent([String: DbThresholdTriggerConfig].self, forKey: .dbThresholdConfigByNodeId) ?? [:]
        self.shureTriggerConfigByNodeId = try c.decodeIfPresent([String: WirelessTriggerConfig].self, forKey: .shureTriggerConfigByNodeId) ?? [:]
        self.sennheiserTriggerConfigByNodeId = try c.decodeIfPresent([String: WirelessTriggerConfig].self, forKey: .sennheiserTriggerConfigByNodeId) ?? [:]
        self.shureSendActionConfigByNodeId = try c.decodeIfPresent([String: ShureSendActionConfig].self, forKey: .shureSendActionConfigByNodeId) ?? [:]
        self.sennheiserSendActionConfigByNodeId = try c.decodeIfPresent([String: SennheiserSendActionConfig].self, forKey: .sennheiserSendActionConfigByNodeId) ?? [:]
        self.wordTriggerConfigByNodeId = try c.decodeIfPresent([String: WordTriggerConfig].self, forKey: .wordTriggerConfigByNodeId) ?? [:]
        self.pcoItemChangedConfigByNodeId = try c.decodeIfPresent([String: PCOItemChangedTriggerConfig].self, forKey: .pcoItemChangedConfigByNodeId) ?? [:]
        self.dawTransportTriggerConfigByNodeId = (try? c.decodeIfPresent([String: DAWTransportTriggerConfig].self, forKey: .dawTransportTriggerConfigByNodeId)) ?? [:]
        self.proPresenterTriggerConfigByNodeId = try c.decodeIfPresent([String: ProPresenterTriggerConfig].self, forKey: .proPresenterTriggerConfigByNodeId) ?? [:]
        self.appStateTriggerConfigByNodeId = try c.decodeIfPresent([String: AppStateTriggerConfig].self, forKey: .appStateTriggerConfigByNodeId) ?? [:]
        self.timecodeTriggerConfigByNodeId = (try? c.decodeIfPresent([String: TimecodeTriggerConfig].self, forKey: .timecodeTriggerConfigByNodeId)) ?? [:]
        self.valueTriggerConfigByNodeId = (try? c.decodeIfPresent([String: ValueTriggerConfig].self, forKey: .valueTriggerConfigByNodeId)) ?? [:]
        self.httpRequestActionConfigByNodeId = try c.decodeIfPresent([String: HTTPRequestActionConfig].self, forKey: .httpRequestActionConfigByNodeId) ?? [:]
        self.setVariableActionConfigByNodeId = try c.decodeIfPresent([String: SetVariableActionConfig].self, forKey: .setVariableActionConfigByNodeId) ?? [:]
        self.smartLightActionConfigByNodeId = try c.decodeIfPresent([String: SmartLightActionConfig].self, forKey: .smartLightActionConfigByNodeId) ?? [:]
        self.toggleNodeConfigByNodeId = try c.decodeIfPresent([String: ToggleNodeConfig].self, forKey: .toggleNodeConfigByNodeId) ?? [:]
        self.counterNodeConfigByNodeId = try c.decodeIfPresent([String: CounterNodeConfig].self, forKey: .counterNodeConfigByNodeId) ?? [:]
        self.sequenceNodeConfigByNodeId = try c.decodeIfPresent([String: SequenceNodeConfig].self, forKey: .sequenceNodeConfigByNodeId) ?? [:]
        self.latchNodeConfigByNodeId = try c.decodeIfPresent([String: LatchNodeConfig].self, forKey: .latchNodeConfigByNodeId) ?? [:]
        self.currentTimeSourceConfigByNodeId = try c.decodeIfPresent([String: CurrentTimeSourceConfig].self, forKey: .currentTimeSourceConfigByNodeId) ?? [:]
        self.sendAllConsolesActionConfigByNodeId = try c.decodeIfPresent([String: SendAllConsolesActionConfig].self, forKey: .sendAllConsolesActionConfigByNodeId) ?? [:]
        self.oscSendActionConfigByNodeId = try c.decodeIfPresent([String: OSCSendActionConfig].self, forKey: .oscSendActionConfigByNodeId) ?? [:]
        self.notifyActionConfigByNodeId = try c.decodeIfPresent([String: NotifyActionConfig].self, forKey: .notifyActionConfigByNodeId) ?? [:]
        self.lanNotifyActionConfigByNodeId = try c.decodeIfPresent([String: LANNotifyActionConfig].self, forKey: .lanNotifyActionConfigByNodeId) ?? [:]
        self.appControlActionConfigByNodeId = try c.decodeIfPresent([String: AppControlActionConfig].self, forKey: .appControlActionConfigByNodeId) ?? [:]
        self.midiSendActionConfigByNodeId = try c.decodeIfPresent([String: MIDISendActionConfig].self, forKey: .midiSendActionConfigByNodeId) ?? [:]
        self.proPresenterTriggerActionConfigByNodeId = try c.decodeIfPresent([String: ProPresenterTriggerActionConfig].self, forKey: .proPresenterTriggerActionConfigByNodeId) ?? [:]
        self.resolumeTriggerActionConfigByNodeId = try c.decodeIfPresent([String: ResolumeTriggerActionConfig].self, forKey: .resolumeTriggerActionConfigByNodeId) ?? [:]
        self.klangActionConfigByNodeId = try c.decodeIfPresent([String: KLANGActionConfig].self, forKey: .klangActionConfigByNodeId) ?? [:]
        self.musicActionConfigByNodeId = (try? c.decodeIfPresent([String: MusicActionConfig].self, forKey: .musicActionConfigByNodeId)) ?? [:]
        self.companionActionConfigByNodeId = ((try? c.decodeIfPresent([String: Readable<CompanionActionConfig>].self, forKey: .companionActionConfigByNodeId)) ?? [:]).compactMapValues(\.value)
        self.musicTriggerConfigByNodeId = (try? c.decodeIfPresent([String: MusicPlayerTriggerConfig].self, forKey: .musicTriggerConfigByNodeId)) ?? [:]
        self.repeaterActionConfigByNodeId = try c.decodeIfPresent([String: RepeaterActionConfig].self, forKey: .repeaterActionConfigByNodeId) ?? [:]
        self.delayActionConfigByNodeId = try c.decodeIfPresent([String: DelayActionConfig].self, forKey: .delayActionConfigByNodeId) ?? [:]
        self.quConsoleActionsByNodeId = try c.decodeIfPresent([String: [QuConsoleAction]].self, forKey: .quConsoleActionsByNodeId) ?? [:]
        self.standardConsoleActionsByNodeId = try c.decodeIfPresent([String: [StandardConsoleAction]].self, forKey: .standardConsoleActionsByNodeId) ?? [:]
        self.digicoConsoleActionsByNodeId = try c.decodeIfPresent([String: [DiGiCoConsoleAction]].self, forKey: .digicoConsoleActionsByNodeId) ?? [:]
        self.digicoSnapshotMIDIActionsByNodeId = (try? c.decodeIfPresent([String: [DiGiCoSnapshotMIDIAction]].self, forKey: .digicoSnapshotMIDIActionsByNodeId)) ?? [:]
        self.consoleTriggerSendConfigByNodeId = try c.decodeIfPresent([String: ConsoleTriggerSendConfig].self, forKey: .consoleTriggerSendConfigByNodeId) ?? [:]
        self.consoleDeviceIdByNodeId = try c.decodeIfPresent([String: UUID].self, forKey: .consoleDeviceIdByNodeId) ?? [:]
        self.nodeIdByPortId = try c.decodeIfPresent([String: UUID].self, forKey: .nodeIdByPortId) ?? [:]
        self.links = try c.decodeIfPresent([GraphLink].self, forKey: .links) ?? []
        self.name = try c.decodeIfPresent(String.self, forKey: .name)
        self.wordTriggerConfigTabId = try c.decodeIfPresent(UUID.self, forKey: .wordTriggerConfigTabId)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tileLayouts, forKey: .tileLayouts)
        try c.encode(hiddenNodeIds, forKey: .hiddenNodeIds)
        try c.encode(peopleSourceByNodeId, forKey: .peopleSourceByNodeId)
        try c.encode(enabledModuleGroupKeys, forKey: .enabledModuleGroupKeys)
        try c.encode(moduleGroupNodeInstances, forKey: .moduleGroupNodeInstances)
        try c.encode(peopleTeamFiltersByNodeId, forKey: .peopleTeamFiltersByNodeId)
        try c.encode(customPeopleByNodeId, forKey: .customPeopleByNodeId)
        try c.encode(rosterSourceConfigByNodeId, forKey: .rosterSourceConfigByNodeId)
        try c.encode(consoleLabelSourceConfigByNodeId, forKey: .consoleLabelSourceConfigByNodeId)
        try c.encode(wirelessLabelSourceConfigByNodeId, forKey: .wirelessLabelSourceConfigByNodeId)
        try c.encode(staticLabelSourceConfigByNodeId, forKey: .staticLabelSourceConfigByNodeId)
        try c.encode(variableNodeConfigByNodeId, forKey: .variableNodeConfigByNodeId)
        try c.encode(conditionNodeConfigByNodeId, forKey: .conditionNodeConfigByNodeId)
        try c.encode(vistaNodeConfigByNodeId, forKey: .vistaNodeConfigByNodeId)
        try c.encode(oscReceiveConfigByNodeId, forKey: .oscReceiveConfigByNodeId)
        try c.encode(midiReceiveConfigByNodeId, forKey: .midiReceiveConfigByNodeId)
        try c.encode(keystrokeTriggerConfigByNodeId, forKey: .keystrokeTriggerConfigByNodeId)
        try c.encode(timeTriggerConfigByNodeId, forKey: .timeTriggerConfigByNodeId)
        try c.encode(dbThresholdConfigByNodeId, forKey: .dbThresholdConfigByNodeId)
        try c.encode(shureTriggerConfigByNodeId, forKey: .shureTriggerConfigByNodeId)
        try c.encode(sennheiserTriggerConfigByNodeId, forKey: .sennheiserTriggerConfigByNodeId)
        try c.encode(shureSendActionConfigByNodeId, forKey: .shureSendActionConfigByNodeId)
        try c.encode(sennheiserSendActionConfigByNodeId, forKey: .sennheiserSendActionConfigByNodeId)
        try c.encode(wordTriggerConfigByNodeId, forKey: .wordTriggerConfigByNodeId)
        try c.encode(pcoItemChangedConfigByNodeId, forKey: .pcoItemChangedConfigByNodeId)
        try c.encode(dawTransportTriggerConfigByNodeId, forKey: .dawTransportTriggerConfigByNodeId)
        try c.encode(proPresenterTriggerConfigByNodeId, forKey: .proPresenterTriggerConfigByNodeId)
        try c.encode(appStateTriggerConfigByNodeId, forKey: .appStateTriggerConfigByNodeId)
        try c.encode(timecodeTriggerConfigByNodeId, forKey: .timecodeTriggerConfigByNodeId)
        try c.encode(valueTriggerConfigByNodeId, forKey: .valueTriggerConfigByNodeId)
        try c.encode(httpRequestActionConfigByNodeId, forKey: .httpRequestActionConfigByNodeId)
        try c.encode(setVariableActionConfigByNodeId, forKey: .setVariableActionConfigByNodeId)
        try c.encode(smartLightActionConfigByNodeId, forKey: .smartLightActionConfigByNodeId)
        try c.encode(toggleNodeConfigByNodeId, forKey: .toggleNodeConfigByNodeId)
        try c.encode(counterNodeConfigByNodeId, forKey: .counterNodeConfigByNodeId)
        try c.encode(sequenceNodeConfigByNodeId, forKey: .sequenceNodeConfigByNodeId)
        try c.encode(latchNodeConfigByNodeId, forKey: .latchNodeConfigByNodeId)
        try c.encode(currentTimeSourceConfigByNodeId, forKey: .currentTimeSourceConfigByNodeId)
        try c.encode(sendAllConsolesActionConfigByNodeId, forKey: .sendAllConsolesActionConfigByNodeId)
        try c.encode(oscSendActionConfigByNodeId, forKey: .oscSendActionConfigByNodeId)
        try c.encode(notifyActionConfigByNodeId, forKey: .notifyActionConfigByNodeId)
        try c.encode(lanNotifyActionConfigByNodeId, forKey: .lanNotifyActionConfigByNodeId)
        try c.encode(appControlActionConfigByNodeId, forKey: .appControlActionConfigByNodeId)
        try c.encode(midiSendActionConfigByNodeId, forKey: .midiSendActionConfigByNodeId)
        try c.encode(proPresenterTriggerActionConfigByNodeId, forKey: .proPresenterTriggerActionConfigByNodeId)
        try c.encode(resolumeTriggerActionConfigByNodeId, forKey: .resolumeTriggerActionConfigByNodeId)
        try c.encode(klangActionConfigByNodeId, forKey: .klangActionConfigByNodeId)
        try c.encode(musicActionConfigByNodeId, forKey: .musicActionConfigByNodeId)
        try c.encode(companionActionConfigByNodeId, forKey: .companionActionConfigByNodeId)
        try c.encode(musicTriggerConfigByNodeId, forKey: .musicTriggerConfigByNodeId)
        try c.encode(repeaterActionConfigByNodeId, forKey: .repeaterActionConfigByNodeId)
        try c.encode(delayActionConfigByNodeId, forKey: .delayActionConfigByNodeId)
        try c.encode(quConsoleActionsByNodeId, forKey: .quConsoleActionsByNodeId)
        try c.encode(standardConsoleActionsByNodeId, forKey: .standardConsoleActionsByNodeId)
        try c.encode(digicoConsoleActionsByNodeId, forKey: .digicoConsoleActionsByNodeId)
        try c.encode(digicoSnapshotMIDIActionsByNodeId, forKey: .digicoSnapshotMIDIActionsByNodeId)
        try c.encode(consoleTriggerSendConfigByNodeId, forKey: .consoleTriggerSendConfigByNodeId)
        try c.encode(consoleDeviceIdByNodeId, forKey: .consoleDeviceIdByNodeId)
        try c.encode(nodeIdByPortId, forKey: .nodeIdByPortId)
        try c.encode(links, forKey: .links)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(wordTriggerConfigTabId, forKey: .wordTriggerConfigTabId)
    }

    init(
        id: UUID = UUID(),
        tileLayouts: [UUID: TileGraphLayout] = [:],
        hiddenNodeIds: [UUID] = [],
        enabledModuleGroupKeys: [String] = [],
        moduleGroupNodeInstances: [ModuleGroupNodeInstance] = [],
        peopleTeamFiltersByNodeId: [String: [String]] = [:],
        customPeopleByNodeId: [String: [CustomPeopleEntry]] = [:],
        rosterSourceConfigByNodeId: [String: RosterSourceConfig] = [:],
        consoleLabelSourceConfigByNodeId: [String: ConsoleLabelSourceConfig] = [:],
        wirelessLabelSourceConfigByNodeId: [String: WirelessLabelSourceConfig] = [:],
        staticLabelSourceConfigByNodeId: [String: StaticLabelSourceConfig] = [:],
        variableNodeConfigByNodeId: [String: VariableNodeConfig] = [:],
        conditionNodeConfigByNodeId: [String: ConditionNodeConfig] = [:],
        vistaNodeConfigByNodeId: [String: VistaNodeConfig] = [:],
        oscReceiveConfigByNodeId: [String: OSCReceiveConfig] = [:],
        midiReceiveConfigByNodeId: [String: MIDIReceiveConfig] = [:],
        keystrokeTriggerConfigByNodeId: [String: KeystrokeTriggerConfig] = [:],
        timeTriggerConfigByNodeId: [String: TimeTriggerConfig] = [:],
        dbThresholdConfigByNodeId: [String: DbThresholdTriggerConfig] = [:],
        shureTriggerConfigByNodeId: [String: WirelessTriggerConfig] = [:],
        sennheiserTriggerConfigByNodeId: [String: WirelessTriggerConfig] = [:],
        shureSendActionConfigByNodeId: [String: ShureSendActionConfig] = [:],
        sennheiserSendActionConfigByNodeId: [String: SennheiserSendActionConfig] = [:],
        wordTriggerConfigByNodeId: [String: WordTriggerConfig] = [:],
        pcoItemChangedConfigByNodeId: [String: PCOItemChangedTriggerConfig] = [:],
        proPresenterTriggerConfigByNodeId: [String: ProPresenterTriggerConfig] = [:],
        appStateTriggerConfigByNodeId: [String: AppStateTriggerConfig] = [:],
        httpRequestActionConfigByNodeId: [String: HTTPRequestActionConfig] = [:],
        setVariableActionConfigByNodeId: [String: SetVariableActionConfig] = [:],
        smartLightActionConfigByNodeId: [String: SmartLightActionConfig] = [:],
        toggleNodeConfigByNodeId: [String: ToggleNodeConfig] = [:],
        counterNodeConfigByNodeId: [String: CounterNodeConfig] = [:],
        sequenceNodeConfigByNodeId: [String: SequenceNodeConfig] = [:],
        latchNodeConfigByNodeId: [String: LatchNodeConfig] = [:],
        currentTimeSourceConfigByNodeId: [String: CurrentTimeSourceConfig] = [:],
        sendAllConsolesActionConfigByNodeId: [String: SendAllConsolesActionConfig] = [:],
        oscSendActionConfigByNodeId: [String: OSCSendActionConfig] = [:],
        notifyActionConfigByNodeId: [String: NotifyActionConfig] = [:],
        lanNotifyActionConfigByNodeId: [String: LANNotifyActionConfig] = [:],
        appControlActionConfigByNodeId: [String: AppControlActionConfig] = [:],
        midiSendActionConfigByNodeId: [String: MIDISendActionConfig] = [:],
        proPresenterTriggerActionConfigByNodeId: [String: ProPresenterTriggerActionConfig] = [:],
        resolumeTriggerActionConfigByNodeId: [String: ResolumeTriggerActionConfig] = [:],
        klangActionConfigByNodeId: [String: KLANGActionConfig] = [:],
        musicActionConfigByNodeId: [String: MusicActionConfig] = [:],
        companionActionConfigByNodeId: [String: CompanionActionConfig] = [:],
        musicTriggerConfigByNodeId: [String: MusicPlayerTriggerConfig] = [:],
        repeaterActionConfigByNodeId: [String: RepeaterActionConfig] = [:],
        delayActionConfigByNodeId: [String: DelayActionConfig] = [:],
        quConsoleActionsByNodeId: [String: [QuConsoleAction]] = [:],
        standardConsoleActionsByNodeId: [String: [StandardConsoleAction]] = [:],
        digicoConsoleActionsByNodeId: [String: [DiGiCoConsoleAction]] = [:],
        consoleTriggerSendConfigByNodeId: [String: ConsoleTriggerSendConfig] = [:],
        consoleDeviceIdByNodeId: [String: UUID] = [:],
        nodeIdByPortId: [String: UUID] = [:],
        links: [GraphLink] = [],
        name: String? = nil
    ) {
        self.id = id
        self.tileLayouts = tileLayouts
        self.hiddenNodeIds = hiddenNodeIds
        self.enabledModuleGroupKeys = enabledModuleGroupKeys
        self.moduleGroupNodeInstances = moduleGroupNodeInstances
        self.peopleTeamFiltersByNodeId = peopleTeamFiltersByNodeId
        self.customPeopleByNodeId = customPeopleByNodeId
        self.rosterSourceConfigByNodeId = rosterSourceConfigByNodeId
        self.consoleLabelSourceConfigByNodeId = consoleLabelSourceConfigByNodeId
        self.wirelessLabelSourceConfigByNodeId = wirelessLabelSourceConfigByNodeId
        self.staticLabelSourceConfigByNodeId = staticLabelSourceConfigByNodeId
        self.variableNodeConfigByNodeId = variableNodeConfigByNodeId
        self.conditionNodeConfigByNodeId = conditionNodeConfigByNodeId
        self.vistaNodeConfigByNodeId = vistaNodeConfigByNodeId
        self.oscReceiveConfigByNodeId = oscReceiveConfigByNodeId
        self.midiReceiveConfigByNodeId = midiReceiveConfigByNodeId
        self.keystrokeTriggerConfigByNodeId = keystrokeTriggerConfigByNodeId
        self.timeTriggerConfigByNodeId = timeTriggerConfigByNodeId
        self.dbThresholdConfigByNodeId = dbThresholdConfigByNodeId
        self.shureTriggerConfigByNodeId = shureTriggerConfigByNodeId
        self.sennheiserTriggerConfigByNodeId = sennheiserTriggerConfigByNodeId
        self.shureSendActionConfigByNodeId = shureSendActionConfigByNodeId
        self.sennheiserSendActionConfigByNodeId = sennheiserSendActionConfigByNodeId
        self.wordTriggerConfigByNodeId = wordTriggerConfigByNodeId
        self.pcoItemChangedConfigByNodeId = pcoItemChangedConfigByNodeId
        self.proPresenterTriggerConfigByNodeId = proPresenterTriggerConfigByNodeId
        self.appStateTriggerConfigByNodeId = appStateTriggerConfigByNodeId
        self.httpRequestActionConfigByNodeId = httpRequestActionConfigByNodeId
        self.setVariableActionConfigByNodeId = setVariableActionConfigByNodeId
        self.smartLightActionConfigByNodeId = smartLightActionConfigByNodeId
        self.toggleNodeConfigByNodeId = toggleNodeConfigByNodeId
        self.counterNodeConfigByNodeId = counterNodeConfigByNodeId
        self.sequenceNodeConfigByNodeId = sequenceNodeConfigByNodeId
        self.latchNodeConfigByNodeId = latchNodeConfigByNodeId
        self.currentTimeSourceConfigByNodeId = currentTimeSourceConfigByNodeId
        self.sendAllConsolesActionConfigByNodeId = sendAllConsolesActionConfigByNodeId
        self.oscSendActionConfigByNodeId = oscSendActionConfigByNodeId
        self.notifyActionConfigByNodeId = notifyActionConfigByNodeId
        self.lanNotifyActionConfigByNodeId = lanNotifyActionConfigByNodeId
        self.appControlActionConfigByNodeId = appControlActionConfigByNodeId
        self.midiSendActionConfigByNodeId = midiSendActionConfigByNodeId
        self.proPresenterTriggerActionConfigByNodeId = proPresenterTriggerActionConfigByNodeId
        self.resolumeTriggerActionConfigByNodeId = resolumeTriggerActionConfigByNodeId
        self.klangActionConfigByNodeId = klangActionConfigByNodeId
        self.musicActionConfigByNodeId = musicActionConfigByNodeId
        self.companionActionConfigByNodeId = companionActionConfigByNodeId
        self.musicTriggerConfigByNodeId = musicTriggerConfigByNodeId
        self.repeaterActionConfigByNodeId = repeaterActionConfigByNodeId
        self.delayActionConfigByNodeId = delayActionConfigByNodeId
        self.quConsoleActionsByNodeId = quConsoleActionsByNodeId
        self.standardConsoleActionsByNodeId = standardConsoleActionsByNodeId
        self.digicoConsoleActionsByNodeId = digicoConsoleActionsByNodeId
        self.consoleTriggerSendConfigByNodeId = consoleTriggerSendConfigByNodeId
        self.consoleDeviceIdByNodeId = consoleDeviceIdByNodeId
        self.nodeIdByPortId = nodeIdByPortId
        self.links = links
        self.name = name
    }
}

/// A directed connection between two ports.
/// Ports are identified by stable string IDs (derived from tile kind/modules).
struct GraphLink: Identifiable, Codable, Equatable {
    var id: UUID = UUID()

    var fromTileId: UUID
    var fromPortId: String

    var toTileId: UUID
    var toPortId: String

    var kind: LinkKind
    var isEnabled: Bool

    /// Optional label for display/debug.
    var label: String?

    init(
        id: UUID = UUID(),
        fromTileId: UUID,
        fromPortId: String,
        toTileId: UUID,
        toPortId: String,
        kind: LinkKind,
        isEnabled: Bool = true,
        label: String? = nil
    ) {
        self.id = id
        self.fromTileId = fromTileId
        self.fromPortId = fromPortId
        self.toTileId = toTileId
        self.toPortId = toPortId
        self.kind = kind
        self.isEnabled = isEnabled
        self.label = label
    }
}

enum LinkKind: String, Codable, CaseIterable {
    /// Data/value flows (e.g. PersonName -> ConsoleChannelName).
    case patch
    /// Identity mapping (e.g. PCO Position -> Person tile).
    case identity
    /// Event/trigger automation (e.g. PCO CurrentItemChanged -> Console Snapshot Fire).
    case automation
}

// MARK: - Graph events

/// External events that can cause graph evaluation.
/// This stays very small; most of the work is handled by the runtime.
enum GraphEvent: Equatable {
    /// User explicitly requests apply (button press or OSC inbound).
    case apply

    /// Apply only for a specific console device.
    case applyForConsole(externalDeviceId: UUID)

    /// A PCO current item changed (rundown follow).
    case pcoCurrentItemChanged(itemId: String?, title: String?)
}

extension DashboardGraph {
    /// Group key of the Timecode trigger node (`timecodeTriggerConfigByNodeId`). It contains
    /// "time", so checks for the Time trigger must rule it out first.
    static let timecodeTriggerGroupKey = "moduleGroup.timecodeTrigger"
    /// Group key of the Value trigger node (`valueTriggerConfigByNodeId`).
    static let valueTriggerGroupKey = "moduleGroup.valueTrigger"
    /// Group key of the DAW Transport trigger node (`dawTransportTriggerConfigByNodeId`).
    static let dawTransportTriggerGroupKey = "moduleGroup.dawTransportTrigger"
}
