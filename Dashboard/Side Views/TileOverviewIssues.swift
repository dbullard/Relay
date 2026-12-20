//
//  TileOverviewIssues.swift
//  Relay Dashboard
//
//  Which modules can't work as they're set up: a receiver, console, processor or
//  ProPresenter connection that was never chosen or was removed, an audio module with
//  no input, a roster module with no roster, a webpage with no address, an image or
//  document with no file. The Tile Overview lists these under
//  Needs Attention. Read from the saved dashboard and settings only, never the network.
//

import Foundation

/// The devices and connections a module can point at, by id, so modules can be checked
/// and described without touching the live stores.
struct TileOverviewLookup: Equatable {
    /// Every device in Settings > Devices. Console Meters and KLANG Cue resolve their device
    /// from this the same way the modules do (only supported consoles; the only one when
    /// none is picked), so the panel and the tile agree.
    var devices: [ExternalDeviceConfig] = []
    var deviceNames: [UUID: String] = [:]
    var proPresenterProfileNames: [UUID: String] = [:]
    /// The audio inputs set up in Settings, by id. Nil when not known, so no input is
    /// called removed.
    var audioInputIDs: Set<UUID>? = nil
    /// The dashboard's rosters. Nil when not known, so no roster is called missing.
    var rosters: [DashboardRoster]? = nil
    /// Whether the tab has the older tab-wide roster a Picker with no roster reads.
    var tabHasRosterColumns: Bool = true
    /// Whether Relay is signed in to Planning Center (the stored flag the PCO tiles read,
    /// not the keychain). Nil when not known, so no Planning Center tile is flagged.
    var pcoSignedIn: Bool? = nil

    /// Whether the tab is shared between computers, which each choose their own gear.
    var tabIsShared = false

    /// Words for gear a module points at that isn't on this computer.
    func missing(_ gear: String) -> String {
        tabIsShared ? "its \(gear) isn\u{2019}t set up on this computer" : "its \(gear) was removed"
    }

    func deviceName(_ id: UUID) -> String? { deviceNames[id] }
    func proPresenterProfileName(_ id: UUID) -> String? { proPresenterProfileNames[id] }

    init(devices: [ExternalDeviceConfig] = [], proPresenterProfileNames: [UUID: String] = [:]) {
        self.devices = devices
        self.deviceNames = Dictionary(devices.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        self.proPresenterProfileNames = proPresenterProfileNames
    }

    init(devices: [ExternalDeviceConfig], proPresenterProfiles: [ProPresenterConnectionProfile]) {
        self.init(
            devices: devices,
            proPresenterProfileNames: Dictionary(
                proPresenterProfiles.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first }
            )
        )
    }
}

/// One module that can't work as it's set up.
struct TileOverviewIssue: Identifiable, Equatable {
    let tileID: UUID
    let moduleID: UUID
    /// The module kind ("Shure Wireless").
    let moduleTitle: String
    let systemImage: String
    /// What's wrong, as the end of a sentence: "its receiver was removed".
    let problem: String

    var id: UUID { moduleID }

    /// "Shure Wireless: its receiver was removed".
    var summary: String { "\(moduleTitle): \(problem)" }
}

enum TileOverviewIssues {
    /// What's wrong with this module, or nil when it can work as set up.
    /// `tile` supplies the older tile-wide Shure channel a module without its own uses.
    static func problem(
        for module: DashboardModuleModel,
        in tile: DashboardTileModel,
        lookup: TileOverviewLookup
    ) -> String? {
        switch module.kind {
        case .shureWireless:
            guard let channel = module.shureConfig?.selectedChannel ?? tile.shureSelectedChannel else {
                return "no channel chosen"
            }
            return lookup.deviceName(channel.deviceID) == nil ? lookup.missing("receiver") : nil
        case .sennheiserWireless:
            guard let id = module.sennheiserConfig?.externalDeviceID else { return "no channel chosen" }
            return lookup.deviceName(id) == nil ? lookup.missing("receiver") : nil
        case .consoleMeters(let model):
            if model.resolvedDeviceID(in: lookup.devices) != nil { return nil }
            guard let id = model.deviceID else { return "no console chosen" }
            return lookup.deviceName(id) == nil ? lookup.missing("console") : "its console can’t show meters"
        case .pcoLive:
            return nil
        case .klangCue(let model):
            if model.resolvedDeviceID(in: lookup.devices) != nil { return nil }
            guard let id = model.deviceID else { return "no processor chosen" }
            return lookup.deviceName(id) == nil ? lookup.missing("processor") : "its device isn’t a KLANG processor"
        case .proPresenter:
            guard let id = module.proPresenterConfig?.connectionProfileID else { return "no connection chosen" }
            return lookup.proPresenterProfileName(id) == nil ? lookup.missing("connection") : nil
        case .webpage(let model):
            return model.trimmedURLString.isEmpty ? "no address" : nil
        case .image(let model):
            let hasFile = !(model.cachedFilePath ?? "").isEmpty || model.relayFileHash != nil
            return hasFile ? nil : "no image chosen"
        case .document(let model):
            let hasFile = model.fileBookmarkData != nil
                || !(model.filePath ?? "").isEmpty
                || !(model.cachedFilePath ?? "").isEmpty
            return hasFile ? nil : "no file chosen"
        case .dbReader(let model):
            return inputProblem(model.inputID, lookup: lookup)
        case .rta(let model):
            if model.inputID == nil, !model.additionalInputIDs.isEmpty { return nil }
            return inputProblem(model.inputID, lookup: lookup)
        case .spectrograph(let model):
            // Linked to the RTA, it reads the RTA's input instead of its own.
            return model.linkToRTA ? nil : inputProblem(model.inputID, lookup: lookup)
        case .liveTranscription(let model):
            return model.sources.contains(where: \.isEnabled) ? nil : "no input turned on"
        case .ndi(let model):
            return model.sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "no source chosen" : nil
        case .rosterTeamAssignments:
            // It reads the chosen People roster, or the first one there is when none was chosen.
            // A shared tab brings its own.
            let config = module.rosterTeamAssignmentsConfig ?? .defaults()
            guard let rosters = lookup.rosters, config.validRosterCopy == nil else { return nil }
            if let id = config.selectedRosterID {
                return rosters.contains { $0.id == id && $0.kind == .people } ? nil : "its roster was removed"
            }
            return rosters.contains { $0.kind == .people } ? nil : "no People roster"
        case .rosterPicker(let model):
            if let id = model.selectedRosterID {
                // A removed roster still shows the values the module saved from it.
                guard let rosters = lookup.rosters, model.cachedRosterColumns == nil else { return nil }
                return rosters.contains { $0.id == id } ? nil : "its roster was removed"
            }
            return lookup.tabHasRosterColumns ? nil : "no roster chosen"
        case .pcoRundown:
            // A Services Live page at a typed address loads without signing in.
            if let config = module.pcoConfig, config.showLiveView, config.liveUseCustomURL,
               !(config.liveURLOverride ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return nil
            }
            return lookup.pcoSignedIn == false ? "not signed in to Planning Center" : nil
        case .pcoTeamAssignments:
            return lookup.pcoSignedIn == false ? "not signed in to Planning Center" : nil
        case .unsupported:
            return "made by a newer Relay, so this version can\u{2019}t show it"
        default:
            return nil
        }
    }

    /// An audio module with no input, or one whose input was deleted in Settings.
    private static func inputProblem(_ id: UUID?, lookup: TileOverviewLookup) -> String? {
        guard let id else { return "no input chosen" }
        guard let known = lookup.audioInputIDs else { return nil }
        return known.contains(id) ? nil : lookup.missing("input")
    }

    /// Every problem on the visible tiles, in list order (tile, then module order).
    /// Hidden tiles aren't on the dashboard, so they're left out.
    static func issues(in items: [TileOverviewListItem]) -> [TileOverviewIssue] {
        items.filter { !$0.tile.isHidden }.flatMap { item in
            item.modules.compactMap { module in
                guard let problem = module.problem else { return nil }
                return TileOverviewIssue(
                    tileID: item.tile.id,
                    moduleID: module.id,
                    moduleTitle: module.title,
                    systemImage: module.systemImage,
                    problem: problem
                )
            }
        }
    }

    static func issues(in tab: DashboardTab, lookup: TileOverviewLookup) -> [TileOverviewIssue] {
        issues(in: TileOverviewListItem.items(in: tab, lookup: lookup))
    }
}

/// One tile row in the overview panel, worked out once per change of the tab so the row,
/// its accessibility text and its menu don't each rebuild the module lines.
struct TileOverviewListItem: Identifiable, Equatable {
    /// Position in the tab's drawing order.
    let index: Int
    let tile: DashboardTileModel
    /// The tile's name, or "Tile 3" when it has none.
    let title: String
    let modules: [TileOverviewModuleRow]

    var id: UUID { tile.id }
    var hasProblem: Bool { modules.contains { $0.problem != nil } }

    static func items(in tab: DashboardTab, lookup: TileOverviewLookup) -> [TileOverviewListItem] {
        var lookup = lookup
        lookup.tabHasRosterColumns = !tab.rosterColumns.isEmpty
        lookup.tabIsShared = tab.syncGroupID != nil
        return tab.tiles.enumerated().map { index, tile in
            TileOverviewListItem(
                index: index,
                tile: tile,
                title: TileEditorCopy.displayName(tileName: tile.name, index: index),
                modules: TileOverviewModules.rows(for: tile, lookup: lookup)
            )
        }
    }

    /// The items whose name, summary or module lines contain the query (case ignored).
    /// An empty query keeps every item.
    static func filter(_ items: [TileOverviewListItem], query: String, in tab: DashboardTab) -> [TileOverviewListItem] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return items }
        return items.filter { item in
            item.title.localizedCaseInsensitiveContains(q)
                || tileSummaryStatic(for: item.tile, in: tab).localizedCaseInsensitiveContains(q)
                || TileOverviewModules.matches(item.modules, query: q)
        }
    }

    /// The Tiles header's count: "5", or "1 of 5" while searching.
    static func countText(shown: Int, total: Int, isSearching: Bool) -> String {
        isSearching ? "\(shown) of \(total)" : "\(total)"
    }
}
