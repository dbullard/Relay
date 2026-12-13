import Foundation
import CoreGraphics

// MARK: - Settings

/// How a rundown column sets its width.
enum PCORundownColumnWidthMode: String, Codable, CaseIterable, Identifiable {
    /// The width saved for the column (drag the header grip). How every column worked before.
    case fixed
    /// As wide as the column's widest content.
    case auto
    /// The saved width, plus a share of whatever room the other columns leave.
    case fill

    static let defaultMode: PCORundownColumnWidthMode = .fixed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixed: return "Fixed"
        case .auto: return "Fit"
        case .fill: return "Fill"
        }
    }

    var help: String {
        switch self {
        case .fixed: return "Fixed: the width you drag the column to."
        case .auto: return "Fit: as wide as the column's widest content."
        case .fill: return "Fill: takes the room the other columns leave."
        }
    }
}

/// How tightly the rundown packs its rows.
enum PCORundownRowDensity: String, Codable, CaseIterable, Identifiable {
    case comfortable
    case compact

    static let defaultDensity: PCORundownRowDensity = .comfortable

    var id: String { rawValue }
    var title: String { self == .comfortable ? "Comfortable" : "Compact" }

    /// Space between rows, in points.
    var rowSpacing: CGFloat { self == .comfortable ? 2 : 0 }
    /// Item title size as a share of the tile's font size (captions are 0.6).
    var titleSizeFactor: CGFloat { self == .comfortable ? 0.7 : 0.62 }
}

/// How Planning Center's section headers ("WORSHIP BAND") show between items.
enum PCORundownSectionHeaderStyle: String, Codable, CaseIterable, Identifiable {
    /// A label with a rule on its own row, as before this setting.
    case fullRow
    /// A smaller label with almost no space above it.
    case compact
    /// No section headers.
    case hidden

    static let defaultStyle: PCORundownSectionHeaderStyle = .fullRow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fullRow: return "Full row"
        case .compact: return "Compact"
        case .hidden: return "Hidden"
        }
    }
}

/// What the rundown does when its items are taller than the tile.
enum PCORundownOverflowBehavior: String, Codable, CaseIterable, Identifiable {
    /// Shrink the text, down to the smallest size, then hide the last items behind "+N more".
    case shrink
    /// Full-size text in a list that scrolls in Live mode and follows the current item.
    case scroll
    /// Leave out the items before the current one, then shrink as `shrink` does.
    case startAtCurrent

    static let defaultBehavior: PCORundownOverflowBehavior = .shrink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .shrink: return "Shrink"
        case .scroll: return "Scroll"
        case .startAtCurrent: return "Start at current item"
        }
    }

    var footnote: String {
        switch self {
        case .shrink:
            return "Text shrinks down to the smallest size, then the last items are counted as \u{201C}+N more\u{201D}."
        case .scroll:
            return "Text stays full size. Scroll the list in Live mode. With a current item marker, the list keeps the current item in view."
        case .startAtCurrent:
            return "Items before the current one drop off, so the next items always show. Needs a current item marker; without one the whole rundown shows."
        }
    }

    /// Whether the rundown shrinks to fit (so the smallest-size setting applies).
    var shrinks: Bool { self != .scroll }
}

// MARK: - Columns

extension PCORundownColumnWidthKey {
    /// Columns in the order the rundown drew them before columns could be reordered, with
    /// the newer columns after them.
    static let defaultOrder: [PCORundownColumnWidthKey] = [
        .time, .item, .leader, .key, .type, .length, .arrangement, .bpm, .ccli,
        .sequence, .notes, .myNotes, .itemDescription, .people, .author, .meter
    ]

    /// Name in the settings list.
    var settingsTitle: String {
        switch self {
        case .time: return "Service times"
        case .myNotes: return "My notes"
        default: return headerTitle
        }
    }

    /// Text in the rundown's header row.
    var headerTitle: String {
        switch self {
        case .time: return "Time"
        case .item: return "Item"
        case .leader: return "Leader"
        case .key: return "Key"
        case .type: return "Type"
        case .length: return "Length"
        case .arrangement: return "Arrangement"
        case .bpm: return "BPM"
        case .ccli: return "CCLI"
        case .sequence: return "Sequence"
        case .notes: return "Notes"
        case .myNotes: return "My Notes"
        case .itemDescription: return "Description"
        case .people: return "People"
        case .author: return "Author"
        case .meter: return "Meter"
        }
    }

    /// Columns of short values (times, keys, numbers) that never wrap.
    var supportsWrap: Bool {
        switch self {
        case .time, .key, .length, .bpm, .ccli: return false
        default: return true
        }
    }

    /// Columns added with the column list, whose widths are kept in one dictionary.
    var isExtraColumn: Bool {
        switch self {
        case .itemDescription, .people, .author, .meter: return true
        default: return false
        }
    }
}

/// Pure rules for the rundown's column order and widths.
enum PCORundownColumnLayout {
    /// A saved column order made whole: unknown names (from a newer build) and repeats are
    /// dropped, and columns it doesn't list are added at the end in their default order.
    static func normalizedOrder(_ stored: [String]?) -> [PCORundownColumnWidthKey] {
        var result: [PCORundownColumnWidthKey] = []
        for raw in stored ?? [] {
            guard let key = PCORundownColumnWidthKey(rawValue: raw), !result.contains(key) else { continue }
            result.append(key)
        }
        for key in PCORundownColumnWidthKey.defaultOrder where !result.contains(key) {
            result.append(key)
        }
        return result
    }

    /// `order` with `column` moved to just before `target` (or to the end when `target` is nil).
    static func moving(
        _ column: PCORundownColumnWidthKey,
        before target: PCORundownColumnWidthKey?,
        in order: [PCORundownColumnWidthKey]
    ) -> [PCORundownColumnWidthKey] {
        guard column != target, order.contains(column) else { return order }
        var updated = order.filter { $0 != column }
        if let target, let index = updated.firstIndex(of: target) {
            updated.insert(column, at: index)
        } else {
            updated.append(column)
        }
        return updated
    }

    /// `order` after dragging `column` onto `target`: it takes the target's place, so the
    /// target moves down when `column` came from above it and up when it came from below.
    static func dropping(
        _ column: PCORundownColumnWidthKey,
        onto target: PCORundownColumnWidthKey,
        in order: [PCORundownColumnWidthKey]
    ) -> [PCORundownColumnWidthKey] {
        guard let from = order.firstIndex(of: column), let to = order.firstIndex(of: target), from != to else { return order }
        if from < to {
            let next = order.index(after: to)
            return moving(column, before: next < order.endIndex ? order[next] : nil, in: order)
        }
        return moving(column, before: target, in: order)
    }

    /// `order` with `column` moved one place earlier (`offset` -1) or later (+1).
    static func shifting(
        _ column: PCORundownColumnWidthKey,
        by offset: Int,
        in order: [PCORundownColumnWidthKey]
    ) -> [PCORundownColumnWidthKey] {
        guard let index = order.firstIndex(of: column) else { return order }
        let destination = index + offset
        guard order.indices.contains(destination) else { return order }
        var updated = order
        updated.swapAt(index, destination)
        return updated
    }

    /// A Fit column's width: its widest content plus a little room, kept between the column's
    /// hard minimum and its maximum.
    static func autoWidth(contentWidths: [CGFloat], column: PCORundownColumnWidthKey) -> CGFloat {
        let widest = contentWidths.max() ?? 0
        let padded = (widest + PCORundownColumnResize.autoFitPadding).rounded(.up)
        return min(max(padded, column.hardMinWidth), column.maxWidth)
    }

    /// Widths for the drawn columns in `available` points (the room left after the indent,
    /// the gaps and any fixed dot columns).
    ///
    /// - `drawnCounts`: how many of each column are drawn (several service-time columns).
    /// - `preferred`: each column's own width (saved, or fitted to content).
    /// - `minimums` / `hardMinimums`: the two squeeze limits, used in turn.
    /// - `fill`: Fill columns, which share any room left over.
    ///
    /// Wider than needed: Fill columns share the spare room (without one it stays empty at the
    /// right, as before). Too narrow: columns give up room toward their minimums, then toward
    /// their hard minimums, then everything scales down.
    static func resolveWidths(
        available: CGFloat,
        drawnCounts: [PCORundownColumnWidthKey: Int],
        preferred: [PCORundownColumnWidthKey: CGFloat],
        minimums: [PCORundownColumnWidthKey: CGFloat],
        hardMinimums: [PCORundownColumnWidthKey: CGFloat],
        fill: Set<PCORundownColumnWidthKey> = []
    ) -> [PCORundownColumnWidthKey: CGFloat] {
        func total(_ widths: [PCORundownColumnWidthKey: CGFloat]) -> CGFloat {
            drawnCounts.reduce(CGFloat.zero) { sum, entry in sum + widths[entry.key, default: 0] * CGFloat(entry.value) }
        }

        let preferredTotal = total(preferred)
        if preferredTotal <= available {
            let fillInstances = drawnCounts.filter { fill.contains($0.key) && $0.value > 0 }
            let shares = fillInstances.values.reduce(0, +)
            guard shares > 0 else { return preferred }
            let extra = (available - preferredTotal) / CGFloat(shares)
            var resolved = preferred
            for key in fillInstances.keys {
                resolved[key] = preferred[key, default: 0] + extra
            }
            return resolved
        }

        let minimumTotal = total(minimums)
        if minimumTotal < preferredTotal, available >= minimumTotal {
            return PCORundownFit.compress(
                from: preferred,
                to: minimums,
                drawnCounts: drawnCounts,
                deficit: preferredTotal - available,
                totalSlack: preferredTotal - minimumTotal
            )
        }

        let hardMinimumTotal = total(hardMinimums)
        if hardMinimumTotal < minimumTotal, available >= hardMinimumTotal {
            return PCORundownFit.compress(
                from: minimums,
                to: hardMinimums,
                drawnCounts: drawnCounts,
                deficit: minimumTotal - available,
                totalSlack: minimumTotal - hardMinimumTotal
            )
        }

        let scale = max(0.35, min(1, available / max(hardMinimumTotal, 1)))
        return Dictionary(
            uniqueKeysWithValues: PCORundownColumnWidthKey.allCases.map { key in
                (key, max(18, hardMinimums[key, default: 0] * scale))
            }
        )
    }
}

// MARK: - Rows

enum PCORundownRowWindow {
    /// The rows to draw: section headers dropped when they're hidden, and, when
    /// `startingAt` names an item, the items before it left out (the section headers just
    /// above it stay, so it keeps its heading). An unknown or nil item keeps every row.
    static func visibleRows(
        _ rows: [PCORundownRow],
        startingAt currentItemID: String?,
        showsSectionHeaders: Bool
    ) -> [PCORundownRow] {
        var window = rows
        if let currentItemID, let index = rows.firstIndex(where: { $0.id == currentItemID && !$0.isHeader }) {
            var start = index
            while start > rows.startIndex, rows[rows.index(before: start)].isHeader {
                start = rows.index(before: start)
            }
            window = Array(rows[start...])
        }
        return showsSectionHeaders ? window : window.filter { !$0.isHeader }
    }

    /// Item rows followed by another item row get a divider; a row before a header (which
    /// has its own rule) or the last row doesn't.
    static func rowIDsWithDivider(_ rows: [PCORundownRow]) -> Set<String> {
        var ids: Set<String> = []
        for (index, row) in rows.enumerated() where !row.isHeader {
            let nextIndex = rows.index(after: index)
            guard nextIndex < rows.endIndex, !rows[nextIndex].isHeader else { continue }
            ids.insert(row.id)
        }
        return ids
    }

    /// Where a scrolling rundown scrolls to keep `currentItemID` in view: the row before it
    /// (so the item just finished stays as context), or the item itself when it's first.
    static func scrollAnchorID(for currentItemID: String?, in rows: [PCORundownRow]) -> String? {
        guard let currentItemID, let index = rows.firstIndex(where: { $0.id == currentItemID }) else { return nil }
        return index > rows.startIndex ? rows[rows.index(before: index)].id : rows[index].id
    }
}

extension PCOModuleConfig {
    /// Whether the column shows (the item column always does).
    func isRundownColumnShown(_ column: PCORundownColumnWidthKey) -> Bool {
        switch column {
        case .time: return showRundownServiceTimeColumn
        case .item: return true
        case .leader: return showRundownLeaderColumn
        case .key: return showRundownKeyColumn
        case .type: return showRundownTypeColumn
        case .length: return showRundownLengthColumn
        case .arrangement: return showRundownArrangementColumn
        case .bpm: return showRundownBPMColumn
        case .ccli: return showRundownCCLIColumn
        case .sequence: return showRundownSequenceColumn
        case .notes: return showRundownNotesColumn
        case .myNotes: return showRundownMyNotesColumn
        case .itemDescription, .people, .author, .meter: return rundownShownExtraColumns.contains(column.rawValue)
        }
    }

    mutating func setRundownColumnShown(_ shown: Bool, for column: PCORundownColumnWidthKey) {
        switch column {
        case .time: showRundownServiceTimeColumn = shown
        case .item: break
        case .leader: showRundownLeaderColumn = shown
        case .key: showRundownKeyColumn = shown
        case .type: showRundownTypeColumn = shown
        case .length: showRundownLengthColumn = shown
        case .arrangement: showRundownArrangementColumn = shown
        case .bpm: showRundownBPMColumn = shown
        case .ccli: showRundownCCLIColumn = shown
        case .sequence: showRundownSequenceColumn = shown
        case .notes: showRundownNotesColumn = shown
        case .myNotes: showRundownMyNotesColumn = shown
        case .itemDescription, .people, .author, .meter:
            rundownShownExtraColumns.removeAll { $0 == column.rawValue }
            if shown { rundownShownExtraColumns.append(column.rawValue) }
        }
    }

    /// Columns in the tile's order, shown or not.
    var rundownColumnOrderKeys: [PCORundownColumnWidthKey] {
        PCORundownColumnLayout.normalizedOrder(rundownColumnOrder)
    }

    mutating func setRundownColumnOrder(_ order: [PCORundownColumnWidthKey]) {
        let normalized = PCORundownColumnLayout.normalizedOrder(order.map(\.rawValue))
        // The default order is stored as nil, so an untouched tile saves nothing new.
        rundownColumnOrder = normalized == PCORundownColumnWidthKey.defaultOrder ? nil : normalized.map(\.rawValue)
    }

    func rundownColumnWidthMode(_ column: PCORundownColumnWidthKey) -> PCORundownColumnWidthMode {
        rundownColumnWidthModes[column.rawValue] ?? .defaultMode
    }

    mutating func setRundownColumnWidthMode(_ mode: PCORundownColumnWidthMode, for column: PCORundownColumnWidthKey) {
        rundownColumnWidthModes[column.rawValue] = mode == .defaultMode ? nil : mode
    }

    func rundownColumnWraps(_ column: PCORundownColumnWidthKey) -> Bool {
        column.supportsWrap && rundownWrappedColumns.contains(column.rawValue)
    }

    mutating func setRundownColumnWraps(_ wraps: Bool, for column: PCORundownColumnWidthKey) {
        rundownWrappedColumns.removeAll { $0 == column.rawValue }
        if wraps { rundownWrappedColumns.append(column.rawValue) }
    }

    /// The smallest the shrink-to-fit may draw the rundown, kept to a sensible range.
    var rundownShrinkMinimumScale: CGFloat {
        PCOModuleConfig.clampedRundownMinimumScale(rundownMinimumScale)
    }

    static let rundownMinimumScaleRange: ClosedRange<Double> = 0.3...1
    static let defaultRundownMinimumScale: Double = 0.55

    static func clampedRundownMinimumScale(_ value: Double) -> CGFloat {
        guard value.isFinite else { return CGFloat(defaultRundownMinimumScale) }
        return CGFloat(min(max(value, rundownMinimumScaleRange.lowerBound), rundownMinimumScaleRange.upperBound))
    }
}
