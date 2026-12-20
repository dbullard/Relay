import Foundation

/// What "Copy Setup from a Dashboard File" would change: this Mac's devices and connections become
/// the file's. The list is the difference between this Mac now and the result, so it always shows
/// what happens.
struct ImportReview: Identifiable {
    enum Action: Int { case remove, update, add }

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

        var removedCount: Int { (devices + connections).count { $0.action == .remove } }
        var hasChanges: Bool { !devices.isEmpty || !connections.isEmpty }
    }

    let id = UUID()
    let fileName: String
    private let current: RelaySetup
    private let incoming: ImportedSetup

    /// `incoming` is already aligned to this Mac's IDs.
    init(fileName: String, current: RelaySetup, incoming: ImportedSetup) {
        self.fileName = fileName
        self.current = current
        var incoming = incoming
        // A file with an empty device list carries none, so it can't wipe this Mac's.
        if incoming.devices?.devices.isEmpty == true { incoming.devices = nil }
        self.incoming = incoming
    }

    // MARK: What it leaves

    /// From this Mac's setup as it is now, since a device can finish reading its channels while
    /// the list is open.
    func result(from setup: RelaySetup? = nil) -> RelaySetup {
        var result = setup ?? current
        if let devices = incoming.devices {
            result.devices.devices = devices.devices
            if let selected = devices.shureSelectedChannel { result.devices.shureSelectedChannel = selected }
        }
        if let settings = incoming.settings { result.settings = Self.replaced(result.settings, with: settings) }
        return result
    }

    /// The file's settings. Where it has none saved, this Mac's stay: an older file, or a
    /// computer without Resolume, says nothing about this Mac's.
    private static func replaced(
        _ mine: DashboardSettingsSnapshot, with file: DashboardSettingsSnapshot
    ) -> DashboardSettingsSnapshot {
        var result = file
        if !file.hasProPresenter { result.takeProPresenter(from: mine) }
        if file.proPresenterProfilesData == nil {
            result.proPresenterProfilesData = mine.proPresenterProfilesData
            result.proPresenterActiveProfileID = mine.proPresenterActiveProfileID
        }
        if file.resolumeProfilesData == nil { result.resolumeProfilesData = mine.resolumeProfilesData }
        if file.companionProfilesData == nil { result.companionProfilesData = mine.companionProfilesData }
        // These name this Mac's own MIDI input and network, so another Mac's mean nothing here.
        result.midiSourceId = mine.midiSourceId
        result.ndiPreferredInterfaceID = mine.ndiPreferredInterfaceID
        result.ndiAllowAutoFallback = mine.ndiAllowAutoFallback
        let x32 = (mine.x32DeviceSettingsByKey ?? [:]).merging(file.x32DeviceSettingsByKey ?? [:]) { _, theirs in theirs }
        result.x32DeviceSettingsByKey = x32.isEmpty ? nil : x32
        return result
    }

    // MARK: The list

    var changes: Changes {
        let result = result()
        return Changes(
            devices: Self.list(Self.entries(devices: current.devices.devices), Self.entries(devices: result.devices.devices)),
            connections: Self.list(
                Self.entries(connections: current.settings, devices: result.devices.devices),
                Self.entries(connections: result.settings, devices: result.devices.devices)))
    }

    /// What could be lost comes first.
    private static func list(_ before: [Entry], _ after: [Entry]) -> [Change] {
        let old = Dictionary(before.map { ($0.id, $0) }) { first, _ in first }
        let kept = Set(after.map(\.id))
        let removed = before.filter { !kept.contains($0.id) }.map {
            Change(id: $0.id, action: .remove, title: $0.title, subtitle: $0.subtitle, details: ["Not in the file"])
        }
        let updated = after.compactMap { entry -> Change? in
            guard let details = old[entry.id]?.differences(to: entry), !details.isEmpty else { return nil }
            return Change(id: entry.id, action: .update, title: entry.title, subtitle: entry.subtitle, details: details)
        }
        let added = after.filter { old[$0.id] == nil }.map {
            Change(id: $0.id, action: .add, title: $0.title, subtitle: $0.subtitle,
                   details: ["Not on \(RelayDeviceWording.thisDevice) yet"])
        }
        return removed + updated + added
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

        func differences(to other: Entry) -> [String] {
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
                shown.append("\(prefix)\(from) → \(to)")
            }
            return hidden.isEmpty ? shown : shown + ["Also changes: \(hidden.joined(separator: ", "))"]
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

private extension String {
    var nonEmpty: String? { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : self }
}

private extension Array where Element == String {
    func uniqued() -> [String] {
        var seen = Set<String>()
        return filter { seen.insert($0).inserted }
    }
}
