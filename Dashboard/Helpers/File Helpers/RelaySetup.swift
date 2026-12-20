import Foundation

/// This Mac's devices and connection settings, or what a choice would leave it with.
struct RelaySetup {
    var devices: ExternalDevicesStore.Snapshot
    var settings: DashboardSettingsSnapshot

    static func current() -> RelaySetup {
        RelaySetup(devices: ExternalDevicesStore.shared.currentSnapshot(), settings: savedSettings())
    }

    /// Makes this the Mac's setup.
    func apply() {
        ExternalDevicesStore.shared.applySnapshot(devices)
        ExternalDevicesStore.shared.savePersistentState()
        Self.apply(settings)
    }

    private static func savedSettings() -> DashboardSettingsSnapshot {
        let defaults = UserDefaults.standard

        let oscEnabled = defaults.bool(forKey: "osc.global.enabled")
        let oscPort = defaults.object(forKey: "osc.global.port") as? Int ?? 8000

        let midiEnabled = defaults.bool(forKey: "midi.global.enabled")
        let midiSourceId = defaults.object(forKey: "midi.global.sourceId") as? Int ?? -1

        let proPresenterHost = defaults.string(forKey: "propresenter_host") ?? ""
        let proPresenterPort = defaults.object(forKey: "propresenter_port") as? Int ?? 1025
        let proPresenterPassword = ProPresenterPasswordPolicy.exportedPassword(ProPresenterKeychainStore.shared.password)
        let proPresenterTransport = defaults.string(forKey: "propresenter_transport") ?? ProPresenterTransport.auto.rawValue
        let proPresenterPollInterval = defaults.object(forKey: "propresenter_pollInterval") as? Double ?? 0.5
        let proPresenterProfilesData = defaults.data(forKey: "propresenter_profiles")
        let proPresenterActiveProfileID = defaults.string(forKey: "propresenter_activeProfileID")

        let resolumeProfilesData = defaults.data(forKey: "Relay.ResolumeProfilesStore.v1")
        let ndiPreferences = NDIPreferencesStore.load(defaults: defaults)

        let x32DeviceSettingsByKey: [String: DashboardSettingsSnapshot.X32DeviceSettings] = {
            let devices = ExternalDevicesStore.shared.devices
            var result: [String: DashboardSettingsSnapshot.X32DeviceSettings] = [:]

            for device in devices {
                let key = "\(device.kind.rawValue)|\(device.host.lowercased())|\(device.port)"
                let syncMapKey = "prodlink.x32sync.map.\(device.id.uuidString)"
                let syncTimestampKey = "prodlink.x32sync.ts.\(device.id.uuidString)"
                let showSendModeKey = "prodlink.x32show.sendmode.\(device.id.uuidString)"

                var settings = DashboardSettingsSnapshot.X32DeviceSettings()
                if let data = defaults.data(forKey: syncMapKey),
                   let decoded = try? JSONDecoder().decode([Int: String].self, from: data) {
                    settings.syncMap = decoded
                }
                if defaults.object(forKey: syncTimestampKey) != nil {
                    let ts = defaults.double(forKey: syncTimestampKey)
                    if ts > 0 { settings.syncTimestamp = ts }
                }
                if let raw = defaults.string(forKey: showSendModeKey) {
                    settings.showSendMode = raw
                }

                if settings.syncMap != nil || settings.syncTimestamp != nil || settings.showSendMode != nil {
                    result[key] = settings
                }
            }

            return result
        }()

        return DashboardSettingsSnapshot(
            oscEnabled: oscEnabled,
            oscPort: oscPort,
            midiEnabled: midiEnabled,
            midiSourceId: midiSourceId,
            proPresenterHost: proPresenterHost,
            proPresenterPort: proPresenterPort,
            proPresenterPassword: proPresenterPassword,
            proPresenterTransport: proPresenterTransport,
            proPresenterPollInterval: proPresenterPollInterval,
            proPresenterProfilesData: proPresenterProfilesData,
            proPresenterActiveProfileID: proPresenterActiveProfileID,
            resolumeProfilesData: resolumeProfilesData,
            companionProfilesData: CompanionProfilesStore.exportedData(in: defaults),
            ndiPreferredInterfaceID: ndiPreferences.preferredInterfaceID,
            ndiAllowAutoFallback: ndiPreferences.allowAutoFallback,
            x32DeviceSettingsByKey: x32DeviceSettingsByKey.isEmpty ? nil : x32DeviceSettingsByKey
        )
    }

    private static func apply(_ snapshot: DashboardSettingsSnapshot) {
        let defaults = UserDefaults.standard

        defaults.setIfChanged(snapshot.oscEnabled, forKey: "osc.global.enabled")
        defaults.setIfChanged(snapshot.oscPort, forKey: "osc.global.port")

        defaults.setIfChanged(snapshot.midiEnabled, forKey: "midi.global.enabled")
        defaults.setIfChanged(snapshot.midiSourceId, forKey: "midi.global.sourceId")

        defaults.setIfChanged(snapshot.proPresenterHost, forKey: "propresenter_host")
        defaults.setIfChanged(snapshot.proPresenterPort, forKey: "propresenter_port")
        if ProPresenterPasswordPolicy.shouldApplyImported(snapshot.proPresenterPassword) { ProPresenterKeychainStore.shared.password = snapshot.proPresenterPassword }
        defaults.setIfChanged(snapshot.proPresenterTransport, forKey: "propresenter_transport")
        defaults.setIfChanged(snapshot.proPresenterPollInterval, forKey: "propresenter_pollInterval")
        if let data = snapshot.proPresenterProfilesData {
            defaults.setIfChanged(data, forKey: "propresenter_profiles")
        } else {
            defaults.removeIfPresent(forKey: "propresenter_profiles")
        }
        if let active = snapshot.proPresenterActiveProfileID {
            defaults.setIfChanged(active, forKey: "propresenter_activeProfileID")
        } else {
            defaults.removeIfPresent(forKey: "propresenter_activeProfileID")
        }

        if let data = snapshot.resolumeProfilesData {
            defaults.setIfChanged(data, forKey: "Relay.ResolumeProfilesStore.v1")
        } else {
            defaults.removeIfPresent(forKey: "Relay.ResolumeProfilesStore.v1")
        }

        NDIPreferencesStore.save(
            NDIGlobalPreferences(
                preferredInterfaceID: snapshot.ndiPreferredInterfaceID,
                allowAutoFallback: snapshot.ndiAllowAutoFallback ?? true
            ),
            defaults: defaults
        )

        if let x32Settings = snapshot.x32DeviceSettingsByKey {
            let devices = ExternalDevicesStore.shared.devices
            for device in devices {
                let key = "\(device.kind.rawValue)|\(device.host.lowercased())|\(device.port)"
                guard let settings = x32Settings[key] else { continue }

                let syncMapKey = "prodlink.x32sync.map.\(device.id.uuidString)"
                let syncTimestampKey = "prodlink.x32sync.ts.\(device.id.uuidString)"
                let showSendModeKey = "prodlink.x32show.sendmode.\(device.id.uuidString)"

                if let map = settings.syncMap, let data = try? JSONEncoder.stableKeyOrder().encode(map) {
                    defaults.setIfChanged(data, forKey: syncMapKey)
                } else {
                    defaults.removeIfPresent(forKey: syncMapKey)
                }

                if let ts = settings.syncTimestamp {
                    defaults.setIfChanged(ts, forKey: syncTimestampKey)
                } else {
                    defaults.removeIfPresent(forKey: syncTimestampKey)
                }

                if let mode = settings.showSendMode {
                    defaults.setIfChanged(mode, forKey: showSendModeKey)
                } else {
                    defaults.removeIfPresent(forKey: showSendModeKey)
                }
            }
        }

        OSCManager.shared.setGlobalListening(enabled: snapshot.oscEnabled, port: UInt16(max(1, min(65535, snapshot.oscPort))))

        let selectedID = snapshot.midiSourceId >= 0 ? Int32(snapshot.midiSourceId) : nil
        MIDIGlobalReceiveManager.shared.setGlobalListening(enabled: snapshot.midiEnabled, preferredSourceID: selectedID)

        ResolumeProfilesStore.shared.loadFromDisk()
        CompanionProfilesStore.shared.applyImported(snapshot.companionProfilesData)
    }
}

/// The devices and settings that came with an opened .relay file or a linked computer's tab.
/// Nil parts say nothing about that part, so it never changes.
struct ImportedSetup {
    var devices: ExternalDevicesStore.Snapshot?
    var settings: DashboardSettingsSnapshot?

    /// Gives each device and saved connection this Mac already has this Mac's own ID for it.
    /// Tiles and automations find theirs by ID, and the same receiver added on two computers
    /// has two IDs, so the imported tiles need `ids` too or they point at nothing.
    func aligned(to mine: RelaySetup) -> (setup: ImportedSetup, ids: ImportedIDs) {
        func device(_ d: ExternalDeviceConfig) -> (UUID, String) { (d.id, ExternalDevicesStore.matchKey(for: d)) }
        func address(_ host: String, _ port: Int) -> String {
            "\(host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()):\(port)"
        }
        func proPresenter(_ s: DashboardSettingsSnapshot?) -> [(UUID, String)] {
            (SavedConnections.proPresenter(s?.proPresenterProfilesData) ?? []).map { ($0.id, address($0.host, $0.port)) }
        }
        func resolume(_ s: DashboardSettingsSnapshot?) -> [(UUID, String)] {
            (ResolumeProfilesStore.saved(in: s?.resolumeProfilesData)?.profiles ?? []).map { ($0.id, address($0.host, $0.port)) }
        }
        func companion(_ s: DashboardSettingsSnapshot?) -> [(UUID, String)] {
            (CompanionProfilesStore.profiles(in: s?.companionProfilesData) ?? [])
                .map { ($0.id, address($0.endpoint.host, $0.endpoint.port)) }
        }

        var ids = ImportedIDs(map: [:])
        ids.match((devices?.devices ?? []).map(device), to: mine.devices.devices.map(device))
        ids.addOldConsoleSteps()
        ids.match(proPresenter(settings), to: proPresenter(mine.settings))
        ids.match(resolume(settings), to: resolume(mine.settings))
        ids.match(companion(settings), to: companion(mine.settings))

        var aligned = self
        aligned.devices = devices.map(ids.rewritten)
        aligned.settings?.proPresenterProfilesData = (settings?.proPresenterProfilesData).map(ids.rewritten(json:))
        aligned.settings?.proPresenterActiveProfileID = (settings?.proPresenterActiveProfileID).map(ids.rewritten)
        aligned.settings?.resolumeProfilesData = (settings?.resolumeProfilesData).map(ids.rewritten(json:))
        aligned.settings?.companionProfilesData = (settings?.companionProfilesData).map(ids.rewritten(json:))
        return (aligned, ids)
    }
}

/// The other computer's IDs, and this Mac's IDs for the same things.
struct ImportedIDs {
    private(set) var map: [UUID: UUID]

    var isEmpty: Bool { map.isEmpty }

    /// The same ID is the same thing even if its address changed; otherwise the address decides.
    mutating func match(_ incoming: [(id: UUID, key: String)], to mine: [(id: UUID, key: String)]) {
        let incomingIDs = Set(incoming.map(\.id))
        var free = mine.filter { !incomingIDs.contains($0.id) }
        let myIDs = Set(mine.map(\.id))
        for thing in incoming where !myIDs.contains(thing.id) {
            guard let index = free.firstIndex(where: { $0.key == thing.key }) else { continue }
            map[thing.id] = free.remove(at: index).id
        }
    }

    /// Old console steps took their ID from the device's, so they follow it.
    fileprivate mutating func addOldConsoleSteps() {
        for (theirs, ours) in map {
            map[DashboardSetupUse.oldStepID(for: theirs)] = DashboardSetupUse.oldStepID(for: ours)
        }
    }

    private static let uuid = /[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}/

    /// Every ID in one pass, so a replaced ID is never replaced again.
    func rewritten(_ text: String) -> String {
        guard !map.isEmpty else { return text }
        return text.replacing(Self.uuid) { match -> String in
            let found = String(match.output)
            guard let mine = UUID(uuidString: found).flatMap({ map[$0] })?.uuidString else { return found }
            return found == found.uppercased() ? mine : mine.lowercased()
        }
    }

    func rewritten(json data: Data) -> Data {
        guard !map.isEmpty, let text = String(data: data, encoding: .utf8) else { return data }
        return Data(rewritten(text).utf8)
    }

    /// Covers every place a tab, its modules or its automations can hold an ID.
    func rewritten<Value: Codable>(_ value: Value) -> Value {
        guard !map.isEmpty, let data = try? JSONEncoder().encode(value),
              let changed = try? JSONDecoder().decode(Value.self, from: rewritten(json: data)) else { return value }
        return changed
    }
}

/// Text and values find a device by name, and the same device can have another name on this Mac.
/// Opening doesn't rename this Mac's, so what came with the file follows this Mac's name instead.
struct ImportedNames {
    private struct Rename { let theirs: String, ours: String }
    private let renames: [Rename]
    private let valuesHere: Set<String>

    /// `valuesHere`: the names of this Mac's values. A value keeps the name it was made with even
    /// after its device is renamed, so only a name with no value here is changed, and only to one
    /// that has one.
    init(theirs: [ExternalDeviceConfig], mine: [ExternalDeviceConfig], valuesHere: Set<String>) {
        let mineByID = Dictionary(mine.map { ($0.id, $0.name) }) { first, _ in first }
        let taken = Set(mine.map { normalizeSharedValueName($0.name) })
        renames = theirs.compactMap { device in
            guard let ours = mineByID[device.id] else { return nil }
            let from = normalizeSharedValueName(device.name)
            guard !from.isEmpty, !normalizeSharedValueName(ours).isEmpty, !taken.contains(from) else { return nil }
            return Rename(theirs: device.name.trimmingCharacters(in: .whitespacesAndNewlines),
                          ours: ours.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        self.valuesHere = valuesHere
    }

    func rewritten<Value: Codable>(_ value: Value) -> Value {
        guard !renames.isEmpty, let data = try? JSONEncoder().encode(value) else { return value }
        let original = String(decoding: data, as: UTF8.self)
        var text = original
        for rename in renames {
            // {Stage Left:1} and {Q338 › Aux Outputs:1}
            if let from = Self.escaped(rename.theirs), let to = Self.escaped(rename.ours) {
                text = Self.replacing(#"(?<=\{)\s*"# + NSRegularExpression.escapedPattern(for: from) + #"(?=\s*(?::|›))"#, in: text) { _ in to }
            }
            let from = normalizeSharedValueName(rename.theirs), to = normalizeSharedValueName(rename.ours)
            // {mic:stage_left:1}
            text = Self.replacing(#"(?<=\{(?:console|mic|wireless):)\s*"# + NSRegularExpression.escapedPattern(for: from) + #"(?=\s*:)"#, in: text) { _ in to }
            // stage_left_ch_1_battery, integration_stage_left_online
            let word = #"(?<![\p{L}\p{N}_])((?:integration_|console_)?)"# + NSRegularExpression.escapedPattern(for: from)
                + #"(_[\p{L}\p{N}_]+)"#
            text = Self.replacing(word, in: text) { groups in
                let renamed = (groups[1] + to + groups[2]).lowercased()
                return !valuesHere.contains(groups[0].lowercased()) && valuesHere.contains(renamed) ? renamed : groups[0]
            }
        }
        guard text != original, let changed = try? JSONDecoder().decode(Value.self, from: Data(text.utf8)) else { return value }
        return changed
    }

    /// As it appears inside a saved JSON string.
    private static func escaped(_ name: String) -> String? {
        (try? JSONEncoder().encode(name)).map { String(String(decoding: $0, as: UTF8.self).dropFirst().dropLast()) }
    }

    private static func replacing(_ pattern: String, in text: String, with change: ([String]) -> String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        let source = text as NSString
        var result = "", end = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: end, length: match.range.location - end))
            result += change((0..<match.numberOfRanges).map {
                match.range(at: $0).location == NSNotFound ? "" : source.substring(with: match.range(at: $0))
            })
            end = match.range.location + match.range.length
        }
        return result + source.substring(from: end)
    }
}

/// Reads and writes the saved ProPresenter connections; the other stores have their own.
enum SavedConnections {
    static func proPresenter(_ data: Data?) -> [ProPresenterConnectionProfile]? {
        data.flatMap { try? JSONDecoder().decode([ProPresenterConnectionProfile].self, from: $0) }
    }
}

extension DashboardSettingsSnapshot {
    var hasProPresenter: Bool { !proPresenterHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    mutating func takeProPresenter(from other: DashboardSettingsSnapshot) {
        proPresenterHost = other.proPresenterHost
        proPresenterPort = other.proPresenterPort
        proPresenterPassword = other.proPresenterPassword
        proPresenterTransport = other.proPresenterTransport
        proPresenterPollInterval = other.proPresenterPollInterval
    }
}

enum RelayDeviceWording {
    #if os(macOS)
    static let thisDevice = "this Mac"
    #else
    static let thisDevice = "this iPad"
    #endif
}

extension DashboardDocument.Payload {
    nonisolated static func read(from url: URL) throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped {
                url.stopAccessingSecurityScopedResource()
            }
        }

        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            throw DashboardDocumentIOError.selectedDirectory
        }

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DashboardDocumentIOError.fileMissing(url)
        }

        do {
            let data = try Data(contentsOf: url)
            let payload = try JSONDecoder().decode(DashboardDocument.Payload.self, from: data)
            guard !payload.tabs.isEmpty else {
                throw DashboardDocumentIOError.invalidPayload("This Relay dashboard file doesn’t contain any tabs.")
            }
            return payload
        } catch let error as DashboardDocumentIOError {
            throw error
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            throw DashboardDocumentIOError.permissionDenied(url)
        } catch let error as DecodingError {
            throw DashboardDocumentIOError.decodeFailed(url, underlying: error)
        } catch {
            throw DashboardDocumentIOError.readFailed(url, underlying: error)
        }
    }
}
