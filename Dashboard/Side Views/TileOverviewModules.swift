//
//  TileOverviewModules.swift
//  Relay Dashboard
//
//  The modules the overview panel lists under each tile in Canvas view.
//

import Foundation

struct TileOverviewModuleRow: Identifiable, Equatable {
    let id: UUID
    let tileID: UUID
    /// The module kind ("Shure Wireless", "Webpage").
    let title: String
    /// What this module shows, when the model says: a person's name, a text header, a
    /// webpage's host, a file's name, button titles.
    let detail: String?
    let systemImage: String
    /// Why the module can't work as it's set up (`TileOverviewIssues`), or nil.
    var problem: String? = nil
}

enum TileOverviewModules {
    /// The tile's modules in display order.
    static func rows(for tile: DashboardTileModel) -> [TileOverviewModuleRow] {
        (tile.modules ?? [])
            .sorted { $0.order < $1.order }
            .map { module in
                TileOverviewModuleRow(
                    id: module.id,
                    tileID: tile.id,
                    title: title(for: module.kind),
                    detail: detail(for: module.kind),
                    systemImage: systemImage(for: module.kind)
                )
            }
    }

    /// The tile's modules in display order, with the detail the tile inspector shows
    /// (receiver and channel, console, countdown…) and any problem. The overview panel's list.
    static func rows(for tile: DashboardTileModel, lookup: TileOverviewLookup) -> [TileOverviewModuleRow] {
        (tile.modules ?? [])
            .sorted { $0.order < $1.order }
            .map { module in
                TileOverviewModuleRow(
                    id: module.id,
                    tileID: tile.id,
                    title: title(for: module.kind),
                    detail: detail(
                        for: module,
                        tileShureChannel: tile.shureSelectedChannel,
                        deviceName: lookup.deviceName,
                        proPresenterProfileName: lookup.proPresenterProfileName,
                        devices: lookup.devices
                    ),
                    systemImage: systemImage(for: module.kind),
                    problem: TileOverviewIssues.problem(for: module, in: tile, lookup: lookup)
                )
            }
    }

    static func title(for kind: DashboardModuleKind) -> String {
        switch kind {
        case .person: return "Person"
        case .pcoRundown: return "PCO Rundown"
        case .pcoTeamAssignments: return "PCO Team Assignments"
        case .rosterTeamAssignments: return "Roster Team Assignments"
        case .shureWireless: return "Shure Wireless"
        case .shureOverview: return "Shure Overview"
        case .sennheiserWireless: return "Sennheiser Wireless"
        case .youtubeStreamMonitor: return "YouTube Stream Monitor"
        case .webpage: return "Webpage"
        case .time: return "Time"
        case .timecode: return "Timecode"
        case .dawTransport: return "DAW Transport"
        case .rosterPicker: return "Picker"
        case .text: return "Text"
        case .image: return "Image"
        case .document: return "Document"
        case .ndi: return "NDI Feed"
        case .separator: return "Separator"
        case .proPresenter: return "ProPresenter"
        case .resolume: return "Resolume"
        case .dbReader: return "SPL Meter"
        case .liveTranscription: return "Live Transcription"
        case .button: return "Button"
        case .rta: return "RTA"
        case .spectrograph: return "Spectrograph"
        case .consoleMeters: return "Console Meters"
        case .klangCue: return "KLANG Cue"
        case .musicPlayer: return "Music Player"
        case .pcoLive: return "Planning Center LIVE"
        case .unsupported: return "Unsupported module"
        }
    }

    /// The module picker's symbol for each kind (`DashboardModuleCatalog`).
    static func systemImage(for kind: DashboardModuleKind) -> String {
        switch kind {
        case .person: return "person.crop.square"
        case .pcoRundown: return "list.bullet.rectangle.portrait"
        case .pcoTeamAssignments: return "person.2.crop.square.stack"
        case .rosterTeamAssignments: return "person.2.crop.square.stack.fill"
        case .shureWireless, .sennheiserWireless: return "dot.radiowaves.left.and.right"
        case .shureOverview: return "list.bullet.rectangle"
        case .youtubeStreamMonitor: return "play.rectangle.fill"
        case .webpage: return "globe"
        case .time: return "clock"
        case .timecode: return "timer"
        case .dawTransport: return "playpause"
        case .rosterPicker: return "list.bullet.below.rectangle"
        case .text: return "text.alignleft"
        case .image: return "photo"
        case .document: return "doc.richtext"
        case .ndi: return "play.tv"
        case .separator: return "line.horizontal.3"
        case .proPresenter: return "play.rectangle.on.rectangle"
        case .resolume: return "square.grid.3x3.square"
        case .dbReader: return "speaker.wave.2.fill"
        case .liveTranscription: return "text.bubble.fill"
        case .button: return "button.programmable"
        case .rta: return "waveform.badge.magnifyingglass"
        case .spectrograph: return "waveform"
        case .consoleMeters: return "slider.vertical.3"
        case .klangCue: return "headphones"
        case .musicPlayer: return "music.note"
        case .pcoLive: return "dot.radiowaves.left.and.right"
        case .unsupported: return "questionmark.square.dashed"
        }
    }

    static func detail(for kind: DashboardModuleKind) -> String? {
        let text: String?
        switch kind {
        case .person(let model):
            text = model.name
        case .text(let model):
            let header = model.header?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            text = header.isEmpty ? firstLine(of: String(model.content.characters)) : header
        case .webpage(let model):
            text = model.normalizedURL?.host() ?? model.trimmedURLString
        case .image(let model):
            text = model.displayName
        case .document(let model):
            text = model.displayName
        case .button(let model):
            let titles = model.buttons
                .map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            text = titles.isEmpty ? nil : GraphNodeOverview.list(titles)
        default:
            text = nil
        }
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The detail line in the tile inspector's module list: `detail(for:)` plus what only a
    /// module's settings say, so two modules of the same kind can be told apart.
    static func detail(
        for module: DashboardModuleModel,
        tileShureChannel: ExternalDevicesStore.ShureSelectedChannel? = nil,
        deviceName: (UUID) -> String?,
        proPresenterProfileName: (UUID) -> String? = { ProPresenterProfilesStore.loadProfile(id: $0)?.name },
        devices: [ExternalDeviceConfig]? = nil
    ) -> String? {
        switch module.kind {
        case .shureWireless:
            // A module with no channel yet takes the tile's older, tile-wide one when shown.
            guard let channel = module.shureConfig?.selectedChannel ?? tileShureChannel else {
                return "No channel chosen"
            }
            return "\(deviceName(channel.deviceID) ?? "Missing receiver") · channel \(channel.channelIndex)"
        case .sennheiserWireless:
            guard let config = module.sennheiserConfig, let id = config.externalDeviceID else {
                return "No channel chosen"
            }
            return "\(deviceName(id) ?? "Missing receiver") · channel \(config.channelIndex)"
        case .time:
            let config = module.timeConfig ?? TimeModuleConfig()
            let mode = TimeModuleView.TimeDisplayMode(rawValue: config.modeRaw) ?? .clock
            if mode == .countdown {
                return "Countdown · \(countdownText(seconds: config.countdownSeconds))"
            }
            return mode.title
        case .consoleMeters(let model):
            // With the device list, name the console the module really reads, which may be
            // the only one set up when none is picked.
            let resolved = devices.flatMap { model.resolvedDeviceID(in: $0) }
            guard let id = resolved ?? model.deviceID else { return "No console chosen" }
            var name = deviceName(id) ?? "Missing console"
            if devices != nil, resolved == nil, deviceName(id) != nil { name += " (no meters)" }
            guard let channels = channelsText(model.channels) else { return name }
            return "\(name) · \(channels)"
        case .klangCue(let model):
            let resolved = devices.flatMap { model.resolvedDeviceID(in: $0) }
            guard let id = resolved ?? model.deviceID else { return "No processor chosen" }
            return deviceName(id) ?? "Missing processor"
        case .proPresenter:
            guard let id = module.proPresenterConfig?.connectionProfileID else { return "No connection chosen" }
            return proPresenterProfileName(id) ?? "Missing connection"
        default:
            return detail(for: module.kind)
        }
    }

    /// "channel 3", "channels 1–16" for a run, or "5 channels" for a scattered pick.
    static func channelsText(_ channels: [Int]) -> String? {
        let sorted = channels.sorted()
        guard let first = sorted.first, let last = sorted.last else { return nil }
        if sorted.count == 1 { return "channel \(first)" }
        if last - first + 1 == sorted.count, Set(sorted).count == sorted.count {
            return "channels \(first)\u{2013}\(last)"
        }
        return "\(sorted.count) channels"
    }

    /// "5:00", or "1:05:00" past an hour.
    static func countdownText(seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    private static func firstLine(of text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.count > 60 ? String(line.prefix(60)) + "…" : line
    }

    /// Text search over a tile's modules: kind names and details.
    static func matches(_ tile: DashboardTileModel, query: String) -> Bool {
        matches(rows(for: tile), query: query)
    }

    /// Text search over the overview panel's module lines (kinds and fuller details).
    static func matches(_ rows: [TileOverviewModuleRow], query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return true }
        return rows.contains { row in
            row.title.localizedCaseInsensitiveContains(q)
                || (row.detail?.localizedCaseInsensitiveContains(q) ?? false)
        }
    }
}
