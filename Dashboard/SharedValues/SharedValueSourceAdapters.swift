import Foundation
import Combine

struct SharedValueWirelessSnapshot: Equatable {
    var batteryPercent: Int?
    var rf: Double?
    var audio: Double?
    var connected: Bool
}

private struct WirelessChannelKey: Hashable {
    let deviceID: UUID
    let channel: Int
}

@MainActor
final class SharedValueWirelessAdapter {
    private let store: SharedValueStore
    private let shureSnapshot: (UUID, Int) -> SharedValueWirelessSnapshot?
    private let sennheiserSnapshot: (UUID, Int) -> SharedValueWirelessSnapshot?
    /// The wireless values, as of a membership generation. Bindings never change after a
    /// value is created, so this only needs rebuilding when values are added or removed,
    /// instead of walking every value (often thousands) twice a second.
    private var wirelessValuesCache: (generation: Int, values: [(id: UUID, binding: SharedValueBinding)])?

    /// Whether any value is bound to a wireless channel.
    var hasWirelessValues: Bool { !wirelessValues().isEmpty }

    private func wirelessValues() -> [(id: UUID, binding: SharedValueBinding)] {
        let generation = store.membershipGeneration
        if let cache = wirelessValuesCache, cache.generation == generation { return cache.values }
        let values = store.snapshot.values.compactMap { value -> (id: UUID, binding: SharedValueBinding)? in
            switch value.binding {
            case .shure, .sennheiser: (value.id, value.binding)
            default: nil
            }
        }
        wirelessValuesCache = (generation, values)
        return values
    }

    init(
        store: SharedValueStore = .shared,
        shureSnapshot: @escaping (UUID, Int) -> SharedValueWirelessSnapshot?,
        sennheiserSnapshot: @escaping (UUID, Int) -> SharedValueWirelessSnapshot?
    ) {
        self.store = store
        self.shureSnapshot = shureSnapshot
        self.sennheiserSnapshot = sennheiserSnapshot
    }

    func refresh(now: Date = Date()) async {
        // Collect every wireless reading first and apply them in one batch: per-value store
        // writes each re-sorted and re-published the whole snapshot (many times per tick).
        var updates: [SharedValueWirelessUpdate] = []
        // Each channel backs four values (battery, RF, audio, connected): read it once per pass
        // instead of four service lookups and reports.
        var shureReadings: [WirelessChannelKey: SharedValueWirelessSnapshot?] = [:]
        var sennheiserReadings: [WirelessChannelKey: SharedValueWirelessSnapshot?] = [:]
        for value in wirelessValues() {
            let snapshot: SharedValueWirelessSnapshot?
            let field: WirelessSharedValueField
            switch value.binding {
            case let .shure(deviceID, channel, bindingField):
                let key = WirelessChannelKey(deviceID: deviceID, channel: channel)
                if let cached = shureReadings[key] {
                    snapshot = cached
                } else {
                    snapshot = shureSnapshot(deviceID, channel)
                    shureReadings[key] = .some(snapshot)
                }
                field = bindingField
            case let .sennheiser(deviceID, channel, bindingField):
                let key = WirelessChannelKey(deviceID: deviceID, channel: channel)
                if let cached = sennheiserReadings[key] {
                    snapshot = cached
                } else {
                    snapshot = sennheiserSnapshot(deviceID, channel)
                    sennheiserReadings[key] = .some(snapshot)
                }
                field = bindingField
            default:
                continue
            }

            guard let snapshot else {
                updates.append(.disconnected(id: value.id))
                continue
            }
            if !snapshot.connected && field != .connected {
                updates.append(.disconnected(id: value.id))
                continue
            }
            let payload: SharedValuePayload?
            switch field {
            case .batteryPercent: payload = snapshot.batteryPercent.map { .number(Double($0)) }
            case .rf: payload = snapshot.rf.map(SharedValuePayload.number)
            case .audio: payload = snapshot.audio.map(SharedValuePayload.number)
            case .connected: payload = .boolean(snapshot.connected)
            }
            if let payload {
                updates.append(.value(id: value.id, payload: payload))
            } else if field != .connected {
                updates.append(.stale(id: value.id))
            }
        }
        guard !updates.isEmpty else { return }
        await store.applyWirelessUpdates(updates, at: now)
    }
}

@MainActor
final class SharedValueOSCAdapter {
    private let store: SharedValueStore

    init(store: SharedValueStore = .shared) { self.store = store }

    func receive(address: String, text: String?, number: Double?, boolean: Bool?, at date: Date = Date()) async {
        let observed: SharedValuePayload = number.map(SharedValuePayload.number)
            ?? boolean.map(SharedValuePayload.boolean)
            ?? text.map(SharedValuePayload.text)
            ?? .payload("")
        await store.observeOSC(address: address, payload: observed, at: date)
        for value in store.snapshot.values {
            guard case let .osc(boundAddress, payloadType) = value.binding, boundAddress == address else { continue }
            let payload: SharedValuePayload? = switch payloadType {
            case .number: number.map(SharedValuePayload.number)
            case .boolean: boolean.map(SharedValuePayload.boolean)
            case .text: text.map(SharedValuePayload.text)
            case .payload: text.map(SharedValuePayload.payload)
            }
            if let payload { _ = await store.update(id: value.id, payload: payload, at: date) }
        }
    }
}

@MainActor
final class SharedValueTriggerAdapter {
    private let store: SharedValueStore

    init(store: SharedValueStore = .shared) { self.store = store }

    func receive(triggerID: UUID, text: String?, number: Double?, boolean: Bool?, address: String? = nil, at date: Date = Date()) async {
        if let text { await store.observeTrigger(triggerID: triggerID, field: "text", payload: .text(text), at: date) }
        if let number { await store.observeTrigger(triggerID: triggerID, field: "number", payload: .number(number), at: date) }
        if let boolean { await store.observeTrigger(triggerID: triggerID, field: "boolean", payload: .boolean(boolean), at: date) }
        var fields: [String: Any] = [:]
        if let text { fields["text"] = text }
        if let number { fields["number"] = number }
        if let boolean { fields["boolean"] = boolean }
        if let address { fields["address"] = address }
        if !fields.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8) {
            await store.observeTrigger(triggerID: triggerID, field: "data", payload: .payload(json), at: date)
        }
    }
}

/// The names a document mentions, remembered per tab. Reading names means encoding a tab to
/// text and scanning every character, which on a big board took a fifth of the main thread
/// whenever any tab changed (an edit, a tab switch). Only tabs that changed are read again.
/// A running automation's results (a Counter step, a variable value) aren't references, so a
/// tab whose only change is one of those isn't read again either.
struct SharedValueReferenceIndex {
    private struct Entry<Source: Equatable> {
        /// What the caller passed last time: an unchanged tab matches here in O(1) while its
        /// arrays and strings still share storage.
        var source: Source
        /// The same without automation results, for telling a result change from an edit.
        var stripped: Source
        var names: Set<String>
    }

    private var tabEntries: [UUID: Entry<DashboardTab>] = [:]
    private var graphEntry: Entry<DashboardGraph?>?
    private var expressions: [String]?
    private var expressionNames: Set<String> = []
    private var combined: Set<String>?

    /// How many tabs or graphs were encoded and scanned so far (for tests).
    private(set) var reads = 0

    /// The names in `tabs`, `universalGraph` and `expressions`; `isNew` is false when they're
    /// the same as last time.
    mutating func names(
        tabs: [DashboardTab],
        universalGraph: DashboardGraph?,
        expressions: [String]
    ) -> (names: Set<String>, isNew: Bool) {
        var changed = false
        var seen = Set<UUID>()
        for tab in tabs {
            seen.insert(tab.id)
            if let entry = tabEntries[tab.id], entry.source == tab { continue }
            var stripped = tab
            stripped.graph = tab.graph.map(SharedValueWirelessUsage.withoutAutomationResults)
            if var entry = tabEntries[tab.id], entry.stripped == stripped {
                entry.source = tab
                tabEntries[tab.id] = entry
                continue
            }
            let names = read(stripped)
            if tabEntries[tab.id]?.names != names { changed = true }
            tabEntries[tab.id] = Entry(source: tab, stripped: stripped, names: names)
        }
        if tabEntries.count != seen.count {
            tabEntries = tabEntries.filter { seen.contains($0.key) }
            changed = true
        }

        if graphEntry == nil || graphEntry?.source != universalGraph {
            let stripped = universalGraph.map(SharedValueWirelessUsage.withoutAutomationResults)
            if var entry = graphEntry, entry.stripped == stripped {
                entry.source = universalGraph
                graphEntry = entry
            } else {
                var names = Set<String>()
                if let stripped { names = read(stripped) }
                if graphEntry?.names != names { changed = true }
                graphEntry = Entry(source: universalGraph, stripped: stripped, names: names)
            }
        }

        if expressions != self.expressions {
            self.expressions = expressions
            var names = Set<String>()
            for expression in expressions {
                names.formUnion(SharedValueWirelessUsage.referencedNames(in: expression))
            }
            if names != expressionNames { changed = true }
            expressionNames = names
        }

        if let combined, !changed { return (combined, false) }
        var all = expressionNames.union(graphEntry?.names ?? [])
        for entry in tabEntries.values { all.formUnion(entry.names) }
        let isNew = all != combined
        combined = all
        return (all, isNew)
    }

    private mutating func read<T: Encodable>(_ value: T) -> Set<String> {
        reads += 1
        return Self.names(in: value)
    }

    private static func names<T: Encodable>(in value: T) -> Set<String> {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return [] }
        return SharedValueWirelessUsage.referencedNames(in: text)
    }
}

/// Decides which wireless receivers shared values need connected. Relay suggests a value for
/// every channel's battery, RF, audio and connected state; keeping every receiver live for
/// values nothing reads costs a connection and a meter stream per receiver. A wireless value
/// counts as used when someone made it (custom), or when its name appears in the document:
/// a tile, an automation, or a computed value's expression.
enum SharedValueWirelessUsage {
    /// Names a document mentions: every run of letters, digits and underscores (how
    /// `#{name}` tokens appear), plus the normalized contents of `{...}` tokens so a token
    /// typed with other spacing or case still counts.
    static func referencedNames(in text: String) -> Set<String> {
        var names = Set<String>()
        var word = ""
        var braceContent: String?
        func flushWord() {
            if !word.isEmpty { names.insert(word.lowercased()) }
            word = ""
        }
        for character in text {
            if character.isLetter || character.isNumber || character == "_" {
                word.append(character)
            } else {
                flushWord()
            }
            if character == "{" {
                braceContent = ""
            } else if character == "}" {
                if let content = braceContent { insertTokenName(content, into: &names) }
                braceContent = nil
            } else if braceContent != nil {
                braceContent?.append(character)
                if (braceContent?.count ?? 0) > 200 { braceContent = nil }
            }
        }
        flushWord()
        return names
    }

    private static func insertTokenName(_ content: String, into names: inout Set<String>) {
        var raw = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") { raw.removeFirst() }
        if raw.lowercased().hasPrefix("shared:") { raw = String(raw.dropFirst("shared:".count)) }
        let name = normalizeSharedValueName(String(raw.split(separator: ".").first ?? ""))
        if !name.isEmpty { names.insert(name) }
    }

    static func isUsed(_ value: SharedValue, referencedNames: Set<String>) -> Bool {
        !value.isSuggested || referencedNames.contains(value.name)
    }

    /// Shure receivers with at least one used value.
    static func shureDeviceIDs(values: [SharedValue], referencedNames: Set<String>) -> Set<UUID> {
        Set(values.compactMap { value -> UUID? in
            let device: UUID?
            if case let .shure(deviceID, _, _) = value.binding {
                device = deviceID
            } else {
                device = SharedValueCatalog.onlineDevice(of: value.binding).flatMap { $0.kind == "shure" ? $0.id : nil }
            }
            guard let device, isUsed(value, referencedNames: referencedNames) else { return nil }
            return device
        })
    }

    static func needsSennheiser(values: [SharedValue], referencedNames: Set<String>) -> Bool {
        values.contains { value in
            if case .sennheiser = value.binding { return isUsed(value, referencedNames: referencedNames) }
            guard SharedValueCatalog.onlineDevice(of: value.binding)?.kind == "sennheiser" else { return false }
            return isUsed(value, referencedNames: referencedNames)
        }
    }

    /// Text that can mention a value: the tabs (tiles and per-tab automations), the
    /// universal automation graph, and every computed value's expression.
    static func referenceText(tabs: [DashboardTab], universalGraph: DashboardGraph?, values: [SharedValue]) -> String {
        let encoder = JSONEncoder()
        // Same document, same text: without sorted keys the order can change between runs,
        // and `SharedValueReferenceNamesCache` would read it again for nothing.
        encoder.outputFormatting = .sortedKeys
        var parts: [String] = []
        let tabs = tabs.map { tab -> DashboardTab in
            guard let graph = tab.graph else { return tab }
            var tab = tab
            tab.graph = withoutAutomationResults(graph)
            return tab
        }
        if let data = try? encoder.encode(tabs), let text = String(data: data, encoding: .utf8) {
            parts.append(text)
        }
        if let universalGraph = universalGraph.map(withoutAutomationResults),
           let data = try? encoder.encode(universalGraph),
           let text = String(data: data, encoding: .utf8) {
            parts.append(text)
        }
        for value in values {
            if case let .computed(expression, _) = value.binding { parts.append(expression) }
        }
        return parts.joined(separator: "\n")
    }

    /// The graph without what running automations write back (the fields
    /// `GraphAutomationRuntime` merges into the document): a Counter step or a variable's new
    /// value isn't a reference to a shared value, and leaving them out keeps the text the same
    /// while an automation runs, so it isn't read for names again.
    static func withoutAutomationResults(_ graph: DashboardGraph) -> DashboardGraph {
        var graph = graph
        for key in graph.counterNodeConfigByNodeId.keys { graph.counterNodeConfigByNodeId[key]?.currentCount = 0 }
        for key in graph.toggleNodeConfigByNodeId.keys { graph.toggleNodeConfigByNodeId[key]?.currentState = false }
        for key in graph.sequenceNodeConfigByNodeId.keys { graph.sequenceNodeConfigByNodeId[key]?.currentStep = 0 }
        for key in graph.latchNodeConfigByNodeId.keys { graph.latchNodeConfigByNodeId[key]?.isEnabled = true }
        for key in graph.variableNodeConfigByNodeId.keys {
            graph.variableNodeConfigByNodeId[key]?.currentTextValue = nil
            graph.variableNodeConfigByNodeId[key]?.currentNumberValue = nil
            graph.variableNodeConfigByNodeId[key]?.currentBooleanValue = nil
            graph.variableNodeConfigByNodeId[key]?.lastUpdatedAt = nil
            graph.variableNodeConfigByNodeId[key]?.sourceNodeId = nil
        }
        for key in graph.conditionNodeConfigByNodeId.keys {
            graph.conditionNodeConfigByNodeId[key]?.lastPayloadText = nil
            graph.conditionNodeConfigByNodeId[key]?.lastPayloadNumber = nil
            graph.conditionNodeConfigByNodeId[key]?.lastPayloadBoolean = nil
            graph.conditionNodeConfigByNodeId[key]?.lastResolvedValueSummary = nil
            graph.conditionNodeConfigByNodeId[key]?.lastEvaluationDebugSummary = nil
            graph.conditionNodeConfigByNodeId[key]?.lastEvaluationResult = nil
            graph.conditionNodeConfigByNodeId[key]?.lastEvaluatedAt = nil
        }
        return graph
    }
}

/// Which values Relay may remove on its own. Sources such as Planning Center create a
/// value per person and position for every plan a tab shows, so without pruning the
/// file only grows (thousands of values, almost all stale), and every pass over the
/// values pays for them.
///
/// The values file is shared by every dashboard while only the open one is known here.
/// Whether a value is used can only be judged against the document that owns it, so the
/// automatic prune only considers values whose key names a tab, tile, module or device
/// in the open document. Everything else (another dashboard's Planning Center tab, say)
/// is left for a Relay that has that dashboard open. Among the values it may judge, age
/// is the test, and a removed value comes back, under the same name, the next time its
/// source reports it.
enum SharedValuePruning {
    /// A value that hasn't updated in this long is removed (if nothing uses it).
    static let maxStaleAge: TimeInterval = 14 * 24 * 60 * 60

    /// What `SharedValueSourceCoordinator` removes, given the open document. Empty until
    /// tabs have loaded, so an empty document can never make every value look unused.
    ///
    /// `onlyOwnedByOpenDocument` limits removal to values whose owner (see `ownerID(ofKey:)`)
    /// appears in the open document. The automatic prune always passes true.
    static func removableIDs(
        values: [SharedValue],
        openTabs tabs: [DashboardTab],
        universalGraph: DashboardGraph?,
        now: Date,
        ignoringAge: Bool = false,
        onlyOwnedByOpenDocument: Bool = true
    ) -> [UUID] {
        guard !tabs.isEmpty else { return [] }
        let text = SharedValueWirelessUsage.referenceText(tabs: tabs, universalGraph: universalGraph, values: values)
        return removableIDs(
            values: values,
            referencedNames: SharedValueWirelessUsage.referencedNames(in: text),
            ownerIDsInOpenDocument: onlyOwnedByOpenDocument ? uuids(in: text) : nil,
            now: now,
            ignoringAge: ignoringAge
        )
    }

    /// Values to remove: ones Relay suggested (never ones the user made), from the system
    /// catalog, currently stale, not mentioned by name in `referencedNames` (the open
    /// dashboard's tiles, automations and computed values), and not updated for
    /// `maxStaleAge`. When `ownerIDsInOpenDocument` is given, a value must also be owned
    /// by one of those ids: one owned by something else may be used by another dashboard,
    /// which this process can't see. Pass `ignoringAge` to drop the age test (the manual
    /// "Remove Stale Variables" action).
    static func removableIDs(
        values: [SharedValue],
        referencedNames: Set<String>,
        ownerIDsInOpenDocument: Set<UUID>? = nil,
        now: Date,
        ignoringAge: Bool = false
    ) -> [UUID] {
        values.compactMap { value -> UUID? in
            guard value.isSuggested, value.status == .stale,
                  case let .system(key) = value.binding,
                  !referencedNames.contains(value.name) else { return nil }
            if let ownerIDsInOpenDocument {
                guard let owner = ownerID(ofKey: key), ownerIDsInOpenDocument.contains(owner) else { return nil }
            }
            if ignoringAge { return value.id }
            guard let updated = value.lastUpdatedAt,
                  now.timeIntervalSince(updated) >= maxStaleAge else { return nil }
            return value.id
        }
    }

    /// The tab, tile, module, device or sync group a catalog key belongs to: its second
    /// segment (`planningcenter:<tab>:…`, `roster:<tab>:…`, `propresenter:<module>:…`,
    /// `transcription:<tile>:…`, `console:<device>:…`). Nil for keys with no owner, such as
    /// `clock:time`.
    static func ownerID(ofKey key: String) -> UUID? {
        let parts = key.split(separator: ":", maxSplits: 2)
        guard parts.count > 1 else { return nil }
        return UUID(uuidString: String(parts[1]))
    }

    /// Every UUID written in `text` (the open document's JSON), in either case.
    static func uuids(in text: String) -> Set<UUID> {
        var result = Set<UUID>()
        var token = ""
        func flush() {
            if token.utf8.count == 36, let id = UUID(uuidString: token) { result.insert(id) }
            token = ""
        }
        for character in text {
            if character == "-" || character.isHexDigit {
                token.append(character)
            } else {
                flush()
            }
        }
        flush()
        return result
    }
}

@MainActor
final class SharedValueSourceCoordinator {
    static let shared = SharedValueSourceCoordinator()

    private var refreshTask: Task<Void, Never>?
    private var oscCancellable: AnyCancellable?
    private var triggerCancellable: AnyCancellable?
    private var deviceCancellable: AnyCancellable?
    private var sennheiserChannelCountCancellable: AnyCancellable?
    private var transcriptionCancellable: AnyCancellable?
    private var tabs: [DashboardTab] = []
    /// The open dashboard's tabs, as last handed over by the root view.
    var openTabs: [DashboardTab] { tabs }
    /// The open dashboard's universal automation graph, if it has one.
    var openUniversalGraph: DashboardGraph? { universalGraph }
    /// Names of the tabs this computer joined from another computer's sync group, by tab id.
    /// Rebuilt when tabs change; the Variables window reads it for every value it shows.
    private(set) var syncedTabNamesByID: [UUID: String] = [:]
    var syncedTabIDs: Set<UUID> { Set(tabs.filter { $0.syncGroupID != nil && !$0.syncIsOwner }.map(\.id)) }
    private var disconnectedGroupIDs: Set<String> = []
    private var transcriptionPayloads: [UUID: TranscriptOutputPayload] = [:]
    private let wirelessConsumerID = UUID()
    private var universalGraph: DashboardGraph?
    /// Names the document mentions; nil when tabs, the universal graph or computed
    /// expressions changed and the next reconcile must rescan.
    private var referencedNames: Set<String>?
    /// Names per tab, so a change to one tab (or a running automation's Counter step) doesn't
    /// read the whole document again.
    private var referenceIndex = SharedValueReferenceIndex()
    private var lastComputedExpressions: [String] = []
    /// Shure receivers this coordinator put into Live mode, so it can release them.
    private var liveShureDeviceIDs: Set<UUID> = []
    /// The catalog's stable observations and the inputs they were built from. Rebuilt only
    /// when tabs, devices or disconnected sync groups change (array comparisons are
    /// immediate while the arrays are untouched), and handed to the store with a generation
    /// so it can skip re-applying them.
    private var stableCatalog: (
        tabs: [DashboardTab],
        devices: [ExternalDeviceConfig],
        disconnectedGroupIDs: Set<String>,
        klangChannels: [KLANGChannelValuesInput],
        generation: Int,
        observations: [SharedValueCatalogObservation]
    )?
    /// Membership generation `lastComputedExpressions` was read at.
    private var computedExpressionsGeneration: Int?
    /// Moves whenever `referencedNames` is rebuilt.
    private var referencedNamesVersion = 0
    /// Which receivers shared values use, as of a membership generation and names version.
    private var wirelessUsageCache: (generation: Int, namesVersion: Int, shureDeviceIDs: Set<UUID>, needsSennheiser: Bool)?
    /// Which receivers used variables need, as last worked out. Reading it starts nothing.
    var wirelessUsage: (shureDeviceIDs: Set<UUID>, needsSennheiser: Bool)? {
        wirelessUsageCache.map { ($0.shureDeviceIDs, $0.needsSennheiser) }
    }
    /// Shure services by device, so the 2×/s refresh doesn't resolve each device's endpoint
    /// again for every channel. Cleared when devices change, and every few seconds in case
    /// a service was re-keyed some other way.
    private var shureServicesByDeviceID: [UUID: ShureWirelessService] = [:]
    private var shureServicesCachedAt = Date.distantPast
    private static let shureServiceCacheLifetime: TimeInterval = 5

    private func shureService(for deviceID: UUID, now: Date = Date()) -> ShureWirelessService {
        if now.timeIntervalSince(shureServicesCachedAt) > Self.shureServiceCacheLifetime {
            shureServicesByDeviceID.removeAll(keepingCapacity: true)
            shureServicesCachedAt = now
        }
        if let service = shureServicesByDeviceID[deviceID] { return service }
        let service = ShureWirelessService.shared(for: deviceID)
        shureServicesByDeviceID[deviceID] = service
        return service
    }

    private func stableCatalogObservations(
        devices: [ExternalDeviceConfig],
        klangChannels: [KLANGChannelValuesInput] = []
    ) -> (observations: [SharedValueCatalogObservation], generation: Int) {
        if let cached = stableCatalog,
           cached.tabs == tabs,
           cached.devices == devices,
           cached.disconnectedGroupIDs == disconnectedGroupIDs,
           cached.klangChannels == klangChannels {
            return (cached.observations, cached.generation)
        }
        let observations = SharedValueCatalog.stableObservations(
            tabs: tabs, devices: devices, disconnectedGroupIDs: disconnectedGroupIDs
        ) + klangChannels.flatMap(SharedValueCatalog.klangChannelObservations)
        let generation = (stableCatalog?.generation ?? 0) + 1
        stableCatalog = (tabs, devices, disconnectedGroupIDs, klangChannels, generation, observations)
        return (observations, generation)
    }

    func updateTabs(_ tabs: [DashboardTab], disconnectedGroupIDs: Set<String>) {
        if tabs != self.tabs {
            referencedNames = nil
            syncedTabNamesByID = Self.syncedTabNames(in: tabs)
        }
        self.tabs = tabs
        self.disconnectedGroupIDs = disconnectedGroupIDs
    }

    func updateUniversalGraph(_ graph: DashboardGraph?) {
        guard graph != universalGraph else { return }
        universalGraph = graph
        referencedNames = nil
    }

    func syncedTabName(for value: SharedValue) -> String? {
        Self.syncedTabName(for: value, in: syncedTabNamesByID)
    }

    /// The joined tab a roster or Planning Center value belongs to, from `syncedTabNamesByID`.
    nonisolated static func syncedTabName(for value: SharedValue, in names: [UUID: String]) -> String? {
        guard !names.isEmpty, case let .system(key) = value.binding else { return nil }
        let prefix: Substring
        if key.hasPrefix("roster:") { prefix = "roster:" }
        else if key.hasPrefix("planningcenter:") { prefix = "planningcenter:" }
        else { return nil }
        let rest = key.dropFirst(prefix.count)
        let idText = rest.prefix { $0 != ":" }
        guard let tabID = UUID(uuidString: String(idText)) else { return nil }
        return names[tabID]
    }

    nonisolated static func syncedTabNames(in tabs: [DashboardTab]) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for tab in tabs where tab.syncGroupID != nil && !tab.syncIsOwner && names[tab.id] == nil {
            names[tab.id] = tab.name
        }
        return names
    }

    func syncedComputerName(for value: SharedValue) -> String? {
        guard case let .system(key) = value.binding else { return nil }
        let parts = key.split(separator: ":")
        guard parts.count > 1 else { return nil }
        let tab: DashboardTab?
        switch parts[0] {
        case "computer": tab = tabs.first { $0.syncGroupID == String(parts[1]) }
        case "roster", "planningcenter":
            guard let tabID = UUID(uuidString: String(parts[1])) else { return nil }
            tab = tabs.first { $0.id == tabID && $0.syncGroupID != nil && !$0.syncIsOwner }
        default: return nil
        }
        guard let tab else { return nil }
        return tab.syncOwnerDeviceName.isEmpty ? "Unknown computer" : tab.syncOwnerDeviceName
    }

    func tabName(for id: UUID) -> String? {
        tabs.first(where: { $0.id == id })?.name
    }

    /// Where a tile, or a module inside one, is in the open dashboard.
    func tileLocation(for id: UUID) -> (tileName: String?, tabName: String)? {
        for tab in tabs {
            guard let tile = tab.tiles.first(where: { $0.id == id || $0.modules?.contains { $0.id == id } == true }) else { continue }
            let name = tile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return (name.isEmpty ? nil : name, tab.name)
        }
        return nil
    }

    func start() {
        guard refreshTask == nil else { return }
        let store = SharedValueStore.shared
        // Only reads connections Relay already has, for the online values.
        ConnectionHealthCenter.shared.start()
        Task { await store.syncSuggestedWirelessValues(devices: ExternalDevicesStore.shared.devices) }
        deviceCancellable = ExternalDevicesStore.shared.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                self?.shureServicesByDeviceID.removeAll()
                Task { await store.syncSuggestedWirelessValues(devices: devices) }
            }
        // A Spectera's channel count is only known once it reports, so re-sync then too.
        sennheiserChannelCountCancellable = ExternalDevicesStore.shared.$sennheiserReportedChannelCount
            .dropFirst()
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { _ in
                Task { await store.syncSuggestedWirelessValues(devices: ExternalDevicesStore.shared.devices) }
            }
        let adapter = SharedValueWirelessAdapter(
            shureSnapshot: { [weak self] deviceID, channel in
                let service = self?.shureService(for: deviceID) ?? ShureWirelessService.shared(for: deviceID)
                return SharedValueWirelessSnapshot(
                    batteryPercent: service.standardReportBatteryPercentage(for: channel),
                    rf: service.standardReportRfBarCount(for: channel).map(Double.init),
                    audio: service.liveAudioLevel(for: channel),
                    connected: service.isConnected
                )
            },
            sennheiserSnapshot: { deviceID, channel in
                let service = SennheiserWirelessService.shared
                let snapshot = service.channelsByDevice[deviceID]?.first { $0.channelIndex == channel }
                return SharedValueWirelessSnapshot(
                    batteryPercent: snapshot?.batteryPercent,
                    rf: snapshot?.rfLevel01,
                    audio: snapshot?.audioLevel01,
                    connected: service.connectionStateByDevice[deviceID] == .connected
                )
            }
        )
        refreshTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                await store.markStaleOSCValues()
                let statuses = ProPresenterModulePlugin.sharedService.stateByModuleID.mapValues(\.status)
                let klangHub = KLANGProcessorHub.shared
                let klangSources = ExternalDevicesStore.shared.devices.compactMap { device -> KLANGSharedValueSource? in
                    guard let snapshot = klangHub.snapshot(for: device.id) else { return nil }
                    return KLANGSharedValueSource(
                        deviceID: device.id, deviceName: device.name, snapshot: snapshot,
                        mixLevelsDB: klangHub.client(for: device.id)?.meters.mixLevelsDB ?? []
                    )
                }
                let live = SharedValueCatalog.liveObservations(
                    now: Date(), clockFormats: ClockFormatPreferences.load(),
                    proPresenterStatuses: statuses, transcriptionPayloads: transcriptionPayloads,
                    klangSources: klangSources,
                    // Only once something uses the player, so a Relay that never plays music
                    // gets no music values.
                    music: MusicPlayerHub.all.filter(\.isMonitoring).map { ($0.app, $0.snapshot) },
                    pcoLiveSources: self.pcoLiveSources(),
                    // Only once something else started the timecode service: reading it here
                    // must not open MIDI on its own.
                    midiTimecode: TimecodeService.hasStarted
                        ? TimecodeService.shared.router.reading(forSourceID: nil, nowNs: TimecodeHostClock.nowNs())
                        : nil,
                    companion: CompanionProfilesStore.shared.profiles.compactMap { profile in
                        CompanionMonitor.shared.readings[profile.id].map { (profile, $0) }
                    }
                )
                let stable = self.stableCatalogObservations(
                    devices: ExternalDevicesStore.shared.devices,
                    klangChannels: klangSources.map(KLANGChannelValuesInput.init)
                )
                let dawLive = SharedValueCatalog.dawTransportObservations(DAWTransportStatusBoard.shared.statuses)
                let online = SharedValueCatalog.onlineObservations(ConnectionHealthCenter.shared.entries)
                await store.syncCatalog(live + dawLive + online, stable: stable.observations, stableGeneration: stable.generation)
                await store.recomputeComputedValues()
                await self.pruneIfDue()
                if adapter.hasWirelessValues {
                    reconcileWirelessServices()
                    await adapter.refresh()
                    try? await Task.sleep(for: .milliseconds(500))
                } else {
                    reconcileWirelessServices()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            self?.refreshTask = nil
        }
        transcriptionCancellable = NotificationCenter.default.publisher(for: .liveTranscriptionDidPublish)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let tileID = note.userInfo?["tileId"] as? UUID,
                      let payload = note.userInfo?["payload"] as? TranscriptOutputPayload else { return }
                self?.transcriptionPayloads[tileID] = payload
            }
        let oscAdapter = SharedValueOSCAdapter()
        oscCancellable = NotificationCenter.default.publisher(for: .oscReceivePacketDidArrive)
            .receive(on: RunLoop.main)
            .sink { note in
                let info = note.userInfo ?? [:]
                guard let address = info["address"] as? String else { return }
                Task { @MainActor in
                    await oscAdapter.receive(
                        address: address,
                        text: info["payloadText"] as? String,
                        number: info["payloadNumber"] as? Double,
                        boolean: info["payloadBoolean"] as? Bool
                    )
                }
            }
        let triggerAdapter = SharedValueTriggerAdapter()
        triggerCancellable = NotificationCenter.default.publisher(for: TriggerNodeNotifications.fired)
            .receive(on: RunLoop.main)
            .sink { note in
                guard let triggerID = note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID else { return }
                Task { @MainActor in
                    await triggerAdapter.receive(
                        triggerID: triggerID,
                        text: note.userInfo?[TriggerNodeUserInfoKeys.payloadText] as? String,
                        number: note.userInfo?[TriggerNodeUserInfoKeys.payloadNumber] as? Double,
                        boolean: note.userInfo?[TriggerNodeUserInfoKeys.payloadBoolean] as? Bool,
                        address: note.userInfo?[TriggerNodeUserInfoKeys.address] as? String
                    )
                }
            }
    }

    /// LIVE state for each tab whose plan something on this computer follows.
    private func pcoLiveSources(now: Date = Date()) -> [PCOLiveSharedValueSource] {
        let live = PCOLiveStatusService.shared
        guard !live.states.isEmpty else { return [] }
        var sources: [PCOLiveSharedValueSource] = []
        for tab in tabs {
            guard let serviceTypeID = tab.serviceTypeID, let planID = tab.planID else { continue }
            let key = PCOLiveStatusService.key(serviceTypeID: serviceTypeID, planID: planID)
            guard let state = live.state(for: key) else { continue }
            let lastSuccess = live.lastSuccessAt[key] ?? .distantPast
            sources.append(PCOLiveSharedValueSource(
                tabID: tab.id,
                tabName: tab.name,
                state: state,
                outline: live.outline(for: key),
                isFresh: now.timeIntervalSince(lastSuccess) < PCOLiveStatusService.failureInterval * 2,
                serverClockOffset: PCOClient.serverClockOffset
            ))
        }
        return sources
    }

    private func reconcileWirelessServices() {
        let isLive = UserDefaults.standard.bool(forKey: "dashboard_live_mode_enabled")
        let values = SharedValueStore.shared.snapshot.values
        let names = currentReferencedNames(values: values)
        let generation = SharedValueStore.shared.membershipGeneration
        let usage: (shureDeviceIDs: Set<UUID>, needsSennheiser: Bool)
        if let cache = wirelessUsageCache, cache.generation == generation, cache.namesVersion == referencedNamesVersion {
            usage = (cache.shureDeviceIDs, cache.needsSennheiser)
        } else {
            usage = (
                SharedValueWirelessUsage.shureDeviceIDs(values: values, referencedNames: names),
                SharedValueWirelessUsage.needsSennheiser(values: values, referencedNames: names)
            )
            wirelessUsageCache = (generation, referencedNamesVersion, usage.shureDeviceIDs, usage.needsSennheiser)
        }
        let shureDeviceIDs = isLive ? usage.shureDeviceIDs : []
        for deviceID in shureDeviceIDs {
            let service = shureService(for: deviceID)
            service.setLiveModeEnabled(true)
            service.setOverviewConsumerVisible(wirelessConsumerID, visible: true)
        }
        // Release receivers no longer needed (Live mode off, or their values went unused),
        // unless a tile still uses them.
        for deviceID in liveShureDeviceIDs.subtracting(shureDeviceIDs) {
            let service = shureService(for: deviceID)
            service.setOverviewConsumerVisible(wirelessConsumerID, visible: false)
            if !isLive || !service.hasConsumers {
                service.setLiveModeEnabled(false)
            }
        }
        liveShureDeviceIDs = shureDeviceIDs
        if usage.needsSennheiser {
            SennheiserWirelessService.shared.setLiveModeEnabled(isLive)
        }
    }

    /// When the next automatic prune may run. The first waits a few minutes so the catalog
    /// has refreshed every value that loaded as stale but is still live.
    private var nextPruneAt = Date().addingTimeInterval(5 * 60)
    private static let pruneInterval: TimeInterval = 60 * 60

    /// Stale values `SharedValuePruning` would remove now. Empty until tabs have loaded,
    /// so an empty document can never make every value look unused.
    func removableStaleValueIDs(ignoringAge: Bool = false, now: Date = Date()) -> [UUID] {
        SharedValuePruning.removableIDs(
            values: SharedValueStore.shared.snapshot.values,
            openTabs: tabs,
            universalGraph: universalGraph,
            now: now,
            ignoringAge: ignoringAge,
            // The manual action is confirmed by the user and lists what it will remove.
            onlyOwnedByOpenDocument: !ignoringAge
        )
    }

    /// Removes unused stale values. Returns how many were removed.
    @discardableResult
    func pruneStaleValues(ignoringAge: Bool = false) async -> Int {
        await SharedValueStore.shared.delete(ids: removableStaleValueIDs(ignoringAge: ignoringAge))
    }

    private func pruneIfDue(now: Date = Date()) async {
        guard now >= nextPruneAt else { return }
        nextPruneAt = now.addingTimeInterval(Self.pruneInterval)
        await pruneStaleValues()
    }

    private func currentReferencedNames(values: [SharedValue]) -> Set<String> {
        // Expressions live in bindings, which never change after creation: rescan them only
        // when values were added or removed.
        let generation = SharedValueStore.shared.membershipGeneration
        if computedExpressionsGeneration != generation {
            computedExpressionsGeneration = generation
            let expressions = values.compactMap { value -> String? in
                if case let .computed(expression, _) = value.binding { return expression }
                return nil
            }
            if expressions != lastComputedExpressions {
                lastComputedExpressions = expressions
                referencedNames = nil
            }
        }
        if let referencedNames { return referencedNames }
        let read = referenceIndex.names(tabs: tabs, universalGraph: universalGraph, expressions: lastComputedExpressions)
        referencedNames = read.names
        if read.isNew { referencedNamesVersion += 1 }
        return read.names
    }
}
