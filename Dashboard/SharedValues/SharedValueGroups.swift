//
//  SharedValueGroups.swift
//  Relay
//
//  Ways to find and scan variables that their generated names alone don't give:
//  words a variable can be searched by (its source, not its name), and groups with
//  short labels for the sources that create many similar variables.
//

import Foundation

// MARK: - Search terms

/// Words a variable is also found by, from where it comes from. Names are generated
/// from whatever the user called a device or tab ("axient_ch_1_battery"), so searching
/// "shure" or "pco" by name alone misses them.
enum SharedValueSearchTerms {
    static func keywords(for binding: SharedValueBinding) -> [String] {
        switch binding {
        case .manual: return ["manual", "custom"]
        case .computed: return ["computed", "formula", "expression"]
        case let .shure(_, _, field): return ["shure", "wireless", "mic", field.label]
        case let .sennheiser(_, _, field): return ["sennheiser", "wireless", "mic", field.label]
        case .osc: return ["osc"]
        case .triggerPayload: return ["automation", "trigger"]
        case let .system(key):
            switch key.split(separator: ":").first.map(String.init) ?? "" {
            case "clock": return ["clock", "time", "date"]
            case "planningcenter": return ["pco", "planning center", "plan", "services"]
            case "roster": return ["roster"]
            case "propresenter": return ["propresenter", "pro7", "slide", "lyrics"]
            case "transcription": return ["transcription", "captions", "subtitles"]
            case "console": return ["console", "mixer", "digico"]
            case "computer": return ["computer", "synced"]
            case "companion": return ["companion", "bitfocus", "stream deck"]
            case "integration": return ["integration", "device"]
            default: return []
            }
        }
    }

    /// Whether every word of `query` starts one of the words in `keywords`.
    static func matches(_ query: String, keywords: [String]) -> Bool {
        let queryWords = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !queryWords.isEmpty else { return false }
        let words = keywords.flatMap { $0.lowercased().split { !$0.isLetter && !$0.isNumber } }
        return queryWords.allSatisfy { queryWord in words.contains { $0.hasPrefix(queryWord) } }
    }
}

extension WirelessSharedValueField {
    var label: String {
        switch self {
        case .batteryPercent: "Battery %"
        case .rf: "RF"
        case .audio: "Audio"
        case .connected: "Connected"
        }
    }
}

// MARK: - Groups

/// A group of variables in the Variables window: a receiver, a roster, a slide feed.
struct SharedValueGroup: Identifiable, Equatable {
    struct Row: Identifiable, Equatable {
        let value: SharedValue
        /// Short label within the group ("Battery %", "Slide text"); the row also shows
        /// the full token.
        let label: String
        var id: UUID { value.id }
    }

    let id: String
    let title: String
    let systemImage: String
    var rows: [Row] = []
    var subgroups: [SharedValueGroup] = []

    var count: Int { rows.count + subgroups.reduce(0) { $0 + $1.count } }
}

/// Builds `SharedValueGroup`s for sources that make many variables with long names.
/// Lookups answer nil when a device, tab or tile isn't known (deleted, or from another
/// dashboard); the group then falls back to what the variable itself says.
struct SharedValueGroupOrganizer {
    var deviceName: (UUID) -> String? = { _ in nil }
    var channelName: (UUID, Int) -> String? = { _, _ in nil }
    var tabName: (UUID) -> String? = { _ in nil }
    /// Where a tile (or a module in one) is: its name, if it has one, and its tab's.
    var tileLocation: (UUID) -> (tileName: String?, tabName: String)? = { _ in nil }

    /// Receiver, then channel; rows are the channel's fields.
    func wireless(_ values: [SharedValue]) -> [SharedValueGroup] {
        struct Key: Hashable { let deviceID: UUID; let isShure: Bool }
        var byDevice: [Key: [Int: [(WirelessSharedValueField, SharedValue)]]] = [:]
        for value in values {
            switch value.binding {
            case let .shure(deviceID, channel, field):
                byDevice[Key(deviceID: deviceID, isShure: true), default: [:]][channel, default: []].append((field, value))
            case let .sennheiser(deviceID, channel, field):
                byDevice[Key(deviceID: deviceID, isShure: false), default: [:]][channel, default: []].append((field, value))
            default:
                continue
            }
        }
        let fieldOrder = WirelessSharedValueField.allCases
        return byDevice.map { key, channels in
            let subgroups = channels.keys.sorted().map { channel -> SharedValueGroup in
                let name = channelName(key.deviceID, channel)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let rows = channels[channel, default: []]
                    .sorted { (fieldOrder.firstIndex(of: $0.0) ?? 0) < (fieldOrder.firstIndex(of: $1.0) ?? 0) }
                    .map { SharedValueGroup.Row(value: $0.1, label: $0.0.label) }
                return SharedValueGroup(
                    id: "wireless:\(key.deviceID):\(channel)",
                    title: name.isEmpty ? "CH \(channel)" : "CH \(channel) · \(name)",
                    systemImage: "mic",
                    rows: rows
                )
            }
            return SharedValueGroup(
                id: "wireless:\(key.deviceID)",
                title: deviceName(key.deviceID) ?? (key.isShure ? "Shure receiver" : "Sennheiser receiver"),
                systemImage: "antenna.radiowaves.left.and.right",
                subgroups: subgroups
            )
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// Roster tab, then row; rows are the row's columns, the whole-row data last.
    func rosters(_ values: [SharedValue]) -> [SharedValueGroup] {
        var byTab: [String: [String: [SharedValue]]] = [:]
        for value in values {
            guard let parts = Self.keyParts(value, prefix: "roster"), parts.count >= 3 else { continue }
            byTab[parts[0], default: [:]][parts[1], default: []].append(value)
        }
        return byTab.map { tabID, rows in
            let tabTitle = UUID(uuidString: tabID).flatMap(tabName) ?? "Roster"
            let subgroups = rows.map { rowID, rowValues -> (number: Int?, group: SharedValueGroup) in
                let number = rowValues.lazy.compactMap { Self.rosterRowNumber(in: $0.name) }.first
                let sorted = rowValues.sorted { lhs, rhs in
                    let lhsIsData = Self.keyParts(lhs, prefix: "roster")?.last == "json"
                    let rhsIsData = Self.keyParts(rhs, prefix: "roster")?.last == "json"
                    if lhsIsData != rhsIsData { return rhsIsData }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
                let group = SharedValueGroup(
                    id: "roster:\(tabID):\(rowID)",
                    title: number.map { "Row \($0)" } ?? "Row",
                    systemImage: "list.bullet",
                    rows: sorted.map { value in
                        let isData = Self.keyParts(value, prefix: "roster")?.last == "json"
                        return .init(value: value, label: isData ? "Whole row (JSON)" : Self.rosterColumnLabel(in: value.name))
                    }
                )
                return (number, group)
            }
            .sorted { ($0.number ?? .max, $0.group.id) < ($1.number ?? .max, $1.group.id) }
            .map(\.group)
            return SharedValueGroup(id: "roster:\(tabID)", title: tabTitle, systemImage: "tablecells", subgroups: subgroups)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// One group per ProPresenter tile.
    func proPresenter(_ values: [SharedValue]) -> [SharedValueGroup] {
        fieldGroups(values, prefix: "propresenter", systemImage: "play.rectangle", fallbackTitle: "ProPresenter", fields: [
            ("connected", "Connected"), ("presentation", "Presentation"), ("slide_number", "Slide number"),
            ("slide_total", "Slide count"), ("slide_text", "Slide text"), ("group", "Group"),
        ])
    }

    /// One group per transcription tile.
    func transcription(_ values: [SharedValue]) -> [SharedValueGroup] {
        fieldGroups(values, prefix: "transcription", systemImage: "captions.bubble", fallbackTitle: "Transcription", fields: [
            ("text", "Latest text"), ("source", "Source"), ("final", "Is final"), ("input_level", "Input level"),
        ])
    }

    private func fieldGroups(
        _ values: [SharedValue],
        prefix: String,
        systemImage: String,
        fallbackTitle: String,
        fields: [(key: String, label: String)]
    ) -> [SharedValueGroup] {
        var byOwner: [String: [(field: String, value: SharedValue)]] = [:]
        for value in values {
            guard let parts = Self.keyParts(value, prefix: prefix), parts.count >= 2 else { continue }
            byOwner[parts[0], default: []].append((parts[1], value))
        }
        let order = fields.map(\.key)
        return byOwner.map { ownerID, entries in
            let location = UUID(uuidString: ownerID).flatMap(tileLocation)
            let title = location.map { $0.tileName ?? "\(fallbackTitle) · \($0.tabName)" }
                ?? "\(fallbackTitle) \(ownerID.prefix(8))"
            let rows = entries
                .sorted { (order.firstIndex(of: $0.field) ?? .max) < (order.firstIndex(of: $1.field) ?? .max) }
                .map { entry in
                    SharedValueGroup.Row(
                        value: entry.value,
                        label: fields.first { $0.key == entry.field }?.label ?? Self.prettified(entry.field)
                    )
                }
            return SharedValueGroup(id: "\(prefix):\(ownerID)", title: title, systemImage: systemImage, rows: rows)
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    /// A system value's key after `prefix:`, split on colons.
    private static func keyParts(_ value: SharedValue, prefix: String) -> [String]? {
        guard case let .system(key) = value.binding, key.hasPrefix(prefix + ":") else { return nil }
        return key.dropFirst(prefix.count + 1).split(separator: ":").map(String.init)
    }

    /// The row number in a roster name: `roster_<tab>_row_<n>_<column>`.
    static func rosterRowNumber(in name: String) -> Int? {
        guard let range = name.range(of: "_row_", options: .backwards) else { return nil }
        return Int(name[range.upperBound...].prefix { $0.isNumber })
    }

    /// The column part of a roster name, readable: "worship_leader" → "Worship leader".
    static func rosterColumnLabel(in name: String) -> String {
        guard let range = name.range(of: "_row_", options: .backwards) else { return name }
        let afterRow = name[range.upperBound...].drop { $0.isNumber }
        let column = afterRow.hasPrefix("_") ? String(afterRow.dropFirst()) : String(afterRow)
        return column.isEmpty ? name : prettified(column)
    }

    static func prettified(_ name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
}
