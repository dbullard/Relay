import SwiftUI

// MARK: - Sizing rules

/// Limits and defaults for the space around and between a tile's modules, and for module
/// heights. Decoding, the inspector and the layout all use these, so a value from an old
/// file, another computer or a typed number can't break the layout.
enum DashboardModuleSizing {
    /// Space between the tile's edge and its modules on a new tile.
    static let defaultEdgePadding: CGFloat = 0
    /// What a tile saved without an edge value has always been drawn with.
    static let legacyEdgePadding: CGFloat = 12
    /// Space between two modules when the tile doesn't set it (what Relay always used).
    static let defaultModuleGap: CGFloat = 8

    static let edgePaddingRange: ClosedRange<CGFloat> = 0...100
    static let moduleGapRange: ClosedRange<CGFloat> = 0...60
    /// Space above or below one module.
    static let modulePaddingRange: ClosedRange<CGFloat> = 0...200
    /// Largest stored fixed height. The layout still fits it to the tile.
    static let maximumModuleHeight: CGFloat = 4000

    /// `value` inside `range`; anything that isn't a finite number becomes the lower bound.
    static func clamp(_ value: CGFloat, to range: ClosedRange<CGFloat>) -> CGFloat {
        guard value.isFinite else { return range.lowerBound }
        return min(range.upperBound, max(range.lowerBound, value))
    }

    /// A stored fixed height, or nil (Auto) when there isn't a usable one.
    static func sanitizedHeight(_ value: CGFloat?) -> CGFloat? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return min(value, maximumModuleHeight)
    }

    /// The least height a module needs before its content starts to clip. Auto modules are
    /// never given less than this while the tile has room, and Fixed heights start here.
    static func minimumHeight(for kind: DashboardModuleKind) -> CGFloat {
        switch kind {
        case .separator: return 6
        case .time, .timecode, .dawTransport: return 60
        case .rosterPicker: return 72
        case .person: return 84
        case .pcoRundown, .pcoTeamAssignments, .rosterTeamAssignments: return 96
        case .text: return 72
        case .shureWireless, .shureOverview, .sennheiserWireless: return 110
        case .proPresenter: return 88
        case .resolume: return 72
        case .liveTranscription: return 160
        case .dbReader: return 180
        case .image, .document, .ndi, .webpage: return 120
        case .youtubeStreamMonitor: return 96
        case .button: return 64
        case .rta, .spectrograph: return 120
        case .consoleMeters: return 140
        case .klangCue: return 120
        case .unsupported: return 72
        }
    }
}

// MARK: - Keeping content clear of the tile's edge and corners

/// How far a module's own view keeps its content from its edges, in points.
struct ModuleOwnContentInset: Equatable {
    var horizontal: CGFloat
    var vertical: CGFloat
}

extension DashboardModuleSizing {
    /// Least space between a module's content and the tile's side edge, counting the tile's
    /// edge padding and the module's own inset. With Compact (0 pt edges), modules that
    /// draw their text right at their edge are given this much.
    static let minimumContentInset: CGFloat = 8

    /// How far in from both edges content has to start to stay clear of a rounded corner
    /// of this radius. Relay's corners are continuous: measured, the curve crosses the
    /// diagonal about 0.30 × radius in (0.36 × radius at very small radii).
    static func cornerClearance(radius: CGFloat) -> CGFloat {
        guard radius.isFinite, radius > 0 else { return 0 }
        return (radius * 0.36).rounded(.up)
    }

    /// The radius a module's own corners are clipped with: the tile's corner less the edge
    /// padding, so the two curves are concentric. With the tile's full radius at the
    /// module's inset frame, a padded tile clipped text that the tile itself didn't.
    static func moduleCornerRadius(tileRadius: CGFloat, edgePadding: CGFloat) -> CGFloat {
        guard tileRadius.isFinite, edgePadding.isFinite else { return 0 }
        return max(0, tileRadius - max(0, edgePadding))
    }

    /// The inset each kind's tile view already keeps around its content (read from the
    /// views), or nil for content meant to run to the tile's edge: a picture, video, web
    /// page, waterfall, divider, or a button whose face is the whole module.
    static func ownContentInset(for kind: DashboardModuleKind) -> ModuleOwnContentInset? {
        switch kind {
        case .image, .ndi, .webpage, .spectrograph, .separator, .button:
            return nil
        case .time, .timecode, .dawTransport, .resolume:
            return ModuleOwnContentInset(horizontal: 0, vertical: 0)
        case .text:
            return ModuleOwnContentInset(horizontal: 10, vertical: 6)
        case .liveTranscription, .proPresenter, .dbReader, .klangCue:
            return ModuleOwnContentInset(horizontal: 10, vertical: 10)
        case .person, .pcoRundown, .unsupported:
            return ModuleOwnContentInset(horizontal: 16, vertical: 16)
        case .pcoTeamAssignments, .youtubeStreamMonitor, .document:
            return ModuleOwnContentInset(horizontal: 12, vertical: 12)
        case .rosterPicker:
            return ModuleOwnContentInset(horizontal: 12, vertical: 10)
        case .consoleMeters, .shureOverview:
            return ModuleOwnContentInset(horizontal: 8, vertical: 8)
        case .shureWireless, .sennheiserWireless, .rosterTeamAssignments:
            return ModuleOwnContentInset(horizontal: 8, vertical: 0)
        case .rta:
            return ModuleOwnContentInset(horizontal: 6, vertical: 6)
        }
    }
}

/// The spacing choices offered for a tile: edge padding and the gap between modules.
enum TileSpacingPreset: String, CaseIterable, Identifiable {
    case compact
    case regular
    case roomy
    case custom

    var id: String { rawValue }

    var label: String {
        switch self {
        case .compact: return "Compact"
        case .regular: return "Regular"
        case .roomy: return "Roomy"
        case .custom: return "Custom"
        }
    }

    /// Edge padding and module gap, in points. Custom has none of its own.
    var values: (edges: CGFloat, gap: CGFloat)? {
        switch self {
        case .compact: return (0, 8)
        case .regular: return (12, 8)
        case .roomy: return (20, 16)
        case .custom: return nil
        }
    }

    /// The preset these values match, to the nearest point, or Custom.
    static func matching(edges: CGFloat, gap: CGFloat) -> TileSpacingPreset {
        allCases.first { preset in
            guard let values = preset.values else { return false }
            return abs(values.edges - edges) < 0.5 && abs(values.gap - gap) < 0.5
        } ?? .custom
    }
}

extension DashboardTileModel {
    /// The edge padding the tile is drawn with. A tile saved before this was stored has
    /// always been drawn with 12 pt, so the inspector shows that too.
    var resolvedContentPadding: CGFloat {
        DashboardModuleSizing.clamp(
            contentPadding ?? DashboardModuleSizing.legacyEdgePadding,
            to: DashboardModuleSizing.edgePaddingRange
        )
    }

    /// The gap between modules the tile is drawn with.
    var resolvedModuleSpacing: CGFloat {
        DashboardModuleSizing.clamp(
            moduleSpacing ?? DashboardModuleSizing.defaultModuleGap,
            to: DashboardModuleSizing.moduleGapRange
        )
    }
}

// MARK: - Layout plan

/// Works out where each module in a tile goes.
///
/// Vertical tiles: a Fixed module gets its height and Auto modules share what's left, never
/// less than their minimum. When the Fixed heights and the Auto minimums don't fit, all of
/// them shrink by the same factor, so the tile keeps their proportions and nothing vanishes.
/// Space above and below modules shrinks when it doesn't fit, so the modules always keep at
/// least half the room.
struct DashboardModuleLayoutPlan {
    let modules: [DashboardModuleModel]
    let layout: TileModuleLayout
    /// Edge padding actually used (never more than half the tile).
    let contentPadding: CGFloat
    /// Gap between modules actually used.
    let spacing: CGFloat
    /// Height left for the modules themselves once padding and gaps are taken out.
    let availableHeight: CGFloat
    /// Sum of the Fixed heights as set.
    let requestedFixedHeight: CGFloat
    /// Sum of the Auto modules' minimum heights.
    let autoMinimumHeight: CGFloat
    /// Vertical tiles: the Fixed heights and Auto minimums are more than the tile has room
    /// for, so everything is drawn smaller than set.
    let isOverflowing: Bool
    /// The factor everything is shrunk by when overflowing (1 otherwise).
    let shrinkFactor: CGFloat

    private let minimumHeights: [UUID: CGFloat]
    private let verticalHeights: [UUID: CGFloat]
    private let paddings: [UUID: (top: CGFloat, bottom: CGFloat)]
    private let fixedWidths: [UUID: CGFloat]
    private let flexibleWidth: CGFloat

    init(
        modules: [DashboardModuleModel],
        layout: TileModuleLayout,
        tileSize: CGSize,
        contentPadding: CGFloat,
        spacing: CGFloat = DashboardModuleSizing.defaultModuleGap,
        minimumHeight: (DashboardModuleModel) -> CGFloat = { DashboardModuleSizing.minimumHeight(for: $0.kind) }
    ) {
        let sortedModules = modules.sorted { $0.order < $1.order }
        let tileWidth = max(0, tileSize.width.isFinite ? tileSize.width : 0)
        let tileHeight = max(0, tileSize.height.isFinite ? tileSize.height : 0)

        let edges = min(
            DashboardModuleSizing.clamp(contentPadding, to: DashboardModuleSizing.edgePaddingRange),
            min(tileWidth, tileHeight) / 2
        )
        let baseHeight = max(0, tileHeight - 2 * edges)
        let baseWidth = max(0, tileWidth - 2 * edges)
        let gapCount = CGFloat(max(0, sortedModules.count - 1))
        let stackLength = layout == .vertical ? baseHeight : baseWidth
        var gap = DashboardModuleSizing.clamp(spacing, to: DashboardModuleSizing.moduleGapRange)
        if gapCount > 0 {
            gap = min(gap, stackLength / gapCount)
        }
        let totalGaps = gapCount * gap

        self.modules = sortedModules
        self.layout = layout
        self.contentPadding = edges
        self.spacing = gap

        var minimums: [UUID: CGFloat] = [:]
        var fixed: [UUID: CGFloat] = [:]
        for module in sortedModules {
            minimums[module.id] = max(0, minimumHeight(module))
            if let height = DashboardModuleSizing.sanitizedHeight(module.moduleHeightPoints) {
                fixed[module.id] = height
            }
        }
        self.minimumHeights = minimums
        /// What a module asks for: its Fixed height, or its minimum when Auto.
        func demand(_ module: DashboardModuleModel) -> CGFloat {
            fixed[module.id] ?? minimums[module.id] ?? 0
        }

        // Padding above and below each module. It keeps its size while the modules still
        // get what they ask for; past that it shrinks (in proportion), but never below
        // half the room, so a module is never squeezed out by its own padding.
        var paddings: [UUID: (top: CGFloat, bottom: CGFloat)] = [:]
        let range = DashboardModuleSizing.modulePaddingRange
        func clampedPadding(_ module: DashboardModuleModel) -> (CGFloat, CGFloat) {
            (DashboardModuleSizing.clamp(module.paddingTop, to: range),
             DashboardModuleSizing.clamp(module.paddingBottom, to: range))
        }
        func shrink(_ total: CGFloat, toFit space: CGFloat, leaving wanted: CGFloat) -> CGFloat {
            let room = max(space - wanted, space / 2, 0)
            return total > room && total > 0 ? room / total : 1
        }
        if layout == .vertical {
            let raw = sortedModules.map(clampedPadding)
            let total = raw.reduce(0) { $0 + $1.0 + $1.1 }
            let wanted = sortedModules.reduce(0) { $0 + demand($1) }
            let factor = shrink(total, toFit: max(0, baseHeight - totalGaps), leaving: wanted)
            for (module, value) in zip(sortedModules, raw) {
                paddings[module.id] = (value.0 * factor, value.1 * factor)
            }
        } else {
            for module in sortedModules {
                let value = clampedPadding(module)
                let factor = shrink(value.0 + value.1, toFit: baseHeight, leaving: demand(module))
                paddings[module.id] = (value.0 * factor, value.1 * factor)
            }
        }
        self.paddings = paddings

        let paddingTotal = paddings.values.reduce(0) { $0 + $1.top + $1.bottom }
        let available = layout == .vertical
            ? max(0, baseHeight - totalGaps - paddingTotal)
            : baseHeight
        self.availableHeight = available

        let autoModules = sortedModules.filter { fixed[$0.id] == nil }
        let fixedTotal = fixed.values.reduce(0, +)
        let autoMinimumTotal = autoModules.reduce(0) { $0 + (minimums[$1.id] ?? 0) }
        self.requestedFixedHeight = fixedTotal
        self.autoMinimumHeight = autoMinimumTotal

        var heights: [UUID: CGFloat] = [:]
        let demand = fixedTotal + autoMinimumTotal
        let overflowing = layout == .vertical && demand > available + 0.5
        if overflowing {
            let factor = demand > 0 ? available / demand : 0
            for module in sortedModules {
                heights[module.id] = (fixed[module.id] ?? minimums[module.id] ?? 0) * factor
            }
            self.shrinkFactor = factor
        } else {
            for (id, height) in fixed { heights[id] = height }
            // Share what's left among Auto modules, giving any module whose equal share is
            // below its minimum that minimum and splitting the rest among the others.
            var remaining = max(0, available - fixedTotal)
            var open = autoModules
            var settled = false
            while !settled, !open.isEmpty {
                settled = true
                let share = remaining / CGFloat(open.count)
                for module in open {
                    let floor = minimums[module.id] ?? 0
                    if floor > share {
                        heights[module.id] = floor
                        remaining = max(0, remaining - floor)
                        open.removeAll { $0.id == module.id }
                        settled = false
                        break
                    }
                }
            }
            if !open.isEmpty {
                let share = remaining / CGFloat(open.count)
                for module in open { heights[module.id] = share }
            }
            self.shrinkFactor = 1
        }
        self.isOverflowing = overflowing
        self.verticalHeights = heights

        var widths: [UUID: CGFloat] = [:]
        for module in sortedModules {
            if case .separator(let model) = module.kind {
                widths[module.id] = max(6, CGFloat(model.thickness) + 8)
            }
        }
        self.fixedWidths = widths

        let availableWidth = layout == .horizontal
            ? max(0, baseWidth - totalGaps)
            : baseWidth
        let fixedWidthTotal = widths.values.reduce(0, +)
        let flexibleWidthCount = max(1, sortedModules.count - widths.count)
        let remainingWidth = max(0, availableWidth - fixedWidthTotal)
        self.flexibleWidth = max(0, remainingWidth / CGFloat(flexibleWidthCount))
    }

    func paddingTop(for module: DashboardModuleModel) -> CGFloat {
        paddings[module.id]?.top ?? 0
    }

    func paddingBottom(for module: DashboardModuleModel) -> CGFloat {
        paddings[module.id]?.bottom ?? 0
    }

    func horizontalHeight(for module: DashboardModuleModel) -> CGFloat? {
        let moduleAvailableHeight = max(0, availableHeight - paddingTop(for: module) - paddingBottom(for: module))
        if let raw = DashboardModuleSizing.sanitizedHeight(module.moduleHeightPoints) {
            return min(moduleAvailableHeight, raw)
        }
        return moduleAvailableHeight
    }

    func horizontalWidth(for module: DashboardModuleModel) -> CGFloat? {
        fixedWidths[module.id] ?? flexibleWidth
    }

    func verticalHeight(for module: DashboardModuleModel) -> CGFloat? {
        verticalHeights[module.id]
    }

    // MARK: Content clear of the edge and corners

    /// The radius this tile's modules clip their own corners with.
    func moduleCornerRadius(tileCornerRadius: CGFloat) -> CGFloat {
        DashboardModuleSizing.moduleCornerRadius(tileRadius: tileCornerRadius, edgePadding: contentPadding)
    }

    /// Extra space inside a module, on top of its own inset, so its content is never under
    /// the tile's edge or a rounded corner. A side that is the tile's side edge keeps at
    /// least `minimumContentInset` from it (edge padding included); a side next to a
    /// rounded corner keeps the corner's clearance. Sides next to another module get
    /// nothing, and content meant to run to the edge is left alone.
    func contentInsets(for module: DashboardModuleModel, tileCornerRadius: CGFloat) -> EdgeInsets {
        guard let own = DashboardModuleSizing.ownContentInset(for: module.kind),
              let index = modules.firstIndex(where: { $0.id == module.id }) else {
            return EdgeInsets()
        }
        let isFirst = index == 0
        let isLast = index == modules.count - 1
        let vertical = layout == .vertical

        // Which sides lie along the tile's edge, and which corners the module rounds
        // (the same rule as `DashboardTileModuleMetadata.cornerStyle`).
        let leadingIsEdge = vertical || isFirst
        let trailingIsEdge = vertical || isLast
        let topCorners = vertical ? isFirst : (isFirst || isLast)
        let bottomCorners = vertical ? isLast : (isFirst || isLast)
        let leadingCorners = vertical ? (isFirst || isLast) : isFirst
        let trailingCorners = vertical ? (isFirst || isLast) : isLast

        let clearance = DashboardModuleSizing.cornerClearance(radius: moduleCornerRadius(tileCornerRadius: tileCornerRadius))
        let sideMinimum = max(0, DashboardModuleSizing.minimumContentInset - contentPadding)

        func extra(isEdge: Bool, hasCorner: Bool, own: CGFloat) -> CGFloat {
            let needed = max(isEdge ? sideMinimum : 0, hasCorner ? clearance : 0)
            return max(0, needed - own)
        }
        return EdgeInsets(
            top: extra(isEdge: false, hasCorner: topCorners, own: own.vertical),
            leading: extra(isEdge: leadingIsEdge, hasCorner: leadingCorners, own: own.horizontal),
            bottom: extra(isEdge: false, hasCorner: bottomCorners, own: own.vertical),
            trailing: extra(isEdge: trailingIsEdge, hasCorner: trailingCorners, own: own.horizontal)
        )
    }

    // MARK: Inspector readouts

    /// The height the module is drawn at, in either layout.
    func renderedHeight(for module: DashboardModuleModel) -> CGFloat {
        (layout == .vertical ? verticalHeight(for: module) : horizontalHeight(for: module)) ?? 0
    }

    func minimumHeight(for module: DashboardModuleModel) -> CGFloat {
        minimumHeights[module.id] ?? DashboardModuleSizing.minimumHeight(for: module.kind)
    }

    /// The tallest Fixed height this module can have before the tile overflows: the room
    /// left after the other Fixed modules and the Auto modules' minimums. Never below the
    /// module's own minimum.
    func largestFixedHeight(for module: DashboardModuleModel) -> CGFloat {
        let ownMinimum = minimumHeight(for: module)
        guard layout == .vertical else {
            let room = max(0, availableHeight - paddingTop(for: module) - paddingBottom(for: module))
            return max(ownMinimum, room)
        }
        var others: CGFloat = 0
        for other in modules where other.id != module.id {
            others += DashboardModuleSizing.sanitizedHeight(other.moduleHeightPoints) ?? minimumHeight(for: other)
        }
        return max(ownMinimum, availableHeight - others)
    }

    /// Fixed heights that make an overflowing tile fit: the room left after the Auto
    /// modules' minimums, shared in the Fixed heights' proportions and rounded down to whole
    /// points. Empty when nothing needs fitting.
    var fittedFixedHeights: [UUID: CGFloat] {
        guard isOverflowing, requestedFixedHeight > 0 else { return [:] }
        let room = max(0, availableHeight - autoMinimumHeight)
        var result: [UUID: CGFloat] = [:]
        for module in modules {
            guard let height = DashboardModuleSizing.sanitizedHeight(module.moduleHeightPoints) else { continue }
            result[module.id] = max(1, (room * height / requestedFixedHeight).rounded(.down))
        }
        return result
    }
}
