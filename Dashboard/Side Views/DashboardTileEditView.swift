//
//  DashboardTileEditView.swift
//  Relay
//
//  Created by David Bullard on 11/20/25.
//


import SwiftUI
import UniformTypeIdentifiers
import AVFoundation
import Combine

#if os(iOS)
import UIKit
#endif

#if os(macOS)
import AppKit
import CoreAudio
#endif

// MARK: - Tile Edit View

struct DashboardTileEditView: View {
    @Environment(\.colorScheme) private var colorScheme
    /// The dashboard's undo manager; only its undo/redo re-seeds the editor.
    @Environment(\.undoManager) private var dashboardUndoManager
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif

    /// The least height a module needs before its content clips (shared with the layout).
    private func minimumHeightPoints(for module: DashboardModuleModel) -> CGFloat {
        DashboardModuleSizing.minimumHeight(for: module.kind)
    }

    #if os(iOS)
    private var isIPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }
    private var isIPadRegularWidth: Bool { isIPad && (horizontalSizeClass != .compact) }
    /// Slightly tighter density on iPad so it matches macOS better.
    private var iPadUIScale: CGFloat { isIPadRegularWidth ? 0.9 : 1.0 }
    private var contentHPadding: CGFloat { isIPadRegularWidth ? 16 : 20 }
    private var contentVPadding: CGFloat { isIPadRegularWidth ? 14 : 18 }
    private var groupSpacing: CGFloat { isIPadRegularWidth ? 12 : 16 }
    private var secondaryLabelFont: Font { isIPadRegularWidth ? .footnote : .caption }
    private var tertiaryLabelFont: Font { isIPadRegularWidth ? .caption : .caption2 }
    #endif
    let tileID: UUID
    /// Optional: the current tile height in points (if the parent can provide it).
    /// When present, we can warn if a module's fixed Height exceeds the tile height.
    let tileHeightPoints: CGFloat?
    let isMultiTileEdit: Bool
    /// With several tiles selected, the values that differ between them (shown as "Mixed").
    let mixedFormatting: TileFormattingMixedState
    /// Whether Reset Style would change anything: false when the tiles already have a new
    /// tile's look.
    let canResetStyle: Bool
    /// The dashboard has a default tile style (Set as Default Style).
    let hasDefaultStyle: Bool
    /// This tile's look is already what new tiles get, so Set as Default Style would do nothing.
    let isDefaultStyle: Bool
    let initialBorder: TileBorder?
    let initialGlow: TileGlow?
    let onSaveTileOutline: (TileBorder?, TileGlow?, TileFieldSet) -> Void
    let initialTitleStyle: TileTitleStyle?
    let onSaveTileTitleStyle: (TileTitleStyle?, TileFieldSet) -> Void
    /// The edited tile's display name (`TileEditorCopy.displayName`), shown in the header.
    let tileName: String
    /// The name as stored (empty when the tile has none), for the editable header field.
    let tileRawName: String
    /// Renames the tile with the given ID. The ID travels with the name so a name typed
    /// for one tile can't land on the next one selected.
    let onRenameTile: (UUID, String) -> Void
    /// How many tiles the inspector is editing; more than one shows "3 Tiles" in the header.
    let selectedTileCount: Int
    let initialPerson: PersonTileModel?
    let hasPCORundown: Bool
    let hasShureWireless: Bool

    let initialBackgroundStyle: TileBackgroundStyle
    let initialBackgroundOpacity: Double
    let initialCornerRadius: CGFloat
    let initialBackgroundColor: CodableColor?
    let initialBackgroundGradient: TileGradientBackground?
    let initialTileContentPaddingValue: CGFloat
    /// The tile's gap between modules, in points.
    let initialTileModuleSpacingValue: CGFloat
    let initialModuleLayout: TileModuleLayout
    let initialShureSelection: ExternalDevicesStore.ShureSelectedChannel?
    let onUpdatePCOModuleConfig: (UUID, PCOModuleConfig) -> Void
    let onUpdateShureModuleConfig: (UUID, ShureModuleConfig) -> Void
    /// Applies a change to one module through the inspector's undo path. The owner names
    /// the undo step and folds a drag or a burst of typing into one step.
    let onCommitModuleChange: (UUID, String, (inout DashboardModuleModel) -> Void) -> Void
    /// Asks the owner to register no undo steps for the given number of seconds.
    let onSuppressUndoRegistration: (TimeInterval) -> Void
    /// Current modules on this tile, in any order. The inspector will sort by
    /// `order` for display.
    let modules: [DashboardModuleModel]

    /// Callback for reordering modules by dragging in the inspector. The closure
    /// is given the module id and the new index in the sorted order.
    let onMoveModule: (UUID, Int) -> Void

    /// Callback for adding a new module of the given kind to this tile.
    let onAddModule: (DashboardModuleKind) -> Void

    /// Callback for removing a module instance by id.
    let onRemoveModule: (UUID) -> Void
    /// Callback for duplicating a module (clone settings).
    let onDuplicateModule: (UUID) -> Void

    /// Callback for updating an existing Text module configuration.
    let onUpdateTextModule: (UUID, TextModuleModel) -> Void
    let onUpdateImageModule: (UUID, ImageModuleModel) -> Void
    let onUpdateDocumentModule: (UUID, DocumentModuleModel) -> Void
    let onUpdateNDIModule: (UUID, NDIModuleModel) -> Void
    let onUpdateWebpageModule: (UUID, WebpageModuleModel) -> Void
    let onUpdateYouTubeStreamMonitorModule: (UUID, YouTubeStreamMonitorModuleModel) -> Void
    /// Callback for updating an existing Button module configuration.
    let onUpdateButtonModule: (UUID, ButtonModuleModel) -> Void
    let onUpdateRosterPickerModule: (UUID, RosterPickerModuleModel) -> Void
    let onUpdateSeparator: (UUID, SeparatorModuleModel) -> Void
    let onOpenPCOTabSettings: () -> Void
    let onUpdateTimeModuleConfig: (UUID, TimeModuleConfig) -> Void
    let onUpdateTimecodeModuleConfig: (UUID, TimecodeModuleConfig) -> Void
    let onUpdateDAWTransportModuleConfig: (UUID, DAWTransportModuleConfiguration) -> Void
    let onUpdateModulePadding: (UUID, CGFloat?, CGFloat?) -> Void
    /// Callback for updating an individual module's scale (1.0 = normal).
    /// Use nil to clear back to default.
    let onUpdateModuleScale: (UUID, CGFloat?) -> Void
    let onPreviewTileAppearance: (TileBackgroundStyle, Double, CGFloat, CodableColor?, TileGradientBackground?) -> Void

    /// Live preview callback for tile content padding (distance between tile
    /// edges and modules inside the tile).
    let onPreviewTileContentPadding: (CGFloat) -> Void

    let onSaveModuleLayout: (TileModuleLayout) -> Void

    let onPreviewTextFormatting: (Double?, PersonFontWeight?, CodableColor?, TextCapitalizationStyle?, TextJustificationStyle?, TextVerticalAlignmentStyle?) -> Void
    let initialTextFontSize: Double?
    let initialTextFontWeight: PersonFontWeight?
    let initialTextColor: CodableColor?
    let initialTextCapitalization: TextCapitalizationStyle?
    let initialTextJustification: TextJustificationStyle?
    let initialTextVerticalAlignment: TextVerticalAlignmentStyle?
    let onSaveTextFormatting: (Double?, PersonFontWeight?, CodableColor?, TextCapitalizationStyle?, TextJustificationStyle?, TextVerticalAlignmentStyle?, TileFieldSet) -> Void
    /// Saves the tile's edge padding and module gap together, as one undo step.
    let onSaveTileSpacing: (CGFloat, CGFloat, TileFieldSet) -> Void
    /// Writes several modules' Fixed heights at once (Fit to Tile).
    let onFitModuleHeights: ([UUID: CGFloat]) -> Void
    let initialTileSizeWidthText: String
    let initialTileSizeHeightText: String
    let defaultTileSize: CGSize
    let currentTileSize: CGSize
    let initialTileSize: CGSize?
    let onBeginTileSizeEdit: () -> Void
    let onUpdateTileSizeLive: (Double?, Double?) -> Void
    /// A slider drag began (true) or ended (false), so the owner can fold the drag's
    /// changes into a single undo step.
    let onContinuousEditChanged: (Bool) -> Void

    @Binding var tab: DashboardTab
    let sharedRosters: [DashboardRoster]
    let onSavePerson: (PersonTileModel?) -> Void
    let onSaveTileAppearance: (TileBackgroundStyle, Double, CGFloat, CodableColor?, TileGradientBackground?, TileFieldSet) -> Void
    let onSaveShureSelection: (ExternalDevicesStore.ShureSelectedChannel?) -> Void
    var allPersonNames: [String]

    let onDismiss: () -> Void
    let initialShowsTitle: Bool
    let onSaveShowsTitle: (Bool) -> Void

    let initialShureShowDeviceName: Bool
    let initialShureShowChannelName: Bool
    let initialShureShowIPPort: Bool
    let initialShureShowFrequency: Bool
    let initialShureShowBattery: Bool
    let initialShureShowRFStrength: Bool

    let onSaveShureDisplayOptions: (Bool, Bool, Bool, Bool, Bool, Bool) -> Void


    @State private var backgroundOpacity: Double = 1.0
    @State private var cornerRadius: Double = 12
    @State private var backgroundColor: Color = .white
    /// User-facing toggle for whether this tile uses a gradient background.
    @State private var useGradientBackground: Bool = false
    @State private var gradientStartColor: Color = .black
    @State private var gradientEndColor: Color = Color.blue.opacity(0.28)
    @State private var gradientDirection: TileGradientDirection = .down
    @State private var useBorder: Bool = false
    @State private var borderColor: Color = TileBorder.standard.color.swiftUIColor
    @State private var borderWidth: Double = Double(TileBorder.standard.width)
    @State private var glowStrength: TileGlow.Strength? = nil
    @State private var glowColor: Color = TileGlow.standardColor.swiftUIColor
    @State private var hasEditedTileOutline: Bool = false
    /// How the tile's name looks in its header row, as the Tile Name controls show it.
    @State private var titleStyleDraft: TileTitleStyle = .standard
    @State private var hasEditedTitleStyle: Bool = false
    @State private var showsTileNameHelp: Bool = false
    /// Padding between the tile edges and its internal modules.
    @State private var tileContentPadding: Double = 0
    /// Gap between modules inside the tile.
    @State private var tileModuleSpacing: Double = Double(DashboardModuleSizing.defaultModuleGap)
    /// Custom chosen in the Spacing picker, so it stays selected even when the values
    /// happen to match a preset.
    @State private var isCustomSpacingSelected: Bool = false
    /// Space above / below disclosure state per module; unset follows whether it has any.
    @State private var modulePaddingDisclosure: [UUID: Bool] = [:]
    @State private var moduleLayout: TileModuleLayout = .vertical
    @State private var showsModuleCatalogModal: Bool = false
    @State private var showsTranscriptionLimitAlert: Bool = false
    @Binding var pendingModuleCatalogTileID: UUID?
    /// Set by the canvas when a tile is opened via double-click, requesting that the
    /// first module's settings be shown immediately instead of the empty-selection state.
    @Binding var pendingFirstModuleSelectTileID: UUID?
    /// A module to select when this tile holds it, then cleared (the overview panel's module rows).
    @Binding var pendingModuleSelectID: UUID?

    // Tile-level text formatting (applies to all modules)
    @State private var textFontSize: Double = 24
    @State private var textFontWeight: PersonFontWeight = .semibold
    @State private var textColor: Color = .white
    @State private var textCapitalization: TextCapitalizationStyle = .normal
    @State private var textJustification: TextJustificationStyle = .leading
    @State private var textVerticalAlignment: TextVerticalAlignmentStyle = .top
    @State private var tileSizeWidthText: String = ""
    @State private var tileSizeHeightText: String = ""
    @State private var hasStartedTileSizeEdit: Bool = false
    /// Shown under the size fields when a committed value isn't a number.
    @State private var tileSizeInputHint: String?
    /// Which tile(s) the size being typed belongs to, captured when a size field
    /// gains focus. Clicking another tile doesn't take focus from the field, so by
    /// the time the typed size is flushed the inspector may show a different tile.
    @State private var tileSizeEditTarget: TileSizeEditTarget?
    @FocusState private var tileSizeFieldFocus: TileSizeField?
    /// The header's name field: what's typed, and which tile it was typed for.
    @State private var nameDraft: String = ""
    @State private var nameDraftTileID: UUID = UUID()
    @FocusState private var isNameFieldFocused: Bool
    
    @State private var selectedInspectorTab: TileInspectorTab = .modules
    /// Width of the Formatting tab's label column: the widest row label, so every
    /// slider, menu and swatch starts at the same x (see `formattingRowLabel`).
    @State private var formattingLabelWidth: CGFloat = 0

    @State private var showsTitle: Bool = true
    @State var shureChannelDescriptors: [ShureChannelDescriptor] = []
    /// Currently selected module in the Modules tab. When nil, the first
    /// module (if any) will be treated as the active one for details.
    @State private var selectedModuleID: UUID? = nil

    /// Local mutable copy of `modules` for inspector edits.
    /// The source of truth still lives in the parent; this lets the settings UI update
    /// immediately without attempting to mutate the `let modules` input.
    @State var editableModules: [DashboardModuleModel] = []
    /// Bumped when an undo or redo changes this tile's modules, so the selected module's
    /// settings view is rebuilt from the restored values instead of keeping stale local state.
    @State private var moduleSettingsRevision: Int = 0
    /// When the last undo or redo ran; a module change that arrives just after it is a restore.
    @State private var lastUndoRedoAt: Date? = nil
    /// Same, for the Formatting values (consumed separately from the module restore).
    @State private var lastFormattingUndoRedoAt: Date? = nil
    /// True while one of the inspector's sliders is being dragged.
    @State private var isContinuousEditInProgress: Bool = false
    @State var liveTranscriptionInputLevel: Double = 0
    @State var liveTranscriptionProcessedPeak: Double = 0
    @StateObject var liveTranscriptionLevelMonitor = LiveTranscriptionLevelMonitor()
    @StateObject var audioInputDeviceCache = AudioInputDeviceCache.shared
    @State var showsDbReaderCalibration: Bool = false
    @State var dbReaderCalibrationTargetDb: Double = 94
    @State var showsDbReaderAdvanced: Bool = false
    @State var dbReaderLimitWarningText: String = ""
    @State var dbReaderLimitAlertText: String = ""
    @State private var showsTileAppearanceHelp: Bool = false
    @State private var showsModuleAppearanceHelp: Bool = false
    @State private var showsTextFormattingHelp: Bool = false
    @State private var showsTileSizeHelp: Bool = false
    @State private var showsModuleSpacingHelp: Bool = false

    static let backgroundColorDisabledReason = "Turn off the gradient to pick a single color."
    static let moduleSpacingHelpText = "Auto modules share the free space in the tile and never get less than they need. A Fixed module keeps the height you set; if the tile is too short, every module shrinks by the same amount."
    
    @State private var selectedModuleIDs: Set<UUID> = []
    /// Dragging a module row by its handle: the row being dragged, where it would land (an
    /// "insert before" offset into `sortedModules`), and each row's centre on screen.
    @State private var draggingModuleID: UUID?
    @State private var moduleDragDestination: Int?
    @State private var moduleRowMidY: [UUID: CGFloat] = [:]
    /// The release of a drag can also count as a tap on the row; taps just after are ignored.
    @State private var lastModuleDragEnd = Date.distantPast
    /// Where a ⇧-click range starts.
    @State private var moduleSelectionAnchorID: UUID?
    /// This list's id with `InspectorDeleteRouting`, which hands it the Delete key after a
    /// click on a row until the next click elsewhere.
    @State private var moduleDeleteRoutingID = UUID()
    @State private var isPointerOverModuleList = false
#if os(macOS)
    @State private var moduleListMouseMonitor: Any?
#endif
    /// The last delete from the Modules tab, offered for undo until it times out.
    @State private var recentModuleDeletion: RecentModuleDeletion?
    /// Prevents initial state seeding / ColorPicker quirks from immediately saving a default color (e.g. white) on device.
    @State private var hasInitializedInspectorState: Bool = false
    /// True while we are programmatically seeding inspector @State from the selected tile.
    /// Prevents `.onChange` handlers from treating seeded/default values as user edits.
    @State private var isSeedingInspectorState: Bool = false

    // Dirty flags so module settings edits don't inadvertently overwrite tile-level formatting.
    @State private var hasEditedTileAppearance: Bool = false
    @State private var hasEditedTileSpacing: Bool = false
    @State private var hasEditedModuleLayout: Bool = false
    @State private var hasEditedTextFormatting: Bool = false
    @State private var hasEditedShowsTitle: Bool = false

    #if os(macOS)
    private var inspectorPanelBaseColor: Color { Color(nsColor: .windowBackgroundColor) }
    private var inspectorSectionColor: Color { Color(nsColor: .controlBackgroundColor) }
    #else
    private var inspectorPanelBaseColor: Color { Color(uiColor: .systemBackground) }
    private var inspectorSectionColor: Color { Color(uiColor: .secondarySystemBackground) }
    #endif

    private var inspectorPanelOverlayColor: Color {
        inspectorPanelBaseColor.opacity(colorScheme == .dark ? 0.16 : 0.92)
    }

    private var inspectorPanelStrokeColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.08)
    }

    private var inspectorSectionFillColor: Color {
        inspectorSectionColor.opacity(colorScheme == .dark ? 0.55 : 0.9)
    }

    private var inspectorSectionStrokeColor: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06)
    }

    @ViewBuilder
    private var inspectorPanelBackground: some View {
        let panelShape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        let overlayShape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        panelShape
            .fill(.ultraThinMaterial)
            .overlay {
                overlayShape.fill(inspectorPanelOverlayColor)
            }
            .liquidGlassIfAvailable()
    }



    init(
        tileID: UUID,
        tileHeightPoints: CGFloat? = nil,
        isMultiTileEdit: Bool = false,
        mixedFormatting: TileFormattingMixedState = TileFormattingMixedState(),
        canResetStyle: Bool = true,
        hasDefaultStyle: Bool = false,
        isDefaultStyle: Bool = false,
        initialBorder: TileBorder? = nil,
        initialGlow: TileGlow? = nil,
        onSaveTileOutline: @escaping (TileBorder?, TileGlow?, TileFieldSet) -> Void = { _, _, _ in },
        initialTitleStyle: TileTitleStyle? = nil,
        onSaveTileTitleStyle: @escaping (TileTitleStyle?, TileFieldSet) -> Void = { _, _ in },
        tileName: String = "",
        tileRawName: String = "",
        onRenameTile: @escaping (UUID, String) -> Void = { _, _ in },
        selectedTileCount: Int = 1,
        initialPerson: PersonTileModel?,
        hasPCORundown: Bool,
        hasShureWireless: Bool,
        initialBackgroundStyle: TileBackgroundStyle,
        initialBackgroundOpacity: Double,
        initialCornerRadius: CGFloat,
        initialBackgroundColor: CodableColor?,
        initialBackgroundGradient: TileGradientBackground?,
        initialModuleLayout: TileModuleLayout,
        initialShureSelection: ExternalDevicesStore.ShureSelectedChannel?,
        modules: [DashboardModuleModel],
        sharedRosters: [DashboardRoster],
        pendingModuleCatalogTileID: Binding<UUID?> = .constant(nil),
        pendingFirstModuleSelectTileID: Binding<UUID?> = .constant(nil),
        pendingModuleSelectID: Binding<UUID?> = .constant(nil),
        onMoveModule: @escaping (UUID, Int) -> Void,
        onAddModule: @escaping (DashboardModuleKind) -> Void,
        onRemoveModule: @escaping (UUID) -> Void,
        onDuplicateModule: @escaping (UUID) -> Void,
        onUpdateTextModule: @escaping (UUID, TextModuleModel) -> Void = { _, _ in },
        onUpdateImageModule: @escaping (UUID, ImageModuleModel) -> Void = { _, _ in },
        onUpdateDocumentModule: @escaping (UUID, DocumentModuleModel) -> Void = { _, _ in },
        onUpdateNDIModule: @escaping (UUID, NDIModuleModel) -> Void = { _, _ in },
        onUpdateWebpageModule: @escaping (UUID, WebpageModuleModel) -> Void = { _, _ in },
        onUpdateYouTubeStreamMonitorModule: @escaping (UUID, YouTubeStreamMonitorModuleModel) -> Void = { _, _ in },
        onUpdateButtonModule: @escaping (UUID, ButtonModuleModel) -> Void = { _, _ in },
        onUpdateRosterPickerModule: @escaping (UUID, RosterPickerModuleModel) -> Void = { _, _ in },
        onUpdateSeparator: @escaping (UUID, SeparatorModuleModel) -> Void = { _, _ in },
        onOpenPCOTabSettings: @escaping () -> Void = {},
        onUpdateTimeModuleConfig: @escaping (UUID, TimeModuleConfig) -> Void = { _, _ in },
        onUpdateTimecodeModuleConfig: @escaping (UUID, TimecodeModuleConfig) -> Void = { _, _ in },
        onUpdateDAWTransportModuleConfig: @escaping (UUID, DAWTransportModuleConfiguration) -> Void = { _, _ in },
        onUpdateModulePadding: @escaping (UUID, CGFloat?, CGFloat?) -> Void,
        onUpdateModuleScale: @escaping (UUID, CGFloat?) -> Void = { _, _ in },
        tab: Binding<DashboardTab>,
        onSavePerson: @escaping (PersonTileModel?) -> Void,
        onSaveTileAppearance: @escaping (TileBackgroundStyle, Double, CGFloat, CodableColor?, TileGradientBackground?, TileFieldSet) -> Void,
        onPreviewTileAppearance: @escaping (TileBackgroundStyle, Double, CGFloat, CodableColor?, TileGradientBackground?) -> Void,
        // New: tile content padding initial value + callbacks
        initialTileContentPadding: CGFloat = 0,
        initialTileModuleSpacing: CGFloat = DashboardModuleSizing.defaultModuleGap,
        onPreviewTileContentPadding: @escaping (CGFloat) -> Void = { _ in },
        onSaveTileSpacing: @escaping (CGFloat, CGFloat, TileFieldSet) -> Void = { _, _, _ in },
        onFitModuleHeights: @escaping ([UUID: CGFloat]) -> Void = { _ in },
        onSaveModuleLayout: @escaping (TileModuleLayout) -> Void = { _ in },
        onSaveShureSelection: @escaping (ExternalDevicesStore.ShureSelectedChannel?) -> Void,
        onDismiss: @escaping () -> Void,
        onPreviewTextFormatting: @escaping (Double?, PersonFontWeight?, CodableColor?, TextCapitalizationStyle?, TextJustificationStyle?, TextVerticalAlignmentStyle?) -> Void,
        initialTextFontSize: Double?,
        initialTextFontWeight: PersonFontWeight?,
        initialTextColor: CodableColor?,
        initialTextCapitalization: TextCapitalizationStyle?,
        initialTextJustification: TextJustificationStyle?,
        initialTextVerticalAlignment: TextVerticalAlignmentStyle?,
        onSaveTextFormatting: @escaping (Double?, PersonFontWeight?, CodableColor?, TextCapitalizationStyle?, TextJustificationStyle?, TextVerticalAlignmentStyle?, TileFieldSet) -> Void,
        initialTileSizeWidthText: String = "",
        initialTileSizeHeightText: String = "",
        defaultTileSize: CGSize = CGSize(width: 260, height: 200),
        currentTileSize: CGSize = CGSize(width: 260, height: 200),
        initialTileSize: CGSize? = nil,
        onBeginTileSizeEdit: @escaping () -> Void = {},
        onUpdateTileSizeLive: @escaping (Double?, Double?) -> Void = { _, _ in },
        onContinuousEditChanged: @escaping (Bool) -> Void = { _ in },
        onUpdatePCOModuleConfig: @escaping (UUID, PCOModuleConfig) -> Void,
        onUpdateShureModuleConfig: @escaping (UUID, ShureModuleConfig) -> Void,
        onCommitModuleChange: @escaping (UUID, String, (inout DashboardModuleModel) -> Void) -> Void = { _, _, _ in },
        onSuppressUndoRegistration: @escaping (TimeInterval) -> Void = { _ in },
        initialShowsTitle: Bool,
        onSaveShowsTitle: @escaping (Bool) -> Void,
        initialShureShowDeviceName: Bool = true,
        initialShureShowChannelName: Bool = true,
        initialShureShowIPPort: Bool = true,
        initialShureShowFrequency: Bool = true,
        initialShureShowBattery: Bool = true,
        initialShureShowRFStrength: Bool = true,
        onSaveShureDisplayOptions: @escaping (Bool, Bool, Bool, Bool, Bool, Bool) -> Void = { _, _, _, _, _, _ in },
        allPersonNames: [String] = []
    ) {
        self.tileID = tileID
        self.tileHeightPoints = tileHeightPoints
        self.isMultiTileEdit = isMultiTileEdit
        self.mixedFormatting = mixedFormatting
        self.canResetStyle = canResetStyle
        self.hasDefaultStyle = hasDefaultStyle
        self.isDefaultStyle = isDefaultStyle
        self.initialBorder = initialBorder
        self.initialGlow = initialGlow
        self.onSaveTileOutline = onSaveTileOutline
        self.initialTitleStyle = initialTitleStyle
        self.onSaveTileTitleStyle = onSaveTileTitleStyle
        self.tileName = tileName
        self.tileRawName = tileRawName
        self.onRenameTile = onRenameTile
        _nameDraft = State(initialValue: tileRawName)
        _nameDraftTileID = State(initialValue: tileID)
        self.selectedTileCount = selectedTileCount
        self.initialPerson = initialPerson
        self.hasPCORundown = hasPCORundown
        self.hasShureWireless = hasShureWireless
        self.initialBackgroundStyle = initialBackgroundStyle
        self.initialBackgroundOpacity = initialBackgroundOpacity
        self.initialCornerRadius = initialCornerRadius
        self.initialBackgroundColor = initialBackgroundColor
        self.initialBackgroundGradient = initialBackgroundGradient
        self.initialTileContentPaddingValue = initialTileContentPadding
        self.initialTileModuleSpacingValue = initialTileModuleSpacing
        self.initialModuleLayout = initialModuleLayout
        self.initialShureSelection = initialShureSelection
        self.modules = modules
        self.sharedRosters = sharedRosters
        _pendingModuleCatalogTileID = pendingModuleCatalogTileID
        _pendingFirstModuleSelectTileID = pendingFirstModuleSelectTileID
        _pendingModuleSelectID = pendingModuleSelectID
        self.onMoveModule = onMoveModule
        self.onAddModule = onAddModule
        self.onRemoveModule = onRemoveModule
        self.onDuplicateModule = onDuplicateModule
        self.onUpdateTextModule = onUpdateTextModule
        self.onUpdateImageModule = onUpdateImageModule
        self.onUpdateDocumentModule = onUpdateDocumentModule
        self.onUpdateNDIModule = onUpdateNDIModule
        self.onUpdateWebpageModule = onUpdateWebpageModule
        self.onUpdateYouTubeStreamMonitorModule = onUpdateYouTubeStreamMonitorModule
        self.onUpdateButtonModule = onUpdateButtonModule
        self.onUpdateRosterPickerModule = onUpdateRosterPickerModule
        self.onUpdateSeparator = onUpdateSeparator
        self.onOpenPCOTabSettings = onOpenPCOTabSettings
        self.onUpdateTimeModuleConfig = onUpdateTimeModuleConfig
        self.onUpdateTimecodeModuleConfig = onUpdateTimecodeModuleConfig
        self.onUpdateDAWTransportModuleConfig = onUpdateDAWTransportModuleConfig
        self.onUpdateModulePadding = onUpdateModulePadding
        self.onUpdateModuleScale = onUpdateModuleScale
        _tab = tab
        self.onSavePerson = onSavePerson
        self.onSaveTileAppearance = onSaveTileAppearance
        self.onPreviewTileAppearance = onPreviewTileAppearance
        self.onPreviewTileContentPadding = onPreviewTileContentPadding
        self.onSaveTileSpacing = onSaveTileSpacing
        self.onFitModuleHeights = onFitModuleHeights
        self.onSaveModuleLayout = onSaveModuleLayout
        self.onSaveShureSelection = onSaveShureSelection
        self.onDismiss = onDismiss
        self.onPreviewTextFormatting = onPreviewTextFormatting
        self.initialTextFontSize = initialTextFontSize
        self.initialTextFontWeight = initialTextFontWeight
        self.initialTextColor = initialTextColor
        self.initialTextCapitalization = initialTextCapitalization
        self.initialTextJustification = initialTextJustification
        self.initialTextVerticalAlignment = initialTextVerticalAlignment
        self.onSaveTextFormatting = onSaveTextFormatting
        self.initialTileSizeWidthText = initialTileSizeWidthText
        self.initialTileSizeHeightText = initialTileSizeHeightText
        self.defaultTileSize = defaultTileSize
        self.currentTileSize = currentTileSize
        self.initialTileSize = initialTileSize
        self.onBeginTileSizeEdit = onBeginTileSizeEdit
        self.onUpdateTileSizeLive = onUpdateTileSizeLive
        self.onContinuousEditChanged = onContinuousEditChanged
        self.onUpdatePCOModuleConfig = onUpdatePCOModuleConfig
        self.onUpdateShureModuleConfig = onUpdateShureModuleConfig
        self.onCommitModuleChange = onCommitModuleChange
        self.onSuppressUndoRegistration = onSuppressUndoRegistration
        self.initialShowsTitle = initialShowsTitle
        self.onSaveShowsTitle = onSaveShowsTitle
        self.initialShureShowDeviceName = initialShureShowDeviceName
        self.initialShureShowChannelName = initialShureShowChannelName
        self.initialShureShowIPPort = initialShureShowIPPort
        self.initialShureShowFrequency = initialShureShowFrequency
        self.initialShureShowBattery = initialShureShowBattery
        self.initialShureShowRFStrength = initialShureShowRFStrength
        self.onSaveShureDisplayOptions = onSaveShureDisplayOptions
        self.allPersonNames = allPersonNames

        _showsTitle = State(initialValue: initialShowsTitle)
        _backgroundOpacity = State(initialValue: initialBackgroundOpacity)
        _cornerRadius = State(initialValue: Double(initialCornerRadius))
        _backgroundColor = State(initialValue: initialBackgroundColor?.swiftUIColor ?? initialBackgroundStyle.color)
        let seedGradient = initialBackgroundGradient ?? TileGradientBackground.defaultGradient
        _useGradientBackground = State(initialValue: initialBackgroundGradient != nil)
        _gradientStartColor = State(initialValue: seedGradient.startColor.swiftUIColor)
        _gradientEndColor = State(initialValue: seedGradient.endColor.swiftUIColor)
        _gradientDirection = State(initialValue: seedGradient.direction)
        let seedBorder = initialBorder ?? TileBorder.standard
        _useBorder = State(initialValue: initialBorder != nil)
        _borderColor = State(initialValue: seedBorder.color.swiftUIColor)
        _borderWidth = State(initialValue: Double(seedBorder.width))
        _glowStrength = State(initialValue: initialGlow?.strength)
        _glowColor = State(initialValue: (initialGlow?.color ?? TileGlow.standardColor).swiftUIColor)
        _titleStyleDraft = State(initialValue: initialTitleStyle ?? .standard)
        _tileContentPadding = State(initialValue: Double(initialTileContentPaddingValue))
        _tileModuleSpacing = State(initialValue: Double(initialTileModuleSpacing))
        _isCustomSpacingSelected = State(initialValue: TileSpacingPreset.matching(
            edges: initialTileContentPaddingValue,
            gap: initialTileModuleSpacing
        ) == .custom)
        _moduleLayout = State(initialValue: initialModuleLayout)

        _textFontSize = State(initialValue: initialTextFontSize ?? 24)
        _textFontWeight = State(initialValue: initialTextFontWeight ?? .semibold)
        _textColor = State(initialValue: initialTextColor?.swiftUIColor ?? .white)
        _textCapitalization = State(initialValue: initialTextCapitalization ?? .normal)
        _textJustification = State(initialValue: initialTextJustification ?? .leading)
        _textVerticalAlignment = State(initialValue: initialTextVerticalAlignment ?? .top)
        _tileSizeWidthText = State(initialValue: initialTileSizeWidthText)
        _tileSizeHeightText = State(initialValue: initialTileSizeHeightText)



        _selectedInspectorTab = State(initialValue: TileInspectorTabChoice.initialTab(
            isMultiTileEdit: isMultiTileEdit,
            hasModules: !modules.isEmpty,
            wantsModules: pendingModuleCatalogTileID.wrappedValue == tileID || pendingModuleSelectID.wrappedValue != nil,
            lastPicked: TileInspectorTabChoice.lastPicked
        ))
        _editableModules = State(initialValue: modules)
    }
}

final class LiveTranscriptionLevelMonitor: NSObject, ObservableObject {
    @Published var level: Double = 0
    @Published var processedPeak: Double = 0
    private var channelIndex: Int = 0
    private var currentChannelIndex: Int?

#if os(macOS)
    private var captureSession: AVCaptureSession?
    private var captureHAL: DeviceInputCaptureHAL?
    private let captureQueue = DispatchQueue(label: "Relay.LiveTranscription.LevelMonitor")
    private let throttler = TranscriptionThrottler()
    private var currentDeviceUID: String?
#elseif os(iOS)
    private let capture = EngineInputCapture()
    private let throttler = TranscriptionThrottler()
    private var isRunning = false
#endif

    func start(deviceUID: String?, channelIndex: Int = 0) {
        self.channelIndex = max(0, channelIndex)
#if os(macOS)
        if (captureSession != nil || captureHAL != nil),
           currentDeviceUID == deviceUID,
           currentChannelIndex == self.channelIndex {
            return
        }
        stop()
        currentDeviceUID = deviceUID
        currentChannelIndex = self.channelIndex

        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            guard let self, granted else { return }
            self.captureQueue.async {
                self.beginCapture(deviceUID: deviceUID)
            }
        }
#elseif os(iOS)
        if isRunning, currentChannelIndex == self.channelIndex { return }
        if isRunning {
            stop()
        }
        currentChannelIndex = self.channelIndex
        guard hasUsageDescription("NSMicrophoneUsageDescription") else { return }

        let permissionHandler: (Bool) -> Void = { [weak self] granted in
            guard let self, granted else { return }
            self.capture.onBuffer = { [weak self] buffer in
                guard let self else { return }
                let peak = self.processedPeakLevel(from: buffer)
                self.throttler.publish(isFinal: false, targetHz: 60) { [weak self] in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        let current = self.level
                        let target = self.normalizedLevel(from: peak)
                        let attack = max(target, current * 0.7)
                        self.level = attack
                        self.processedPeak = peak
                    }
                }
            }
            do {
                try self.capture.start()
                self.isRunning = true
            } catch { }
        }

        if #available(iOS 17.0, *) {
            AVAudioApplication.requestRecordPermission { permissionHandler($0) }
        } else {
            AVAudioSession.sharedInstance().requestRecordPermission { permissionHandler($0) }
        }
#else
        _ = deviceUID
#endif
    }

    func stop() {
#if os(macOS)
        captureSession?.stopRunning()
        captureSession = nil
        captureHAL?.stop()
        captureHAL = nil
        currentDeviceUID = nil
        currentChannelIndex = nil
#elseif os(iOS)
        capture.stop()
        isRunning = false
        currentChannelIndex = nil
#endif
    }

#if os(iOS)
    private func hasUsageDescription(_ key: String) -> Bool {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
#endif

#if os(macOS)
    private func beginCapture(deviceUID: String?) {
        captureSession?.stopRunning()
        captureSession = nil
        captureHAL?.stop()
        captureHAL = nil

        if let device = captureDevice(for: deviceUID) {
            startCaptureSession(device)
        } else {
            startCaptureHAL(deviceUID: deviceUID)
        }
    }

    private func captureDevice(for deviceUID: String?) -> AVCaptureDevice? {
        guard deviceUID == nil || deviceUID?.isEmpty == true else {
            return nil
        }
        return AVCaptureDevice.default(for: .audio)
    }

    private func startCaptureSession(_ device: AVCaptureDevice) {
        let session = AVCaptureSession()
        session.beginConfiguration()

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) { session.addInput(input) }
        } catch {
            session.commitConfiguration()
            return
        }

        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsNonInterleaved: false
        ]
        if session.canAddOutput(output) { session.addOutput(output) }
        output.setSampleBufferDelegate(self, queue: captureQueue)

        session.commitConfiguration()
        session.startRunning()
        captureSession = session
    }

    private func startCaptureHAL(deviceUID: String?) {
        let uid = deviceUID ?? ""
        let deviceId = AudioDeviceEnumerator.deviceId(for: uid) ?? AudioDeviceEnumerator.defaultInputDeviceId()
        guard let resolvedDeviceId = deviceId else { return }

        let hal = DeviceInputCaptureHAL(deviceId: resolvedDeviceId)
        hal.channelIndex = channelIndex
        hal.onBuffer = { [weak self] buffer in
            guard let self else { return }
            let peak = self.processedPeakLevel(from: buffer)
            self.throttler.publish(isFinal: false, targetHz: 60) { [weak self] in
                DispatchQueue.main.async {
                    guard let self else { return }
                    let current = self.level
                    let target = self.normalizedLevel(from: peak)
                    let attack = max(target, current * 0.7)
                    self.level = attack
                    self.processedPeak = peak
                }
            }
        }
        captureHAL = hal
        do {
            try hal.start()
        } catch {
            captureHAL = nil
        }
    }
#endif
}

#if os(macOS)
extension LiveTranscriptionLevelMonitor: AVCaptureAudioDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard CMSampleBufferIsValid(sampleBuffer),
              let buffer = pcmBuffer(from: sampleBuffer) else { return }
        let peak = processedPeakLevel(from: buffer)
        throttler.publish(isFinal: false, targetHz: 60) { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let current = self.level
                let target = self.normalizedLevel(from: peak)
                let attack = max(target, current * 0.7)
                self.level = attack
                self.processedPeak = peak
            }
        }
    }

    private func pcmBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc)?.pointee else {
            return nil
        }

        var streamDesc = asbd
        guard let format = AVAudioFormat(streamDescription: &streamDesc) else { return nil }

        let frameCount = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount) else { return nil }
        buffer.frameLength = frameCount

        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 0, mDataByteSize: 0, mData: nil)
        )
        var bufferListSize = MemoryLayout<AudioBufferList>.size

        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSize,
            bufferListOut: &audioBufferList,
            bufferListSize: bufferListSize,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }

        let destList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let srcList = UnsafeMutableAudioBufferListPointer(&audioBufferList)
        for i in 0..<min(destList.count, srcList.count) {
            let src = srcList[i]
            let dst = destList[i]
            guard let srcData = src.mData, let dstData = dst.mData else { continue }
            memcpy(dstData, srcData, Int(min(src.mDataByteSize, dst.mDataByteSize)))
        }
        return buffer
    }

    private func rmsLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }

        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            if let channelData = buffer.floatChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i])
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            } else if buffer.format.isInterleaved {
                let bufferList = buffer.audioBufferList.pointee.mBuffers
                guard let data = bufferList.mData else { return 0 }
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let stride = channelCount
                let samples = data.bindMemory(to: Float32.self, capacity: frameCount * stride)
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(samples[i * stride + idx])
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            }
        case .pcmFormatInt16:
            if let channelData = buffer.int16ChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i]) / Double(Int16.max)
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            }
        case .pcmFormatInt32:
            if let channelData = buffer.int32ChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i]) / Double(Int32.max)
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            }
        default:
            break
        }
        return 0
    }

    private func processedPeakLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let gain = computeAutoGain(from: buffer)
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            if let channelData = buffer.floatChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            } else if buffer.format.isInterleaved {
                let bufferList = buffer.audioBufferList.pointee.mBuffers
                guard let data = bufferList.mData else { return 0 }
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let stride = channelCount
                let samples = data.bindMemory(to: Float32.self, capacity: frameCount * stride)
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(samples[i * stride + idx] * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        case .pcmFormatInt16:
            if let channelData = buffer.int16ChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) / Float(Int16.max) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        case .pcmFormatInt32:
            if let channelData = buffer.int32ChannelData {
                let channelCount = Int(buffer.format.channelCount)
                let idx = min(max(0, channelIndex), max(0, channelCount - 1))
                let channel = channelData[idx]
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) / Float(Int32.max) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        default:
            break
        }
        return 0
    }

    private func computeAutoGain(from buffer: AVAudioPCMBuffer) -> Float {
        let rms = rmsLevel(from: buffer)
        guard rms > 0 else { return 1.0 }
        let target = 0.06
        let gain = min(8.0, max(0.25, target / rms))
        return Float(gain)
    }

    private func softLimit(_ sample: Float) -> Float {
        let drive: Float = 2.0
        let x = Double(sample * drive)
        let denom = tanh(Double(drive))
        guard denom != 0 else { return sample }
        return Float(tanh(x) / denom)
    }

    private func normalizedLevel(from processedPeak: Double) -> Double {
        let expectedPeak: Double = 0.2
        return min(1.0, processedPeak / expectedPeak)
    }
}
#endif

#if os(iOS)
private extension LiveTranscriptionLevelMonitor {
    func rmsLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            if let channelData = buffer.floatChannelData {
                let channel = channelData.pointee
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i])
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            } else if buffer.format.isInterleaved {
                let bufferList = buffer.audioBufferList.pointee.mBuffers
                guard let data = bufferList.mData else { return 0 }
                let sampleCount = frameCount * Int(buffer.format.channelCount)
                let samples = data.bindMemory(to: Float32.self, capacity: sampleCount)
                var sum: Double = 0
                for i in 0..<sampleCount {
                    let sample = Double(samples[i])
                    sum += sample * sample
                }
                return sqrt(sum / Double(sampleCount))
            }
        case .pcmFormatInt16:
            if let channelData = buffer.int16ChannelData {
                let channel = channelData.pointee
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i]) / Double(Int16.max)
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            }
        case .pcmFormatInt32:
            if let channelData = buffer.int32ChannelData {
                let channel = channelData.pointee
                var sum: Double = 0
                for i in 0..<frameCount {
                    let sample = Double(channel[i]) / Double(Int32.max)
                    sum += sample * sample
                }
                return sqrt(sum / Double(frameCount))
            }
        default:
            break
        }
        return 0
    }

    func processedPeakLevel(from buffer: AVAudioPCMBuffer) -> Double {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let gain = computeAutoGain(from: buffer)
        switch buffer.format.commonFormat {
        case .pcmFormatFloat32:
            if let channelData = buffer.floatChannelData {
                let channel = channelData.pointee
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            } else if buffer.format.isInterleaved {
                let bufferList = buffer.audioBufferList.pointee.mBuffers
                guard let data = bufferList.mData else { return 0 }
                let sampleCount = frameCount * Int(buffer.format.channelCount)
                let samples = data.bindMemory(to: Float32.self, capacity: sampleCount)
                var peak: Double = 0
                for i in 0..<sampleCount {
                    let sample = abs(Double(softLimit(samples[i] * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        case .pcmFormatInt16:
            if let channelData = buffer.int16ChannelData {
                let channel = channelData.pointee
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) / Float(Int16.max) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        case .pcmFormatInt32:
            if let channelData = buffer.int32ChannelData {
                let channel = channelData.pointee
                var peak: Double = 0
                for i in 0..<frameCount {
                    let sample = abs(Double(softLimit(Float(channel[i]) / Float(Int32.max) * gain)))
                    if sample > peak { peak = sample }
                }
                return peak
            }
        default:
            break
        }
        return 0
    }

    func computeAutoGain(from buffer: AVAudioPCMBuffer) -> Float {
        let rms = rmsLevel(from: buffer)
        guard rms > 0 else { return 1.0 }
        let target = 0.06
        let gain = min(8.0, max(0.25, target / rms))
        return Float(gain)
    }

    func softLimit(_ sample: Float) -> Float {
        let drive: Float = 2.0
        let x = Double(sample * drive)
        let denom = tanh(Double(drive))
        guard denom != 0 else { return sample }
        return Float(tanh(x) / denom)
    }

    func normalizedLevel(from processedPeak: Double) -> Double {
        let expectedPeak: Double = 0.2
        guard expectedPeak > 0 else { return min(1.0, processedPeak) }
        return min(1.0, processedPeak / expectedPeak)
    }
}
#endif


// MARK: - Dashboard Tile Defaults

/// App-wide defaults for tile-level formatting.
private enum DashboardTileDefaults {
    static let backgroundOpacity: Double = 1.0
    static let cornerRadius: CGFloat = 12
    static let textFontSize: Double = 24
}

// MARK: - Liquid Glass helpers (iOS 26+)

/// Applies iOS 26+ `backgroundExtensionEffect()` when available. No-op everywhere else.
private struct LiquidGlassExtensionEffectIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        if #available(iOS 26.0, *) {
            content.backgroundExtensionEffect()
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private extension View {
    /// Convenience wrapper for applying the Liquid Glass extension effect when available.
    func liquidGlassIfAvailable() -> some View {
        self.modifier(LiquidGlassExtensionEffectIfAvailable())
    }
}

struct DbReaderInspectorInputMeter: View {
    let isEnabled: Bool
    let inputID: UUID?

    @StateObject private var levelMonitor = LiveTranscriptionLevelMonitor()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Input Level")
                .font(.caption)
                .foregroundStyle(.secondary)
            GeometryReader { geo in
                let width = max(0, geo.size.width)
                let level = CGFloat(min(1.0, max(0.0, levelMonitor.level)))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(meterColor(forPeak: levelMonitor.processedPeak))
                        .frame(width: max(4, width * level), height: 6)
                }
            }
            .frame(height: 6)
        }
        .onAppear(perform: updateMonitor)
        .onChange(of: isEnabled) { _, _ in updateMonitor() }
        .onChange(of: inputID) { _, _ in updateMonitor() }
        .onDisappear {
            levelMonitor.stop()
        }
    }

    private func updateMonitor() {
        if isEnabled {
            let config = inputID.flatMap { AudioInputsConfigStore.shared.input(for: $0) }
            levelMonitor.start(deviceUID: config?.deviceUID, channelIndex: config?.channelIndex ?? 0)
        } else {
            levelMonitor.stop()
        }
    }

    private func meterColor(forPeak peak: Double) -> Color {
        if peak >= 0.30 {
            return Color.red
        }
        if peak >= 0.18 {
            return Color.yellow
        }
        return Color.green
    }
}

// MARK: - Shure Helpers

extension DashboardTileEditView {
    private var isOS26OrNewer: Bool {
        if #available(iOS 26.0, macOS 26.0, *) {
            return true
        } else {
            return false
        }
    }

    func meterColor(forPeak peak: Double) -> Color {
        if peak >= 0.30 {
            return Color.red
        }
        if peak >= 0.18 {
            return Color.yellow
        }
        return Color.green
    }
    /// Persist any settings that need an explicit save callback.
    /// (Used by module plugin settings views.)
    func persistChanges() {
        // Guard against seeding-time calls from module settings `.onAppear`.
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }

        // Tile title visibility is persisted via this callback.
        if hasEditedShowsTitle {
            onSaveShowsTitle(showsTitle)
        }

        if hasEditedTileOutline {
            onSaveTileOutline(resolvedGlowAndBorder.border, resolvedGlowAndBorder.glow, [])
        }

        if hasEditedTitleStyle {
            onSaveTileTitleStyle(resolvedTitleStyle, [])
        }

        // Tile spacing (edge padding and module gap) is persisted via this callback.
        if hasEditedTileSpacing {
            onSaveTileSpacing(CGFloat(tileContentPadding), CGFloat(tileModuleSpacing), [])
        }

        // Tile module layout is persisted via this callback.
        if hasEditedModuleLayout {
            onSaveModuleLayout(moduleLayout)
        }

        // Tile-level text formatting persistence.
        if hasEditedTextFormatting {
            onSaveTextFormatting(
                textFontSize,
                textFontWeight,
                CodableColor(textColor),
                textCapitalization,
                textJustification,
                textVerticalAlignment,
                []
            )
        }

        // Tile appearance persistence.
        if hasEditedTileAppearance {
            let resolvedColor = CodableColor(backgroundColor)
            onSaveTileAppearance(initialBackgroundStyle, backgroundOpacity, CGFloat(cornerRadius), resolvedColor, resolvedGradient, [])
        }
    }

    /// Records an undo/redo so the next change to this tile's modules or formatting is
    /// treated as a restore and re-seeds the editor.
    private func noteUndoOrRedo(_ note: Notification) {
        // Only the dashboard's undo manager; text fields and other views have their own.
        guard let manager = note.object as? UndoManager, manager === dashboardUndoManager else { return }
        let now = Date()
        lastUndoRedoAt = now
        lastFormattingUndoRedoAt = now
    }

    /// Wraps the owner's drag callback so a restore never re-seeds a slider mid-drag.
    func handleContinuousEditChanged(_ isEditing: Bool) {
        isContinuousEditInProgress = isEditing
        onContinuousEditChanged(isEditing)
    }

    /// A slider removed mid-drag (closing the inspector, switching tiles) never reports the
    /// end of its drag; end it here so the flag can't stay stuck.
    func endContinuousEditIfNeeded() {
        guard isContinuousEditInProgress else { return }
        handleContinuousEditChanged(false)
    }

    /// The tile's formatting as passed in by the owner; a change right after an undo/redo
    /// means the Formatting controls must be re-seeded.
    fileprivate var formattingInputs: TileFormattingInputs {
        TileFormattingInputs(
            backgroundStyle: initialBackgroundStyle,
            backgroundOpacity: initialBackgroundOpacity,
            cornerRadius: initialCornerRadius,
            backgroundColor: initialBackgroundColor,
            backgroundGradient: initialBackgroundGradient,
            contentPadding: initialTileContentPaddingValue,
            moduleSpacing: initialTileModuleSpacingValue,
            moduleLayout: initialModuleLayout,
            textFontSize: initialTextFontSize,
            textFontWeight: initialTextFontWeight,
            textColor: initialTextColor,
            textCapitalization: initialTextCapitalization,
            textJustification: initialTextJustification,
            textVerticalAlignment: initialTextVerticalAlignment,
            showsTitle: initialShowsTitle,
            border: initialBorder,
            glow: initialGlow,
            titleStyle: initialTitleStyle
        )
    }

    /// Seeds the editor's @State from the tile. Pass `includingTileSize: false` for an
    /// undo/redo restore: the size fields follow `currentTileSize` on their own, and
    /// flushing or unfocusing them here could commit typed text as a new edit.
    func resetEditorStateFromInitialValues(includingTileSize: Bool = true) {
        // A size typed without Return/Tab would be overwritten by the re-seed below.
        if includingTileSize {
            flushPendingTileSizeEdit()
        }

        // Disable change handlers while we seed @State from the model.
        isSeedingInspectorState = true
        hasInitializedInspectorState = false

        // Tile appearance
        backgroundOpacity = initialBackgroundOpacity
        cornerRadius = Double(initialCornerRadius)
        backgroundColor = initialBackgroundColor?.swiftUIColor ?? initialBackgroundStyle.color
        let seedGradient = initialBackgroundGradient ?? TileGradientBackground.defaultGradient
        useGradientBackground = initialBackgroundGradient != nil
        gradientStartColor = seedGradient.startColor.swiftUIColor
        gradientEndColor = seedGradient.endColor.swiftUIColor
        gradientDirection = seedGradient.direction
        let seedBorder = initialBorder ?? TileBorder.standard
        useBorder = initialBorder != nil
        borderColor = seedBorder.color.swiftUIColor
        borderWidth = Double(seedBorder.width)
        glowStrength = initialGlow?.strength
        glowColor = (initialGlow?.color ?? TileGlow.standardColor).swiftUIColor
        titleStyleDraft = initialTitleStyle ?? .standard
        tileContentPadding = Double(initialTileContentPaddingValue)
        tileModuleSpacing = Double(initialTileModuleSpacingValue)
        isCustomSpacingSelected = TileSpacingPreset.matching(
            edges: initialTileContentPaddingValue,
            gap: initialTileModuleSpacingValue
        ) == .custom
        moduleLayout = initialModuleLayout

        // Text formatting
        textFontSize = initialTextFontSize ?? DashboardTileDefaults.textFontSize
        textFontWeight = initialTextFontWeight ?? .semibold
        textColor = initialTextColor?.swiftUIColor ?? .white
        textCapitalization = initialTextCapitalization ?? .normal
        textJustification = initialTextJustification ?? .leading
        textVerticalAlignment = initialTextVerticalAlignment ?? .top

        // Tile size
        if includingTileSize {
            tileSizeWidthText = initialTileSizeWidthText
            tileSizeHeightText = initialTileSizeHeightText
            hasStartedTileSizeEdit = false
            tileSizeFieldFocus = nil
        }

        // Title visibility
        showsTitle = initialShowsTitle

        // Reset dirty flags whenever we seed from the model.
        hasEditedTileAppearance = false
        hasEditedTileSpacing = false
        hasEditedModuleLayout = false
        hasEditedTextFormatting = false
        hasEditedShowsTitle = false
        hasEditedTileOutline = false
        hasEditedTitleStyle = false

        // Re-enable change handlers on the next runloop so SwiftUI state settles.
        DispatchQueue.main.async {
            hasInitializedInspectorState = true
            isSeedingInspectorState = false
        }
    }
}

/// The tile formatting values the inspector seeds its Formatting controls from.
fileprivate struct TileFormattingInputs: Equatable {
    var backgroundStyle: TileBackgroundStyle
    var backgroundOpacity: Double
    var cornerRadius: CGFloat
    var backgroundColor: CodableColor?
    var backgroundGradient: TileGradientBackground?
    var contentPadding: CGFloat
    var moduleSpacing: CGFloat
    var moduleLayout: TileModuleLayout
    var textFontSize: Double?
    var textFontWeight: PersonFontWeight?
    var textColor: CodableColor?
    var textCapitalization: TextCapitalizationStyle?
    var textJustification: TextJustificationStyle?
    var textVerticalAlignment: TextVerticalAlignmentStyle?
    var showsTitle: Bool
    var border: TileBorder?
    var glow: TileGlow?
    var titleStyle: TileTitleStyle?
}

struct DbReaderCalibrationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var targetDb: Double
    let currentSpl: Double
    let currentRawDbFS: Double
    let currentOffset: Double
    let liveSplProvider: (() -> Double)?
    let liveRawDbFSProvider: (() -> Double)?
    let onApply: (Double, Double?, Double?) -> Void
    let onSetOffset: (Double) -> Void

    @State private var targetText: String = ""
    @State private var offsetText: String = ""
    @State private var offsetDisplay: Double
    @State private var isCapturing: Bool = false
    @State private var captureValues: [Double] = []
    @State private var captureRawValues: [Double] = []
    @State private var captureRemaining: TimeInterval = 0
    @State private var capturedSpl: Double? = nil
    @State private var capturedRawDbFS: Double? = nil
    @State private var warningText: String = ""
    @State private var applyAfterCapture: Bool = false
    @State private var captureTask: Task<Void, Never>? = nil

    private let captureDuration: TimeInterval = 5
    private let captureTick: TimeInterval = 0.1

    init(
        targetDb: Binding<Double>,
        currentSpl: Double,
        currentRawDbFS: Double,
        currentOffset: Double,
        liveSplProvider: (() -> Double)? = nil,
        liveRawDbFSProvider: (() -> Double)? = nil,
        onApply: @escaping (Double, Double?, Double?) -> Void,
        onSetOffset: @escaping (Double) -> Void
    ) {
        _targetDb = targetDb
        self.currentSpl = currentSpl
        self.currentRawDbFS = currentRawDbFS
        self.currentOffset = currentOffset
        self.liveSplProvider = liveSplProvider
        self.liveRawDbFSProvider = liveRawDbFSProvider
        self.onApply = onApply
        self.onSetOffset = onSetOffset
        _targetText = State(initialValue: String(format: "%.1f", targetDb.wrappedValue))
        _offsetText = State(initialValue: String(format: "%.1f", currentOffset))
        _offsetDisplay = State(initialValue: currentOffset)
    }

    var body: some View {
        let measuredRawDbFS = capturedRawDbFS
            ?? liveRawDbFSProvider?()
            ?? currentRawDbFS
        let offsetRequired = targetDb - measuredRawDbFS
        let captureProgress = isCapturing
            ? max(0, min(1, 1 - (captureRemaining / max(0.01, captureDuration))))
            : 1.0
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Calibration Progress")
                    .font(.headline)
                ProgressView(value: captureProgress)
                    .progressViewStyle(.linear)
                Text("\(Int(captureProgress * 100))%")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("Measured Level is: \(String(format: "%.1f", measuredRawDbFS)) dBFS RMS")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if !warningText.isEmpty {
                Text(warningText)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            HStack {
                Text("Set this value to:")
                Spacer()
                TextField("", text: $targetText)
                .frame(width: 70)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .onChange(of: targetText) { _, newValue in
                    if let value = Double(newValue) {
                        targetDb = value
                    }
                }
                Text("dB")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Offset required is:")
                Spacer()
                Text(String(format: "%.1f dB", offsetRequired))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Mic sensitivity is:")
                Spacer()
                Text("NA")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Text("Current Offset")
                Spacer()
                Text(String(format: "%.1f dB", offsetDisplay))
                    .foregroundStyle(.secondary)
            }

            HStack {
                TextField("Offset dB", text: $offsetText)
                    .frame(width: 90)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)

                Button("Set Offset") {
                    let value = Double(offsetText) ?? offsetDisplay
                    offsetDisplay = value
                    offsetText = String(format: "%.1f", value)
                    onSetOffset(value)
                }
                .buttonStyle(.bordered)
            }

            HStack {
                Spacer()
                Button(isCapturing ? "Capturing…" : (capturedSpl == nil ? "Capture & Apply" : "Apply Calibration")) {
                    handleApplyTap()
                }
                .buttonStyle(.borderedProminent)
                .disabled(isCapturing)
            }

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                Spacer()
                Button("Done") {
                    if let value = Double(offsetText) {
                        offsetDisplay = value
                        offsetText = String(format: "%.1f", value)
                        onSetOffset(value)
                    }
                    if let capturedSpl {
                        onApply(targetDb, capturedSpl, capturedRawDbFS)
                    }
                    dismiss()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
        .onDisappear {
            captureTask?.cancel()
            captureTask = nil
        }
    }

    private func startCapture() {
        captureTask?.cancel()
        captureValues.removeAll()
        captureRawValues.removeAll()
        capturedSpl = nil
        capturedRawDbFS = nil
        warningText = ""
        let resetOffset = 0.0
        offsetDisplay = resetOffset
        offsetText = String(format: "%.1f", resetOffset)
        onSetOffset(resetOffset)
        captureRemaining = captureDuration
        isCapturing = true
        let start = Date()
        captureTask = Task {
            while !Task.isCancelled {
                let elapsed = Date().timeIntervalSince(start)
                await MainActor.run {
                    captureRemaining = max(0, captureDuration - elapsed)
                    if let live = liveSplProvider?() {
                        captureValues.append(live)
                    }
                    if let liveRaw = liveRawDbFSProvider?() {
                        captureRawValues.append(liveRaw)
                    }
                }
                if elapsed >= captureDuration {
                    break
                }
                let sleepNs = UInt64(captureTick * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNs)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                finishCapture()
            }
        }
    }

    private func finishCapture() {
        isCapturing = false
        guard !captureValues.isEmpty else {
            capturedSpl = nil
            capturedRawDbFS = nil
            return
        }
        let minValue = captureValues.min() ?? 0
        let maxValue = captureValues.max() ?? 0
        let variance = maxValue - minValue
        guard variance <= 2.0 else {
            warningText = "Signal varied by \(String(format: "%.1f", variance)) dB. Keep it within ±1 dB."
            capturedSpl = nil
            capturedRawDbFS = nil
            applyAfterCapture = false
            return
        }
        capturedSpl = DecibelMath.powerMean(captureValues)
        if !captureRawValues.isEmpty {
            // Energy average: a plain mean of dB values reads low when the level fluctuates.
            capturedRawDbFS = DecibelMath.powerMean(captureRawValues)
        }
        if applyAfterCapture {
            applyAfterCapture = false
            applyCalibration(usingCaptured: capturedSpl)
        }
    }

    private func handleApplyTap() {
        warningText = ""
        if capturedSpl == nil {
            applyAfterCapture = true
            startCapture()
            return
        }
        applyCalibration(usingCaptured: capturedSpl)
    }

    private func applyCalibration(usingCaptured captured: Double?) {
        let currentSpl = captured ?? liveSplProvider?() ?? currentSpl
        let currentRawDbFS = capturedRawDbFS ?? liveRawDbFSProvider?() ?? currentRawDbFS
        let resetOffset = 0.0
        offsetDisplay = resetOffset
        offsetText = String(format: "%.1f", resetOffset)
        onSetOffset(resetOffset)

        let preCalibrated = currentRawDbFS.isFinite && currentRawDbFS != 0 ? currentRawDbFS : currentSpl
        let newOffset = targetDb - preCalibrated
        offsetDisplay = newOffset
        offsetText = String(format: "%.1f", newOffset)
        onApply(targetDb, captured, capturedRawDbFS)
    }
}

struct DbReaderAdvancedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DbReaderModuleModel
    let onApply: (DbReaderModuleModel) -> Void

    init(model: DbReaderModuleModel, onApply: @escaping (DbReaderModuleModel) -> Void) {
        _draft = State(initialValue: model)
        self.onApply = onApply
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Advanced Settings")
                .font(.headline)

            HStack {
                Text("Publish Rate")
                Spacer()
                DeferredNumberField("", value: $draft.publishHz, formatter: publishRateFormatter)
                    .frame(width: 60)
                    .multilineTextAlignment(.trailing)
                Text("Hz")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("History Buffer")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Stored for exporting and peak hold.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                HStack {
                    Slider(value: $draft.historyMaxSeconds, in: 60...1800, step: 10)
                    DeferredNumberField("", value: $draft.historyMaxSeconds, formatter: historySecondsFormatter)
                        .frame(width: 60)
                        .multilineTextAlignment(.trailing)
                }
            }

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                Spacer()
                Button("Done") {
                    var updated = draft
                    updated.publishHz = max(1, min(20, updated.publishHz))
                    updated.historyWindowSeconds = max(5, min(30, updated.historyWindowSeconds))
                    updated.historyMaxSeconds = max(60, min(1800, updated.historyMaxSeconds))
                    onApply(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 320)
    }

    private var publishRateFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 60
        formatter.maximumFractionDigits = 0
        return formatter
    }

    var historySecondsFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 3600
        formatter.maximumFractionDigits = 0
        return formatter
    }
}

// MARK: - Body

extension DashboardTileEditView {
    var editorContent: some View {
        VStack(alignment: .leading, spacing: {
            #if os(iOS)
            return groupSpacing
            #else
            return 16
            #endif
        }()) {
            HStack {
                if isMultiTileEdit {
                    Text(TileEditorCopy.headerTitle(
                        tileName: tileName,
                        selectedTileCount: selectedTileCount
                    ))
                        .font(.title2.bold())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    tileNameField
                }
                Spacer(minLength: 8)
                Button("Close") {
                    onDismiss()
                }
                #if os(iOS)
                .buttonStyle(.bordered)
                #else
                .buttonStyle(.borderless)
                #endif
            }

            if isMultiTileEdit {
                // When editing multiple tiles at once, only show formatting controls
                // (tile appearance + text formatting) and apply changes to all
                // selected tiles via the callbacks passed in from the root view.
                // Scrollable content for multi-tile edit
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        tileNameSection
                        tileAppearanceSection
                        tileSizeSection
                        moduleAppearanceSection
                        textFormattingSection
                        resetStyleSection
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
                .background(Color.clear)
                #if os(iOS)
                .scrollDismissesKeyboard(.immediately)
                #endif
            } else {
                // Tab selector for the inspector content
                // A tab picked here is remembered for the next tile (`TileInspectorTabChoice`).
                Picker("Inspector section", selection: Binding(
                    get: { selectedInspectorTab },
                    set: { tab in
                        selectedInspectorTab = tab
                        TileInspectorTabChoice.lastPicked = tab
                    }
                )) {
                    ForEach(TileInspectorTab.allCases) { tab in
                        Text(tab.label).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(.ultraThinMaterial)
                        .liquidGlassIfAvailable()
                }
                .tutorialAnchor("inspector.sections")

                // Content for the selected tab
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 12) {
                        switch selectedInspectorTab {
                        case .formatting:
                            tileNameSection
                            tileAppearanceSection
                            tileSizeSection
                            moduleAppearanceSection
                            textFormattingSection
                            resetStyleSection
                        case .modules:
                            modulesReorderSection
                            selectedModuleDetailSection
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(.top, 8)
                    .padding(.bottom, 8)
                }
                .scrollIndicators(.hidden)
                .background(Color.clear)
                #if os(iOS)
                .scrollDismissesKeyboard(.immediately)
                #endif
            }

            // Scrollable content below; footer is pinned on iOS.
        }
        .onPreferenceChange(FormattingLabelWidthKey.self) { width in
            // Only grow: the Modules tab has no row labels and reports 0.
            if width > formattingLabelWidth { formattingLabelWidth = width }
        }
    }

    var observedEditorContent: some View {
        editorContent
        .onAppear {
            // Seed the inspector state from the tile's current values.
            resetEditorStateFromInitialValues()
            syncModuleSelection(with: modules)
            consumePendingFirstModuleSelectionIfNeeded()
            consumePendingModuleSelectionIfNeeded()
            rebuildShureChannelDescriptors()
            if pendingModuleCatalogTileID == tileID {
                selectedInspectorTab = .modules
                showsModuleCatalogModal = true
                pendingModuleCatalogTileID = nil
            }
        }
        .onReceive(ExternalDevicesStore.shared.$devices) { _ in
            rebuildShureChannelDescriptors()
        }
        .onChange(of: tileID, initial: false) { _, _ in
            if pendingModuleCatalogTileID == tileID {
                selectedInspectorTab = .modules
                showsModuleCatalogModal = true
                pendingModuleCatalogTileID = nil
            }
        }
        .onDisappear {
            #if os(macOS)
            NSColorPanel.shared.close()
            #endif
            endContinuousEditIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { note in
            noteUndoOrRedo(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { note in
            noteUndoOrRedo(note)
        }
        .onReceive(NotificationCenter.default.publisher(for: .tileStylePasted)) { note in
            // Paste or Reset Style changes this tile's formatting from outside the inspector: treat
            // it like an undo, so the controls re-seed instead of saving their old values
            // back over the pasted look on the next change.
            guard let ids = note.object as? Set<UUID>, ids.contains(tileID) else { return }
            lastFormattingUndoRedoAt = Date()
        }
        // Here rather than on the Formatting tab's sections: the Modules tab's size warning
        // also changes the layout ("Stack Vertically"), and a handler on a section that
        // isn't on screen never runs, so the tile stayed horizontal.
        .onChange(of: moduleLayout, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedModuleLayout = true
            onSaveModuleLayout(moduleLayout)
        }
        .onChange(of: formattingInputs, initial: false) { _, _ in
            // The tile's formatting changed. Right after an undo/redo that is a restore:
            // re-seed the Formatting controls from the restored tile. Seeding disables the
            // change handlers, so it doesn't write back or register an undo step.
            guard let undoneAt = lastFormattingUndoRedoAt,
                  Date().timeIntervalSince(undoneAt) < 1,
                  !isContinuousEditInProgress else { return }
            lastFormattingUndoRedoAt = nil
            resetEditorStateFromInitialValues(includingTileSize: false)
        }
        .onChange(of: modules, initial: false) { _, newValue in
            // Edits made here update `editableModules` before they reach the tile, so a
            // difference right after an undo/redo means the modules were restored.
            let restoredByUndo = InspectorModuleRestore.isRestore(
                local: editableModules,
                incoming: newValue,
                lastUndoRedoAt: lastUndoRedoAt,
                isDragging: isContinuousEditInProgress
            )
            editableModules = newValue
            syncModuleSelection(with: newValue)
            if restoredByUndo {
                lastUndoRedoAt = nil
                // The rebuilt settings view may write defaults as it appears (e.g. a first
                // Shure channel); those must not register a step and clear redo.
                onSuppressUndoRegistration(0.5)
                moduleSettingsRevision &+= 1
            }
        }
        .onChange(of: initialTileSizeWidthText, initial: false) { _, newValue in
            guard tileSizeFieldFocus == nil, !hasStartedTileSizeEdit else { return }
            if !newValue.isEmpty {
                tileSizeWidthText = newValue
            }
        }
        .onChange(of: initialTileSizeHeightText, initial: false) { _, newValue in
            guard tileSizeFieldFocus == nil, !hasStartedTileSizeEdit else { return }
            if !newValue.isEmpty {
                tileSizeHeightText = newValue
            }
        }
        .onChange(of: currentTileSize, initial: false) { _, newValue in
            guard tileSizeFieldFocus == nil else { return }
            // A size that still differs between the selected tiles stays empty ("Mixed").
            tileSizeWidthText = mixedFormatting.isWidthMixed ? "" : String(Int(newValue.width.rounded()))
            tileSizeHeightText = mixedFormatting.isHeightMixed ? "" : String(Int(newValue.height.rounded()))
            hasStartedTileSizeEdit = false
        }
        .onChange(of: tileID, initial: false) { _, _ in
            endContinuousEditIfNeeded()
            // Switching tiles should re-seed inspector state; reset handles gating.
            resetEditorStateFromInitialValues()
            syncModuleSelection(with: modules)
            consumePendingFirstModuleSelectionIfNeeded()
            consumePendingModuleSelectionIfNeeded()
        }
        // The inspector may already be showing this tile, so neither of the above runs.
        .onChange(of: pendingModuleSelectID, initial: false) { _, _ in
            consumePendingModuleSelectionIfNeeded()
        }
    }

    #if os(iOS)
    private func applyIOSInspectorChrome<Content: View>(to content: Content) -> some View {
        content
            .padding(.horizontal, contentHPadding)
            .padding(.vertical, contentVPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .controlSize(isIPadRegularWidth ? .regular : .small)
            .background {
                inspectorPanelBackground
            }
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .strokeBorder(inspectorPanelStrokeColor, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(6)
    }
    #endif

    #if os(macOS)
    private func applyMacInspectorChrome<Content: View>(to content: Content) -> some View {
        content
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            // The owner sizes the panel; a larger minimum width here overflowed it.
            .frame(maxWidth: .infinity, minHeight: 340)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(inspectorPanelOverlayColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .strokeBorder(inspectorPanelStrokeColor, lineWidth: 1)
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .padding(6)
    }
    #endif

    @ViewBuilder
    var coreBody: some View {
        #if os(iOS)
        applyIOSInspectorChrome(to: observedEditorContent)
        #else
        applyMacInspectorChrome(to: observedEditorContent)
            .environment(\.dashboardVariableValues, GraphRuntime.variableValuesByName(tab: tab))
        #endif
    }
}

// Insert main body property into struct
extension DashboardTileEditView {
    var body: some View {
        coreBody
    }
}

// MARK: - DashboardModuleModel Text Model Helper
extension DashboardModuleModel {
    var rosterPickerModel: RosterPickerModuleModel? {
        if case .rosterPicker(let model) = kind { return model }
        return nil
    }

    var textModel: TextModuleModel? {
        if case .text(let model) = kind { return model }
        return nil
    }

    var imageModel: ImageModuleModel? {
        if case .image(let model) = kind { return model }
        return nil
    }

    var documentModel: DocumentModuleModel? {
        if case .document(let model) = kind { return model }
        return nil
    }

    var ndiModel: NDIModuleModel? {
        if case .ndi(let model) = kind { return model }
        return nil
    }

    var webpageModel: WebpageModuleModel? {
        if case .webpage(let model) = kind { return model }
        return nil
    }

    var youtubeStreamMonitorModel: YouTubeStreamMonitorModuleModel? {
        if case .youtubeStreamMonitor(let model) = kind { return model }
        return nil
    }

    var buttonModel: ButtonModuleModel? {
        if case .button(let model) = kind { return model }
        return nil
    }
}

// MARK: - Sections

extension DashboardTileEditView {
    /// True when the active tab's automation graph has at least one outgoing link
    /// from this Button's auto-mirrored trigger node.
    func isButtonLinkedInAutomation(buttonModuleId: UUID) -> Bool {
        guard let links = tab.graph?.links, !links.isEmpty else { return false }
        let portId = "node:\(buttonModuleId.uuidString)"
        return links.contains { link in
            link.fromTileId == buttonModuleId || link.fromPortId == portId
        }
    }

    /// The currently active module for showing details. If an explicit
    /// selection exists and is still in the modules array, that module is
    /// used. Otherwise, the first module in sorted order is used.
    private var activeSelectedModule: DashboardModuleModel? {
        if let id = selectedModuleID,
           let found = sortedModules.first(where: { $0.id == id }) {
            return found
        }
        return sortedModules.first
    }

    /// Detail section for the currently selected module in the Modules tab.
    @ViewBuilder
    var selectedModuleDetailSection: some View {
        if let module = activeSelectedModule {
            let detailModule = editableModules.first(where: { $0.id == module.id }) ?? module
            VStack(alignment: .leading, spacing: 12) {
                moduleSettingsView(for: detailModule)
                    .toggleStyle(.switch)
                modulePaddingSection(for: detailModule)
            }
            .id(moduleDetailIdentity(for: detailModule))
        } else {
            // No modules at all; nothing to show.
            EmptyView()
        }
    }

    private func moduleSettingsView(for module: DashboardModuleModel) -> AnyView {
        switch module.kind {
        case .person: AnyView(moduleSettings_person(module: module))
        case .pcoRundown: AnyView(moduleSettings_pcoRundown(module: module))
        case .pcoTeamAssignments: AnyView(moduleSettings_pcoTeamAssignments(module: module))
        case .rosterTeamAssignments: AnyView(moduleSettings_rosterTeamAssignments(module: module))
        case .time: AnyView(moduleSettings_time(module: module))
        case .timecode: AnyView(moduleSettings_timecode(module: module))
        case .dawTransport: AnyView(moduleSettings_dawTransport(module: module))
        case .shureWireless: AnyView(moduleSettings_shureWireless(module: module))
        case .shureOverview: AnyView(moduleSettings_shureOverview(module: module))
        case .sennheiserWireless: AnyView(moduleSettings_sennheiserWireless(module: module))
        case .proPresenter: AnyView(moduleSettings_proPresenter(module: module))
        case .rosterPicker: AnyView(moduleSettings_rosterPicker(module: module))
        case .text: AnyView(moduleSettings_text(module: module))
        case .image: AnyView(moduleSettings_image(module: module))
        case .document: AnyView(moduleSettings_document(module: module))
        case .ndi: AnyView(moduleSettings_ndi(module: module))
        case .webpage: AnyView(moduleSettings_webpage(module: module))
        case .youtubeStreamMonitor: AnyView(moduleSettings_youtubeStreamMonitor(module: module))
        case .button: AnyView(moduleSettings_button(module: module))
        case .separator: AnyView(moduleSettings_separator(module: module))
        case .resolume: AnyView(moduleSettings_resolume(module: module))
        case .dbReader: AnyView(moduleSettings_dbReader(module: module))
        case .liveTranscription: AnyView(moduleSettings_liveTranscription(module: module))
        case .rta: AnyView(moduleSettings_rta(module: module))
        case .spectrograph: AnyView(moduleSettings_spectrograph(module: module))
        case .consoleMeters: AnyView(moduleSettings_consoleMeters(module: module))
        case .klangCue: AnyView(moduleSettings_klangCue(module: module))
        case .unsupported:
            AnyView(UnavailableModuleView(
                title: moduleLabel(for: module),
                message: module.kind.unavailableInCurrentBuildMessage
            ))
        }
    }

    var modulesReorderSection: some View {
        GroupBox("Modules in Tile") {
            VStack(alignment: .leading, spacing: 8) {

                if sortedModules.isEmpty {
                    Text("No modules have been added to this tile yet.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // The list's + button adds modules once there are any; until then
                    // adding one is the main thing to do here.
                    addModuleLargeButton
                } else {
                    moduleOrderList
                    if let deletion = recentModuleDeletion,
                       dashboardUndoManager?.undoActionName == Self.removeModuleUndoName {
                        moduleDeletionUndoBar(deletion)
                    }
                }

            }
        }
        .sheet(isPresented: $showsModuleCatalogModal) {
            #if os(macOS)
            DashboardModuleCatalog.modalView(
                title: "Add Module",
                initialPerson: initialPerson,
                tileID: tileID,
                style: .sheet,
                transcriptionAlreadyPresent: tileHasLiveTranscription(),
                ndiModuleCount: NDIStreamRegistry.shared.ndiModuleCount(forTab: tab.id)
            ) { item in
                addModuleFromPalette(identifier: item.id)
            }
            .padding(12)
            .frame(minWidth: 700, minHeight: 640)
            #else
            DashboardModuleCatalog.modalView(
                title: "Add Module",
                initialPerson: initialPerson,
                tileID: tileID,
                style: .sheet,
                transcriptionAlreadyPresent: tabHasLiveTranscription(),
                ndiModuleCount: NDIStreamRegistry.shared.ndiModuleCount(forTab: tab.id)
            ) { item in
                addModuleFromPalette(identifier: item.id)
            }
            .inspectorPresentationStaysDark()
            #endif
        }
        .alert("Live Transcription Limit", isPresented: $showsTranscriptionLimitAlert) {
            Button("OK", role: .cancel) {}
        } message: {
#if os(iOS)
            Text("Only one Live Transcription module is allowed per tab on iPad.")
#else
            Text("Only one Live Transcription module is allowed per tile.")
#endif
        }
    }


    private func addModuleFromPalette(identifier: String) {
        switch identifier {
        case "person":
            let basePerson = initialPerson ?? PersonTileModel(
                name: "Person",
                role: "Role",
                initials: "P"
            )
            onAddModule(.person(basePerson))
        case "pcoRundown", "pco":
            onAddModule(.pcoRundown)
        case "pcoTeamAssignments":
            onAddModule(.pcoTeamAssignments)
        case "rosterTeamAssignments":
            onAddModule(.rosterTeamAssignments)
        case "separator":
            let model = SeparatorModuleModel()
            onAddModule(.separator(model))
        case "shure":
            onAddModule(.shureWireless)
        case "shureOverview":
            onAddModule(.shureOverview)
        case "sennheiser":
            onAddModule(.sennheiserWireless)
        case "propresenter":
            onAddModule(.proPresenter)
        case "ndi":
            onAddModule(.ndi(NDIModuleModel()))
        case "resolume":
            let model = ResolumeModuleModel.default()
            onAddModule(.resolume(model))
        case "time":
            onAddModule(.time)
        case "timecode":
            onAddModule(.timecode)
        case "dawTransport", "proToolsTransport":
            onAddModule(.dawTransport)
        case "rosterPicker":
            onAddModule(.rosterPicker(RosterPickerModuleModel()))
        case "text":
            var defaultText = AttributedString("New text module")
            defaultText.foregroundColor = .white
            defaultText.font = .system(size: 16)
            let model = TextModuleModel(
                header: nil,
                content: defaultText
            )
            onAddModule(.text(model))
        case "image":
            onAddModule(.image(ImageModuleModel()))
        case "document":
            onAddModule(.document(DocumentModuleModel()))
        case "webpage":
            onAddModule(.webpage(WebpageModuleModel()))
        case "youtubeStreamMonitor":
            onAddModule(.youtubeStreamMonitor(YouTubeStreamMonitorModuleModel()))
        case "button":
            onAddModule(.button(ButtonModuleModel()))
        case "dbReader":
            onAddModule(.dbReader(DbReaderModuleModel()))
        case "rta":
            onAddModule(.rta(RTAModuleModel()))
        case "spectrograph":
            onAddModule(.spectrograph(SpectrogramModuleModel()))
        case "consoleMeters":
            onAddModule(.consoleMeters(ConsoleMetersModuleModel()))
        case "klangCue":
            onAddModule(.klangCue(KLANGCueModuleModel()))
        case "transcription":
#if os(iOS)
            let transcriptionBlocked = tabHasLiveTranscription()
#else
            let transcriptionBlocked = tileHasLiveTranscription()
#endif
            if transcriptionBlocked {
                showsTranscriptionLimitAlert = true
            } else {
                onAddModule(.liveTranscription(LiveTranscriptionModuleModel()))
            }
        default:
            break
        }
    }

    private func tileHasLiveTranscription() -> Bool {
        guard let tile = tab.tiles.first(where: { $0.id == tileID }),
              let modules = tile.modules else {
            return false
        }
        return modules.contains(where: { if case .liveTranscription = $0.kind { return true } else { return false } })
    }

    private func tabHasLiveTranscription() -> Bool {
        tab.tiles.contains { tile in
            (tile.modules ?? []).contains { if case .liveTranscription = $0.kind { return true } else { return false } }
        }
    }

    func enabledLiveTranscriptionSourceCount(excludingTileId excludedTileId: UUID? = nil) -> Int {
        tab.tiles.reduce(into: 0) { count, tile in
            if let excludedTileId, tile.id == excludedTileId {
                return
            }
            guard let modules = tile.modules else { return }
            for module in modules {
                guard case .liveTranscription(let model) = module.kind else { continue }
                count += model.sources.filter(\.isEnabled).count
            }
        }
    }

    private var sortedModules: [DashboardModuleModel] {
        editableModules.sorted { $0.order < $1.order }
    }

    private func rebuildShureChannelDescriptors() {
        let devices = ExternalDevicesStore.shared.devices.filter { $0.kind == .shureWireless }

        var out: [ShureChannelDescriptor] = []
        for device in devices {
            let count = device.effectiveShureChannelCount
            guard count > 0 else { continue }
            for index in 1...count {
                out.append(
                    ShureChannelDescriptor(
                        deviceID: device.id,
                        deviceName: device.name,
                        channelIndex: index
                    )
                )
            }
        }

        shureChannelDescriptors = out
    }

    // MARK: - Module order list

    /// The modules as rows in a plain stack. A List would claim a press on a row to select
    /// rows on macOS, and its drag handle would never get the drop.
    @ViewBuilder
    private var moduleOrderList: some View {
        let modules = sortedModules
        if modules.count > 1 {
            Label(
                moduleLayout == .horizontal ? "Left to right, as on the tile" : "Top to bottom, as on the tile",
                systemImage: moduleLayout == .horizontal ? "arrow.right" : "arrow.down"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            if moduleLayout == .horizontal {
                moduleOrderStrip(modules)
            }
        }
        VStack(spacing: 0) {
            ForEach(Array(modules.enumerated()), id: \.element.id) { index, module in
                moduleOrderRow(module, index: index, count: modules.count)
            }
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 1)
            moduleListFooter
        }
        .onHover { isPointerOverModuleList = $0 }
#if os(macOS)
        .onAppear { installModuleListMouseMonitor() }
        .onDisappear { removeModuleListMouseMonitor() }
#endif
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.06 : 0.04))
        )
    }

    private func moduleOrderRow(_ module: DashboardModuleModel, index: Int, count: Int) -> some View {
        let isSelected = isModuleRowHighlighted(module)
        let detail = TileOverviewModules.detail(
            for: module,
            tileShureChannel: initialShureSelection,
            deviceName: { id in ExternalDevicesStore.shared.devices.first(where: { $0.id == id })?.name }
        )
        return HStack(spacing: 10) {
            DashboardSymbolImage(TileOverviewModules.systemImage(for: module.kind))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(TileOverviewModules.title(for: module.kind))
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Image(systemName: "line.3.horizontal")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .overlay {
                    RowReorderDragHandle(
                        isEnabled: count > 1,
                        onChanged: { translation in moduleDragChanged(module, translation: translation) },
                        onEnded: { moduleDragEnded(module) }
                    )
                }
                .help("Drag to change the order")
                .accessibilityHidden(true)
        }
        .padding(.leading, 10)
        .padding(.trailing, 2)
        .frame(minHeight: 48)
        .background(isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16) : Color.clear)
        .overlay(alignment: .top) {
            if index > 0 {
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 1)
                    .padding(.leading, 46)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .top) { moduleInsertionLine(at: index) }
        .overlay(alignment: .bottom) {
            if index == count - 1 { moduleInsertionLine(at: count) }
        }
        .opacity(draggingModuleID == module.id ? 0.5 : 1)
        .contentShape(Rectangle())
        .onTapGesture { selectModuleRow(module) }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .global).midY
        } action: { midY in
            moduleRowMidY[module.id] = midY
        }
        .contextMenu { moduleRowContextMenu(module, index: index, count: count) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityHint("Shows this module\u{2019}s settings")
        .accessibilityAction { selectModuleRow(module) }
        .accessibilityAction(named: "Move Up") { moveModuleUpInline(module) }
        .accessibilityAction(named: "Move Down") { moveModuleDownInline(module) }
        .accessibilityAction(named: "Delete") { deleteModules([module.id]) }
    }

#if os(macOS)
    /// After a click on a row, Delete removes the highlighted modules instead of the tile.
    private func claimDeleteKeyForModuleList() {
        let ids = $selectedModuleIDs
        InspectorDeleteRouting.shared.claim(owner: moduleDeleteRoutingID) {
            let targets = ids.wrappedValue.isEmpty ? moduleFooterTargets : ids.wrappedValue
            guard !targets.isEmpty else { return false }
            deleteModules(targets)
            return true
        }
    }

    /// Any click outside the list gives Delete back to the canvas.
    private func installModuleListMouseMonitor() {
        guard moduleListMouseMonitor == nil else { return }
        let routingID = moduleDeleteRoutingID
        let isOverList = $isPointerOverModuleList
        moduleListMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { event in
            MainActor.assumeIsolated {
                if !isOverList.wrappedValue {
                    InspectorDeleteRouting.shared.release(owner: routingID)
                }
            }
            return event
        }
    }

    private func removeModuleListMouseMonitor() {
        if let monitor = moduleListMouseMonitor {
            NSEvent.removeMonitor(monitor)
            moduleListMouseMonitor = nil
        }
        InspectorDeleteRouting.shared.release(owner: moduleDeleteRoutingID)
    }
#endif

    static let removeModuleUndoName = "Remove Module"

    /// What the footer's Delete and Duplicate act on: the highlighted rows.
    private var moduleFooterTargets: Set<UUID> {
        if !selectedModuleIDs.isEmpty { return selectedModuleIDs }
        return activeSelectedModule.map { [$0.id] } ?? []
    }

    /// + / − / Duplicate along the bottom edge of the list, as under lists in System Settings.
    private var moduleListFooter: some View {
        let targets = moduleFooterTargets
        let deleteTitle = targets.count > 1 ? "Delete \(targets.count) Modules" : "Delete Module"
        let duplicateTitle = targets.count > 1 ? "Duplicate \(targets.count) Modules" : "Duplicate Module"
        return HStack(spacing: 0) {
            moduleFooterButton("plus", title: "Add Module") {
                showsModuleCatalogModal = true
            }
            moduleFooterButton("minus", title: deleteTitle) {
                deleteModules(targets)
            }
            .disabled(targets.isEmpty)
            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 16)
                .padding(.horizontal, 4)
            moduleFooterButton("plus.square.on.square", title: duplicateTitle) {
                duplicateModules(targets)
            }
            .disabled(targets.isEmpty)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
    }

    private func moduleFooterButton(_ systemImage: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .semibold))
#if os(macOS)
                .frame(width: 32, height: 28)
#else
                .frame(width: 44, height: 44)
#endif
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(title)
        .accessibilityLabel(title)
    }

    /// Shown after a delete until it is undone, replaced or times out.
    private func moduleDeletionUndoBar(_ deletion: RecentModuleDeletion) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(deletion.title)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Undo") { undoRecentModuleDeletion() }
            Button {
                recentModuleDeletion = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
            .help("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .contain)
        .task(id: deletion.id) {
            try? await Task.sleep(for: .seconds(8))
            if recentModuleDeletion?.id == deletion.id { recentModuleDeletion = nil }
        }
    }

    /// Undoes the delete only while it is still the last thing done.
    private func undoRecentModuleDeletion() {
        defer { recentModuleDeletion = nil }
        guard let manager = dashboardUndoManager,
              manager.canUndo,
              manager.undoActionName == Self.removeModuleUndoName else { return }
        manager.undo()
    }

    /// The big Add Module button, shown while the tile has no modules.
    private var addModuleLargeButton: some View {
        Button {
            showsModuleCatalogModal = true
        } label: {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.accentColor.opacity(0.22))
                    DashboardSymbolImage("square.grid.2x2")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? Color.white : Color.accentColor)
                }
                .frame(width: 36, height: 36)

                Text("Add Module")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 0)

                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.70 : 0.16))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(inspectorSectionStrokeColor, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }

    @ViewBuilder
    private func moduleRowContextMenu(_ module: DashboardModuleModel, index: Int, count: Int) -> some View {
        // Duplicate and Delete act on the selection when the row is part of it.
        let targets = selectedModuleIDs.contains(module.id) ? selectedModuleIDs : Set([module.id])
        Button(targets.count > 1 ? "Duplicate \(targets.count) Modules" : "Duplicate") {
            if !selectedModuleIDs.contains(module.id) { setModuleSelection(targets, anchor: module.id) }
            duplicateModules(targets)
        }
        Divider()
        Button("Move Up") { moveModuleUpInline(module) }
            .disabled(index == 0)
        Button("Move Down") { moveModuleDownInline(module) }
            .disabled(index == count - 1)
        Divider()
        Button(targets.count > 1 ? "Delete \(targets.count) Modules" : "Delete", role: .destructive) {
            if !selectedModuleIDs.contains(module.id) { setModuleSelection(targets, anchor: module.id) }
            deleteModules(targets)
        }
    }

    /// A sketch of a horizontal tile: one box per module, left to right, with the drop
    /// point while a row is dragged.
    private func moduleOrderStrip(_ modules: [DashboardModuleModel]) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(modules.enumerated()), id: \.element.id) { index, module in
                if showsModuleInsertion(at: index) { moduleStripGap }
                Text(TileOverviewModules.title(for: module.kind))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.primary.opacity(0.08))
                    )
                    .opacity(draggingModuleID == module.id ? 0.45 : 1)
            }
            if showsModuleInsertion(at: modules.count) { moduleStripGap }
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.black.opacity(colorScheme == .dark ? 0.3 : 0.06))
        )
        .accessibilityHidden(true)
    }

    private var moduleStripGap: some View {
        Capsule()
            .fill(Color.accentColor)
            .frame(width: 3, height: 26)
    }

    @ViewBuilder
    private func moduleInsertionLine(at destination: Int) -> some View {
        if showsModuleInsertion(at: destination) {
            Capsule()
                .fill(Color.accentColor)
                .frame(height: 3)
                .padding(.horizontal, 6)
                .offset(y: destination < sortedModules.count ? -1.5 : 1.5)
                .allowsHitTesting(false)
        }
    }

    /// Whether the drop point of the row being dragged is before `destination`.
    private func showsModuleInsertion(at destination: Int) -> Bool {
        guard let draggingModuleID, let moduleDragDestination, moduleDragDestination == destination,
              let from = sortedModules.firstIndex(where: { $0.id == draggingModuleID }) else { return false }
        return !RowReorder.isNoOp(from: from, destination: destination)
    }

    private func moduleDragChanged(_ module: DashboardModuleModel, translation: CGFloat) {
        guard let startMidY = moduleRowMidY[module.id] else { return }
        draggingModuleID = module.id
        moduleDragDestination = RowReorder.dropDestination(
            pointerY: startMidY + translation,
            rowMidYs: sortedModules.map { moduleRowMidY[$0.id] }
        )
    }

    private func moduleDragEnded(_ module: DashboardModuleModel) {
        defer {
            draggingModuleID = nil
            moduleDragDestination = nil
            lastModuleDragEnd = Date()
        }
        guard let destination = moduleDragDestination,
              let from = sortedModules.firstIndex(where: { $0.id == module.id }),
              !RowReorder.isNoOp(from: from, destination: destination) else { return }
        onMoveModule(module.id, RowReorder.finalIndex(from: from, destination: destination))
    }

    private func isModuleRowHighlighted(_ module: DashboardModuleModel) -> Bool {
        if selectedModuleIDs.count > 1 { return selectedModuleIDs.contains(module.id) }
        return activeSelectedModule?.id == module.id
    }

    /// A click selects the row and shows its settings. On macOS ⌘-click adds or removes a
    /// row and ⇧-click selects a range, for Duplicate and Delete.
    private func selectModuleRow(_ module: DashboardModuleModel) {
        if draggingModuleID != nil || Date().timeIntervalSince(lastModuleDragEnd) < 0.4 { return }
#if os(macOS)
        claimDeleteKeyForModuleList()
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift),
           let anchor = moduleSelectionAnchorID ?? selectedModuleID,
           let from = sortedModules.firstIndex(where: { $0.id == anchor }),
           let to = sortedModules.firstIndex(where: { $0.id == module.id }) {
            let range = sortedModules[min(from, to)...max(from, to)].map(\.id)
            setModuleSelection(Set(range), anchor: anchor)
            return
        }
        if flags.contains(.command) {
            var ids = selectedModuleIDs
            if ids.contains(module.id) { ids.remove(module.id) } else { ids.insert(module.id) }
            setModuleSelection(ids, anchor: module.id)
            return
        }
#endif
        setModuleSelection([module.id], anchor: module.id)
    }

    private func setModuleSelection(_ ids: Set<UUID>, anchor: UUID?) {
        selectedModuleIDs = ids
        moduleSelectionAnchorID = anchor
        if ids.count == 1 {
            selectedModuleID = ids.first
        } else if ids.isEmpty {
            selectedModuleID = nil
        }
    }

    private func moveModuleUpInline(_ module: DashboardModuleModel) {
        guard let currentIndex = sortedModules.firstIndex(where: { $0.id == module.id }) else { return }
        let newIndex = max(0, currentIndex - 1)
        guard newIndex != currentIndex else { return }
        onMoveModule(module.id, newIndex)
    }

    private func moveModuleDownInline(_ module: DashboardModuleModel) {
        let modulesArray = sortedModules
        guard let currentIndex = modulesArray.firstIndex(where: { $0.id == module.id }) else { return }
        let newIndex = min(modulesArray.count - 1, currentIndex + 1)
        guard newIndex != currentIndex else { return }
        onMoveModule(module.id, newIndex)
    }

    private func moduleDetailIdentity(for module: DashboardModuleModel) -> String {
        let moduleIDs = sortedModules.map(\.id.uuidString).joined(separator: ",")
        return "\(module.id.uuidString)|\(moduleKindIdentifier(for: module))|\(moduleIDs)|\(moduleSettingsRevision)"
    }

    private func moduleKindIdentifier(for module: DashboardModuleModel) -> String {
        switch module.kind {
        case .person: return "person"
        case .pcoRundown: return "pcoRundown"
        case .pcoTeamAssignments: return "pcoTeamAssignments"
        case .rosterTeamAssignments: return "rosterTeamAssignments"
        case .shureWireless: return "shureWireless"
        case .shureOverview: return "shureOverview"
        case .sennheiserWireless: return "sennheiserWireless"
        case .proPresenter: return "proPresenter"
        case .resolume: return "resolume"
        case .time: return "time"
        case .timecode: return "timecode"
        case .dawTransport: return "dawTransport"
        case .rosterPicker: return "rosterPicker"
        case .text: return "text"
        case .image: return "image"
        case .document: return "document"
        case .ndi: return "ndi"
        case .webpage: return "webpage"
        case .youtubeStreamMonitor: return "youtubeStreamMonitor"
        case .separator: return "separator"
        case .liveTranscription: return "liveTranscription"
        case .dbReader: return "dbReader"
        case .button: return "button"
        case .rta: return "rta"
        case .spectrograph: return "spectrograph"
        case .consoleMeters: return "consoleMeters"
        case .klangCue: return "klangCue"
        case .unsupported: return "unsupported"
        }
    }

    private func syncModuleSelection(with modules: [DashboardModuleModel]) {
        let ids = Set(modules.map(\.id))

        if let selectedModuleID, ids.contains(selectedModuleID) {
            selectedModuleIDs = [selectedModuleID]
            return
        }

        let survivingSelections = selectedModuleIDs.intersection(ids)
        if let survivingSelection = survivingSelections.first {
            selectedModuleID = survivingSelection
            selectedModuleIDs = [survivingSelection]
            return
        }

        // Both platforms open on the first module (in display order), so its
        // settings show straight away instead of a "Select a Module" placeholder.
        let first = modules.sorted { $0.order < $1.order }.first
        selectedModuleID = first?.id
        selectedModuleIDs = first.map { [$0.id] } ?? []
    }

    /// Explicitly selects the first module when this tile was opened via double-click,
    /// replacing any surviving selection from a previous visit.
    /// Selects the module the overview panel asked for, if this tile holds it.
    private func consumePendingModuleSelectionIfNeeded() {
        guard let moduleID = pendingModuleSelectID,
              sortedModules.contains(where: { $0.id == moduleID }) else { return }
        pendingModuleSelectID = nil
        selectedModuleID = moduleID
        selectedModuleIDs = [moduleID]
        // Chosen to be edited: show it, whichever tab was open.
        selectedInspectorTab = .modules
    }

    private func consumePendingFirstModuleSelectionIfNeeded() {
        guard pendingFirstModuleSelectTileID == tileID else { return }
        pendingFirstModuleSelectTileID = nil
        guard let first = sortedModules.first else { return }
        selectedModuleID = first.id
        selectedModuleIDs = [first.id]
    }


    private func moduleLabel(for module: DashboardModuleModel) -> String {
        switch module.kind {
        case .person(let person):
            if person.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "Person"
            } else {
                return "Person: \(person.name)"
            }
        case .pcoRundown:
            return "PCO Rundown"
        case .pcoTeamAssignments:
            return "PCO Team Assignments"
        case .rosterTeamAssignments:
            return "Roster Team Assignments"
        case .time:
            return "Time"
        case .timecode:
            return "Timecode"
        case .dawTransport:
            return "DAW Transport"
        case .rosterPicker:
            return "Picker"
        case .shureWireless:
            return "Shure Wireless"
        case .shureOverview:
            return "Shure Overview"
        case .sennheiserWireless:
            return "Sennheiser Wireless"
        case .proPresenter:
            return "ProPresenter"
        case .text:
            return "Text"
        case .image(let model):
            let trimmed = (model.displayName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Image"
            }
            return "Image: \(trimmed)"
        case .document:
            return "Document"
        case .ndi(let model):
            let trimmed = model.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "NDI Feed"
            }
            return "NDI: \(trimmed)"
        case .webpage:
            return "Webpage"
        case .youtubeStreamMonitor:
            return "YouTube Stream Monitor"
        case .separator:
            return "Separator"
        case .resolume:
            return "Resolume"
        case .dbReader:
            return "SPL Meter"
        case .button(let model):
            let trimmed = (model.buttons.first?.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Button"
            }
            return "Button: \(trimmed)"
        case .liveTranscription(let model):
            let trimmed = model.label.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Live Transcription"
            }
            return "Live Transcription: \(trimmed)"
        case .rta:
            return "RTA"
        case .spectrograph:
            return "Spectrograph"
        case .consoleMeters:
            return "Console Meters"
        case .klangCue:
            return "KLANG Cue"
        case .unsupported:
            return "Unsupported module"
        }
    }
    /// The tile's name on the tile: whether it shows, and how its header row looks.
    var tileNameSection: some View {
        let fontSize = Binding<Double>(
            get: { Double(titleStyleDraft.fontSize) },
            set: { titleStyleDraft.fontSize = CGFloat($0.rounded()) }
        )
        let sizeRange = Double(TileTitleStyle.fontSizeRange.lowerBound)...Double(TileTitleStyle.fontSizeRange.upperBound)
        let textColor = Binding<Color>(
            get: { titleStyleDraft.color.swiftUIColor },
            set: { titleStyleDraft.color = CodableColor($0) }
        )
        let barColor = Binding<Color>(
            get: { titleStyleDraft.barColor.swiftUIColor },
            set: { titleStyleDraft.barColor = CodableColor($0) }
        )
        let field = \DashboardTileModel.titleStyle
        return GroupBox(label: sectionHeader(
            title: "Tile Name",
            helpText: "Show the tile's name in a row across the top of the tile, above its modules, and choose how it looks.",
            isShowingHelp: $showsTileNameHelp
        )) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    formattingRowLabel("Show on Tile")
                    Toggle("Show tile name", isOn: $showsTitle)
                        .labelsHidden()
                    mixedNote(\DashboardTileModel.showsTitle)
                }
#if os(macOS)
                .help("Show the tile's name in a row across the top of the tile.")
#endif

                if showsTitle {
                    HStack {
                        formattingRowLabel("Style")
                        Picker("Name style", selection: mixedAware($titleStyleDraft.style, field, save: pushTileTitleStyleLive)) {
                            ForEach(TileTitleStyle.Kind.allCases) { kind in
                                Text(kind.label).tag(kind)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        mixedNote(field)
                    }
#if os(macOS)
                    .help("Text shows the name on the tile's background. Bar puts it on a colored strip.")
#endif

                    HStack {
                        formattingRowLabel("Size")
                        Slider(value: fontSize, in: sizeRange, onEditingChanged: handleContinuousEditChanged)
                            .accessibilityLabel("Name size")
                        HStack(spacing: 2) {
                            DeferredNumberField(
                                value: mixedAware(fontSize, field, save: pushTileTitleStyleLive),
                                formatter: pointsFormatter(maximum: sizeRange.upperBound)
                            )
                            .frame(width: 40)
                            .multilineTextAlignment(.trailing)
                            Text("pt")
                        }
                        #if os(iOS)
                        .font(tertiaryLabelFont)
                        #else
                        .font(.caption2)
                        #endif
                        .foregroundStyle(.secondary)
                    }
#if os(macOS)
                    .help("How big the tile's name is.")
#endif

                    HStack {
                        formattingRowLabel("Weight")
                        Picker("Name weight", selection: mixedAware($titleStyleDraft.fontWeight, field, save: pushTileTitleStyleLive)) {
                            ForEach(PersonFontWeight.allCases) { weight in
                                Text(weight.label).tag(weight)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }

                    HStack {
                        formattingRowLabel("Color")
                        ColorPicker("Name color", selection: textColor, supportsOpacity: true)
                            .labelsHidden()
                    }

                    HStack {
                        formattingRowLabel("Alignment")
                        Picker("Name alignment", selection: mixedAware($titleStyleDraft.alignment, field, save: pushTileTitleStyleLive)) {
                            ForEach(TextJustificationStyle.allCases) { style in
                                DashboardSymbolImage(style.systemImageName)
                                    .accessibilityLabel(style.accessibilityLabel)
                                    .tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }

                    HStack {
                        formattingRowLabel("Capitalization")
                        Picker("Name capitalization", selection: mixedAware($titleStyleDraft.capitalization, field, save: pushTileTitleStyleLive)) {
                            ForEach(TextCapitalizationStyle.allCases) { style in
                                Text(style.label).tag(style)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .fixedSize()
                    }

                    switch titleStyleDraft.style {
                    case .text:
                        HStack {
                            formattingRowLabel("Divider")
                            Toggle("Line under the name", isOn: mixedAware($titleStyleDraft.showsDivider, field, save: pushTileTitleStyleLive))
                                .labelsHidden()
                        }
#if os(macOS)
                        .help("Draw a thin line between the name and the modules.")
#endif
                    case .bar:
                        HStack {
                            formattingRowLabel("Bar Color")
                            ColorPicker("Bar color", selection: barColor, supportsOpacity: true)
                                .labelsHidden()
                        }
#if os(macOS)
                        .help("Color of the strip behind the name.")
#endif
                    }
                }
            }
            .toggleStyle(SwitchToggleStyle())
        }
        .onChange(of: showsTitle, initial: false) { _, _ in
            // Like the other controls: a re-seed (undo, Paste or Reset Style,
            // another tile) isn't an edit, and saving it would clear Redo.
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedShowsTitle = true
            onSaveShowsTitle(showsTitle)
        }
        .onChange(of: titleStyleDraft, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            pushTileTitleStyleLive(changed: [\DashboardTileModel.titleStyle])
        }
    }

    var tileAppearanceSection: some View {
        GroupBox(label: sectionHeader(
            title: "Tile Appearance",
            helpText: "Adjust the tile background, opacity, corner radius, border, and glow.",
            isShowingHelp: $showsTileAppearanceHelp
        )) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        formattingRowLabel("Background Color")
                        // No opacity here: the Opacity row below sets how see-through the tile is.
                        ColorPicker("Background color", selection: $backgroundColor, supportsOpacity: false)
                            .labelsHidden()
                            .disabled(useGradientBackground)
                        mixedNote(\DashboardTileModel.backgroundCustomColor)
                    }
                    if useGradientBackground {
                        Text(Self.backgroundColorDisabledReason)
                            #if os(iOS)
                            .font(tertiaryLabelFont)
                            #else
                            .font(.caption2)
                            #endif
                            .foregroundStyle(.secondary)
                    }
                }
#if os(macOS)
                .help(useGradientBackground
                      ? Self.backgroundColorDisabledReason
                      : "Set the tile background color. Opacity, below, makes it see-through.")
#endif

                HStack {
                    formattingRowLabel("Gradient")
                    Toggle("Gradient background", isOn: $useGradientBackground)
                        .labelsHidden()
                    mixedNote(\DashboardTileModel.backgroundGradient)
                }
#if os(macOS)
                    .help("Replace the flat background with a gradient.")
#endif

                if useGradientBackground {
                    HStack {
                        formattingRowLabel("Direction")
                        Picker("Gradient direction", selection: $gradientDirection) {
                            ForEach(TileGradientDirection.allCases) { direction in
                                Image(systemName: direction.systemImage)
                                    .accessibilityLabel(direction.label)
                                    .tag(direction)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
#if os(macOS)
                        .help("Which way the gradient runs.")
#endif

                        Button {
                            swap(&gradientStartColor, &gradientEndColor)
                        } label: {
                            Image(systemName: "arrow.left.arrow.right")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Swap gradient colors")
#if os(macOS)
                        .help("Swap the two colors, to run the gradient the other way.")
#endif
                    }

                    // Named for where each color sits in the chosen direction.
                    let ends = gradientDirection.startEndNames
                    HStack {
                        formattingRowLabel("Gradient \(ends.start)")
                        ColorPicker("Gradient \(ends.start.lowercased()) color", selection: $gradientStartColor, supportsOpacity: true)
                            .labelsHidden()
                    }
#if os(macOS)
                    .help("Color used at the \(ends.start.lowercased()) of the tile.")
#endif

                    HStack {
                        formattingRowLabel("Gradient \(ends.end)")
                        ColorPicker("Gradient \(ends.end.lowercased()) color", selection: $gradientEndColor, supportsOpacity: true)
                            .labelsHidden()
                    }
#if os(macOS)
                    .help("Color used at the \(ends.end.lowercased()) of the tile.")
#endif
                }

                HStack {
                    formattingRowLabel("Opacity")

                    Slider(value: $backgroundOpacity, in: 0.2...1.0, onEditingChanged: handleContinuousEditChanged)

                    // Editable percentage field (0–100%)
                    let opacityPercentBinding = Binding<Double>(
                        get: { backgroundOpacity * 100.0 },
                        set: { newValue in
                            // The field only accepts 20–100; clamp anyway for the slider's range.
                            backgroundOpacity = max(0.2, min(1.0, newValue / 100.0))
                        }
                    )

                    HStack(spacing: 2) {
                        // 20–100, the slider's range: a number outside it reverts with a
                        // "from 20 to 100" hint instead of quietly becoming 20.
                        DeferredNumberField(
                            value: mixedAware(opacityPercentBinding, \DashboardTileModel.backgroundOpacity, save: pushTileAppearanceLive),
                            formatter: opacityPercentFormatter
                        )
                        .mixed(mixedFormatting.contains(\DashboardTileModel.backgroundOpacity))
                        .frame(width: 40)
                        .multilineTextAlignment(.trailing)
                        Text("%")
                    }
                    #if os(iOS)
                    .font(tertiaryLabelFont)
                    #else
                    .font(.caption2)
                    #endif
                    .foregroundStyle(.secondary)

                    Button {
                        backgroundOpacity = DashboardTileDefaults.backgroundOpacity
                        pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundOpacity])
                    } label: {
                        InspectorResetButtonLabel(font: .caption2)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reset opacity")
#if os(macOS)
                    .help("Reset opacity to default")
#endif
                }
#if os(macOS)
                .help("Adjust the tile background opacity.")
#endif

                HStack {
                    formattingRowLabel("Corner Radius")
                    Slider(value: $cornerRadius, in: 0...40, onEditingChanged: handleContinuousEditChanged)
                    HStack(spacing: 2) {
                        DeferredNumberField(
                            value: mixedAware($cornerRadius, \DashboardTileModel.cornerRadius, save: pushTileAppearanceLive),
                            formatter: dimensionNumberFormatter
                        )
                        .mixed(mixedFormatting.contains(\DashboardTileModel.cornerRadius))
                        .frame(width: 40)
                        .multilineTextAlignment(.trailing)
                        Text("pt")
                    }
                    #if os(iOS)
                    .font(tertiaryLabelFont)
                    #else
                    .font(.caption2)
                    #endif
                    .foregroundStyle(.secondary)
                    Button {
                        cornerRadius = Double(DashboardTileDefaults.cornerRadius)
                        pushTileAppearanceLive(changed: [\DashboardTileModel.cornerRadius])
                    } label: {
                        #if os(iOS)
                        InspectorResetButtonLabel(font: tertiaryLabelFont)
                        #else
                        InspectorResetButtonLabel(font: .caption2)
                        #endif
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reset corner radius")
#if os(macOS)
                    .help("Reset corner radius to default")
#endif
                }
#if os(macOS)
                .help("Adjust how rounded the tile corners are.")
#endif

                HStack {
                    formattingRowLabel("Border")
                    Toggle("Tile border", isOn: $useBorder)
                        .labelsHidden()
                    mixedNote(\DashboardTileModel.border)
                }
#if os(macOS)
                .help("Draw a line around the edge of the tile.")
#endif

                if useBorder {
                    HStack {
                        formattingRowLabel("Border Color")
                        ColorPicker("Border color", selection: $borderColor, supportsOpacity: true)
                            .labelsHidden()
                    }
#if os(macOS)
                    .help("Color of the line around the tile.")
#endif

                    let widthRange = Double(TileBorder.widthRange.lowerBound)...Double(TileBorder.widthRange.upperBound)
                    let roundedBorderWidth = Binding<Double>(
                        get: { borderWidth },
                        set: { borderWidth = min(widthRange.upperBound, max(widthRange.lowerBound, $0.rounded())) }
                    )
                    HStack {
                        formattingRowLabel("Border Width")
                        Slider(value: roundedBorderWidth, in: widthRange, onEditingChanged: handleContinuousEditChanged)
                            .accessibilityLabel("Border width")
                        HStack(spacing: 2) {
                            DeferredNumberField(
                                value: mixedAware(roundedBorderWidth, \DashboardTileModel.border, save: pushTileOutlineLive),
                                formatter: pointsFormatter(maximum: widthRange.upperBound)
                            )
                            .frame(width: 40)
                            .multilineTextAlignment(.trailing)
                            Text("pt")
                        }
                        #if os(iOS)
                        .font(tertiaryLabelFont)
                        #else
                        .font(.caption2)
                        #endif
                        .foregroundStyle(.secondary)
                    }
#if os(macOS)
                    .help("How thick the line around the tile is.")
#endif
                }

                HStack {
                    formattingRowLabel("Glow")
                    Picker("Tile glow", selection: $glowStrength) {
                        Text("None").tag(TileGlow.Strength?.none)
                        ForEach(TileGlow.Strength.allCases) { strength in
                            Text(strength.label).tag(TileGlow.Strength?.some(strength))
                        }
                    }
#if os(macOS)
                    .pickerStyle(.menu)
#else
                    .pickerStyle(.segmented)
#endif
                    .labelsHidden()
                    .fixedSize()
                    mixedNote(\DashboardTileModel.glow)
                }
#if os(macOS)
                .help("A soft halo of color around the tile, to lift it off the black canvas.")
#endif

                if glowStrength != nil {
                    HStack {
                        formattingRowLabel("Glow Color")
                        ColorPicker("Glow color", selection: $glowColor, supportsOpacity: true)
                            .labelsHidden()
                    }
#if os(macOS)
                    .help("Color of the glow around the tile.")
#endif
                }
            }
            .toggleStyle(SwitchToggleStyle())
        }
        .onChange(of: backgroundOpacity, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundOpacity])
        }
        .onChange(of: cornerRadius, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.cornerRadius])
        }
        .onChange(of: backgroundColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundCustomColor])
        }
        .onChange(of: useGradientBackground, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundGradient])
        }
        .onChange(of: gradientStartColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            guard useGradientBackground else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundGradient])
        }
        .onChange(of: gradientEndColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            guard useGradientBackground else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundGradient])
        }
        .onChange(of: useBorder, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            pushTileOutlineLive(changed: [\DashboardTileModel.border])
        }
        .onChange(of: borderColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState, useBorder else { return }
            pushTileOutlineLive(changed: [\DashboardTileModel.border])
        }
        .onChange(of: borderWidth, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState, useBorder else { return }
            pushTileOutlineLive(changed: [\DashboardTileModel.border])
        }
        .onChange(of: glowStrength, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            pushTileOutlineLive(changed: [\DashboardTileModel.glow])
        }
        .onChange(of: glowColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState, glowStrength != nil else { return }
            pushTileOutlineLive(changed: [\DashboardTileModel.glow])
        }
        .onChange(of: gradientDirection, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            guard useGradientBackground else { return }
            hasEditedTileAppearance = true
            pushTileAppearanceLive(changed: [\DashboardTileModel.backgroundGradient])
        }
        // Separate handlers so each names its own field: with several tiles selected,
        // moving Edges must not also copy Between (a preset changes both).
        .onChange(of: tileContentPadding, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileSpacing = true
            pushTileSpacingLive(changed: [\DashboardTileModel.contentPadding])
        }
        .onChange(of: tileModuleSpacing, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTileSpacing = true
            pushTileSpacingLive(changed: [\DashboardTileModel.moduleSpacing])
        }
    }

    var tileSizeSection: some View {
        GroupBox(label: sectionHeader(
            title: "Tile Size",
            helpText: "Set a fixed height and width for this tile.",
            isShowingHelp: $showsTileSizeHelp
        )) {
            VStack(alignment: .leading, spacing: 8) {
                // One row per dimension, in the shared label column like the other sections.
                tileSizeRow(.width)
                tileSizeRow(.height)
                // Typing used to resize the tile on every keystroke; the size now
                // applies when you press Return or leave the field.
                .onChange(of: tileSizeFieldFocus, initial: false) { oldFocus, newFocus in
                    if oldFocus == nil, newFocus != nil {
                        tileSizeEditTarget = TileSizeEditTarget(update: onUpdateTileSizeLive, baseline: currentTileSize)
                    }
                    guard oldFocus != nil, oldFocus != newFocus else { return }
                    commitTileSizeFields()
                    if newFocus == nil {
                        tileSizeEditTarget = nil
                    }
                }

                if let tileSizeInputHint {
                    Label(tileSizeInputHint, systemImage: "exclamationmark.triangle.fill")
                        #if os(iOS)
                        .font(secondaryLabelFont)
                        #else
                        .font(.caption2)
                        #endif
                        .foregroundStyle(.orange)
                        .transition(.opacity)
                }

                // With differing sizes there's no one original size to show.
                if !mixedFormatting.isWidthMixed, !mixedFormatting.isHeightMixed {
                    let labelPrefix = (initialTileSize == nil) ? "Default" : "Original"
                    let labelSize = initialTileSize ?? defaultTileSize
                    Text("\(labelPrefix) \(Int(labelSize.width))×\(Int(labelSize.height)) pt")
                        #if os(iOS)
                        .font(secondaryLabelFont)
                        #else
                        .font(.caption2)
                        #endif
                        .foregroundStyle(.secondary)
                }
            }
            // Closing the inspector or switching its tab removes the fields before
            // they report losing focus.
            .onDisappear { flushPendingTileSizeEdit() }
        }
    }
    /// The style actions at the end of the Formatting tab: Reset Style for the tile (or
    /// tiles) being edited, and for one tile Set as Default Style / Clear Default Style.
    /// They go through the same paths as the Edit menu: one undo step each, and the controls
    /// re-seed from the changed tiles.
    var resetStyleSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                styleActionButton(
                    isMultiTileEdit ? "Reset Style of Tiles" : "Reset Style",
                    systemImage: "arrow.counterclockwise",
                    help: hasDefaultStyle
                        ? "Give the tile the dashboard's default style. Its size, module layout and modules stay."
                        : "Give the tile a new tile's look. Its size, module layout and modules stay.",
                    isEnabled: canResetStyle
                ) {
                    // nil is the selection, which is what a multi-tile inspector edits.
                    NotificationCenter.default.post(
                        name: .resetTileStyleRequested,
                        object: isMultiTileEdit ? nil : Set([tileID])
                    )
                }

                if !isMultiTileEdit {
                    styleActionButton(
                        "Set as Default Style",
                        systemImage: "star",
                        help: "New tiles in this dashboard start with this tile's look, and Reset Style returns tiles to it.",
                        isEnabled: !isDefaultStyle
                    ) {
                        NotificationCenter.default.post(name: .setDefaultTileStyleRequested, object: tileID)
                    }
                }
            }

            Text(styleCaption)
                #if os(iOS)
                .font(secondaryLabelFont)
                #else
                .font(.caption2)
                #endif
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if hasDefaultStyle {
                styleActionButton(
                    "Clear Default Style",
                    systemImage: "star.slash",
                    help: "New tiles start with a plain look again. Tiles keep the look they have.",
                    isEnabled: true
                ) {
                    NotificationCenter.default.post(name: .clearDefaultTileStyleRequested, object: nil)
                }
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 4)
    }

    private var styleCaption: String {
        hasDefaultStyle
            ? "This dashboard has a default style: new tiles start with it, and Reset Style returns to it. Size, module layout and modules stay."
            : "Size, module layout and modules stay. Undo puts the style back."
    }

    private func styleActionButton(
        _ title: String,
        systemImage: String,
        help: String,
        isEnabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        #if os(iOS)
        .buttonStyle(.bordered)
        #else
        .buttonStyle(.link)
        #endif
        .disabled(!isEnabled)
#if os(macOS)
        .help(help)
#endif
    }

    /// A Tile Size row: label, number field, "pt" and a reset for that dimension, which
    /// puts back the size the tile had when the inspector opened on it. With several tiles
    /// of different sizes the field starts empty with a "Mixed" prompt; left empty, each
    /// tile keeps its own value.
    private func tileSizeRow(_ field: TileSizeField) -> some View {
        let isWidth = field == .width
        let title = isWidth ? "Width" : "Height"
        let isMixed = isWidth ? mixedFormatting.isWidthMixed : mixedFormatting.isHeightMixed
        return HStack {
            formattingRowLabel(title)
            HStack(spacing: 2) {
                TextField(title, text: isWidth ? $tileSizeWidthText : $tileSizeHeightText, prompt: isMixed ? Text("Mixed") : nil)
                    .frame(width: 56)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .focused($tileSizeFieldFocus, equals: field)
                    .onSubmit { commitTileSizeFields() }
                Text("pt")
                    #if os(iOS)
                    .font(tertiaryLabelFont)
                    #else
                    .font(.caption2)
                    #endif
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                if isWidth {
                    tileSizeWidthText = initialTileSizeWidthText
                } else {
                    tileSizeHeightText = initialTileSizeHeightText
                }
                tileSizeInputHint = nil
                applyTileSizeEdits()
            } label: {
                #if os(iOS)
                InspectorResetButtonLabel(font: tertiaryLabelFont)
                #else
                InspectorResetButtonLabel(font: .caption2)
                #endif
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Reset tile \(title.lowercased())")
#if os(macOS)
            .help("Reset the tile's \(title.lowercased()) to its size when you opened it")
#endif
        }
    }

    var moduleAppearanceSection: some View {
        GroupBox(label: sectionHeader(
            title: "Module Appearance",
            helpText: "Choose the space around and between this tile's modules, and how they stack.",
            isShowingHelp: $showsModuleAppearanceHelp
        )) {
            VStack(alignment: .leading, spacing: 8) {
                tileSpacingControls

                HStack {
                    formattingRowLabel("Module Layout")
                    Picker("Module Layout", selection: mixedAware($moduleLayout, \DashboardTileModel.moduleLayout) { _ in
                        onSaveModuleLayout(moduleLayout)
                    }) {
                        ForEach(TileModuleLayout.allCases) { layout in
                            Text(layout.label).tag(layout)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    mixedNote(\DashboardTileModel.moduleLayout)
                }
#if os(macOS)
                .help("Choose how modules stack inside the tile.")
#endif
                if let plan = inspectorLayoutPlan {
                    horizontalWidthWarning(plan)
                }
            }
            // The spacing menu doesn't stretch, so fill the row width here to
            // keep this box as wide as the other formatting sections.
            .frame(maxWidth: .infinity, alignment: .leading)
            .toggleStyle(SwitchToggleStyle())
        }
    }

    var textFormattingSection: some View {
        let header = sectionHeader(
            title: "Text Formatting",
            helpText: "Apply font size, weight, color, capitalization, and alignment to all text in this tile's modules.",
            isShowingHelp: $showsTextFormattingHelp
        )
        return GroupBox(label: header) {
            textFormattingControls
        }
    }

    private var textFormattingControls: some View {
        VStack(alignment: .leading, spacing: 8) {
                HStack {
                    formattingRowLabel("Font Size")
                    Slider(value: $textFontSize, in: 12...120, onEditingChanged: handleContinuousEditChanged)
                    HStack(spacing: 2) {
                        DeferredNumberField(
                            value: mixedAware($textFontSize, \DashboardTileModel.textFontSize, save: pushTextFormattingLive),
                            formatter: dimensionNumberFormatter
                        )
                        .mixed(mixedFormatting.contains(\DashboardTileModel.textFontSize))
                        .frame(width: 40)
                        .multilineTextAlignment(.trailing)
                        Text("pt")
                    }
                    #if os(iOS)
                    .font(tertiaryLabelFont)
                    #else
                    .font(.caption2)
                    #endif
                    .foregroundStyle(.secondary)
                    Button {
                        textFontSize = DashboardTileDefaults.textFontSize
                        pushTextFormattingLive(changed: [\DashboardTileModel.textFontSize])
                    } label: {
                        #if os(iOS)
                        InspectorResetButtonLabel(font: tertiaryLabelFont)
                        #else
                        InspectorResetButtonLabel(font: .caption2)
                        #endif
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Reset font size")
#if os(macOS)
                    .help("Reset font size to default")
#endif
                }
#if os(macOS)
                .help("Change the font size for text in the tile.")
#endif

                HStack {
                    formattingRowLabel("Font Weight")
                    Picker("Font weight", selection: mixedAware($textFontWeight, \DashboardTileModel.textFontWeight, save: pushTextFormattingLive)) {
                        ForEach(PersonFontWeight.allCases) { weight in
                            Text(weight.label).tag(weight)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    mixedNote(\DashboardTileModel.textFontWeight)
                }
#if os(macOS)
                .help("Set the font weight for text in the tile.")
#endif

                HStack {
                    formattingRowLabel("Text Color")
                    ColorPicker("Text color", selection: $textColor, supportsOpacity: true)
                        .labelsHidden()
                    mixedNote(\DashboardTileModel.textColor)
                }
#if os(macOS)
                .help("Pick the text color used in the tile.")
#endif

                HStack {
                    formattingRowLabel("Capitalization")
                    Picker("Capitalization", selection: mixedAware($textCapitalization, \DashboardTileModel.textCapitalization, save: pushTextFormattingLive)) {
                        ForEach(TextCapitalizationStyle.allCases) { style in
                            Text(style.label).tag(style)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    mixedNote(\DashboardTileModel.textCapitalization)
                }
#if os(macOS)
                .help("Control how text is capitalized in the tile.")
#endif

                HStack {
                    formattingRowLabel("Alignment")
                    Picker("Alignment", selection: mixedAware($textJustification, \DashboardTileModel.textJustification, save: pushTextFormattingLive)) {
                        ForEach(TextJustificationStyle.allCases) { style in
                            DashboardSymbolImage(style.systemImageName)
                                .accessibilityLabel(style.accessibilityLabel)
                                .tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    mixedNote(\DashboardTileModel.textJustification)
                }
#if os(macOS)
                .help("Set the text alignment for the tile.")
#endif

                HStack {
                    formattingRowLabel("Vertical Align")
                    Picker("Vertical alignment", selection: mixedAware($textVerticalAlignment, \DashboardTileModel.textVerticalAlignment, save: pushTextFormattingLive)) {
                        ForEach(TextVerticalAlignmentStyle.allCases) { style in
                            DashboardSymbolImage(style.inspectorSymbolName)
                                .accessibilityLabel(style.inspectorAccessibilityLabel)
                                .tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    mixedNote(\DashboardTileModel.textVerticalAlignment)
                }
#if os(macOS)
                .help("Set the vertical alignment for text in the tile.")
#endif

                Text("These settings apply to all text inside this tile's modules.")
                    #if os(iOS)
                    .font(secondaryLabelFont)
                    #else
                    .font(.caption2)
                    #endif
                    .foregroundStyle(.secondary)
            }.toggleStyle(SwitchToggleStyle())
        .onChange(of: textFontSize, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textFontSize])
        }
        .onChange(of: textFontWeight, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textFontWeight])
        }
        .onChange(of: textColor, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textColor])
        }
        .onChange(of: textCapitalization, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textCapitalization])
        }
        .onChange(of: textJustification, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textJustification])
        }
        .onChange(of: textVerticalAlignment, initial: false) { _, _ in
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
            hasEditedTextFormatting = true
            pushTextFormattingLive(changed: [\DashboardTileModel.textVerticalAlignment])
        }
    }

    /// "Mixed" after a control whose value differs between the selected tiles (the control
    /// shows one tile's value). `always` shows it without checking `field`.
    @ViewBuilder
    private func mixedNote(_ field: PartialKeyPath<DashboardTileModel>, always: Bool = false) -> some View {
        if always || mixedFormatting.contains(field) {
            Text("Mixed")
                #if os(iOS)
                .font(tertiaryLabelFont)
                #else
                .font(.caption2)
                #endif
                .foregroundStyle(.secondary)
                .fixedSize()
                .accessibilityLabel("Mixed: the selected tiles differ")
        }
    }

    private var isSpacingMixed: Bool {
        mixedFormatting.contains(\DashboardTileModel.contentPadding)
            || mixedFormatting.contains(\DashboardTileModel.moduleSpacing)
    }

    /// A control's binding while its value may differ between the selected tiles. Picking
    /// the value the inspector already shows leaves its state unchanged, so `onChange`
    /// wouldn't save it; while the field is mixed, that pick is saved through `save`, so it
    /// still reaches every selected tile.
    private func mixedAware<V: Equatable>(
        _ binding: Binding<V>,
        _ field: PartialKeyPath<DashboardTileModel>,
        save: @escaping (TileFieldSet) -> Void
    ) -> Binding<V> {
        Binding(
            get: { binding.wrappedValue },
            set: { newValue in
                let isSame = binding.wrappedValue == newValue
                binding.wrappedValue = newValue
                if isSame, mixedFormatting.contains(field) { save([field]) }
            }
        )
    }

    /// A Formatting row's label, in a column as wide as the widest label so the
    /// controls after it line up. Labels report their natural width up to
    /// `editorContent`, which stores the largest in `formattingLabelWidth`.
    private func formattingRowLabel(_ text: String) -> some View {
        Text(text)
            .lineLimit(1)
            .fixedSize()
            .background(
                GeometryReader { geometry in
                    Color.clear.preference(key: FormattingLabelWidthKey.self, value: geometry.size.width)
                }
            )
            .frame(width: formattingLabelWidth > 0 ? formattingLabelWidth : nil, alignment: .leading)
    }

    private func sectionHeader(
        title: String,
        helpText: String,
        isShowingHelp: Binding<Bool>
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer()
#if os(iOS)
            sectionHelpButton(title: title, helpText: helpText, isShowingHelp: isShowingHelp)
#endif
        }
    }

#if os(iOS)
    /// The iPad/iPhone "info" button that shows a section's help in a popover (iPad) or sheet.
    @ViewBuilder
    private func sectionHelpButton(
        title: String,
        helpText: String,
        isShowingHelp: Binding<Bool>
    ) -> some View {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let helpContent = VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            Text(helpText)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Close") {
                isShowingHelp.wrappedValue = false
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)

        let helpButton = Button {
            isShowingHelp.wrappedValue = true
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Help")

        if isPad {
            helpButton
                .popover(isPresented: isShowingHelp, arrowEdge: .top) {
                    helpContent.frame(width: 320)
                        .inspectorPresentationStaysDark()
                }
        } else {
            helpButton
                .sheet(isPresented: isShowingHelp) {
                    helpContent
                        .inspectorPresentationStaysDark()
                }
        }
    }
#endif

    var productionSection: some View {
        GroupBox("Production Module") {
            Text("No editable settings for this module yet.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

}

// MARK: - Live Preview Helpers

extension DashboardTileEditView {
    /// How a module's height is set.
    private enum ModuleHeightMode: String, CaseIterable, Identifiable {
        case auto
        case fixed

        var id: String { rawValue }
        var label: String { self == .auto ? "Auto" : "Fixed" }
    }

    /// The tile's layout as the inspector currently has it, for live readouts. Nil when
    /// the owner didn't pass the tile's height.
    private var inspectorLayoutPlan: DashboardModuleLayoutPlan? {
        guard let tileHeightPoints, tileHeightPoints > 0 else { return nil }
        let width = (initialTileSize ?? defaultTileSize).width
        // The modules get the height below the name's header row.
        let headerHeight = showsTitle ? titleStyleDraft.headerHeight : 0
        return DashboardModuleLayoutPlan(
            modules: editableModules,
            layout: moduleLayout,
            tileSize: CGSize(width: width, height: max(0, tileHeightPoints - headerHeight)),
            contentPadding: CGFloat(tileContentPadding),
            spacing: CGFloat(tileModuleSpacing)
        )
    }

    private static func points(_ value: CGFloat) -> String {
        "\(Int(value.rounded())) pt"
    }

    @ViewBuilder
    private func inspectorCaption(_ text: String) -> some View {
        Text(text)
            .monospacedDigit()
            #if os(iOS)
            .font(secondaryLabelFont)
            #else
            .font(.caption2)
            #endif
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Horizontal tiles too narrow for their modules side by side: what's needed, and a
    /// one-click way back to a vertical stack.
    @ViewBuilder
    private func horizontalWidthWarning(_ plan: DashboardModuleLayoutPlan) -> some View {
        if plan.layout == .horizontal, plan.isWidthOverflowing {
            inspectorWarning(
                "Side by side, these modules need \(Self.points(plan.minimumTotalWidth)) of width, "
                    + "but the tile has room for \(Self.points(plan.horizontalRoom)). "
                    + "Make the tile wider or stack the modules vertically."
            )
            Button("Stack Vertically") { moduleLayout = .vertical }
                .controlSize(.small)
#if os(macOS)
                .help("Switch this tile's Module Layout to Vertical.")
#endif
        }
    }

    @ViewBuilder
    private func inspectorWarning(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            #if os(iOS)
            .font(secondaryLabelFont)
            #else
            .font(.caption2)
            #endif
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A slider with a typed value in points. `range` bounds the slider; `fieldMaximum`
    /// bounds what can be typed. Values are whole points.
    @ViewBuilder
    private func pointsSliderRow(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        fieldMaximum: Double,
        fieldWidth: CGFloat = 44,
        isMixed: Bool = false
    ) -> some View {
        let lower = range.lowerBound
        let rounded = Binding<Double>(
            get: { value.wrappedValue },
            set: { value.wrappedValue = min(fieldMaximum, max(lower, $0.rounded())) }
        )
        HStack {
            Text(title)
            // No `step:` here: on macOS it draws a tick for every point. The binding rounds.
            Slider(value: rounded, in: range, onEditingChanged: handleContinuousEditChanged)
                .accessibilityLabel(title)
            HStack(spacing: 2) {
                DeferredNumberField(title, value: rounded, formatter: pointsFormatter(maximum: fieldMaximum))
                    .mixed(isMixed)
                    .frame(width: fieldWidth)
                    .multilineTextAlignment(.trailing)
                Text("pt")
            }
            #if os(iOS)
            .font(tertiaryLabelFont)
            #else
            .font(.caption2)
            #endif
            .foregroundStyle(.secondary)
        }
    }

    private func pointsFormatter(maximum: Double) -> NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = NSNumber(value: maximum)
        formatter.maximumFractionDigits = 0
        return formatter
    }

    // MARK: Tile spacing

    private var tileSpacingPresetBinding: Binding<TileSpacingPreset> {
        Binding(
            get: {
                isCustomSpacingSelected
                    ? .custom
                    : TileSpacingPreset.matching(edges: CGFloat(tileContentPadding), gap: CGFloat(tileModuleSpacing))
            },
            set: { preset in
                guard let values = preset.values else {
                    isCustomSpacingSelected = true
                    return
                }
                isCustomSpacingSelected = false
                let isSame = tileContentPadding == Double(values.edges) && tileModuleSpacing == Double(values.gap)
                // Both change in one update, so they're saved as one undo step.
                tileContentPadding = Double(values.edges)
                tileModuleSpacing = Double(values.gap)
                // The preset the inspector already shows: nothing changed for `onChange` to
                // save, but with differing tiles selected it should still reach all of them.
                if isSame, isSpacingMixed {
                    pushTileSpacingLive(changed: [\DashboardTileModel.contentPadding, \DashboardTileModel.moduleSpacing])
                }
            }
        )
    }

    /// Spacing presets for the tile, with edge and between-module values under Custom.
    @ViewBuilder
    var tileSpacingControls: some View {
        HStack {
            formattingRowLabel("Spacing")
            TileSpacingPresetPicker(selection: tileSpacingPresetBinding)
            if isSpacingMixed {
                mixedNote(\DashboardTileModel.contentPadding, always: true)
            }
        }
#if os(macOS)
        .help("Space between the tile's edge and its modules, and between modules.")
#endif

        if tileSpacingPresetBinding.wrappedValue == .custom {
            pointsSliderRow(
                "Edges",
                value: mixedAware($tileContentPadding, \DashboardTileModel.contentPadding, save: pushTileSpacingLive),
                range: 0...50,
                fieldMaximum: Double(DashboardModuleSizing.edgePaddingRange.upperBound),
                isMixed: mixedFormatting.contains(\DashboardTileModel.contentPadding)
            )
#if os(macOS)
            .help("Space between the tile's edge and its modules.")
#endif
            pointsSliderRow(
                "Between",
                value: mixedAware($tileModuleSpacing, \DashboardTileModel.moduleSpacing, save: pushTileSpacingLive),
                range: 0...40,
                fieldMaximum: Double(DashboardModuleSizing.moduleGapRange.upperBound),
                isMixed: mixedFormatting.contains(\DashboardTileModel.moduleSpacing)
            )
#if os(macOS)
            .help("Space between one module and the next.")
#endif
        } else if isSpacingMixed {
            inspectorCaption("The selected tiles use different spacing. Pick one to use it for all of them.")
        } else {
            inspectorCaption(
                "Edges \(Self.points(CGFloat(tileContentPadding))) · between modules \(Self.points(CGFloat(tileModuleSpacing)))"
            )
        }
    }

    // MARK: Module size

    @ViewBuilder
    private func modulePaddingSection(for module: DashboardModuleModel) -> some View {
        let current = editableModules.first(where: { $0.id == module.id }) ?? module
        let plan = inspectorLayoutPlan
        let minimum = minimumHeightPoints(for: current)
        let rendered = plan?.renderedHeight(for: current)
        let mode: ModuleHeightMode = current.moduleHeightPoints == nil ? .auto : .fixed

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Size")
                    .font(.caption)
                    .foregroundStyle(.secondary)

#if os(macOS)
                Image(systemName: "info.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .help(Self.moduleSpacingHelpText)
#else
                sectionHelpButton(
                    title: "Size",
                    helpText: Self.moduleSpacingHelpText,
                    isShowingHelp: $showsModuleSpacingHelp
                )
                .font(.caption2)
                .foregroundStyle(.secondary)
#endif

                Spacer()
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Height")
                    Picker("Height", selection: Binding<ModuleHeightMode>(
                        get: { mode },
                        set: { newMode in setHeightMode(newMode, for: current, plan: plan) }
                    )) {
                        ForEach(ModuleHeightMode.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer(minLength: 8)
                    if mode == .auto, let rendered {
                        inspectorCaption("Fills \(Self.points(rendered))")
                    }
                }

                if let fixed = current.moduleHeightPoints {
                    let largest = plan?.largestFixedHeight(for: current) ?? max(minimum + 120, 320)
                    let upper = max(minimum + 40, largest, fixed)
                    pointsSliderRow(
                        "Fixed height",
                        value: Binding<Double>(
                            get: { Double(editableModules.first(where: { $0.id == module.id })?.moduleHeightPoints ?? fixed) },
                            set: { setFixedHeight(CGFloat($0), for: current) }
                        ),
                        range: Double(minimum)...Double(upper),
                        fieldMaximum: Double(DashboardModuleSizing.maximumModuleHeight),
                        fieldWidth: 54
                    )
                    if plan != nil, let rendered, abs(rendered - fixed) >= 1 {
                        inspectorCaption("Shown at \(Self.points(rendered)) · \(Self.points(minimum)) minimum")
                    } else if plan != nil {
                        inspectorCaption("\(Self.points(minimum)) minimum · up to \(Self.points(largest)) fits")
                    }
                }

                if let plan, plan.isOverflowing {
                    let needed = Self.points(plan.requestedFixedHeight + plan.autoMinimumHeight)
                    let room = Self.points(plan.availableHeight)
                    inspectorWarning(
                        plan.requestedFixedHeight > 0
                            ? "Fixed heights need \(needed), but the tile has room for \(room). Every module is drawn smaller."
                            : "The modules need at least \(needed), but the tile has room for \(room). "
                                + "Make the tile taller or use less spacing."
                    )
                    let fitted = plan.fittedFixedHeights
                    if !fitted.isEmpty {
                        Button("Fit to Tile") { fitModuleHeights(fitted) }
                            .controlSize(.small)
#if os(macOS)
                            .help("Set each Fixed height to what fits, keeping their proportions.")
#endif
                    }
                } else if let plan, plan.isWidthOverflowing {
                    horizontalWidthWarning(plan)
                } else if let rendered, rendered + 0.5 < minimum {
                    inspectorWarning(
                        "The tile is too short for this module (\(Self.points(minimum)) minimum). Content may be clipped."
                    )
                }

                modulePaddingDisclosure(for: current)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(inspectorSectionFillColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(inspectorSectionStrokeColor, lineWidth: 1)
                )
        )
    }

    @ViewBuilder
    private func modulePaddingDisclosure(for module: DashboardModuleModel) -> some View {
        let hasPadding = module.paddingTop > 0 || module.paddingBottom > 0
        DisclosureGroup(
            isExpanded: Binding(
                get: { modulePaddingDisclosure[module.id] ?? hasPadding },
                set: { modulePaddingDisclosure[module.id] = $0 }
            )
        ) {
            VStack(alignment: .leading, spacing: 8) {
                pointsSliderRow(
                    "Above",
                    value: Binding<Double>(
                        get: { Double(editableModules.first(where: { $0.id == module.id })?.paddingTop ?? 0) },
                        set: { updateModulePadding(moduleID: module.id, top: CGFloat($0), bottom: nil) }
                    ),
                    range: 0...80,
                    fieldMaximum: Double(DashboardModuleSizing.modulePaddingRange.upperBound)
                )
                pointsSliderRow(
                    "Below",
                    value: Binding<Double>(
                        get: { Double(editableModules.first(where: { $0.id == module.id })?.paddingBottom ?? 0) },
                        set: { updateModulePadding(moduleID: module.id, top: nil, bottom: CGFloat($0)) }
                    ),
                    range: 0...80,
                    fieldMaximum: Double(DashboardModuleSizing.modulePaddingRange.upperBound)
                )
                if hasPadding {
                    Button("Reset to None") {
                        updateModulePadding(moduleID: module.id, top: 0, bottom: 0)
                    }
                    .controlSize(.small)
                }
            }
            .padding(.top, 4)
        } label: {
            HStack {
                Text("Space above and below")
                Spacer(minLength: 8)
                if !(modulePaddingDisclosure[module.id] ?? hasPadding) {
                    inspectorCaption("\(Int(module.paddingTop.rounded())) / \(Int(module.paddingBottom.rounded())) pt")
                }
            }
        }
    }

    /// Auto clears the fixed height. Fixed starts at the height the module is drawn at now,
    /// so switching doesn't move anything.
    private func setHeightMode(_ mode: ModuleHeightMode, for module: DashboardModuleModel, plan: DashboardModuleLayoutPlan?) {
        switch mode {
        case .auto:
            guard module.moduleHeightPoints != nil else { return }
            updateModuleHeightPoints(moduleID: module.id, heightPoints: nil)
        case .fixed:
            guard module.moduleHeightPoints == nil else { return }
            let minimum = minimumHeightPoints(for: module)
            let start = plan.map { $0.renderedHeight(for: module).rounded() } ?? (minimum + 40)
            updateModuleHeightPoints(moduleID: module.id, heightPoints: max(minimum, start))
        }
    }

    private func setFixedHeight(_ value: CGFloat, for module: DashboardModuleModel) {
        let minimum = minimumHeightPoints(for: module)
        let clamped = min(DashboardModuleSizing.maximumModuleHeight, max(minimum, value.rounded()))
        updateModuleHeightPoints(moduleID: module.id, heightPoints: clamped)
    }

    private func fitModuleHeights(_ heights: [UUID: CGFloat]) {
        guard !heights.isEmpty else { return }
        for (id, height) in heights {
            applyLocalModuleHeight(moduleID: id, heightPoints: height)
        }
        onFitModuleHeights(heights)
    }
}

extension DashboardTileEditView {
    // Each of these updates `editableModules` first, like the module settings, so the
    // inspector can tell its own edits apart from an undo/redo restore.

    private func updateModulePadding(moduleID: UUID, top: CGFloat?, bottom: CGFloat?) {
        if let idx = editableModules.firstIndex(where: { $0.id == moduleID }) {
            if let top { editableModules[idx].paddingTop = top }
            if let bottom { editableModules[idx].paddingBottom = bottom }
        }
        onUpdateModulePadding(moduleID, top, bottom)
    }

    private func updateModuleHeightPoints(moduleID: UUID, heightPoints: CGFloat?) {
        applyLocalModuleHeight(moduleID: moduleID, heightPoints: heightPoints)
        // Reuse the existing callback signature for now.
        onUpdateModuleScale(moduleID, heightPoints)
    }

    private func updateModuleScale(moduleID: UUID, scale: CGFloat?) {
        applyLocalModuleHeight(moduleID: moduleID, heightPoints: scale)
        // Back-compat shim: treat scale as "height points" if this is still called.
        onUpdateModuleScale(moduleID, scale)
    }

    /// Mirrors what the owner's `onUpdateModuleScale` writes to the tile.
    private func applyLocalModuleHeight(moduleID: UUID, heightPoints: CGFloat?) {
        guard let idx = editableModules.firstIndex(where: { $0.id == moduleID }) else { return }
        editableModules[idx].moduleHeightPoints = heightPoints
        editableModules[idx].moduleScale = nil
    }

    private func sortServiceTimeLabelsChronologically(_ labels: [String]) -> [String] {
        guard !labels.isEmpty else { return labels }

        struct Formatter {
            static let shared: DateFormatter = {
                let df = DateFormatter()
                df.locale = Locale(identifier: "en_US_POSIX")
                df.dateFormat = "h:mm a"
                return df
            }()
        }

        return labels.sorted { lhs, rhs in
            let f = Formatter.shared
            let lDate = f.date(from: lhs)
            let rDate = f.date(from: rhs)

            switch (lDate, rDate) {
            case let (l?, r?):
                return l < r
            case (nil, nil):
                return lhs < rhs
            case (nil, _?):
                return false
            case (_?, nil):
                return true
            }
        }
    }

    func settingsSection<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(inspectorSectionFillColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(inspectorSectionStrokeColor, lineWidth: 1)
                )
        )
    }

    /// Formatter for percentage-like values (0–100 or -100–100).
    /// The Opacity field: 20–100, the slider's range.
    private var opacityPercentFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 20
        formatter.maximum = 100
        formatter.maximumFractionDigits = 0
        return formatter
    }

    private var percentNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = -100
        formatter.maximum = 100
        formatter.maximumFractionDigits = 0
        return formatter
    }

    private var calibrationNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = -2000
        formatter.maximum = 2000
        formatter.allowsFloats = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 1
        return formatter
    }

    private var thresholdNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = 200
        formatter.allowsFloats = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 1
        return formatter
    }

    func resolvedDbReaderZSlow(for moduleID: UUID, model: DbReaderModuleModel) -> Double {
        let controller = DbReaderControllerStore.shared.controller(moduleId: moduleID, tileId: tileID, settings: model)
        if controller.currentZSlow.isFinite, controller.currentZSlow != 0 { return controller.currentZSlow }
        let payload = DbReaderOutputStore.shared.payload(for: moduleID)
        return payload.isStale ? 0 : payload.spl
    }

    func resolvedDbReaderRawDbFS(for moduleID: UUID, model: DbReaderModuleModel) -> Double {
        let controller = DbReaderControllerStore.shared.controller(moduleId: moduleID, tileId: tileID, settings: model)
        if controller.rawDbFS.isFinite, controller.rawDbFS != 0 { return controller.rawDbFS }
        let payload = DbReaderOutputStore.shared.payload(for: moduleID)
        return payload.isStale ? 0 : payload.rawDbFS
    }

    private var publishRateNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 60
        formatter.maximumFractionDigits = 0
        return formatter
    }

    var historySecondsFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 3600
        formatter.maximumFractionDigits = 0
        return formatter
    }

    /// Formatter for general dimension-like values (e.g., font sizes, radii, thickness).
    private var dimensionNumberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimum = 0
        formatter.maximum = 500
        formatter.maximumFractionDigits = 0
        return formatter
    }

    /// Format an integer number of seconds as m:ss for display.
    private func formattedDuration(_ totalSeconds: Int) -> String {
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    func pushTextFormattingLive(changed: TileFieldSet = []) {
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        hasEditedTextFormatting = true
        let codableColor = CodableColor(textColor)
        // `onSave…` writes the change itself. Previewing first made its undo
        // snapshot record the new value instead of the one to return to.
        onSaveTextFormatting(
            textFontSize,
            textFontWeight,
            codableColor,
            textCapitalization,
            textJustification,
            textVerticalAlignment,
            changed
        )
    }

    /// The gradient the controls show, or nil with Gradient off.
    private var resolvedGradient: TileGradientBackground? {
        guard useGradientBackground else { return nil }
        return TileGradientBackground(
            startColor: CodableColor(gradientStartColor),
            endColor: CodableColor(gradientEndColor),
            direction: gradientDirection
        )
    }

    /// The border the controls show, or nil with Border off.
    private var resolvedBorder: TileBorder? {
        guard useBorder else { return nil }
        return TileBorder(color: CodableColor(borderColor), width: CGFloat(borderWidth))
    }

    /// The border and glow the controls show.
    private var resolvedGlowAndBorder: (border: TileBorder?, glow: TileGlow?) {
        (resolvedBorder, glowStrength.map { TileGlow(strength: $0, color: CodableColor(glowColor)) })
    }

    /// The tile's name, editable in place. An unnamed tile shows "Tile 3" as the hint.
    /// Return or clicking away renames; Esc puts the name back.
    private var tileNameField: some View {
        TextField(tileName, text: $nameDraft)
            .textFieldStyle(.plain)
            .font(.title2.bold())
            .lineLimit(1)
            .focused($isNameFieldFocused)
            .onSubmit {
                commitNameDraft()
                // Let go of the field, so ⌘Z undoes the rename rather than the typing.
                isNameFieldFocused = false
            }
            .onChange(of: isNameFieldFocused) { _, focused in
                if !focused { commitNameDraft() }
            }
            #if os(macOS)
            .onExitCommand {
                nameDraft = tileRawName
                isNameFieldFocused = false
            }
            .help("Click to rename the tile.")
            #endif
            .onChange(of: tileRawName) { _, newName in
                // Undo, the Overview or the tile itself renamed it: follow along.
                if !isNameFieldFocused { nameDraft = newName }
            }
            .onChange(of: tileID) { _, newID in
                nameDraft = tileRawName
                nameDraftTileID = newID
            }
            // Closing the inspector or picking another tile rebuilds it without a focus
            // change, so keep a typed name as the size fields do. Unchanged is a no-op.
            .onDisappear { commitNameDraft() }
            .onReceive(NotificationCenter.default.publisher(for: .focusTileNameFieldRequested)) { note in
                guard (note.object as? UUID) == tileID else { return }
                isNameFieldFocused = true
            }
            .accessibilityLabel("Tile name")
            .accessibilityAddTraits(.isHeader)
    }

    private func commitNameDraft() {
        onRenameTile(nameDraftTileID, nameDraft)
        if nameDraftTileID != tileID {
            nameDraft = tileRawName
            nameDraftTileID = tileID
        }
    }

    /// The title style to save: nil for the default look, so an unstyled tile saves as before.
    private var resolvedTitleStyle: TileTitleStyle? {
        titleStyleDraft == .standard ? nil : titleStyleDraft
    }

    func pushTileTitleStyleLive(changed: TileFieldSet = []) {
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        hasEditedTitleStyle = true
        onSaveTileTitleStyle(resolvedTitleStyle, changed)
    }

    func pushTileOutlineLive(changed: TileFieldSet = []) {
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        hasEditedTileOutline = true
        onSaveTileOutline(resolvedGlowAndBorder.border, resolvedGlowAndBorder.glow, changed)
    }

    func pushTileAppearanceLive(changed: TileFieldSet = []) {
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        hasEditedTileAppearance = true
        let codableColor = CodableColor(backgroundColor)
        // See `pushTextFormattingLive`: save writes, so don't preview first.
        onSaveTileAppearance(
            initialBackgroundStyle,
            backgroundOpacity,
            CGFloat(cornerRadius),
            codableColor,
            resolvedGradient,
            changed
        )
    }

    func pushTileSpacingLive(changed: TileFieldSet = []) {
        guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        hasEditedTileSpacing = true
        // See `pushTextFormattingLive`: save writes, so don't preview first.
        onSaveTileSpacing(CGFloat(tileContentPadding), CGFloat(tileModuleSpacing), changed)
    }

    private func beginTileSizeEditIfNeeded() {
        guard !hasStartedTileSizeEdit else { return }
        onBeginTileSizeEdit()
        hasStartedTileSizeEdit = true
    }

    private func deleteModules(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        if let current = selectedModuleID, ids.contains(current) {
            selectedModuleID = nil
        }
        let names = sortedModules.filter { ids.contains($0.id) }.map { TileOverviewModules.title(for: $0.kind) }
        // Each removal registers an undo step; one event groups them, so one Undo
        // brings them all back.
        ids.forEach { onRemoveModule($0) }
        selectedModuleIDs.subtract(ids)
        recentModuleDeletion = RecentModuleDeletion(
            title: names.count == 1 ? "\(names[0]) deleted" : "\(names.count) modules deleted"
        )
    }

    private func duplicateModules(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let ordered = sortedModules.filter { ids.contains($0.id) }
        ordered.forEach { onDuplicateModule($0.id) }
    }

    /// Applies a size still being typed before the fields are re-seeded or removed.
    private func flushPendingTileSizeEdit() {
        guard tileSizeFieldFocus != nil || tileSizeEditTarget != nil else { return }
        commitTileSizeFields(isFlushing: true)
        tileSizeEditTarget = nil
    }

    /// Applies the typed size (Return or focus leaving the fields). Input that
    /// isn't a number reverts to the tile's current size with an inline hint.
    /// `isFlushing`: called just before a re-seed or removal, which skips the
    /// seeding guard (a re-seed sets it) and drops invalid input silently.
    private func commitTileSizeFields(isFlushing: Bool = false) {
        if !isFlushing {
            guard hasInitializedInspectorState, !isSeedingInspectorState else { return }
        }
        let baseline = tileSizeEditTarget?.baseline ?? currentTileSize
        let update = tileSizeEditTarget?.update ?? onUpdateTileSizeLive

        let trimmedWidth = tileSizeWidthText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHeight = tileSizeHeightText.trimmingCharacters(in: .whitespacesAndNewlines)
        let widthIsValid = trimmedWidth.isEmpty || Double(trimmedWidth) != nil
        let heightIsValid = trimmedHeight.isEmpty || Double(trimmedHeight) != nil

        guard widthIsValid, heightIsValid else {
            guard !isFlushing else { return }
            if !widthIsValid { tileSizeWidthText = String(Int(currentTileSize.width.rounded())) }
            if !heightIsValid { tileSizeHeightText = String(Int(currentTileSize.height.rounded())) }
            let message = "Width and height must be numbers"
            withAnimation(.easeOut(duration: 0.15)) { tileSizeInputHint = message }
            AccessibilityNotification.Announcement(message).post()
            return
        }

        if tileSizeInputHint != nil {
            withAnimation(.easeOut(duration: 0.15)) { tileSizeInputHint = nil }
        }

        let widthInput = Double(trimmedWidth)
        let heightInput = Double(trimmedHeight)
        guard widthInput != nil || heightInput != nil else { return }

        // Nothing to do when the fields still show the target's size.
        let widthChanged = widthInput.map { abs($0 - Double(baseline.width)) > 0.5 } ?? false
        let heightChanged = heightInput.map { abs($0 - Double(baseline.height)) > 0.5 } ?? false
        guard widthChanged || heightChanged else { return }

        beginTileSizeEditIfNeeded()
        update(widthInput, heightInput)
        tileSizeEditTarget?.baseline = CGSize(
            width: widthInput.map { CGFloat($0) } ?? baseline.width,
            height: heightInput.map { CGFloat($0) } ?? baseline.height
        )
    }

    private func applyTileSizeEdits() {
        let trimmedWidth = tileSizeWidthText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHeight = tileSizeHeightText.trimmingCharacters(in: .whitespacesAndNewlines)

        let widthInput = trimmedWidth.isEmpty ? nil : Double(trimmedWidth)
        let heightInput = trimmedHeight.isEmpty ? nil : Double(trimmedHeight)

        if !trimmedWidth.isEmpty, widthInput == nil { return }
        if !trimmedHeight.isEmpty, heightInput == nil { return }

        guard widthInput != nil || heightInput != nil else { return }

        beginTileSizeEditIfNeeded()
        onUpdateTileSizeLive(widthInput, heightInput)
    }


}
// MARK: - Text Justification Style

enum TextJustificationStyle: String, CaseIterable, Identifiable, Codable {
    case leading
    case center
    case trailing

    var id: String { rawValue }

    var label: String {
        switch self {
        case .leading: return "Left"
        case .center: return "Center"
        case .trailing: return "Right"
        }
    }
    var systemImageName: String {
        switch self {
        case .leading: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .trailing: return "text.alignright"
        }
    }

    /// Spoken name for the icon-only alignment segment.
    var accessibilityLabel: String {
        switch self {
        case .leading: return "Align Left"
        case .center: return "Align Center"
        case .trailing: return "Align Right"
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

extension TextVerticalAlignmentStyle {
    /// Symbol for the inspector's icon-only Vertical Align segment.
    fileprivate var inspectorSymbolName: String {
        switch self {
        case .top: return "align.vertical.top"
        case .center: return "align.vertical.center"
        case .bottom: return "align.vertical.bottom"
        }
    }

    /// Spoken name for the icon-only Vertical Align segment.
    fileprivate var inspectorAccessibilityLabel: String {
        switch self {
        case .top: return "Align Top"
        case .center: return "Align Middle"
        case .bottom: return "Align Bottom"
        }
    }
}

// MARK: - Inspector Tabs

/// The widest Formatting row label (see `formattingRowLabel`).
private struct FormattingLabelWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// The tile's Spacing preset. On macOS it's a pop-up menu: a four-segment control is 316 pt
/// wide and can't shrink, so next to the row label it pushed the Formatting tab past the
/// inspector's fixed width and the panel jumped wider whenever that tab was shown.
struct TileSpacingPresetPicker: View {
    @Binding var selection: TileSpacingPreset

    var body: some View {
        Picker("Spacing", selection: $selection) {
            ForEach(TileSpacingPreset.allCases) { preset in
                Text(preset.label).tag(preset)
            }
        }
#if os(macOS)
        .pickerStyle(.menu)
#else
        .pickerStyle(.segmented)
#endif
        .labelsHidden()
    }
}

/// Which tab the tile inspector opens on. It stays on the tab last picked by hand as you
/// move from tile to tile (formatting several tiles in turn no longer means re-picking
/// Formatting each time), except where Modules is wanted: an empty tile, one about to show
/// the module catalog, or a module chosen from the overview. Several tiles at once only
/// have Formatting.
enum TileInspectorTabChoice {
    /// The tab last picked in the inspector's Modules/Formatting control, this session.
    @MainActor static var lastPicked: TileInspectorTab = .modules

    static func initialTab(
        isMultiTileEdit: Bool,
        hasModules: Bool,
        wantsModules: Bool,
        lastPicked: TileInspectorTab
    ) -> TileInspectorTab {
        if isMultiTileEdit { return .formatting }
        if !hasModules || wantsModules { return .modules }
        return lastPicked
    }
}

enum TileInspectorTab: String, CaseIterable, Identifiable {
    case modules
    case formatting

    var id: String { rawValue }

    var label: String {
        switch self {
        case .modules: return "Modules"
        case .formatting: return "Formatting"
        }
    }
}

private enum TileSizeField: Hashable {
    case width
    case height
}

/// The size-update callback (bound to the tile/selection being edited) and that
/// tile's size, captured when a size field gains focus.
private struct TileSizeEditTarget {
    let update: (Double?, Double?) -> Void
    var baseline: CGSize
}

/// The ↺ glyph for inspector reset buttons: small to look at, with a full-size
/// hit target (28pt on macOS, 44pt on iPad).
private struct InspectorResetButtonLabel: View {
    let font: Font

    private static var minimumHitSize: CGFloat {
        #if os(iOS)
        return 44
        #else
        return 28
        #endif
    }

    var body: some View {
        Image(systemName: "arrow.counterclockwise")
            .font(font)
            .frame(minWidth: Self.minimumHitSize, minHeight: Self.minimumHitSize)
            .contentShape(Rectangle())
    }
}

/// A delete in the tile inspector's Modules tab that can still be undone.
struct RecentModuleDeletion: Equatable {
    let id = UUID()
    let title: String
}
