//
//  CommandPalette.swift
//  Relay
//
//  View ▸ Command Palette (⌘K): one search box for everything in the dashboard. Type a
//  few letters to run a menu command, add a module or node, or jump to any tab, tile,
//  module or Automation node, or insert a variable where you were typing, all from the
//  keyboard. Results come grouped by section, a few from each, and the bar under the
//  search field (or Tab) narrows them to one section. The root view supplies the items
//  (the Automation View adds its own); this file has the model, the ranking, the layout
//  and the panel.
//

import SwiftUI

struct CommandPaletteItem: Identifiable {
    /// Declared in display order.
    enum Section: String, CaseIterable {
        case recent = "Recent"
        case commands = "Commands"
        case add = "Add"
        case tabs = "Tabs"
        case tiles = "Tiles"
        case automation = "Automation"
        /// Listed only once something is typed: a dashboard can have thousands.
        case variables = "Variables"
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
    /// Shown at the trailing edge where a shortcut would be: what choosing it does
    /// ("Insert" or "Copy" for a variable).
    var trailingNote: String? = nil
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
    /// initials ("gs" for Group Selected) or, scoring lowest and in the title only, its
    /// letters in order and close together. A match in the title counts a little more
    /// than one elsewhere.
    static func ranked(_ items: [CommandPaletteItem], query: String) -> [CommandPaletteItem] {
        let words = query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return items }
        let scored = items.enumerated().compactMap { index, item -> (score: Int, index: Int, item: CommandPaletteItem)? in
            var total = 0
            for word in words {
                let titleScore = score(word, in: item.title)
                let otherScore = (item.keywords + [item.subtitle].compactMap { $0 })
                    .compactMap { score(word, in: $0, lettersInOrder: false) }.max().map { $0 - 50 }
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
    static func score(_ query: String, in text: String, lettersInOrder: Bool = true) -> Int? {
        let text = text.lowercased()
        guard !query.isEmpty else { return 0 }
        if text == query { return 1000 }
        if text.hasPrefix(query) { return 900 }
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        if words.contains(where: { $0.hasPrefix(query) }) { return 800 }
        if text.contains(query) { return 700 }
        if query.count >= 2, String(words.compactMap(\.first)).hasPrefix(query) { return 650 }

        guard lettersInOrder, let run = tightestRun(of: query, in: text) else { return nil }
        // Tighter and earlier matches score higher.
        let gaps = run.start + run.length - query.count
        return max(100, 500 - gaps * 10)
    }

    /// The shortest stretch of `text` holding `query`'s letters in order, if it's at most
    /// twice the query's length: "clk" finds clock_local_time, but "time" doesn't find
    /// every long name with a t, an i, an m and an e somewhere in it.
    static func tightestRun(of query: String, in text: String) -> (start: Int, length: Int)? {
        let letters = Array(query)
        let characters = Array(text)
        guard let first = letters.first else { return nil }
        let limit = letters.count * 2
        var best: (start: Int, length: Int)?
        for start in characters.indices where characters[start] == first {
            var next = 1
            var position = start + 1
            let end = min(characters.count, start + limit)
            while next < letters.count, position < end {
                if characters[position] == letters[next] { next += 1 }
                position += 1
            }
            guard next == letters.count else { continue }
            let length = position - start
            if length < (best?.length ?? .max) { best = (start, length) }
            if length == letters.count { break }
        }
        return best
    }
}

/// One line of the palette's list: a command, tab, tile and so on, or the line that
/// stands for the rest of a section.
struct CommandPaletteRow: Identifiable {
    enum Content {
        case item(CommandPaletteItem)
        /// Past the section's first few; choosing it shows only that section.
        case showAll(total: Int)
    }

    let content: Content
    let section: CommandPaletteItem.Section

    /// Unique even when a recent command is also listed under Commands.
    var id: String {
        switch content {
        case .item(let item): return "\(section.rawValue):\(item.id)"
        case .showAll: return "\(section.rawValue):show-all"
        }
    }

    var item: CommandPaletteItem? {
        if case .item(let item) = content { return item }
        return nil
    }
}

enum CommandPaletteLayout {
    /// Rows a section shows before its Show All line, when every section is listed.
    static let perSectionLimit = 5
    /// Rows one section shows on its own; a dashboard can have thousands of variables.
    static let scopedLimit = 500

    struct Result {
        let rows: [CommandPaletteRow]
        /// Matches in each section while searching; empty with nothing typed.
        let matchCounts: [CommandPaletteItem.Section: Int]
    }

    /// The sections that have something in them, in display order: the section bar's choices.
    static func scopes(for items: [CommandPaletteItem]) -> [CommandPaletteItem.Section] {
        let present = Set(items.map(\.section))
        return CommandPaletteItem.Section.allCases.filter { $0 != .recent && present.contains($0) }
    }

    /// With a `scope`, that section's items alone. Otherwise every section, a few rows
    /// each: with nothing typed, recent commands and then the sections in their usual
    /// order (variables only once something is typed); searching, the section with the
    /// best match first, so one long section can't push the others out of sight.
    static func layout(
        items: [CommandPaletteItem],
        recentIDs: [String],
        query: String,
        scope: CommandPaletteItem.Section?
    ) -> Result {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let searching = !trimmed.isEmpty
        let candidates = searching ? CommandPaletteSearch.ranked(items, query: trimmed) : items

        var counts: [CommandPaletteItem.Section: Int] = [:]
        if searching {
            for item in candidates { counts[item.section, default: 0] += 1 }
        }

        if let scope {
            let rows = candidates.lazy
                .filter { $0.section == scope }
                .prefix(scopedLimit)
                .map { CommandPaletteRow(content: .item($0), section: scope) }
            return Result(rows: Array(rows), matchCounts: counts)
        }

        var rows: [CommandPaletteRow] = []
        if !searching {
            let byID = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            rows += recentIDs.compactMap { byID[$0] }.map { CommandPaletteRow(content: .item($0), section: .recent) }
        }

        var order: [CommandPaletteItem.Section] = []
        var grouped: [CommandPaletteItem.Section: [CommandPaletteItem]] = [:]
        for item in candidates {
            if !searching && item.section == .variables { continue }
            if grouped[item.section] == nil { order.append(item.section) }
            grouped[item.section, default: []].append(item)
        }
        if !searching {
            let allCases = CommandPaletteItem.Section.allCases
            order.sort { allCases.firstIndex(of: $0)! < allCases.firstIndex(of: $1)! }
        }

        for section in order {
            let sectionItems = grouped[section] ?? []
            rows += sectionItems.prefix(perSectionLimit).map { CommandPaletteRow(content: .item($0), section: section) }
            if sectionItems.count > perSectionLimit {
                rows.append(CommandPaletteRow(content: .showAll(total: sectionItems.count), section: section))
            }
        }
        return Result(rows: rows, matchCounts: counts)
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
    /// The one section shown, or nil for all of them.
    @State private var scope: CommandPaletteItem.Section?
    @FocusState private var isSearchFocused: Bool

    private typealias Row = CommandPaletteRow

    private func currentLayout() -> CommandPaletteLayout.Result {
        CommandPaletteLayout.layout(items: items, recentIDs: recentIDs, query: query, scope: scope)
    }

    private var searchPrompt: String {
        switch scope {
        case nil, .recent: return "Search commands, tabs, tiles and variables"
        case .commands: return "Search commands"
        case .add: return "Search modules and nodes to add"
        case .tabs: return "Search tabs"
        case .tiles: return "Search tiles"
        case .automation: return "Search Automation nodes"
        case .variables: return "Search variables"
        }
    }

    var body: some View {
        let layout = currentLayout()
        let rows = layout.rows
        let highlighted = rows.first { $0.id == highlightedID } ?? rows.first
        let scopes = CommandPaletteLayout.scopes(for: items)
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField(searchPrompt, text: $query)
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
                    .onKeyPress(keys: [.tab, Self.backTab], phases: [.down, .repeat]) { press in
                        let backward = press.key == Self.backTab || press.modifiers.contains(.shift)
                        cycleScope(by: backward ? -1 : 1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        // Out of one section first, then out of the palette.
                        if scope != nil { setScope(nil) } else { onDismiss() }
                        return .handled
                    }
                    // Backspace arrives as U+007F on the Mac, U+0008 elsewhere.
                    .onKeyPress(keys: [.delete, KeyEquivalent("\u{7F}")]) { _ in
                        guard query.isEmpty, scope != nil else { return .ignored }
                        setScope(nil)
                        return .handled
                    }
                    .accessibilityLabel(searchPrompt)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            if scopes.count > 1 {
                scopeBar(scopes, counts: searching ? layout.matchCounts : nil)
            }

            Divider()

            if rows.isEmpty {
                Text(scope.map { "No matching \($0.rawValue.lowercased())" } ?? "No matches")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                                // One section shown: the bar already names it.
                                if scope == nil, index == 0 || rows[index - 1].section != row.section {
                                    Text(row.section.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(Self.listSecondary)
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
                    .onChange(of: scope) { _, _ in
                        if let first = currentLayout().rows.first { proxy.scrollTo(first.id, anchor: .top) }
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
        .onChange(of: scope) { _, _ in highlightedID = nil }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Palette")
        .accessibilityAddTraits(.isModal)
    }

    private static let backTab = KeyEquivalent("\u{19}")

    /// Under the search field: All, then each section; while searching, with its matches.
    private func scopeBar(_ scopes: [CommandPaletteItem.Section], counts: [CommandPaletteItem.Section: Int]?) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                scopeChip(nil, title: "All", count: nil)
                ForEach(scopes, id: \.self) { section in
                    scopeChip(section, title: section.rawValue, count: counts.map { $0[section, default: 0] })
                }
            }
            .padding(.horizontal, 16)
        }
        .padding(.top, -4)
        .padding(.bottom, 10)
    }

    private func scopeChip(_ chipScope: CommandPaletteItem.Section?, title: String, count: Int?) -> some View {
        let isSelected = scope == chipScope
        return Button {
            setScope(chipScope)
        } label: {
            HStack(spacing: 5) {
                Text(title)
                if let count {
                    Text("\(count)")
                        .monospacedDigit()
                        .foregroundStyle(isSelected ? Color.white.opacity(0.8) : Color.secondary)
                }
            }
            .font(.callout)
            .foregroundStyle(isSelected ? Color.white : (count == 0 ? Color.secondary : Color.primary))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(isSelected ? Color.accentColor : Color.primary.opacity(0.07)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Tab and Shift-Tab switch sections")
        .accessibilityLabel(count.map { "\(title), \($0) matches" } ?? title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Secondary text and icons in the list. iOS draws `.secondary` with vibrancy over the
    /// material, and inside the scroll view that blended to nothing (headers, icons and values
    /// vanished in light mode); a plain colour stays readable.
    private static var listSecondary: Color {
        #if os(iOS)
        Color(uiColor: .secondaryLabel)
        #else
        Color.secondary
        #endif
    }

    @ViewBuilder
    private func rowView(_ row: Row, isHighlighted: Bool) -> some View {
        switch row.content {
        case .item(let item):
            itemRow(row, item: item, isHighlighted: isHighlighted)
        case .showAll(let total):
            rowButton(row, isHighlighted: isHighlighted) {
                HStack(spacing: 10) {
                    Color.clear.frame(width: 20, height: 1)
                    Text("Show All \(total)")
                        .foregroundStyle(isHighlighted ? Color.white : Self.listSecondary)
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.callout)
                        .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : Self.listSecondary)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Show all \(total) \(row.section.rawValue.lowercased())")
        }
    }

    private func itemRow(_ row: Row, item: CommandPaletteItem, isHighlighted: Bool) -> some View {
        rowButton(row, isHighlighted: isHighlighted) {
            HStack(spacing: 10) {
                Image(systemName: item.systemImage)
                    .frame(width: 20)
                    .foregroundStyle(isHighlighted ? Color.white : Self.listSecondary)
                    .accessibilityHidden(true)
                Text(item.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let subtitle = item.subtitle, !subtitle.isEmpty {
                    // Whole if it fits, else shortened, else left out: squeezed beside a
                    // long title it would otherwise shrink to a letter or two.
                    ViewThatFits(in: .horizontal) {
                        Text(subtitle).lineLimit(1)
                        Text(subtitle).lineLimit(1).frame(width: 72, alignment: .leading)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .foregroundStyle(isHighlighted ? Color.white.opacity(0.75) : Self.listSecondary)
                }
                Spacer(minLength: 12)
                if let shortcut = item.shortcut {
                    Text(shortcut)
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : Self.listSecondary)
                        .accessibilityLabel("Shortcut \(shortcut)")
                } else if let note = item.trailingNote {
                    // Always whole: a long variable name truncates instead.
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(isHighlighted ? Color.white.opacity(0.85) : Self.listSecondary)
                        .fixedSize()
                }
            }
        }
    }

    private func rowButton<Label: View>(_ row: Row, isHighlighted: Bool, @ViewBuilder label: () -> Label) -> some View {
        Button {
            run(row)
        } label: {
            label()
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
        let rows = currentLayout().rows
        return rows.first { $0.id == highlightedID } ?? rows.first
    }

    private func setScope(_ newScope: CommandPaletteItem.Section?) {
        scope = newScope
        isSearchFocused = true
    }

    private func cycleScope(by step: Int) {
        let choices: [CommandPaletteItem.Section?] = [nil] + CommandPaletteLayout.scopes(for: items)
        guard choices.count > 1 else { return }
        let index = choices.firstIndex(of: scope) ?? 0
        setScope(choices[(index + step + choices.count) % choices.count])
    }

    private func move(by step: Int) {
        let rows = currentLayout().rows
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == highlightedID } ?? 0
        let next = min(max(index + step, 0), rows.count - 1)
        highlightedID = rows[next].id
    }

    private func run(_ row: Row?) {
        guard let row else { return }
        switch row.content {
        case .item(let item): onRun(item)
        case .showAll: setScope(row.section)
        }
    }
}
