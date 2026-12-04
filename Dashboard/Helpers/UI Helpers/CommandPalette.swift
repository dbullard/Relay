//
//  CommandPalette.swift
//  Relay
//
//  View ▸ Command Palette (⌘K): one search box for everything in the dashboard. Type a
//  few letters to run a menu command, add a module or node, or jump to any tab, tile,
//  module or Automation node, all from the keyboard. The root view supplies the items
//  (the Automation View adds its own); this file has the model, the ranking and the panel.
//

import SwiftUI

struct CommandPaletteItem: Identifiable {
    enum Section: String {
        case recent = "Recent"
        case commands = "Commands"
        case add = "Add"
        case tabs = "Tabs"
        case tiles = "Tiles"
        case automation = "Automation"
    }

    /// Stable across openings, so recent commands can be remembered.
    let id: String
    let title: String
    let section: Section
    let systemImage: String
    /// As the menu shows it, for example "⇧⌘N".
    var shortcut: String? = nil
    /// Other words it should be found by ("remove" for Delete).
    var keywords: [String] = []
    /// Shown dimmed after the title, and searched: where a tile is and what it holds.
    var subtitle: String? = nil
    let perform: () -> Void
}

/// Sent with `.dashboardCommandPaletteCollectGraphItems` as the palette opens. The showing
/// Automation View hands its nodes and Add Node entries to `deliver`, which may run after
/// the palette is already up.
final class CommandPaletteGraphRequest {
    let deliver: ([CommandPaletteItem]) -> Void

    init(deliver: @escaping ([CommandPaletteItem]) -> Void) {
        self.deliver = deliver
    }
}

/// Whether the palette is showing, for key handlers outside SwiftUI focus (the canvas key
/// catcher and the graph's key monitor) that must leave its search field alone.
@MainActor
enum CommandPalettePresence {
    static var isOpen = false
}

enum CommandPaletteSearch {
    /// Items matching `query`, best first. Every word of the query has to match the title,
    /// a keyword or the subtitle: as a prefix of the text, of a word in it, the words'
    /// initials ("gs" for Group Selected) or, scoring lowest, its letters in order. A match
    /// in the title counts a little more than one elsewhere.
    static func ranked(_ items: [CommandPaletteItem], query: String) -> [CommandPaletteItem] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        let scored = items.enumerated().compactMap { index, item -> (score: Int, index: Int, item: CommandPaletteItem)? in
            var total = 0
            for word in words {
                let titleScore = score(word, in: item.title)
                let otherScore = (item.keywords + [item.subtitle].compactMap { $0 })
                    .compactMap { score(word, in: $0) }.max().map { $0 - 50 }
                guard let best = [titleScore, otherScore].compactMap({ $0 }).max() else { return nil }
                total += best
            }
            return (total, index, item)
        }
        return scored
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            .map(\.item)
    }

    /// How well `query` (one lowercased word) matches `text`, or nil when it doesn't.
    static func score(_ query: String, in text: String) -> Int? {
        let text = text.lowercased()
        guard !query.isEmpty else { return 0 }
        if text == query { return 1000 }
        if text.hasPrefix(query) { return 900 }
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if words.contains(where: { $0.hasPrefix(query) }) { return 800 }
        if text.contains(query) { return 700 }
        if query.count >= 2, String(words.compactMap(\.first)).hasPrefix(query) { return 650 }

        // Letters in order; tighter matches score higher.
        var gaps = 0
        var searchStart = text.startIndex
        for character in query {
            guard let found = text[searchStart...].firstIndex(of: character) else { return nil }
            gaps += text.distance(from: searchStart, to: found)
            searchStart = text.index(after: found)
        }
        return max(100, 500 - gaps * 10)
    }
}

/// Remembers the commands run from the palette, most recent first, so an empty search
/// starts with them.
enum CommandPaletteRecents {
    static let defaultsKey = "relay.commandPalette.recentIDs"
    static let limit = 5

    static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: defaultsKey) ?? []
    }

    static func record(_ id: String, _ defaults: UserDefaults = .standard) {
        defaults.set(updated(load(defaults), adding: id), forKey: defaultsKey)
    }

    static func updated(_ ids: [String], adding id: String) -> [String] {
        Array(([id] + ids.filter { $0 != id }).prefix(limit))
    }
}

struct CommandPaletteView: View {
    let items: [CommandPaletteItem]
    let recentIDs: [String]
    let onRun: (CommandPaletteItem) -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var highlightedID: String?
    @FocusState private var isSearchFocused: Bool

    private struct Row: Identifiable {
        let item: CommandPaletteItem
        let section: CommandPaletteItem.Section
        /// Unique even when a recent command is also listed under Commands.
        var id: String { "\(section.rawValue):\(item.id)" }
    }

    private var rows: [Row] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let recents = recentIDs.compactMap { byID[$0] }.map { Row(item: $0, section: .recent) }
            return recents + items.map { Row(item: $0, section: $0.section) }
        }
        return CommandPaletteSearch.ranked(items, query: trimmed)
            .prefix(60)
            .map { Row(item: $0, section: $0.section) }
    }

    var body: some View {
        let rows = rows
        let highlighted = rows.first { $0.id == highlightedID } ?? rows.first

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search commands, tabs and tiles", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($isSearchFocused)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                    // Read the rows and highlight when the key arrives, not when this
                    // closure was made: a submit action can be an earlier body's.
                    .onSubmit { run(currentHighlightedRow()) }
                    .onKeyPress(.return) { run(currentHighlightedRow()); return .handled }
                    .onKeyPress(.downArrow) { move(by: 1); return .handled }
                    .onKeyPress(.upArrow) { move(by: -1); return .handled }
                    .onKeyPress(.escape) { onDismiss(); return .handled }
                    .accessibilityLabel("Search commands, tabs and tiles")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            if rows.isEmpty {
                Text("No matching commands")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                if index == 0 || rows[index - 1].section != row.section {
                                    Text(row.section.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 16)
                                        .padding(.top, index == 0 ? 8 : 12)
                                        .padding(.bottom, 4)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                rowView(row, isHighlighted: row.id == highlighted?.id)
                                    .id(row.id)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .onChange(of: highlightedID) { _, id in
                        guard let id else { return }
                        proxy.scrollTo(id)
                    }
                }
            }
        }
        .frame(width: 560)
        .frame(maxHeight: 440)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        .onAppear {
            // Once now and once after this pass: the first can land before the field is in
            // the window, and then typing went nowhere until you clicked the field.
            isSearchFocused = true
            DispatchQueue.main.async { isSearchFocused = true }
        }
        .onChange(of: query) { _, _ in highlightedID = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Palette")
        .accessibilityAddTraits(.isModal)
    }

    private func rowView(_ row: Row, isHighlighted: Bool) -> some View {
        Button {
            run(row)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: row.item.systemImage)
                    .frame(width: 20)
                    .foregroundStyle(isHighlighted ? Color.white : Color.secondary)
                    .accessibilityHidden(true)
                Text(row.item.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let subtitle = row.item.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .lineLimit(1)
                        .foregroundStyle(isHighlighted ? Color.white.opacity(0.75) : Color.secondary)
                }
                Spacer(minLength: 12)
                if let shortcut = row.item.shortcut {
                    Text(shortcut)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : Color.secondary)
                        .accessibilityLabel("Shortcut \(shortcut)")
                }
            }
            .foregroundStyle(isHighlighted ? Color.white : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHighlighted ? Color.accentColor : Color.clear)
            )
            .contentShape(Rectangle())
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .onHover { inside in
            if inside { highlightedID = row.id }
        }
        #endif
    }

    private func currentHighlightedRow() -> Row? {
        let rows = rows
        return rows.first { $0.id == highlightedID } ?? rows.first
    }

    private func move(by step: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == highlightedID } ?? 0
        let next = min(max(index + step, 0), rows.count - 1)
        highlightedID = rows[next].id
    }

    private func run(_ row: Row?) {
        guard let row else { return }
        onRun(row.item)
    }
}
