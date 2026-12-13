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
        /// The Dots style: once the fit narrows dot columns, the first one narrows too.
        var firstServiceTimeIsDot: Bool = false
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
        case .itemDescription, .people, .author, .meter: return !stacksDetails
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
            let firstWidth = showsExtraTimesAsDots && columns.firstServiceTimeIsDot
                ? columns.dotColumnWidth : minWidth(.time)
            total += firstWidth + gap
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
    /// length, arrangement, BPM, sequence, notes, description, people, author, meter. Only columns the tile turned on, and only
    /// values the row has. `capitalize` is the tile's capitalization for words (not keys or times).
    func stackedDetails(
        fit: PCORundownFit,
        config: PCOModuleConfig,
        serviceTimeLabels: [String],
        notesText: String,
        capitalize: (String) -> String = { $0 }
    ) -> [String] {
        var parts: [String] = []
        // The Dots style shows no item times, so none moves under the title either.
        if fit.stacksStartTime, config.showRundownServiceTimeColumn,
           config.rundownServiceTimeCellStyle != .dots,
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
            if config.isRundownColumnShown(.itemDescription) { parts.append(capitalize(descriptionText)) }
            if config.isRundownColumnShown(.people) { parts.append(PCOItemLeaders.Leader.peopleText(for: leaders)) }
            if config.isRundownColumnShown(.author) { parts.append(capitalize(authorText)) }
            if config.isRundownColumnShown(.meter) { parts.append(meterText) }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

// MARK: - Column resizing

/// Sizes for the rundown header's column-resize handles and the widths they set.
enum PCORundownColumnResize {
    /// Grab width a handle aims for on screen: wide enough for a finger on the FOH touchscreen.
    static let targetHitWidth: CGFloat = 40
    /// Grab height a handle aims for on screen, centred on the header row.
    static let targetHitHeight: CGFloat = 30
    /// Share of a neighbouring column a handle may reach into. Under half, so the handles
    /// on either side of a column never overlap.
    static let maxNeighbourReach: CGFloat = 0.4
    /// Room added to measured content when auto-fitting, so text doesn't touch the next column.
    static let autoFitPadding: CGFloat = 6

    /// A handle's grab width in the rundown's own (unscaled) points. The rundown is drawn
    /// shrunk by `scale`, so the width grows as it shrinks to stay `targetHitWidth` on screen,
    /// but never reaches more than `maxNeighbourReach` into the columns on either side.
    static func hitWidth(
        scale: CGFloat,
        gapWidth: CGFloat,
        leadingColumnWidth: CGFloat,
        trailingColumnWidth: CGFloat?
    ) -> CGFloat {
        let desired = targetHitWidth / max(scale, 0.1)
        let narrowest = min(leadingColumnWidth, trailingColumnWidth ?? leadingColumnWidth)
        let limit = gapWidth + 2 * maxNeighbourReach * max(0, narrowest)
        return max(gapWidth, min(desired, limit))
    }

    /// A handle's grab height in the rundown's own points: at least the header row, and
    /// `targetHitHeight` on screen when the header is shorter.
    static func hitHeight(scale: CGFloat, headerHeight: CGFloat) -> CGFloat {
        max(headerHeight, targetHitHeight / max(scale, 0.1))
    }

    /// A column's width after a drag of `delta` (rundown points) from `startWidth`, kept within
    /// the column's limits.
    static func draggedWidth(startWidth: CGFloat, delta: CGFloat, column: PCORundownColumnWidthKey) -> CGFloat {
        clamped(startWidth + delta, for: column)
    }

    /// The width that fits a column's widest content (`contentWidths`: the header and each
    /// row's text, already measured), kept within the column's limits.
    static func autoFitWidth(contentWidths: [CGFloat], column: PCORundownColumnWidthKey) -> CGFloat {
        let widest = contentWidths.max() ?? 0
        return clamped((widest + autoFitPadding).rounded(.up), for: column)
    }

    static func clamped(_ width: CGFloat, for column: PCORundownColumnWidthKey) -> CGFloat {
        min(max(width, column.minWidth), column.maxWidth)
    }

    /// The readout shown while dragging, e.g. "Key 64 pt".
    static func readout(title: String, width: CGFloat) -> String {
        "\(title) \(Int(width.rounded())) pt"
    }
}

extension PCOModuleConfig {
    /// A column's saved width.
    func rundownColumnWidth(_ column: PCORundownColumnWidthKey) -> Double {
        switch column {
        case .time: return rundownTimeColumnWidth
        case .item: return rundownItemColumnWidth
        case .leader: return rundownLeaderColumnWidth
        case .key: return rundownKeyColumnWidth
        case .type: return rundownTypeColumnWidth
        case .length: return rundownLengthColumnWidth
        case .arrangement: return rundownArrangementColumnWidth
        case .bpm: return rundownBPMColumnWidth
        case .ccli: return rundownCCLIColumnWidth
        case .sequence: return rundownSequenceColumnWidth
        case .notes: return rundownNotesColumnWidth
        case .myNotes: return rundownMyNotesColumnWidth
        case .itemDescription, .people, .author, .meter:
            return rundownExtraColumnWidths[column.rawValue] ?? column.defaultWidth
        }
    }

    /// Saves a column's width, kept within the column's limits.
    mutating func setRundownColumnWidth(_ width: CGFloat, for column: PCORundownColumnWidthKey) {
        let value = Double(PCORundownColumnResize.clamped(width, for: column))
        switch column {
        case .time: rundownTimeColumnWidth = value
        case .item: rundownItemColumnWidth = value
        case .leader: rundownLeaderColumnWidth = value
        case .key: rundownKeyColumnWidth = value
        case .type: rundownTypeColumnWidth = value
        case .length: rundownLengthColumnWidth = value
        case .arrangement: rundownArrangementColumnWidth = value
        case .bpm: rundownBPMColumnWidth = value
        case .ccli: rundownCCLIColumnWidth = value
        case .sequence: rundownSequenceColumnWidth = value
        case .notes: rundownNotesColumnWidth = value
        case .myNotes: rundownMyNotesColumnWidth = value
        case .itemDescription, .people, .author, .meter:
            rundownExtraColumnWidths[column.rawValue] = value == column.defaultWidth ? nil : value
        }
    }

    /// Every column back to its default width (the Item column included).
    mutating func resetRundownColumnWidths() {
        for column in PCORundownColumnWidthKey.allCases {
            setRundownColumnWidth(CGFloat(column.defaultWidth), for: column)
        }
    }

    /// Whether any column has been resized away from its default.
    var hasCustomRundownColumnWidths: Bool {
        PCORundownColumnWidthKey.allCases.contains { rundownColumnWidth($0) != $0.defaultWidth }
    }
}

// MARK: - Leader badges

/// How a rundown row's leader photos or initials sit side by side. Badges never overlap:
/// when a cell can't fit them all, it shows fewer and a "+N" count.
enum PCOLeaderBadgeLayout {
    /// Most badges a cell draws before "+N".
    static let maxBadges = 3

    /// Space between two badges.
    static func spacing(badgeSize: CGFloat) -> CGFloat {
        max(2, (badgeSize * 0.15).rounded())
    }

    /// Room for a "+N" count after the badges.
    static func overflowWidth(badgeSize: CGFloat) -> CGFloat {
        (badgeSize * 1.1).rounded(.up)
    }

    /// Width of `count` badges in a row, plus a "+N" count when `showsOverflow`.
    static func width(count: Int, badgeSize: CGFloat, showsOverflow: Bool) -> CGFloat {
        guard count > 0 else { return showsOverflow ? overflowWidth(badgeSize: badgeSize) : 0 }
        let gap = spacing(badgeSize: badgeSize)
        var total = CGFloat(count) * badgeSize + CGFloat(count - 1) * gap
        if showsOverflow { total += gap + overflowWidth(badgeSize: badgeSize) }
        return total
    }

    /// How many of `total` badges to draw in `availableWidth`: up to `maxBadges`, fewer when
    /// they don't fit, leaving room for "+N" whenever some are left out (and `countsOverflow`).
    /// At least one badge is drawn when there are any.
    static func visibleCount(
        total: Int,
        badgeSize: CGFloat,
        availableWidth: CGFloat?,
        countsOverflow: Bool = true
    ) -> Int {
        guard total > 0 else { return 0 }
        let cap = min(total, maxBadges)
        guard let availableWidth else { return cap }
        for count in stride(from: cap, through: 1, by: -1) {
            let overflow = countsOverflow && count < total
            if width(count: count, badgeSize: badgeSize, showsOverflow: overflow) <= availableWidth + 0.5 {
                return count
            }
        }
        return 1
    }
}
