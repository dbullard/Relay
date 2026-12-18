import Foundation

/// This Mac's devices and connection settings, or what one choice would leave it with.
struct RelaySetup {
    var devices: ExternalDevicesStore.Snapshot
    var settings: DashboardSettingsSnapshot
}

/// The devices and settings that came with an opened .relay file or a linked computer's tab.
/// Nil parts say nothing about that part, so no choice changes it.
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

/// Reads and writes the saved ProPresenter connections; the other stores have their own.
enum SavedConnections {
    static func proPresenter(_ data: Data?) -> [ProPresenterConnectionProfile]? {
        data.flatMap { try? JSONDecoder().decode([ProPresenterConnectionProfile].self, from: $0) }
    }
}

/// What opening a file, or importing a tab, could change on this Mac, held until the person
/// chooses. Opening never changes devices or connections by itself.
///
/// The list for a choice is the difference between this Mac now and that choice's result, so
/// it always shows what the choice does.
struct ImportReview: Identifiable {
    enum Choice: Hashable { case merge, replace }

    enum Source: Equatable {
        case file(name: String)
        case linkedComputer(name: String)

        /// "The file" or "Booth Mac", for the middle of a sentence.
        var noun: String {
            switch self {
            case .file: "the file"
            case .linkedComputer(let name): name.isEmpty ? "the other computer" : name
            }
        }

        var missing: String {
            switch self {
            case .file: "Not in the file"
            case .linkedComputer: "Not on \(noun)"
            }
        }
    }

    enum Action: Int { case remove, update, add, keep }

    struct Change: Identifiable {
        let id: String
        let action: Action
        let title: String
        let subtitle: String
        let details: [String]
    }

    struct Changes {
        var devices: [Change]
        var connections: [Change]

        func count(_ action: Action) -> Int { (devices + connections).count { $0.action == action } }
        var removedCount: Int { count(.remove) }
        var changedCount: Int { devices.count + connections.count - count(.keep) }
        var hasChanges: Bool { changedCount > 0 }
    }

    let id = UUID()
    let source: Source
    let current: RelaySetup
    let incoming: ImportedSetup

    /// Nil when no choice would change anything. `incoming` is already aligned to this Mac's IDs.
    init?(source: Source, current: RelaySetup, incoming: ImportedSetup) {
        self.source = source
        self.current = current
        var incoming = incoming
        // A file with an empty device list carries none, so Replace can't wipe this Mac's.
        if incoming.devices?.devices.isEmpty == true { incoming.devices = nil }
        self.incoming = incoming
        guard changes(for: .replace).hasChanges || changes(for: .merge).hasChanges else { return nil }
    }

    // MARK: What each choice leaves

    func result(of choice: Choice, from setup: RelaySetup? = nil) -> RelaySetup {
        let mine = setup ?? current
        var result = mine
        if let devices = incoming.devices {
            switch choice {
            case .merge:
                result.devices = ExternalDevicesStore.merged(devices, into: mine.devices)
            case .replace:
                result.devices.devices = devices.devices
                if let selected = devices.shureSelectedChannel { result.devices.shureSelectedChannel = selected }
            }
        }
        if let settings = incoming.settings {
            result.settings = switch choice {
            case .merge: Self.merged(settings, into: mine.settings)
            case .replace: Self.replaced(mine.settings, with: settings)
            }
        }
        return result
    }

    /// The file's settings. Where it has none saved, this Mac's stay: an older file, or a
    /// computer without Resolume, says nothing about this Mac's.
    private static func replaced(
        _ mine: DashboardSettingsSnapshot, with file: DashboardSettingsSnapshot
    ) -> DashboardSettingsSnapshot {
        var result = file
        if !file.hasProPresenter {
            result.takeProPresenter(from: mine)
        }
        if file.proPresenterProfilesData == nil {
            result.proPresenterProfilesData = mine.proPresenterProfilesData
            result.proPresenterActiveProfileID = mine.proPresenterActiveProfileID
        }
        if file.resolumeProfilesData == nil { result.resolumeProfilesData = mine.resolumeProfilesData }
        if file.companionProfilesData == nil { result.companionProfilesData = mine.companionProfilesData }
        if file.ndiAllowAutoFallback == nil {
            result.ndiPreferredInterfaceID = mine.ndiPreferredInterfaceID
            result.ndiAllowAutoFallback = mine.ndiAllowAutoFallback
        }
        result.x32DeviceSettingsByKey = (mine.x32DeviceSettingsByKey ?? [:])
            .merging(file.x32DeviceSettingsByKey ?? [:]) { _, theirs in theirs }
        return result
    }

    /// This Mac's settings, plus what it doesn't have set up.
    private static func merged(
        _ file: DashboardSettingsSnapshot, into mine: DashboardSettingsSnapshot
    ) -> DashboardSettingsSnapshot {
        var result = mine
        result.proPresenterPassword = ""
        if !mine.oscEnabled, file.oscEnabled {
            result.oscEnabled = true
            result.oscPort = file.oscPort
        }
        if !mine.midiEnabled, file.midiEnabled {
            result.midiEnabled = true
            result.midiSourceId = file.midiSourceId
        }
        if !mine.hasProPresenter, mine.proPresenterActiveProfileID == nil {
            if file.hasProPresenter { result.takeProPresenter(from: file) }
            result.proPresenterActiveProfileID = file.proPresenterActiveProfileID
        }
        if let theirs = SavedConnections.proPresenter(file.proPresenterProfilesData) {
            let ours = SavedConnections.proPresenter(mine.proPresenterProfilesData) ?? []
            let all = adding(theirs, to: ours)
            if all.count != ours.count {
                result.proPresenterProfilesData = try? JSONEncoder.stableKeyOrder().encode(all)
            }
        }
        if let theirs = ResolumeProfilesStore.saved(in: file.resolumeProfilesData) {
            let ours = ResolumeProfilesStore.saved(in: mine.resolumeProfilesData)
            let all = adding(theirs.profiles, to: ours?.profiles ?? [])
            if all.count != ours?.profiles.count {
                result.resolumeProfilesData = ResolumeProfilesStore.data(
                    profiles: all, selectedProfileID: ours?.selectedProfileID ?? theirs.selectedProfileID)
            }
        }
        if let theirs = CompanionProfilesStore.profiles(in: file.companionProfilesData) {
            let ours = CompanionProfilesStore.profiles(in: mine.companionProfilesData) ?? []
            var all = adding(theirs, to: ours)
            for index in all.indices {
                // Tiles that came along can show values only Relay's own list makes it read.
                guard let match = theirs.first(where: { $0.id == all[index].id }) else { continue }
                let missing = match.watchedValues.filter { !all[index].watchedValues.contains($0) }
                let room = max(0, CompanionMonitor.maxWatchedValues - all[index].watchedValues.count)
                all[index].watchedValues += missing.prefix(room)
            }
            if all != ours { result.companionProfilesData = CompanionProfilesStore.data(profiles: all) }
        }
        result.x32DeviceSettingsByKey = (mine.x32DeviceSettingsByKey ?? [:])
            .merging(file.x32DeviceSettingsByKey ?? [:]) { ours, _ in ours }
        return result
    }

    private static func adding<Item: Identifiable>(_ theirs: [Item], to ours: [Item]) -> [Item] {
        let known = Set(ours.map(\.id))
        return ours + theirs.filter { !known.contains($0.id) }
    }

    // MARK: The list

    func changes(for choice: Choice) -> Changes {
        let result = result(of: choice)
        let incomingDevices = incoming.devices.map { Self.entries(devices: $0.devices) }
        let incomingConnections = incoming.settings.map {
            Self.entries(connections: $0, devices: result.devices.devices)
        }
        return Changes(
            devices: list(
                Self.entries(devices: current.devices.devices), Self.entries(devices: result.devices.devices),
                incoming: incomingDevices, listsOnlyHere: choice == .merge),
            connections: list(
                Self.entries(connections: current.settings, devices: result.devices.devices),
                Self.entries(connections: result.settings, devices: result.devices.devices),
                incoming: incomingConnections, listsOnlyHere: false)
        )
    }

    private func list(
        _ before: [Entry], _ after: [Entry], incoming: [Entry]?, listsOnlyHere: Bool
    ) -> [Change] {
        let old = Dictionary(before.map { ($0.id, $0) }) { first, _ in first }
        let kept = Set(after.map(\.id))
        let theirs = Dictionary((incoming ?? []).map { ($0.id, $0) }) { first, _ in first }

        var changes = before.filter { !kept.contains($0.id) }.map {
            Change(id: $0.id, action: .remove, title: $0.title, subtitle: $0.subtitle,
                   details: [source.missing])
        }
        for entry in after {
            guard let mine = old[entry.id] else {
                changes.append(Change(id: entry.id, action: .add, title: entry.title, subtitle: entry.subtitle,
                                      details: ["Not on \(RelayDeviceWording.thisDevice) yet"]))
                continue
            }
            let updates = mine.differences(to: entry)
            // What the file says that this choice doesn't take.
            let passedOver = theirs[entry.id].map { entry.differences(to: $0, onlyTheirs: true) } ?? []
            let stays = passedOver.isEmpty ? [] : [
                "\(source.noun.capitalizedFirst) has \(passedOver.joined(separator: ", ")). Yours stays."
            ]
            if !updates.isEmpty {
                changes.append(Change(id: entry.id, action: .update, title: entry.title, subtitle: entry.subtitle,
                                      details: updates + stays))
            } else if !stays.isEmpty {
                changes.append(Change(id: entry.id, action: .keep, title: entry.title, subtitle: entry.subtitle,
                                      details: stays))
            } else if listsOnlyHere, incoming != nil, theirs[entry.id] == nil {
                changes.append(Change(id: entry.id, action: .keep, title: entry.title, subtitle: entry.subtitle,
                                      details: ["Only on \(RelayDeviceWording.thisDevice)"]))
            }
        }
        return Action.listOrder.flatMap { action in changes.filter { $0.action == action } }
    }

    // MARK: One device or connection, as the list describes it

    private struct Entry {
        struct Field {
            let label: String
            let value: String
            /// False for passwords and for lists too long to show: only that they change.
            var isShown = true
        }

        let id: String
        let title: String
        let subtitle: String
        let fields: [Field]

        func differences(to other: Entry, onlyTheirs: Bool = false) -> [String] {
            let theirs = Dictionary(other.fields.map { ($0.label, $0) }) { first, _ in first }
            let ours = Dictionary(fields.map { ($0.label, $0) }) { first, _ in first }
            var shown: [String] = [], hidden: [String] = []
            for label in (fields + other.fields).map(\.label).uniqued() {
                let mine = ours[label], their = theirs[label]
                guard mine?.value != their?.value else { continue }
                if (mine ?? their)?.isShown == false {
                    hidden.append(label)
                    continue
                }
                let from = mine?.value.nonEmpty ?? "none", to = their?.value.nonEmpty ?? "none"
                let prefix = label.isEmpty ? "" : "\(label): "
                shown.append(onlyTheirs ? (label.isEmpty ? to : "\(label.lowercasedFirst) \(to)") : "\(prefix)\(from) → \(to)")
            }
            if hidden.isEmpty { return shown }
            let names = hidden.joined(separator: ", ")
            return shown + [onlyTheirs ? "different \(names.lowercasedFirst)" : "Also changes: \(names)"]
        }
    }

    private static func entries(devices: [ExternalDeviceConfig]) -> [Entry] {
        devices.map { device in
            let address = device.host.isEmpty ? "" : "\(device.host):\(device.port)"
            var fields = [
                Entry.Field(label: "Name", value: device.name),
                Entry.Field(label: "Address", value: address),
                Entry.Field(label: "", value: device.isEnabled ? "On" : "Off"),
            ]
            // Everything else a person can set, grouped under the name it goes by in Settings.
            let saved = (try? JSONEncoder().encode(device))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
            var groups: [String: [String]] = [:]
            for key in saved.keys.sorted() {
                guard let label = deviceFieldLabel(key), let value = saved[key],
                      let data = try? JSONSerialization.data(
                        withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]) else { continue }
                groups[label, default: []].append("\(key)=\(String(decoding: data, as: UTF8.self))")
            }
            fields += groups.keys.sorted().map {
                Entry.Field(label: $0, value: groups[$0, default: []].joined(separator: ";"), isShown: false)
            }
            return Entry(
                id: device.id.uuidString, title: device.name.nonEmpty ?? device.kind.displayName,
                subtitle: [device.kind.displayName, device.host].filter { !$0.isEmpty }.joined(separator: " · "),
                fields: fields)
        }
    }

    /// Nil for what's listed on its own, and for what Relay reads from the device by itself.
    private static func deviceFieldLabel(_ key: String) -> String? {
        switch key {
        case "id", "kind", "name", "host", "port", "isEnabled",
             "lastChannelSyncAt", "shureChannelNames", "shureDetectedChannelCount", "shureDeviceIDName",
             "shureDiscoveryCID", "shureDiscoveryUACN", "shureDiscoveryFCTN", "shureDiscoveryDDLURL",
             "shureSdtHost", "shureSdtPort", "psmSessionPort", "psmSessionHost",
             "digicoOSCSyncedAt", "digicoRTFImportedAt":
            return nil
        case "consoleTLSPassword": return "Password"
        case "notes": return "Notes"
        case "consoleModelIdentifier", "consoleSubmodelIdentifier", "shureModelIdentifier",
             "sennheiserModelIdentifier", "digicoConsoleModel", "shureAnx4Mode":
            return "Model"
        case "batteryNames": return "Battery levels in channel names"
        case "consoleChannelAssignments", "consolePositionChannelDefaults": return "Channel assignments"
        case "psmChannel1Name", "psmChannel2Name", "shureChannelCountOverride", "digicoInputChannels",
             "digicoDiscoveredChannels", "digicoRTFFileName", "digicoOSCConsoleName", "digicoOSCSessionFilename",
             "digicoMaxScanCounts":
            return "Channel list"
        case "consoleNameFormat", "consoleNameCasing": return "Name format"
        case "consoleExistingSnapshots", "consoleExistingSnapshotCount", "consoleSnapshotNameCasing",
             "consoleSnapshotShortenEnabled", "consoleSnapshotShortenLimit", "yamahaDm7SceneBank",
             "yamahaProgramChangeMappings", "venueSceneRecallAddressTemplate":
            return "Scenes and snapshots"
        default: return "Connection options"
        }
    }

    private static func entries(
        connections s: DashboardSettingsSnapshot, devices: [ExternalDeviceConfig]
    ) -> [Entry] {
        typealias Field = Entry.Field
        var entries = [
            Entry(id: "osc", title: "OSC", subtitle: "Receiving", fields: [
                Field(label: "", value: s.oscEnabled ? "On, port \(s.oscPort)" : "Off"),
            ]),
            Entry(id: "midi", title: "MIDI", subtitle: "Receiving", fields: [
                Field(label: "", value: s.midiEnabled ? "On" : "Off"),
                // A source's number only means something on the Mac that saved it.
                Field(label: "MIDI source", value: s.midiEnabled ? "\(s.midiSourceId)" : "", isShown: false),
            ]),
        ]

        let proPresenter = SavedConnections.proPresenter(s.proPresenterProfilesData) ?? []
        let active = s.proPresenterActiveProfileID.flatMap { id in proPresenter.first { $0.id.uuidString == id } }
        if s.hasProPresenter || active != nil {
            entries.append(Entry(id: "propresenter", title: "ProPresenter", subtitle: s.proPresenterHost, fields: [
                Field(label: "Address", value: s.hasProPresenter ? "\(s.proPresenterHost):\(s.proPresenterPort)" : ""),
                Field(label: "Connection used", value: active?.name ?? ""),
                Field(label: "Connection type", value: s.proPresenterTransport, isShown: false),
                Field(label: "Update speed", value: "\(s.proPresenterPollInterval)", isShown: false),
                Field(label: "Password", value: s.proPresenterPassword, isShown: false),
            ]))
        }
        entries += proPresenter.map {
            saved($0.id, kind: "ProPresenter", name: $0.name, host: $0.host, port: $0.port, extra: [
                Field(label: "Connection type", value: $0.transportRaw, isShown: false),
                Field(label: "Password", value: $0.password, isShown: false),
            ])
        }
        if let resolume = ResolumeProfilesStore.saved(in: s.resolumeProfilesData) {
            entries += resolume.profiles.map {
                saved($0.id, kind: "Resolume", name: $0.name, host: $0.host, port: $0.port, extra: [
                    Field(label: "", value: $0.isEnabled ? "On" : "Off"),
                ])
            }
            if let chosen = resolume.profiles.first(where: { $0.id == resolume.selectedProfileID }) {
                entries.append(Entry(id: "resolume.default", title: "Resolume", subtitle: "Default connection", fields: [
                    Field(label: "Connection used", value: chosen.name),
                ]))
            }
        }
        entries += (CompanionProfilesStore.profiles(in: s.companionProfilesData) ?? []).map { profile in
            saved(profile.id, kind: "Companion", name: profile.name, host: profile.endpoint.host,
                  port: profile.endpoint.port, extra: [
                Field(label: "", value: profile.isEnabled ? "On" : "Off"),
                Field(label: "Values Relay reads", value: profile.watchedValues.map(\.token).sorted().joined(separator: " "),
                      isShown: false),
                Field(label: "Hidden device problems", value: profile.ignoredDeviceIDs.sorted().joined(separator: " "),
                      isShown: false),
            ])
        }
        if let fallback = s.ndiAllowAutoFallback {
            entries.append(Entry(id: "ndi", title: "NDI", subtitle: "Receiving", fields: [
                Field(label: "Network", value: s.ndiPreferredInterfaceID?.nonEmpty ?? "Automatic"),
                Field(label: "Use another network if it's missing", value: fallback ? "On" : "Off"),
            ]))
        }
        // Only for consoles this Mac would have: Relay keeps these per device.
        for device in devices {
            guard let x32 = s.x32DeviceSettingsByKey?[
                "\(device.kind.rawValue)|\(device.host.lowercased())|\(device.port)"] else { continue }
            let map = (x32.syncMap ?? [:]).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
            entries.append(Entry(id: "x32.\(device.id)", title: device.name, subtitle: "Show sync", fields: [
                Field(label: "Synced cues", value: map.joined(separator: ";"), isShown: false),
                Field(label: "Send mode", value: x32.showSendMode ?? "", isShown: false),
            ]))
        }
        return entries
    }

    private static func saved(
        _ id: UUID, kind: String, name: String, host: String, port: Int, extra: [Entry.Field]
    ) -> Entry {
        Entry(id: "\(kind).\(id)", title: name.nonEmpty ?? kind, subtitle: "\(kind) · \(host)", fields: [
            .init(label: "Name", value: name), .init(label: "Address", value: "\(host):\(port)"),
        ] + extra)
    }
}

private extension ImportReview.Action {
    /// What could be lost comes first.
    static let listOrder: [Self] = [.remove, .update, .add, .keep]
}

private extension DashboardSettingsSnapshot {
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

private extension String {
    var nonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
