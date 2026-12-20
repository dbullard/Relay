import CryptoKit
import Foundation

/// What an opened file's tiles and automations, or an imported tab's, use that this Mac doesn't
/// have. Opening never changes this Mac's devices or connections; this is what it offers to add,
/// and what stays in the file until it's added.
struct MissingSetup: Identifiable {
    enum Source: Equatable {
        case file(name: String)
        case linkedComputer(name: String)
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        let subtitle: String
        var isDevice = false
    }

    /// Something this Mac has too, at another address.
    struct Move: Identifiable, Equatable {
        let id: UUID
        let title: String
        let subtitle: String
        let here: String
        let there: String
    }

    let id = UUID()
    let source: Source
    private(set) var moves: [Move] = []

    private let incoming: ImportedSetup
    private var devices: [ExternalDeviceConfig] = []
    private var proPresenter: [ProPresenterConnectionProfile] = []
    /// The dashboard uses whichever ProPresenter the Mac is set to, and this Mac is set to none.
    private var needsMainProPresenter = false
    private var resolume: [ResolumeProfilesStore.Profile] = []
    private var companion: [CompanionProfile] = []
    /// Values the dashboard shows from a Companion this Mac has but doesn't read them from.
    private var companionValues: [UUID: [CompanionVariable]] = [:]
    private var needsOSC = false
    private var needsMIDI = false

    /// `incoming` is already aligned to this Mac's IDs. `deletedHere`: devices the person took off
    /// this Mac, which a tile showing every receiver shouldn't ask to bring back.
    init(
        source: Source, incoming: ImportedSetup, mine: RelaySetup,
        usedBy use: DashboardSetupUse, deletedHere: Set<UUID> = []
    ) {
        self.source = source
        self.incoming = incoming
        findDevices(mine: mine.devices.devices, use: use, deletedHere: deletedHere)
        if let file = incoming.settings { findConnections(file: file, mine: mine.settings, use: use) }
    }

    /// True when the dashboard has everything it uses. An address that differs isn't missing.
    var isEmpty: Bool { items.isEmpty }

    // MARK: Finding it

    private mutating func findDevices(mine: [ExternalDeviceConfig], use: DashboardSetupUse, deletedHere: Set<UUID>) {
        let file = incoming.devices?.devices ?? []
        let here = Dictionary(mine.map { ($0.id, $0) }) { first, _ in first }

        var found = Set<UUID>()
        let missing = file.filter { here[$0.id] == nil }
        if !missing.isEmpty {
            found = use.devices(among: file, missing: missing, mine: mine, deletedHere: deletedHere)
            // A console's battery names come from receivers it points at.
            var waiting = missing.filter { found.contains($0.id) }
            while let device = waiting.popLast() {
                let linked = DashboardSetupUse.ids(in: device)
                for other in missing where linked.contains(other.id) && found.insert(other.id).inserted {
                    waiting.append(other)
                }
            }
        }
        devices = missing.filter { found.contains($0.id) }

        for device in file {
            guard let ours = here[device.id], use.pointsAt(device, among: file + mine) else { continue }
            addMove(device.id, title: ours.displayTitle, kind: ours.kind.displayName,
                    here: (ours.host, Int(ours.port)), there: (device.host, Int(device.port)))
        }
    }

    private mutating func findConnections(
        file: DashboardSettingsSnapshot, mine: DashboardSettingsSnapshot, use: DashboardSetupUse
    ) {
        let theirPro = SavedConnections.proPresenter(file.proPresenterProfilesData) ?? []
        let myPro = SavedConnections.proPresenter(mine.proPresenterProfilesData) ?? []
        let hasMain = mine.hasProPresenter || myPro.contains { $0.id.uuidString == mine.proPresenterActiveProfileID }
        let theirMain = theirPro.first { $0.id.uuidString == file.proPresenterActiveProfileID }
        needsMainProPresenter = !hasMain && (theirMain != nil || file.hasProPresenter)
            && use.usesMainProPresenter(known: Set((theirPro + myPro).map(\.id)))
        proPresenter = theirPro.filter { profile in
            !myPro.contains { $0.id == profile.id }
                && (use.ids.contains(profile.id) || needsMainProPresenter && profile.id == theirMain?.id)
        }

        let theirResolume = ResolumeProfilesStore.saved(in: file.resolumeProfilesData)?.profiles ?? []
        let myResolume = ResolumeProfilesStore.saved(in: mine.resolumeProfilesData)?.profiles ?? []
        let mainResolume = !myResolume.contains(where: \.isEnabled) && use.usesMainResolume
            ? ResolumeProfilesStore.effectiveProfile(for: nil, in: theirResolume)?.id : nil
        resolume = theirResolume.filter { profile in
            !myResolume.contains { $0.id == profile.id } && (profile.id == mainResolume || use.ids.contains(profile.id))
        }

        let theirCompanion = CompanionProfilesStore.profiles(in: file.companionProfilesData) ?? []
        let myCompanion = CompanionProfilesStore.profiles(in: mine.companionProfilesData) ?? []
        let enabled = theirCompanion.filter(\.isEnabled)
        let mainCompanion = !myCompanion.contains(where: \.isEnabled) && use.usesMainCompanion && enabled.count == 1
            ? enabled[0].id : nil
        for profile in theirCompanion {
            let read = Set(myCompanion.flatMap(\.watchedValues).map(\.token))
            let values = profile.watchedValues.filter { !read.contains($0.token) && use.mentions($0) }
            if myCompanion.contains(where: { $0.id == profile.id }) {
                if !values.isEmpty { companionValues[profile.id] = values }
            } else if profile.id == mainCompanion || !values.isEmpty || use.ids.contains(profile.id) {
                companion.append(profile)
            }
        }

        needsOSC = file.oscEnabled && !mine.oscEnabled && use.hasStep("trigger.oscReceive")
        needsMIDI = file.midiEnabled && !mine.midiEnabled && use.hasStep("trigger.midiReceive")

        for profile in theirPro where use.ids.contains(profile.id) {
            guard let ours = myPro.first(where: { $0.id == profile.id }) else { continue }
            addMove(profile.id, title: ours.name, kind: "ProPresenter",
                    here: (ours.host, ours.port), there: (profile.host, profile.port))
        }
        for profile in theirResolume where use.ids.contains(profile.id) {
            guard let ours = myResolume.first(where: { $0.id == profile.id }) else { continue }
            addMove(profile.id, title: ours.name, kind: "Resolume",
                    here: (ours.host, ours.port), there: (profile.host, profile.port))
        }
        for profile in theirCompanion where use.ids.contains(profile.id) {
            guard let ours = myCompanion.first(where: { $0.id == profile.id }) else { continue }
            addMove(profile.id, title: ours.displayName, kind: "Companion",
                    here: (ours.endpoint.host, ours.endpoint.port), there: (profile.endpoint.host, profile.endpoint.port))
        }
    }

    private mutating func addMove(
        _ id: UUID, title: String, kind: String, here: (host: String, port: Int), there: (host: String, port: Int)
    ) {
        let mine = here.host.trimmingCharacters(in: .whitespacesAndNewlines)
        let theirs = there.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !mine.isEmpty, !theirs.isEmpty else { return }
        let sameHost = mine.lowercased() == theirs.lowercased()
        guard !sameHost || (here.port != there.port && here.port != 0 && there.port != 0) else { return }
        // The port only matters to the reader when it's the part that differs.
        moves.append(Move(id: id, title: title.isEmpty ? kind : title, subtitle: kind,
                          here: sameHost ? "\(mine):\(here.port)" : mine,
                          there: sameHost ? "\(theirs):\(there.port)" : theirs))
    }

    // MARK: Showing it

    var items: [Item] {
        func subtitle(_ kind: String, _ host: String) -> String {
            host.isEmpty ? kind : "\(kind) · \(host)"
        }
        var items = devices.map {
            Item(id: $0.id.uuidString, title: $0.displayTitle, subtitle: subtitle($0.kind.displayName, $0.host), isDevice: true)
        }
        items += proPresenter.map {
            Item(id: $0.id.uuidString, title: $0.name.isEmpty ? "ProPresenter" : $0.name, subtitle: subtitle("ProPresenter", $0.host))
        }
        if needsMainProPresenter, !takesSavedMainProPresenter, let file = incoming.settings {
            items.append(Item(id: "propresenter", title: "ProPresenter", subtitle: file.proPresenterHost))
        }
        items += resolume.map {
            Item(id: $0.id.uuidString, title: $0.name.isEmpty ? "Resolume" : $0.name, subtitle: subtitle("Resolume", $0.host))
        }
        items += companion.map {
            Item(id: $0.id.uuidString, title: $0.displayName, subtitle: subtitle("Companion", $0.endpoint.host))
        }
        for profile in CompanionProfilesStore.profiles(in: incoming.settings?.companionProfilesData) ?? [] {
            guard let values = companionValues[profile.id] else { continue }
            items.append(Item(
                id: "values.\(profile.id)", title: "\(values.count) \(values.count == 1 ? "value" : "values") from \(profile.displayName)",
                subtitle: "Companion"))
        }
        if needsOSC, let port = incoming.settings?.oscPort {
            items.append(Item(id: "osc", title: "OSC receiving", subtitle: "Turned off here · port \(port)"))
        }
        if needsMIDI { items.append(Item(id: "midi", title: "MIDI receiving", subtitle: "Turned off here")) }
        return items
    }

    /// The main ProPresenter is one of the saved connections, not an address of its own.
    private var takesSavedMainProPresenter: Bool {
        guard let file = incoming.settings else { return false }
        return (SavedConnections.proPresenter(file.proPresenterProfilesData) ?? [])
            .contains { $0.id.uuidString == file.proPresenterActiveProfileID }
    }

    // MARK: Adding it

    /// `setup` plus what's missing. Nothing it already has changes, except the address of what's
    /// in `switching`.
    func added(to setup: RelaySetup, switching: Set<UUID> = []) -> RelaySetup {
        var result = setup
        let theirDevices = incoming.devices?.devices ?? []
        for index in result.devices.devices.indices where switching.contains(result.devices.devices[index].id) {
            guard let theirs = theirDevices.first(where: { $0.id == result.devices.devices[index].id }) else { continue }
            result.devices.devices[index].host = theirs.host
            result.devices.devices[index].port = theirs.port
        }
        let known = Set(result.devices.devices.map(\.id))
        let newDevices = devices.filter { !known.contains($0.id) }
        result.devices.devices += newDevices

        guard let file = incoming.settings else { return result }
        for device in newDevices {
            let key = "\(device.kind.rawValue)|\(device.host.lowercased())|\(device.port)"
            guard let x32 = file.x32DeviceSettingsByKey?[key] else { continue }
            result.settings.x32DeviceSettingsByKey = (result.settings.x32DeviceSettingsByKey ?? [:])
                .merging([key: x32]) { ours, _ in ours }
        }

        addProPresenter(from: file, to: &result.settings, switching: switching)
        addResolume(from: file, to: &result.settings, switching: switching)
        addCompanion(from: file, to: &result.settings, switching: switching)
        if needsOSC, !result.settings.oscEnabled {
            result.settings.oscEnabled = true
            result.settings.oscPort = file.oscPort
        }
        // Which MIDI input to use stays this Mac's choice: its number means nothing on another.
        if needsMIDI { result.settings.midiEnabled = true }
        return result
    }

    private func addProPresenter(
        from file: DashboardSettingsSnapshot, to settings: inout DashboardSettingsSnapshot, switching: Set<UUID>
    ) {
        let ours = SavedConnections.proPresenter(settings.proPresenterProfilesData) ?? []
        let theirs = SavedConnections.proPresenter(file.proPresenterProfilesData) ?? []
        let all = ours.map { profile -> ProPresenterConnectionProfile in
            guard switching.contains(profile.id), let their = theirs.first(where: { $0.id == profile.id }) else { return profile }
            var profile = profile
            profile.host = their.host
            profile.port = their.port
            return profile
        } + proPresenter.filter { profile in !ours.contains { $0.id == profile.id } }
        if all != ours { settings.proPresenterProfilesData = try? JSONEncoder.stableKeyOrder().encode(all) }
        guard needsMainProPresenter else { return }
        if takesSavedMainProPresenter {
            settings.proPresenterActiveProfileID = file.proPresenterActiveProfileID
        } else if !settings.hasProPresenter {
            settings.takeProPresenter(from: file)
        }
    }

    private func addResolume(
        from file: DashboardSettingsSnapshot, to settings: inout DashboardSettingsSnapshot, switching: Set<UUID>
    ) {
        let saved = ResolumeProfilesStore.saved(in: settings.resolumeProfilesData)
        let ours = saved?.profiles ?? []
        let theirs = ResolumeProfilesStore.saved(in: file.resolumeProfilesData)?.profiles ?? []
        let switched = ours.map { profile -> ResolumeProfilesStore.Profile in
            guard switching.contains(profile.id), let their = theirs.first(where: { $0.id == profile.id }) else { return profile }
            var profile = profile
            profile.endpoint = their.endpoint
            return profile
        }
        let new = resolume.filter { profile in !ours.contains { $0.id == profile.id } }
        guard !new.isEmpty || switched != ours else { return }
        settings.resolumeProfilesData = ResolumeProfilesStore.data(
            profiles: switched + new, selectedProfileID: saved?.selectedProfileID)
    }

    private func addCompanion(
        from file: DashboardSettingsSnapshot, to settings: inout DashboardSettingsSnapshot, switching: Set<UUID>
    ) {
        let ours = CompanionProfilesStore.profiles(in: settings.companionProfilesData) ?? []
        let theirs = CompanionProfilesStore.profiles(in: file.companionProfilesData) ?? []
        var all = ours
        for index in all.indices {
            if switching.contains(all[index].id), let their = theirs.first(where: { $0.id == all[index].id }) {
                all[index].endpoint = their.endpoint
            }
            let new = (companionValues[all[index].id] ?? []).filter { !all[index].watchedValues.contains($0) }
            all[index].watchedValues += new.prefix(max(0, CompanionMonitor.maxWatchedValues - all[index].watchedValues.count))
        }
        all += companion.filter { profile in !ours.contains { $0.id == profile.id } }
        if all != ours { settings.companionProfilesData = CompanionProfilesStore.data(profiles: all) }
    }
}

/// What a dashboard's tiles and automations use. IDs and names are read from the saved form, so a
/// new kind of tile or step that stores a device counts without being listed here. Only uses that
/// name nothing ("the only console", "every receiver") need a rule of their own.
final class DashboardSetupUse {
    private let tabs: [DashboardTab]
    private let graphs: [DashboardGraph]
    private let modules: [DashboardModuleModel]

    init(tabs: [DashboardTab], universalGraph: DashboardGraph?) {
        // A tile that used to show a receiver can still hold its channel.
        self.tabs = tabs.map { tab in
            var tab = tab
            for index in tab.tiles.indices {
                let tile = tab.tiles[index]
                guard tile.shureSelectedChannel != nil, let modules = tile.modules,
                      !modules.contains(where: { $0.kind == .shureWireless && $0.shureConfig?.selectedChannel == nil })
                else { continue }
                tab.tiles[index].shureSelectedChannel = nil
            }
            return tab
        }
        graphs = tabs.compactMap(\.graph) + (universalGraph.map { [$0] } ?? [])
        modules = tabs.flatMap(\.tiles).flatMap { $0.modules ?? [] }
    }

    // Reading the saved form of a large dashboard takes a moment, so it waits until something
    // in the file isn't on this Mac.
    private lazy var text = Self.text(tabs) + Self.text(graphs)
    private(set) lazy var ids = Self.ids(inText: text)
    private lazy var names = SharedValueWirelessUsage.referencedNames(in: text)

    private static func text(_ value: some Encodable) -> String {
        (try? JSONEncoder().encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static let uuid = try? NSRegularExpression(pattern: "[0-9A-Fa-f]{8}-(?:[0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}")

    private static func ids(inText text: String) -> Set<UUID> {
        let source = text as NSString
        let matches = uuid?.matches(in: text, range: NSRange(location: 0, length: source.length)) ?? []
        return Set(matches.compactMap { UUID(uuidString: source.substring(with: $0.range)) })
    }

    static func ids(in value: some Encodable) -> Set<UUID> { ids(inText: text(value)) }

    // MARK: Devices

    /// A tile or step chose this device, by its ID or by its name in a value or text.
    func pointsAt(_ device: ExternalDeviceConfig, among all: [ExternalDeviceConfig]) -> Bool {
        ids.contains(device.id) || ids.contains(Self.oldStepID(for: device.id))
            || devicesNamed(among: all).contains(normalizeSharedValueName(device.name))
    }

    /// Which of `missing` the dashboard uses.
    func devices(
        among file: [ExternalDeviceConfig], missing: [ExternalDeviceConfig], mine: [ExternalDeviceConfig],
        deletedHere: Set<UUID>
    ) -> Set<UUID> {
        let myNames = Set(mine.map { normalizeSharedValueName($0.name) })
        let named = devicesNamed(among: file + mine).subtracting(myNames)
        var used = Set(missing.filter {
            ids.contains($0.id) || ids.contains(Self.oldStepID(for: $0.id))
                || named.contains(normalizeSharedValueName($0.name))
        }.map(\.id))

        // Tiles and steps that use every device of a kind.
        let overviews = modules.filter { $0.kind == .shureOverview }.map { $0.shureOverviewConfig ?? ShureOverviewModuleConfig() }
            .filter { $0.deviceScope == .allShureDevices }
        let usesEveryConsole = hasStep("action.sendAllConsoles")
        for device in missing where device.isEnabled && !deletedHere.contains(device.id) {
            let shown = overviews.contains {
                ShureOverviewModuleConfig.shows(kind: device.kind, includeSennheiser: $0.includeSennheiser)
            }
            if shown || (usesEveryConsole && device.kind == .audioConsole) { used.insert(device.id) }
        }

        // Ones that use "the only one", when this Mac has none to use instead.
        func useOnly(_ isKind: (ExternalDeviceConfig) -> Bool, if isUsed: Bool) {
            guard isUsed, !mine.contains(where: isKind) else { return }
            let candidates = file.filter(isKind)
            if candidates.count == 1 { used.insert(candidates[0].id) }
        }
        useOnly({ ConsoleMetersModuleModel.isSupportedConsole($0) }, if: modules.contains {
            if case .consoleMeters(let model) = $0.kind { return model.deviceID == nil }
            return false
        })
        useOnly({ KLANGCueModuleModel.isKLANG($0) }, if: usesOnlyKLANG)
        useOnly({ $0.kind == .audioConsole }, if: names.contains { $0.wholeMatch(of: /console_(ch|channel|input)?_?\d+/) != nil })
        useOnly({ $0.kind == .shureWireless || $0.kind == .sennheiserWireless },
                if: names.contains { $0.wholeMatch(of: /(mic|wireless)_(ch|channel|input)?_?\d+/) != nil })
        return used
    }

    private var usesOnlyKLANG: Bool {
        modules.contains {
            if case .klangCue(let model) = $0.kind { return model.deviceID == nil }
            return false
        } || buttonActions.contains {
            if case .klang(let config) = $0 { return config.deviceId == nil }
            return false
        } || graphs.contains { graph in
            graph.steps("action.klang").contains { graph.klangActionConfigByNodeId[$0]?.deviceId == nil }
        }
    }

    private var buttonActions: [ButtonModuleAction] {
        modules.flatMap { module -> [ButtonModuleAction] in
            guard case .button(let model) = module.kind else { return [] }
            return model.buttons.flatMap(\.actions).map(\.action)
        }
    }

    /// Names of devices the dashboard mentions: `#{stage_left_ch_1_battery}`,
    /// `#{integration_stage_left_online}`, `{Stage Left:1}`. With "FOH" and "FOH Wing", a value
    /// that starts with "foh_wing_" is the second one's.
    private func devicesNamed(among devices: [ExternalDeviceConfig]) -> Set<String> {
        let candidates = Set(devices.map { normalizeSharedValueName($0.name) }).subtracting([""])
        var found = Set<String>()
        for name in names where name.contains("_") {
            var best: (name: String, length: Int)?
            for prefix in ["", "integration_", "console_", "mic_", "wireless_"] where name.hasPrefix(prefix) {
                let rest = name.dropFirst(prefix.count)
                for candidate in candidates where rest.hasPrefix(candidate + "_") {
                    let length = prefix.count + candidate.count
                    if length > best?.length ?? 0 { best = (candidate, length) }
                }
            }
            if let best { found.insert(best.name) }
        }
        return found
    }

    /// Console steps made before devices were saved with them took their ID from the device's.
    static func oldStepID(for device: UUID) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(device.uuidString.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    // MARK: Connections

    func hasStep(_ kind: String) -> Bool { graphs.contains { !$0.steps(kind).isEmpty } }

    /// A tile or step with no ProPresenter of its own, or one nobody has, uses the Mac's main one.
    func usesMainProPresenter(known: Set<UUID>) -> Bool {
        func usesMain(_ id: UUID?) -> Bool { id.map { !known.contains($0) } ?? true }
        return modules.contains { $0.kind == .proPresenter && usesMain($0.proPresenterConfig?.connectionProfileID) }
            || graphs.contains { graph in
                graph.steps("action.proPresenterTrigger").contains {
                    usesMain(graph.proPresenterTriggerActionConfigByNodeId[$0]?.profileId)
                } || graph.steps("moduleGroup.proPresenterTrigger").contains {
                    usesMain(graph.proPresenterTriggerConfigByNodeId[$0]?.profileId)
                }
            }
    }

    var usesMainResolume: Bool {
        modules.contains {
            if case .resolume(let model) = $0.kind { return model.profileID == nil }
            return false
        } || graphs.contains { graph in
            graph.steps("action.resolumeTrigger").contains { graph.resolumeTriggerActionConfigByNodeId[$0]?.profileId == nil }
        }
    }

    var usesMainCompanion: Bool {
        buttonActions.contains {
            if case .companion(let config) = $0 { return config.profileId == nil }
            return false
        } || graphs.contains { graph in
            graph.steps("action.companion").contains { graph.companionActionConfigByNodeId[$0]?.profileId == nil }
        }
    }

    func mentions(_ variable: CompanionVariable) -> Bool {
        names.contains(normalizeSharedValueName(SharedValueCatalog.companionValueName(for: variable)))
    }
}

private extension DashboardGraph {
    /// The IDs of this kind's steps, as their settings are keyed.
    func steps(_ kind: String) -> [String] {
        moduleGroupNodeInstances.filter { $0.groupKey == kind }.map(\.id.uuidString)
    }
}

private extension ExternalDeviceConfig {
    var displayTitle: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? kind.displayName : name
    }
}

/// Devices the person took off this Mac. A tile that shows every receiver doesn't ask for them
/// again; one that points at such a device still does.
enum DeletedDevices {
    private static let key = "Relay.DeletedDeviceIDs"

    static func ids(in defaults: UserDefaults = .standard) -> Set<UUID> {
        Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    static func note(_ deleted: some Sequence<UUID>, in defaults: UserDefaults = .standard) {
        let new = deleted.map(\.uuidString)
        let old = (defaults.stringArray(forKey: key) ?? []).filter { !new.contains($0) }
        defaults.set(Array((old + new).suffix(500)), forKey: key)
    }
}
