import Foundation
import Observation

protocol SharedValueStorage: Sendable {
    func load() async -> Data?
    func save(_ data: Data) async
}

actor InMemorySharedValueStorage: SharedValueStorage {
    private var data: Data?

    func load() -> Data? { data }
    func save(_ data: Data) { self.data = data }
}

/// Stores shared values in a JSON file in Application Support.
///
/// They used to live in `UserDefaults`. Live values (wireless battery/RF/audio, clocks) change
/// constantly, so the store persisted every ~5 s, and every `UserDefaults` write notifies every
/// `@AppStorage` in the app: views that use `@AppStorage`, including the whole Automation graph,
/// re-rendered every 5 s for nothing.
actor FileSharedValueStorage: SharedValueStorage {
    /// The previous `UserDefaults` key. Also what `PreviousRelayImporter` writes on import.
    static let legacyDefaultsKey = "relay_shared_values_v1"

    private let fileURL: URL?
    private let defaults: UserDefaults
    private var lastSaved: Data?

    init(fileURL: URL? = FileSharedValueStorage.defaultFileURL(), defaults: UserDefaults = .standard) {
        self.fileURL = fileURL
        self.defaults = defaults
    }

    /// Where unit test runs keep their values instead: one file per test process.
    static let testRunFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("RelayTestSharedValues", isDirectory: true)

    /// Whether this process is the copy of Relay that Xcode launches to host unit tests.
    /// Xcode sets these in that copy's environment, including each parallel clone's.
    nonisolated static func isTestHost(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]
            .contains { environment[$0] != nil }
    }

    /// Whether this process was launched to record Learn Relay clips.
    nonisolated static func isTutorialCaptureRun(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains("-RelayTutorialCapture")
    }

    static func defaultFileURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        // Unit tests run inside a copy of Relay, which would otherwise load and rewrite the
        // real values file every dashboard on this Mac shares. Each test process gets its own.
        if isTestHost(environment: environment) {
            return testRunFolder.appendingPathComponent("SharedValues-\(getpid()).json")
        }
        // Learn Relay clip capture runs (Tools/TutorialCapture) play on a sample dashboard and
        // must not touch the values this Mac's real dashboards share.
        if isTutorialCaptureRun() {
            return testRunFolder.appendingPathComponent("SharedValues-capture-\(getpid()).json")
        }
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return support.appendingPathComponent("Relay", isDirectory: true)
            .appendingPathComponent("SharedValues.json")
    }

    func load() -> Data? {
        // Values in the legacy key (an older build, or an import from the previous Relay applied
        // at launch) take precedence: move them into the file and clear the key, so a later
        // import is picked up again.
        if let legacy = defaults.data(forKey: Self.legacyDefaultsKey) {
            if write(legacy) {
                defaults.removeObject(forKey: Self.legacyDefaultsKey)
            }
            return legacy
        }
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        lastSaved = data
        return data
    }

    func save(_ data: Data) {
        guard data != lastSaved else { return }
        _ = write(data)
    }

    @discardableResult
    private func write(_ data: Data) -> Bool {
        guard let fileURL else { return false }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            lastSaved = data
            return true
        } catch {
            print("[SharedValues] Failed to save \(fileURL.path): \(error)")
            return false
        }
    }
}

enum SharedValueValidationError: Error, Equatable {
    case emptyName
    case invalidName(String)
    case duplicateName(String)
    case missingValue(UUID)
}

/// One reading from a wireless refresh pass, applied in a batch by `SharedValueStore`.
enum SharedValueWirelessUpdate: Sendable {
    case value(id: UUID, payload: SharedValuePayload)
    case disconnected(id: UUID)
    case stale(id: UUID)
}

struct SharedValueSnapshot: Sendable, Equatable {
    var values: [SharedValue]
    var recentOSCAddresses: [OSCAddressObservation] = []
    var recentTriggerValues: [TriggerValueObservation] = []

    static let empty = SharedValueSnapshot(values: [])
}

/// A snapshot the registry hands out because something changed since the last one.
struct SharedValueSnapshotChange: Sendable {
    var snapshot: SharedValueSnapshot
    /// False when the only differences are `lastUpdatedAt` refreshes.
    var contentChanged: Bool
    /// Moves whenever a value is added or removed (see `SharedValueRegistry`).
    var membershipGeneration: Int
    /// Increases with every change handed out, so a late arrival can't replace a newer one.
    var sequence: Int
}

actor SharedValueRegistry {
    private let storage: any SharedValueStorage
    private var valuesByID: [UUID: SharedValue] = [:]
    /// Value ids in name order. `snapshot()` runs on every refresh tick; re-sorting 1,000+
    /// values by name (Unicode string comparison) each time was most of the idle CPU. Names
    /// never change after creation, so the order only goes stale when values are added or
    /// removed, which `sortedValues()` detects (count differs, or a cached id is gone).
    private var sortedIDsCache: [UUID]?
    /// Bumped whenever a value is added or removed. Bindings never change after creation, so
    /// the binding indexes below only need rebuilding when this moves.
    private var membershipGeneration = 0
    private var systemIDByKeyCache: (generation: Int, index: [String: UUID])?
    private var oscIDsCache: (generation: Int, ids: [UUID])?
    private var recentOSCAddresses: [OSCAddressObservation] = []
    private var recentTriggerValues: [TriggerValueObservation] = []
    /// What changed since the last `takeChange`. Tracked as values are written, so the
    /// store no longer compares every value of two snapshots on the main thread each pass
    /// to find out (twice: once for any change, again for timestamp-only ones).
    private var contentChanged = false
    private var timestampsChanged = false
    private var changeSequence = 0
    /// Computed values and every value's id by name, rebuilt when membership moves.
    private var computedIndexCache: (generation: Int, computedIDs: [UUID], idByName: [String: UUID])?
    /// The last full sync of the rarely changing observations: their keys and value ids.
    private var stableCatalogCache: (generation: Int, membershipGeneration: Int, keys: Set<String>, ids: Set<UUID>)?
    /// Catalog keys of the system values that are live: the only ones a pass can mark
    /// stale. Usually a small part of the system values (most are stale history), so
    /// checking these instead of every system value saves hashing thousands of keys a pass.
    private var liveSystemKeyByID: [UUID: String] = [:]

    init(storage: any SharedValueStorage = FileSharedValueStorage()) {
        self.storage = storage
    }

    /// Stores `value`, noting whether that changed what readers see or only `lastUpdatedAt`.
    private func put(_ value: SharedValue) {
        if let old = valuesByID[value.id] {
            guard old != value else { return }
            var probe = old
            probe.lastUpdatedAt = value.lastUpdatedAt
            if probe == value { timestampsChanged = true } else { contentChanged = true }
        } else {
            contentChanged = true
            membershipGeneration += 1
        }
        valuesByID[value.id] = value
        noteLiveSystemStatus(value)
    }

    private func noteLiveSystemStatus(_ value: SharedValue) {
        guard case let .system(key) = value.binding else { return }
        if value.status == .live {
            liveSystemKeyByID[value.id] = key
        } else {
            liveSystemKeyByID.removeValue(forKey: value.id)
        }
    }

    /// The snapshot, if anything changed since the last call; nil otherwise. Changes that
    /// only refresh `lastUpdatedAt` are handed out only when `includingTimestampOnly`, and
    /// stay pending until then.
    func takeChange(includingTimestampOnly: Bool) -> SharedValueSnapshotChange? {
        guard contentChanged || (timestampsChanged && includingTimestampOnly) else { return nil }
        changeSequence += 1
        let change = SharedValueSnapshotChange(
            snapshot: snapshot(),
            contentChanged: contentChanged,
            membershipGeneration: membershipGeneration,
            sequence: changeSequence
        )
        contentChanged = false
        timestampsChanged = false
        return change
    }

    func load() async {
        guard let data = await storage.load(),
              let values = try? JSONDecoder().decode([SharedValue].self, from: data) else {
            return
        }
        valuesByID = Dictionary(uniqueKeysWithValues: values.map { original in
            var value = original
            if value.status == .live && value.binding != .manual {
                value.markStale()
            }
            return (value.id, value)
        })
        liveSystemKeyByID = [:]
        for value in valuesByID.values { noteLiveSystemStatus(value) }
        membershipGeneration += 1
        contentChanged = true
    }

    func create(name: String, binding: SharedValueBinding) throws -> SharedValue {
        let normalized = normalizeSharedValueName(name)
        try validateName(normalized, excluding: nil)
        let value = SharedValue(name: normalized, binding: binding)
        put(value)
        return value
    }

    /// Applies one catalog pass. Returns whether any value changed (including only its
    /// `lastUpdatedAt`).
    ///
    /// `stable` observations (tabs, rosters, Planning Center, devices) rarely change while
    /// `observations` (clocks, ProPresenter, transcription) change every pass. Pass a
    /// `stableGeneration` that moves whenever `stable` changes: while it and the set of
    /// values stay the same, `stable` is skipped instead of re-applied value by value.
    /// Those values keep the `lastUpdatedAt` of their last real change.
    @discardableResult
    func syncCatalog(
        _ observations: [SharedValueCatalogObservation],
        stable: [SharedValueCatalogObservation] = [],
        stableGeneration: Int? = nil,
        at date: Date = Date()
    ) -> Bool {
        let before = (contentChanged, timestampsChanged)
        contentChanged = false
        timestampsChanged = false
        defer {
            contentChanged = contentChanged || before.0
            timestampsChanged = timestampsChanged || before.1
        }
        let skipStable = stableGeneration != nil
            && stableCatalogCache?.generation == stableGeneration
            && stableCatalogCache?.membershipGeneration == membershipGeneration
        let liveKeys = Set(observations.map(\.key))
        apply(observations, at: date)
        // System values with no observation this pass go stale. Only live ones can, and
        // `liveSystemKeyByID` lists just those.
        var goneStale: [UUID] = []
        if skipStable, let cache = stableCatalogCache {
            // Every stable value counts as observed (unchanged).
            for (id, key) in liveSystemKeyByID where !liveKeys.contains(key) && !cache.ids.contains(id) {
                goneStale.append(id)
            }
        } else {
            let stableKeys = Set(stable.map(\.key))
            apply(stable, at: date)
            for (id, key) in liveSystemKeyByID where !liveKeys.contains(key) && !stableKeys.contains(key) {
                goneStale.append(id)
            }
            if let stableGeneration {
                let index = systemValueIndex()
                let ids = Set(stableKeys.compactMap { index[$0] })
                stableCatalogCache = (stableGeneration, membershipGeneration, stableKeys, ids)
            }
        }
        for id in goneStale { markStaleIfLive(id) }
        // A pass that created values (new live observations) moved membership: note the
        // stable values against the new membership so the next pass can skip them again.
        if let stableGeneration, stableCatalogCache?.generation == stableGeneration {
            stableCatalogCache?.membershipGeneration = membershipGeneration
        }
        return contentChanged || timestampsChanged
    }

    private func markStaleIfLive(_ id: UUID) {
        guard var value = valuesByID[id], value.status == .live else { return }
        value.markStale()
        put(value)
    }

    private func apply(_ observations: [SharedValueCatalogObservation], at date: Date) {
        // Index system values by key once instead of scanning every value per observation.
        var systemIDByKey = systemValueIndex()
        for observation in observations {
            let binding = SharedValueBinding.system(key: observation.key)
            let existing = systemIDByKey[observation.key].flatMap { valuesByID[$0] }
            let value = existing ?? createSuggested(baseName: observation.name, binding: binding)
            if existing == nil { systemIDByKey[observation.key] = value.id }
            var updated = value
            updated.origin = .suggested
            if observation.status == .live {
                updated.apply(payload: observation.payload, at: date)
            } else {
                if updated.payload != observation.payload {
                    updated.payload = observation.payload
                    updated.lastUpdatedAt = date
                }
                updated.status = observation.status
            }
            put(updated)
        }
    }

    /// Re-evaluates computed values. Returns whether any value changed.
    @discardableResult
    func recomputeComputedValues() -> Bool {
        // Names and bindings never change after creation, so this index only goes stale
        // when values are added or removed; it used to be rebuilt over every value each pass.
        let index: (generation: Int, computedIDs: [UUID], idByName: [String: UUID])
        if let cache = computedIndexCache, cache.generation == membershipGeneration {
            index = cache
        } else {
            var idByName: [String: UUID] = [:]
            var computedIDs: [UUID] = []
            for (id, value) in valuesByID {
                idByName[value.name] = id
                if case .computed = value.binding { computedIDs.append(id) }
            }
            index = (membershipGeneration, computedIDs, idByName)
            computedIndexCache = index
        }
        let computedIDs = index.computedIDs
        let idByName = index.idByName
        guard !computedIDs.isEmpty else { return false }
        var changed = false
        var visiting: Set<UUID> = []
        var completed: Set<UUID> = []
        func evaluate(_ id: UUID) -> SharedValuePayload? {
            guard let value = valuesByID[id] else { return nil }
            guard case let .computed(expression, type) = value.binding else { return value.payload }
            if completed.contains(id) { return value.payload }
            guard visiting.insert(id).inserted else { return nil }
            let payload = SharedValueExpression.evaluate(expression, type: type) { name in
                guard let dependencyID = idByName[normalizeSharedValueName(name)] else { return nil }
                return evaluate(dependencyID)
            }
            visiting.remove(id)
            completed.insert(id)
            var updated = value
            if let payload { _ = updated.apply(payload: payload, at: Date()) }
            else { updated.payload = nil; updated.status = .neverReceived }
            if updated != value { changed = true }
            put(updated)
            return payload
        }
        for id in computedIDs { _ = evaluate(id) }
        return changed
    }

    func createSuggested(baseName: String, binding: SharedValueBinding) -> SharedValue {
        if let existing = valuesByID.values.first(where: { $0.binding == binding }) {
            return existing
        }
        let base = normalizeSharedValueName(baseName).isEmpty ? "value" : normalizeSharedValueName(baseName)
        var candidate = base
        var suffix = 2
        while valuesByID.values.contains(where: { $0.name == candidate }) {
            candidate = "\(base)_\(suffix)"
            suffix += 1
        }
        let value = SharedValue(name: candidate, binding: binding)
        put(value)
        return value
    }

    /// `sennheiserChannelCounts` comes from the main actor (ExternalDevicesStore), since a
    /// Spectera's count is only known from what it reported.
    func syncSuggestedWirelessValues(devices: [ExternalDeviceConfig], sennheiserChannelCounts: [UUID: Int] = [:]) -> Bool {
        var didChange = false
        for device in devices {
            let channelCount: Int
            let makeBinding: (Int, WirelessSharedValueField) -> SharedValueBinding
            switch device.kind {
            case .shureWireless:
                channelCount = device.effectiveShureChannelCount
                makeBinding = { .shure(deviceID: device.id, channel: $0, field: $1) }
            case .sennheiserWireless:
                channelCount = sennheiserChannelCounts[device.id] ?? device.sennheiserNetworkModel?.channelCount ?? 1
                makeBinding = { .sennheiser(deviceID: device.id, channel: $0, field: $1) }
            default:
                continue
            }
            let fields: [WirelessSharedValueField] = [.batteryPercent, .rf, .audio, .connected]
            for channel in 1...max(1, channelCount) {
                let channelName: String?
                if device.kind == .shureWireless {
                    channelName = device.shureChannelNames[channel]
                } else {
                    channelName = nil
                }
                for field in fields {
                    let binding = makeBinding(channel, field)
                    guard !valuesByID.values.contains(where: { $0.binding == binding }) else { continue }
                    let baseName = "\(device.name)_\(channelName ?? "ch_\(channel)")_\(field.variableName)"
                    let value = createSuggested(baseName: baseName, binding: binding)
                    put(SharedValue(
                        id: value.id,
                        name: value.name,
                        binding: value.binding,
                        origin: .suggested
                    ))
                    didChange = true
                }
            }
        }
        return didChange
    }

    @discardableResult
    func update(id: UUID, payload: SharedValuePayload, at date: Date = Date()) -> Bool {
        guard var value = valuesByID[id] else { return false }
        let changed = value.apply(payload: payload, at: date)
        put(value)
        return changed
    }

    func setManualValue(id: UUID, payload: SharedValuePayload) -> Bool {
        guard let value = valuesByID[id], value.binding == .manual else { return false }
        return update(id: id, payload: payload)
    }

    @discardableResult
    func markDisconnected(binding: SharedValueBinding) -> Bool {
        var changed = false
        for (id, var value) in valuesByID where value.binding == binding {
            guard value.status != .disconnected && value.status != .neverReceived else { continue }
            value.markDisconnected()
            put(value)
            changed = true
        }
        return changed
    }

    /// Applies one wireless refresh pass. Returns whether any value changed.
    func applyWirelessUpdates(_ updates: [SharedValueWirelessUpdate], at date: Date) -> Bool {
        var changed = false
        for update in updates {
            switch update {
            case let .value(id, payload):
                changed = self.update(id: id, payload: payload, at: date) || changed
            case let .disconnected(id):
                // By id: the binding-based variants scan every value per call.
                guard var value = valuesByID[id],
                      value.status != .disconnected && value.status != .neverReceived else { continue }
                value.markDisconnected()
                put(value)
                changed = true
            case let .stale(id):
                guard var value = valuesByID[id], value.status == .live else { continue }
                value.markStale()
                put(value)
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    func markStale(binding: SharedValueBinding) -> Bool {
        var changed = false
        for (id, var value) in valuesByID where value.binding == binding {
            guard value.status == .live else { continue }
            value.markStale()
            put(value)
            changed = true
        }
        return changed
    }

    func markStaleOSCValues(now: Date, timeout: TimeInterval = 30) -> Bool {
        var changed = false
        for id in oscIDs() {
            guard var value = valuesByID[id],
                  value.status == .live,
                  let lastUpdatedAt = value.lastUpdatedAt,
                  now.timeIntervalSince(lastUpdatedAt) >= timeout else { continue }
            value.markStale()
            put(value)
            changed = true
        }
        return changed
    }

    func value(named name: String) -> SharedValue? {
        let normalized = normalizeSharedValueName(name)
        return valuesByID.values.first { $0.name == normalized }
    }

    func value(id: UUID) -> SharedValue? { valuesByID[id] }

    /// Every value in name order.
    private func sortedValues() -> [SharedValue] {
        if let ids = sortedIDsCache, ids.count == valuesByID.count {
            var result: [SharedValue] = []
            result.reserveCapacity(ids.count)
            for id in ids {
                guard let value = valuesByID[id] else { break }
                result.append(value)
            }
            if result.count == ids.count { return result }
        }
        let sorted = valuesByID.values.sorted { $0.name < $1.name }
        sortedIDsCache = sorted.map(\.id)
        return sorted
    }

    func snapshot() -> SharedValueSnapshot {
        SharedValueSnapshot(
            values: sortedValues(),
            recentOSCAddresses: recentOSCAddresses,
            recentTriggerValues: recentTriggerValues
        )
    }

    func observeOSC(address: String, payload: SharedValuePayload, at date: Date = Date()) {
        recentOSCAddresses.removeAll { $0.address == address }
        recentOSCAddresses.insert(OSCAddressObservation(address: address, payload: payload, receivedAt: date), at: 0)
        recentOSCAddresses = Array(recentOSCAddresses.prefix(100))
        contentChanged = true
    }

    func observeTrigger(triggerID: UUID, field: String, payload: SharedValuePayload, at date: Date = Date()) {
        recentTriggerValues.removeAll { $0.triggerID == triggerID && $0.field == field }
        recentTriggerValues.insert(TriggerValueObservation(triggerID: triggerID, field: field, payload: payload, receivedAt: date), at: 0)
        recentTriggerValues = Array(recentTriggerValues.prefix(100))
        contentChanged = true
        let matchingIDs = valuesByID.compactMap { id, value -> UUID? in
            guard case let .triggerPayload(boundID, boundField, type) = value.binding,
                  boundID == triggerID, boundField == field, type == payload.valueType else { return nil }
            return id
        }
        for id in matchingIDs {
            _ = update(id: id, payload: payload, at: date)
        }
    }

    func bindings() -> [SharedValue] {
        sortedValues()
    }

    func delete(id: UUID) -> Bool {
        guard valuesByID.removeValue(forKey: id) != nil else { return false }
        liveSystemKeyByID.removeValue(forKey: id)
        membershipGeneration += 1
        contentChanged = true
        return true
    }

    /// Removes several values in one change. Returns how many were removed.
    func delete(ids: [UUID]) -> Int {
        var removed = 0
        for id in ids where valuesByID.removeValue(forKey: id) != nil {
            liveSystemKeyByID.removeValue(forKey: id)
            removed += 1
        }
        if removed > 0 {
            membershipGeneration += 1
            contentChanged = true
        }
        return removed
    }

    /// System values by catalog key. Built once per membership change instead of every
    /// refresh tick (which walked, copied and re-hashed 1,000+ values twice a second).
    private func systemValueIndex() -> [String: UUID] {
        if let cache = systemIDByKeyCache, cache.generation == membershipGeneration { return cache.index }
        var index: [String: UUID] = [:]
        for (id, value) in valuesByID {
            if case let .system(key) = value.binding { index[key] = id }
        }
        systemIDByKeyCache = (membershipGeneration, index)
        return index
    }

    private func oscIDs() -> [UUID] {
        if let cache = oscIDsCache, cache.generation == membershipGeneration { return cache.ids }
        let ids = valuesByID.compactMap { id, value -> UUID? in
            if case .osc = value.binding { return id }
            return nil
        }
        oscIDsCache = (membershipGeneration, ids)
        return ids
    }

    func persistNow() async {
        let values = sortedValues()
        guard let data = try? JSONEncoder().encode(values) else { return }
        await storage.save(data)
    }

    private func validateName(_ name: String, excluding id: UUID?) throws {
        guard !name.isEmpty else { throw SharedValueValidationError.emptyName }
        guard name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else {
            throw SharedValueValidationError.invalidName(name)
        }
        if valuesByID.values.contains(where: { $0.id != id && $0.name == name }) {
            throw SharedValueValidationError.duplicateName(name)
        }
    }
}

private extension WirelessSharedValueField {
    var variableName: String {
        switch self {
        case .batteryPercent: "battery"
        case .rf: "rf"
        case .audio: "audio"
        case .connected: "connected"
        }
    }
}

@MainActor @Observable
final class SharedValueStore {
    static let shared = SharedValueStore()

    private let registry: SharedValueRegistry
    private(set) var snapshot: SharedValueSnapshot = .empty
    // Bookkeeping, never rendered: excluded from observation. As tracked properties, the
    // 5 s persistence timer setting `pendingPersistence` re-rendered every observer, which
    // included the whole Automation graph (a full ~100–150 ms re-render every ~5 s).
    @ObservationIgnored private var pendingPersistence: Task<Void, Never>?
    @ObservationIgnored private var pendingOSCSnapshotRefresh: Task<Void, Never>?
    @ObservationIgnored private var hasLoaded = false
    @ObservationIgnored private var lastTimestampOnlyPublishAt: Date = .distantPast

    /// How often a snapshot that differs only in `lastUpdatedAt` is published.
    static let timestampOnlyPublishInterval: TimeInterval = 5

    /// Moves whenever a value is added or removed, as of the published snapshot. Lets
    /// per-pass work that depends only on which values exist (and their bindings, which
    /// never change) skip rescanning every value.
    @ObservationIgnored private(set) var membershipGeneration = 0
    @ObservationIgnored private var lastPublishedSequence = 0

    /// The single place the snapshot is published. Unchanged live values (wireless levels,
    /// clocks) refresh `lastUpdatedAt` about every second, which made every refresh tick a new
    /// snapshot and re-rendered every view that resolves shared values 3–4 times a second.
    /// A change that only refreshes those timestamps is published at most every
    /// `timestampOnlyPublishInterval`; any change to a payload, status, value list or recent
    /// OSC/trigger activity is published immediately. The registry tracks which kind of
    /// change is pending, so nothing here compares snapshots.
    private func publishPendingChanges(now: Date = Date()) async {
        let timestampsDue = now.timeIntervalSince(lastTimestampOnlyPublishAt) >= Self.timestampOnlyPublishInterval
        guard let change = await registry.takeChange(includingTimestampOnly: timestampsDue),
              change.sequence > lastPublishedSequence else { return }
        lastPublishedSequence = change.sequence
        if !change.contentChanged { lastTimestampOnlyPublishAt = now }
        membershipGeneration = change.membershipGeneration
        snapshot = change.snapshot
        if change.contentChanged { updateCells(from: change.snapshot) }
    }

    // MARK: Per-name observation

    /// One observable box per value name that something has looked up. Reading `snapshot`
    /// subscribes a view to every value, so a text tile showing one token re-rendered whenever
    /// any of the (often 1,000+) values changed, including the clock every second. Views that
    /// show specific values should use `value(named:)`, which only observes that name.
    @ObservationIgnored private var cells: [String: SharedValueCell] = [:]

    /// The value with this exact name, observing only that name (its payload and status).
    /// `lastUpdatedAt` on the returned value can lag; read `snapshot` where that matters.
    func value(named name: String) -> SharedValue? {
        if let cell = cells[name] { return cell.value }
        // `_snapshot`: the macro's untracked storage, so creating a cell doesn't subscribe the
        // caller to the whole snapshot.
        let cell = SharedValueCell(value: _snapshot.values.first { $0.name == name })
        cells[name] = cell
        return cell.value
    }

    private func updateCells(from next: SharedValueSnapshot) {
        guard !cells.isEmpty else { return }
        var byName: [String: SharedValue] = [:]
        byName.reserveCapacity(next.values.count)
        for value in next.values where byName[value.name] == nil {
            byName[value.name] = value
        }
        for (name, cell) in cells {
            let newValue = byName[name]
            // Ignore `lastUpdatedAt`-only changes; readers show payload and status.
            guard newValue?.payload != cell.value?.payload
                || newValue?.status != cell.value?.status
                || (newValue == nil) != (cell.value == nil) else { continue }
            cell.value = newValue
        }
    }

    init(registry: SharedValueRegistry = SharedValueRegistry()) {
        self.registry = registry
    }

    func load() async {
        guard !hasLoaded else { return }
        await registry.load()
        await publishPendingChanges()
        hasLoaded = true
    }

    @discardableResult
    func create(name: String, binding: SharedValueBinding) async throws -> SharedValue {
        let value = try await registry.create(name: name, binding: binding)
        await registry.persistNow()
        await publishPendingChanges()
        return value
    }

    @discardableResult
    func createSuggested(baseName: String, binding: SharedValueBinding) async -> SharedValue {
        let value = await registry.createSuggested(baseName: baseName, binding: binding)
        await registry.persistNow()
        await publishPendingChanges()
        return value
    }

    func delete(id: UUID) async {
        guard await registry.delete(id: id) else { return }
        await registry.persistNow()
        await publishPendingChanges()
    }

    /// Removes several values with one save and one publish. Returns how many were removed.
    @discardableResult
    func delete(ids: [UUID]) async -> Int {
        guard !ids.isEmpty else { return 0 }
        let removed = await registry.delete(ids: ids)
        guard removed > 0 else { return 0 }
        await registry.persistNow()
        await publishPendingChanges()
        return removed
    }

    @discardableResult
    func update(id: UUID, payload: SharedValuePayload, at date: Date = Date()) async -> Bool {
        let changed = await registry.update(id: id, payload: payload, at: date)
        guard changed else { return false }
        await publishPendingChanges()
        schedulePersistence()
        return true
    }

    @discardableResult
    func setManualValue(id: UUID, payload: SharedValuePayload) async -> Bool {
        let changed = await registry.setManualValue(id: id, payload: payload)
        guard changed else { return false }
        await publishPendingChanges()
        await registry.persistNow()
        return true
    }

    func markDisconnected(binding: SharedValueBinding) async {
        guard await registry.markDisconnected(binding: binding) else { return }
        await publishPendingChanges()
        schedulePersistence()
    }

    func markStale(binding: SharedValueBinding) async {
        guard await registry.markStale(binding: binding) else { return }
        await publishPendingChanges()
        schedulePersistence()
    }

    func markStaleOSCValues(now: Date = Date()) async {
        guard await registry.markStaleOSCValues(now: now) else { return }
        await publishPendingChanges()
        schedulePersistence()
    }

    func observeOSC(address: String, payload: SharedValuePayload, at date: Date = Date()) async {
        await registry.observeOSC(address: address, payload: payload, at: date)
        // The recent-address list only feeds the Shared Values window, so refresh it at most
        // 4×/s instead of re-sorting and re-publishing the snapshot for every OSC message (a
        // console can send 30–100/s). Bound values still publish immediately via `update`.
        guard pendingOSCSnapshotRefresh == nil else { return }
        let registry = registry
        pendingOSCSnapshotRefresh = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            await publishPendingChanges()
            pendingOSCSnapshotRefresh = nil
        }
    }

    func observeTrigger(triggerID: UUID, field: String, payload: SharedValuePayload, at date: Date = Date()) async {
        await registry.observeTrigger(triggerID: triggerID, field: field, payload: payload, at: date)
        await publishPendingChanges()
        schedulePersistence()
    }

    func syncSuggestedWirelessValues(devices: [ExternalDeviceConfig]) async {
        let sennheiserChannelCounts = Dictionary(
            devices.filter { $0.kind == .sennheiserWireless }
                .map { ($0.id, ExternalDevicesStore.shared.sennheiserChannelCount(for: $0)) },
            uniquingKeysWith: { first, _ in first }
        )
        guard await registry.syncSuggestedWirelessValues(
            devices: devices,
            sennheiserChannelCounts: sennheiserChannelCounts
        ) else { return }
        await registry.persistNow()
        await publishPendingChanges()
    }

    /// See `SharedValueRegistry.syncCatalog(_:stable:stableGeneration:at:)`.
    func syncCatalog(
        _ observations: [SharedValueCatalogObservation],
        stable: [SharedValueCatalogObservation] = [],
        stableGeneration: Int? = nil,
        at date: Date = Date()
    ) async {
        guard await registry.syncCatalog(observations, stable: stable, stableGeneration: stableGeneration, at: date) else { return }
        await registry.recomputeComputedValues()
        await publishPendingChanges()
        schedulePersistence()
    }

    func recomputeComputedValues() async {
        // Runs every refresh tick; only publish (and wake every observing view) on a change.
        guard await registry.recomputeComputedValues() else { return }
        await publishPendingChanges()
        schedulePersistence()
    }

    /// Applies one wireless refresh pass with a single snapshot rebuild and publish.
    func applyWirelessUpdates(_ updates: [SharedValueWirelessUpdate], at date: Date = Date()) async {
        guard await registry.applyWirelessUpdates(updates, at: date) else { return }
        await publishPendingChanges()
        schedulePersistence()
    }

    /// How long payload and status churn waits before the values file is rewritten. Live
    /// values (clocks, wireless levels) change every tick, so this was a full rewrite of a file
    /// that reaches 1 MB+ every few seconds, indefinitely. Those values load as stale anyway,
    /// and structural changes (create, delete, manual values) still save immediately.
    static let payloadPersistenceDelay: Duration = .seconds(60)

    private func schedulePersistence() {
        guard pendingPersistence == nil else { return }
        let registry = registry
        pendingPersistence = Task { @MainActor in
            try? await Task.sleep(for: Self.payloadPersistenceDelay)
            await registry.persistNow()
            pendingPersistence = nil
        }
    }
}

/// Observable holder for one shared value; see `SharedValueStore.value(named:)`.
@MainActor @Observable
final class SharedValueCell {
    fileprivate(set) var value: SharedValue?

    init(value: SharedValue?) {
        self.value = value
    }
}
