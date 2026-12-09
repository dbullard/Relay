import Foundation

/// How far a rundown has consolidated to fit a narrow tile. Each step keeps every
/// step before it, so a narrower tile only ever shows less.
enum PCORundownFitStep: Int, CaseIterable, Comparable {
    /// Every column the tile has turned on.
    case full
    /// Type is hidden (the item icon already shows it).
    case hideType
    case hideCCLI
    /// The leader shows as a photo or initials.
    case compactLeader
    /// Service times after the first show a dot instead of a time.
    case extraTimesAsDots
    /// Arrangement, Sequence, BPM and Notes move to a line under the title.
    case stackDetails
    /// Key and Length move under the title too.
    case stackKeyLength
    /// The empty indent left from the old order-number column goes.
    case dropIndent
    /// Only the first service-time column stays.
    case dropExtraTimes
    case stackMyNotes
    /// The start time moves under the title; title and leader are the only columns.
    case stackStartTime

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Which rundown columns stay columns at a tile width, and which move under the title.
///
/// The rundown takes the first step whose columns, at their narrowest, fit the tile's
/// real width. Real width, not the shrink-to-fit layout width: a second line under the
/// title makes the rundown shrink, which widens its layout, which would otherwise bring
/// the columns back.
struct PCORundownFit: Equatable {
    /// What the tile shows before fitting, with each column's narrowest width.
    struct Columns: Equatable {
        /// Service-time columns turned on (0 when the column is off).
        var serviceTimeCount: Int
        /// Trailing columns turned on, in display order.
        var trailing: [PCORundownColumnWidthKey]
        /// Narrowest width per column (service time, item and each trailing column).
        var minWidths: [PCORundownColumnWidthKey: CGFloat]
        /// The leader column's width as photos or initials.
        var compactLeaderWidth: CGFloat
        /// Width of a service-time column showing dots.
        var dotColumnWidth: CGFloat
        /// The empty indent before the first column.
        var indentWidth: CGFloat
        /// Space after the indent and after every column.
        var gapWidth: CGFloat
    }

    var step: PCORundownFitStep

    static let full = PCORundownFit(step: .full)

    var compactsLeader: Bool { step >= .compactLeader }
    var showsExtraTimesAsDots: Bool { step >= .extraTimesAsDots }
    var stacksDetails: Bool { step >= .stackDetails }
    var stacksKeyAndLength: Bool { step >= .stackKeyLength }
    var dropsIndent: Bool { step >= .dropIndent }
    var dropsExtraTimes: Bool { step >= .dropExtraTimes }
    var stacksMyNotes: Bool { step >= .stackMyNotes }
    var stacksStartTime: Bool { step >= .stackStartTime }

    /// Whether a trailing column the tile turned on is still drawn as a column.
    func keepsColumn(_ column: PCORundownColumnWidthKey) -> Bool {
        switch column {
        case .type: return step < .hideType
        case .ccli: return step < .hideCCLI
        case .arrangement, .bpm, .sequence, .notes: return !stacksDetails
        case .key, .length: return !stacksKeyAndLength
        case .myNotes: return !stacksMyNotes
        case .time, .item, .leader: return true
        }
    }

    /// Service-time columns drawn at this step.
    func serviceTimeColumnCount(of columns: Columns) -> Int {
        guard !stacksStartTime else { return 0 }
        return dropsExtraTimes ? min(1, columns.serviceTimeCount) : columns.serviceTimeCount
    }

    /// The narrowest the rundown can be at this step.
    func requiredWidth(for columns: Columns) -> CGFloat {
        let gap = columns.gapWidth
        func minWidth(_ key: PCORundownColumnWidthKey) -> CGFloat { columns.minWidths[key] ?? key.minWidth }

        var total: CGFloat = dropsIndent ? 0 : columns.indentWidth + gap
        let times = serviceTimeColumnCount(of: columns)
        if times > 0 {
            total += minWidth(.time) + gap
            let extraWidth = showsExtraTimesAsDots ? columns.dotColumnWidth : minWidth(.time)
            total += CGFloat(times - 1) * (extraWidth + gap)
        }
        total += minWidth(.item)
        let trailing = columns.trailing.filter(keepsColumn)
        if !trailing.isEmpty { total += gap }
        for column in trailing {
            let width = column == .leader && compactsLeader ? columns.compactLeaderWidth : minWidth(column)
            total += width + gap
        }
        return total
    }

    /// The first step that fits `availableWidth`, or the last step when none does.
    /// An unmeasured (zero) width keeps every column.
    static func fitting(_ columns: Columns, in availableWidth: CGFloat) -> PCORundownFit {
        guard availableWidth > 0 else { return .full }
        for step in PCORundownFitStep.allCases {
            let fit = PCORundownFit(step: step)
            // Half a point of slack so rounding in the measured width can't flip a step.
            if fit.requiredWidth(for: columns) <= availableWidth + 0.5 { return fit }
        }
        return PCORundownFit(step: .stackStartTime)
    }

    /// Narrows columns from `upper` toward `lower` widths by `deficit` in all, each column
    /// giving up its share of the room it has. Only drawn columns (`drawnCounts`: how many of
    /// each, several for service times) take part: a hidden column's room isn't there to give,
    /// and counting it left the drawn columns too wide, pushing the last ones out of the tile.
    static func compress(
        from upper: [PCORundownColumnWidthKey: CGFloat],
        to lower: [PCORundownColumnWidthKey: CGFloat],
        drawnCounts: [PCORundownColumnWidthKey: Int],
        deficit: CGFloat,
        totalSlack: CGFloat
    ) -> [PCORundownColumnWidthKey: CGFloat] {
        var capacities: [PCORundownColumnWidthKey: CGFloat] = [:]
        for (key, count) in drawnCounts where count > 0 {
            capacities[key] = max(0, upper[key, default: 0] - lower[key, default: 0]) * CGFloat(count)
        }
        let totalCapacity = max(totalSlack, capacities.values.reduce(CGFloat.zero, +))
        guard totalCapacity > 0 else { return lower }

        var resolved = upper
        for (key, capacity) in capacities where capacity > 0 {
            let reduction = deficit * (capacity / totalCapacity) / CGFloat(max(drawnCounts[key, default: 1], 1))
            resolved[key] = max(lower[key, default: 0], upper[key, default: 0] - reduction)
        }
        return resolved
    }

    /// A service-time label short enough for a dot column: "10:30 AM" becomes "10:30".
    /// Labels that aren't clock times are left alone.
    static func compactServiceTimeLabel(_ label: String) -> String {
        let trimmed = label.trimmingCharacters(in: .whitespaces)
        for suffix in [" AM", " PM", "AM", "PM"] where trimmed.uppercased().hasSuffix(suffix) {
            let head = String(trimmed.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            if head.first?.isNumber == true, head.last?.isNumber == true { return head }
        }
        return trimmed
    }
}

extension PCORundownRow {
    /// What moves to the line under the title at `fit`, in reading order: start time, key,
    /// length, arrangement, BPM, sequence, notes. Only columns the tile turned on, and only
    /// values the row has. `capitalize` is the tile's capitalization for words (not keys or times).
    func stackedDetails(
        fit: PCORundownFit,
        config: PCOModuleConfig,
        serviceTimeLabels: [String],
        notesText: String,
        capitalize: (String) -> String = { $0 }
    ) -> [String] {
        var parts: [String] = []
        if fit.stacksStartTime, config.showRundownServiceTimeColumn,
           let start = serviceTimeLabels.lazy.compactMap({ timeTextsByLabel[$0] }).first {
            parts.append(start)
        }
        if fit.stacksKeyAndLength {
            if config.showRundownKeyColumn { parts.append(keyText) }
            if config.showRundownLengthColumn { parts.append(lengthText) }
        }
        if fit.stacksDetails {
            if config.showRundownArrangementColumn { parts.append(capitalize(arrangementText)) }
            if config.showRundownBPMColumn, !bpmText.trimmingCharacters(in: .whitespaces).isEmpty {
                parts.append("\(bpmText.trimmingCharacters(in: .whitespaces)) BPM")
            }
            if config.showRundownSequenceColumn { parts.append(capitalize(sequenceText)) }
            if config.showRundownNotesColumn { parts.append(capitalize(notesText)) }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}
