//
//  DashboardInspectorPanelView.swift
//  Relay
//
//  Extracted from DashboardRootView.inspectorView(for:) to keep DashboardRootView.swift smaller.
//  This view is intentionally UI-focused and receives bindings + closures from DashboardRootView.
//

import SwiftUI

struct DashboardInspectorPanelView: View {

    // MARK: - Inputs

    let inspectorPanelWidth: CGFloat

    @Binding var tabs: [DashboardTab]
    @Binding var sharedRosters: [DashboardRoster]
    @Binding var selectedTabIndex: Int
    @Binding var selectedTileIDs: Set<UUID>

    @Binding var editingTileID: UUID?
    @Binding var isInspectorVisible: Bool
    @Binding var pendingModuleCatalogTileID: UUID?
    @Binding var pendingFirstModuleSelectTileID: UUID?
    /// A module to select once the inspector shows the tile that holds it (the overview panel's module rows).
    @Binding var pendingModuleSelectID: UUID?

    /// Temporary focus offsets used by the canvas to keep tiles visible next to the inspector.
    let clearEditFocusOffsetsX: () -> Void

    /// Persist / undo hooks owned by DashboardRootView
    let pushUndoSnapshot: (_ actionName: String) -> Void
    let markUnsavedAndScheduleSave: () -> Void

    /// Tile + tab bindings
    let tileBinding: Binding<DashboardTileModel>
    let tabBinding: Binding<DashboardTab>
    let onOpenPCOTabSettings: () -> Void

    /// Precomputed from RootView so this file doesn't need to know tile sizing rules.
    let tileHeightPoints: CGFloat
    let defaultTileSize: CGSize
    /// The dashboard's default tile style (Set as Default Style), or nil for a plain look.
    let defaultTileStyle: TileStyle?

    // Snapshot the size at the moment the inspector opens so reset stays stable.
    @State private var initialTileSizeWidthSnapshot: String = ""
    @State private var initialTileSizeHeightSnapshot: String = ""
    @State private var initialTileSizeSnapshot: CGSize? = nil

    /// Folds a slider drag (or a burst of colour-panel changes) into one undo step.
    /// A reference box: updating it must not re-render the inspector.
    @State private var undoCoalescing = InspectorUndoCoalescingBox()

    /// The dashboard's undo manager (the one `pushUndoSnapshot` registers with).
    @Environment(\.undoManager) private var undoManager

    // MARK: - Body

    var body: some View {
        let tileValue = tileBinding.wrappedValue
        let modules = tileValue.modules ?? []

        let hasPCORundown: Bool = modules.contains { m in
            if case .pcoRundown = m.kind { return true }
            return false
        }

        let hasShureWireless: Bool = modules.contains { m in
            switch m.kind {
            case .shureWireless, .shureOverview:
                return true
            default:
                return false
            }
        }

        let initialPerson: PersonTileModel? = {
            if let modules = tileValue.modules {
                for module in modules {
                    if case .person(let model) = module.kind {
                        return model
                    }
                }
            }

            if case .person(let model) = tileValue.kind {
                return model
            }

            return nil
        }()

        let isMultiTileEdit = selectedTileIDs.count > 1
        // With several tiles selected, the inspector shows one tile's values; these are the
        // ones that differ between them, shown as "Mixed".
        let mixedFormatting: TileFormattingMixedState = isMultiTileEdit && tabs.indices.contains(selectedTabIndex)
            ? TileFormattingMixedState(
                tiles: tabs[selectedTabIndex].tiles.filter { selectedTileIDs.contains($0.id) },
                defaultTileSize: defaultTileSize
            )
            : TileFormattingMixedState()
        let styledTiles = isMultiTileEdit && tabs.indices.contains(selectedTabIndex)
            ? tabs[selectedTabIndex].tiles.filter { selectedTileIDs.contains($0.id) }
            : [tileValue]
        let resetStyle = defaultTileStyle ?? .standard
        let canResetStyle = styledTiles.contains { TileStyle(tile: $0) != resetStyle }
        let isDefaultStyle = defaultTileStyle.map { $0 == TileStyle(tile: tileValue) }
            ?? (TileStyle(tile: tileValue) == .standard)

        // Only the Shure Overview settings list people; skip walking every tile in every
        // tab on each inspector redraw otherwise.
        let hasShureOverview = modules.contains { m in
            if case .shureOverview = m.kind { return true }
            return false
        }
        let allPersonNames = hasShureOverview ? Self.personNames(in: tabs) : []

        DashboardTileEditView(
            tileID: tileValue.id,
            tileHeightPoints: tileHeightPoints,
            isMultiTileEdit: isMultiTileEdit,
            mixedFormatting: mixedFormatting,
            canResetStyle: canResetStyle,
            hasDefaultStyle: defaultTileStyle != nil,
            isDefaultStyle: isDefaultStyle,
            initialBorder: tileValue.border,
            initialGlow: tileValue.glow,
            onSaveTileOutline: { border, glow, changed in
                let name = changed == [\DashboardTileModel.glow] ? "Edit Tile Glow" : "Edit Tile Border"
                commitFormattingEdit(name, changed: changed, toSelection: isMultiTileEdit) { tile in
                    tile.border = border
                    tile.glow = glow
                }
            },
            initialCollapse: tileValue.collapse,
            onSaveCollapse: { collapse in
                commitTileEdit("Change Tile Collapse", toSelection: isMultiTileEdit) { $0.collapse = collapse }
            },
            initialTitleStyle: tileValue.titleStyle,
            onSaveTileTitleStyle: { style, changed in
                commitFormattingEdit("Edit Tile Name Style", changed: changed, toSelection: isMultiTileEdit) { tile in
                    tile.titleStyle = style
                }
            },
            // "Tile 3" for an unnamed tile, matching the Overview.
            tileName: TileEditorCopy.displayName(
                tileName: tileValue.name,
                index: tabs.indices.contains(selectedTabIndex)
                    ? tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == tileValue.id })
                    : nil
            ),
            tileRawName: tileValue.name,
            onRenameTile: { tileID, name in
                // The tile's own tab, not the selected one: switching tabs commits the
                // typed name after the other tab is already selected.
                let selectedTabID = tabs.indices.contains(selectedTabIndex) ? tabs[selectedTabIndex].id : nil
                guard let tabID = DashboardTabIdentityMutation.tabID(containingTile: tileID, preferring: selectedTabID, in: tabs),
                      let renamed = DashboardTabIdentityMutation.renamedTile(tileID, tabID: tabID, to: name, in: tabs) else { return }
                pushUndoSnapshot("Rename Tile")
                DashboardTabIdentityMutation.replaceTile(renamed, tabID: tabID, tileID: tileID, in: &tabs)
                markUnsavedAndScheduleSave()
            },
            selectedTileCount: selectedTileIDs.count,
            initialPerson: initialPerson,
            hasPCORundown: hasPCORundown,
            hasShureWireless: hasShureWireless,
            initialBackgroundStyle: tileValue.backgroundStyle,
            initialBackgroundOpacity: tileValue.backgroundOpacity,
            initialCornerRadius: tileValue.cornerRadius,
            initialBackgroundColor: tileValue.backgroundCustomColor,
            initialBackgroundGradient: tileValue.backgroundGradient,
            initialModuleLayout: tileValue.moduleLayout,
            initialShureSelection: tileValue.shureSelectedChannel,
            modules: tileValue.modules ?? [],
            sharedRosters: sharedRosters,
            pendingModuleCatalogTileID: $pendingModuleCatalogTileID,
            pendingFirstModuleSelectTileID: $pendingFirstModuleSelectTileID,
            pendingModuleSelectID: $pendingModuleSelectID,

            onMoveModule: { moduleID, newIndex in
                pushUndoSnapshot("Reorder Modules")

                var tile = tileBinding.wrappedValue
                guard var modules = tile.modules else { return }

                modules.sort { $0.order < $1.order }

                guard let oldIndex = modules.firstIndex(where: { $0.id == moduleID }) else {
                    return
                }

                let clampedIndex = max(0, min(newIndex, modules.count - 1))
                let moved = modules.remove(at: oldIndex)
                modules.insert(moved, at: clampedIndex)

                for idx in modules.indices {
                    modules[idx].order = idx
                }

                tile.modules = modules
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onAddModule: { kind in
                pushUndoSnapshot("Add Module")
                var tile = tileBinding.wrappedValue
                var modules = tile.modules ?? []
                let nextOrder = (modules.map { $0.order }.max() ?? -1) + 1
                modules.append(DashboardModuleModel.newModule(kind: kind, order: nextOrder))
                tile.modules = modules
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onRemoveModule: { moduleID in
                pushUndoSnapshot("Remove Module")
                var tile = tileBinding.wrappedValue
                guard var modules = tile.modules else { return }
                modules.removeAll { $0.id == moduleID }
                tile.modules = modules.isEmpty ? nil : modules
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onDuplicateModule: { moduleID in
                pushUndoSnapshot("Duplicate Module")
                var tile = tileBinding.wrappedValue
                guard var modules = tile.modules else { return }

                modules.sort { $0.order < $1.order }

                guard let sourceIndex = modules.firstIndex(where: { $0.id == moduleID }) else {
                    return
                }

                let copy = modules[sourceIndex].duplicated()

                let insertIndex = min(sourceIndex + 1, modules.count)
                modules.insert(copy, at: insertIndex)

                for idx in modules.indices {
                    modules[idx].order = idx
                }

                tile.modules = modules
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onUpdateTextModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Text")) { module in
                    module.kind = .text(updatedModel)
                }
            },

            onUpdateImageModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Image")) { module in
                    module.kind = .image(updatedModel)
                }
            },

            onUpdateDocumentModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Document")) { module in
                    module.kind = .document(updatedModel)
                }
            },

            onUpdateNDIModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("NDI")) { module in
                    module.kind = .ndi(updatedModel)
                }
            },

            onUpdateWebpageModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Webpage")) { module in
                    module.kind = .webpage(updatedModel)
                }
            },

            onUpdateYouTubeStreamMonitorModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("YouTube Stream Monitor")) { module in
                    module.kind = .youtubeStreamMonitor(updatedModel)
                }
            },

            onUpdateButtonModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Button")) { module in
                    module.kind = .button(updatedModel)
                }
            },

            onUpdateRosterPickerModule: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Picker")) { module in
                    module.kind = .rosterPicker(updatedModel)
                }
            },

            onUpdateSeparator: { moduleID, updatedModel in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Separator")) { module in
                    module.kind = .separator(updatedModel)
                }
            },
            onOpenPCOTabSettings: onOpenPCOTabSettings,

            onUpdateTimeModuleConfig: { moduleID, config in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Time")) { module in
                    module.timeConfig = config
                }
            },

            onUpdateTimecodeModuleConfig: { moduleID, config in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Timecode")) { module in
                    module.timecodeConfig = config
                }
            },

            onUpdateDAWTransportModuleConfig: { moduleID, config in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("DAW Transport")) { module in
                    module.dawTransportConfig = config
                }
            },

            onUpdateModulePadding: { moduleID, top, bottom in
                guard tileBinding.wrappedValue.modules?.contains(where: { $0.id == moduleID }) == true else { return }
                commitTileEdit("Edit Space Above and Below", toSelection: false) { tile in
                    guard let idx = tile.modules?.firstIndex(where: { $0.id == moduleID }) else { return }
                    if let top = top { tile.modules?[idx].paddingTop = top }
                    if let bottom = bottom { tile.modules?[idx].paddingBottom = bottom }
                }
            },

            onUpdateModuleScale: { moduleID, scale in
                guard tileBinding.wrappedValue.modules?.contains(where: { $0.id == moduleID }) == true else { return }
                commitTileEdit("Edit Module Height", toSelection: false) { tile in
                    guard let mIdx = tile.modules?.firstIndex(where: { $0.id == moduleID }) else { return }
                    // Height is in points; nil means Auto.
                    tile.modules?[mIdx].moduleHeightPoints = scale
                    // Clear legacy scale so height points are the sole driver.
                    tile.modules?[mIdx].moduleScale = nil
                }
            },

            tab: tabBinding,

            onSavePerson: { updatedPerson in
                guard let updated = updatedPerson else { return }

                pushUndoSnapshot("Edit Person")
                var tile = tileBinding.wrappedValue

                if var modules = tile.modules {
                    for idx in modules.indices {
                        switch modules[idx].kind {
                        case .person:
                            modules[idx].kind = .person(updated)
                        default:
                            break
                        }
                    }
                    tile.modules = modules
                }

                switch tile.kind {
                case .person:
                    tile.kind = .person(updated)
                default:
                    break
                }

                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onSaveTileAppearance: { style, opacity, radius, color, gradient, changed in
                commitFormattingEdit("Edit Tile Appearance", changed: changed, toSelection: isMultiTileEdit) { tile in
                    tile.backgroundStyle = style
                    tile.backgroundOpacity = opacity
                    tile.cornerRadius = radius
                    tile.backgroundCustomColor = color
                    tile.backgroundGradient = gradient
                }
            },

            onPreviewTileAppearance: { style, opacity, radius, color, gradient in
                if isMultiTileEdit {
                    guard tabs.indices.contains(selectedTabIndex) else { return }
                    for id in selectedTileIDs {
                        if let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) {
                            tabs[selectedTabIndex].tiles[idx].backgroundStyle = style
                            tabs[selectedTabIndex].tiles[idx].backgroundOpacity = opacity
                            tabs[selectedTabIndex].tiles[idx].cornerRadius = radius
                            tabs[selectedTabIndex].tiles[idx].backgroundCustomColor = color
                            tabs[selectedTabIndex].tiles[idx].backgroundGradient = gradient
                        }
                    }
                } else {
                    var tile = tileBinding.wrappedValue
                    tile.backgroundStyle = style
                    tile.backgroundOpacity = opacity
                    tile.cornerRadius = radius
                    tile.backgroundCustomColor = color
                    tile.backgroundGradient = gradient
                    tileBinding.wrappedValue = tile
                }
            },

            initialTileContentPadding: tileValue.resolvedContentPadding,
            initialTileModuleSpacing: tileValue.resolvedModuleSpacing,

            onPreviewTileContentPadding: { padding in
                if isMultiTileEdit {
                    guard tabs.indices.contains(selectedTabIndex) else { return }
                    for id in selectedTileIDs {
                        if let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) {
                            tabs[selectedTabIndex].tiles[idx].contentPadding = padding
                        }
                    }
                } else {
                    var tile = tileBinding.wrappedValue
                    tile.contentPadding = padding
                    tileBinding.wrappedValue = tile
                }
            },

            onSaveTileSpacing: { edges, gap, changed in
                commitFormattingEdit("Edit Tile Spacing", changed: changed, toSelection: isMultiTileEdit) { tile in
                    tile.contentPadding = edges
                    tile.moduleSpacing = gap
                }
            },

            onFitModuleHeights: { heights in
                guard !heights.isEmpty else { return }
                commitTileEdit("Fit Modules to Tile", toSelection: false) { tile in
                    guard var modules = tile.modules else { return }
                    for idx in modules.indices {
                        if let height = heights[modules[idx].id] {
                            modules[idx].moduleHeightPoints = height
                            modules[idx].moduleScale = nil
                        }
                    }
                    tile.modules = modules
                }
            },

            onSaveModuleLayout: { layout in
                pushUndoSnapshot("Edit Module Layout")

                if isMultiTileEdit {
                    guard tabs.indices.contains(selectedTabIndex) else { return }
                    for id in selectedTileIDs {
                        if let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) {
                            tabs[selectedTabIndex].tiles[idx].moduleLayout = layout
                        }
                    }
                } else {
                    var tile = tileBinding.wrappedValue
                    tile.moduleLayout = layout
                    tileBinding.wrappedValue = tile
                }

                markUnsavedAndScheduleSave()
            },

            onSaveShureSelection: { selection in
                pushUndoSnapshot("Edit Shure Selection")
                var tile = tileBinding.wrappedValue
                tile.shureSelectedChannel = selection
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },

            onDismiss: {
                editingTileID = nil
                isInspectorVisible = false
                clearEditFocusOffsetsX()
            },

            onPreviewTextFormatting: { size, weight, color, caps, justification, verticalAlignment in
                if isMultiTileEdit {
                    guard tabs.indices.contains(selectedTabIndex) else { return }
                    for id in selectedTileIDs {
                        if let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) {
                            tabs[selectedTabIndex].tiles[idx].textFontSize = size
                            tabs[selectedTabIndex].tiles[idx].textFontWeight = weight
                            tabs[selectedTabIndex].tiles[idx].textColor = color
                            tabs[selectedTabIndex].tiles[idx].textCapitalization = caps
                            tabs[selectedTabIndex].tiles[idx].textJustification = justification
                            tabs[selectedTabIndex].tiles[idx].textVerticalAlignment = verticalAlignment
                        }
                    }
                } else {
                    var tile = tileBinding.wrappedValue
                    tile.textFontSize = size
                    tile.textFontWeight = weight
                    tile.textColor = color
                    tile.textCapitalization = caps
                    tile.textJustification = justification
                    tile.textVerticalAlignment = verticalAlignment
                    tileBinding.wrappedValue = tile
                }
            },

            initialTextFontSize: tileValue.textFontSize,
            initialTextFontWeight: tileValue.textFontWeight,
            initialTextColor: tileValue.textColor,
            initialTextCapitalization: tileValue.textCapitalization,
            initialTextJustification: tileValue.textJustification,
            initialTextVerticalAlignment: tileValue.textVerticalAlignment,

            onSaveTextFormatting: { size, weight, color, caps, justification, verticalAlignment, changed in
                commitFormattingEdit("Edit Text Formatting", changed: changed, toSelection: isMultiTileEdit) { tile in
                    tile.textFontSize = size
                    tile.textFontWeight = weight
                    tile.textColor = color
                    tile.textCapitalization = caps
                    tile.textJustification = justification
                    tile.textVerticalAlignment = verticalAlignment
                }
            },

            initialTileSizeWidthText: initialTileSizeWidthSnapshot,
            initialTileSizeHeightText: initialTileSizeHeightSnapshot,
            defaultTileSize: defaultTileSize,
            currentTileSize: DashboardTileMetrics.effectiveSize(
                for: tileValue,
                defaultTileSize: defaultTileSize
            ),
            initialTileSize: initialTileSizeSnapshot,
            onBeginTileSizeEdit: {
                pushUndoSnapshot("Resize Tile")
            },
            onUpdateTileSizeLive: { widthInput, heightInput in
                let selectedIDs = selectedTileIDs.contains(tileValue.id) ? selectedTileIDs : [tileValue.id]
                for id in selectedIDs {
                    guard let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) else { continue }
                    let currentSize = DashboardTileMetrics.effectiveSize(
                        for: tabs[selectedTabIndex].tiles[idx],
                        defaultTileSize: defaultTileSize
                    )
                    let rawWidth = widthInput ?? Double(currentSize.width)
                    let rawHeight = heightInput ?? Double(currentSize.height)

                    let clampedWidth = max(44, rawWidth)
                    let clampedHeight = max(44, rawHeight)

                    tabs[selectedTabIndex].tiles[idx].size = CGSize(width: clampedWidth, height: clampedHeight)
                }

                markUnsavedAndScheduleSave()
            },

            onContinuousEditChanged: { isEditing in
                if isEditing {
                    undoCoalescing.coalescer.beginContinuousEdit()
                } else {
                    undoCoalescing.coalescer.endContinuousEdit()
                }
            },

            onUpdatePCOModuleConfig: { moduleID, newConfig in
                commitModuleEdit(moduleID, TileEditorCopy.moduleSettingsActionName("Planning Center")) { module in
                    module.pcoConfig = newConfig
                }
            },

            onUpdateShureModuleConfig: { moduleID, newConfig in
                let actionName = TileEditorCopy.moduleSettingsActionName("Shure")
                commitTileEdit(
                    actionName,
                    coalescingKey: InspectorUndoCoalescer.moduleKey(actionName: actionName, moduleID: moduleID),
                    toSelection: false
                ) { tile in
                    guard let moduleIndex = tile.modules?.firstIndex(where: { $0.id == moduleID }) else { return }

                    // Update the per-module Shure configuration.
                    tile.modules?[moduleIndex].shureConfig = newConfig

                    // Keep tile-level Shure properties in sync for backward compatibility.
                    tile.shureSelectedChannel = newConfig.selectedChannel
                    tile.shureShowDeviceName = newConfig.showDeviceName
                    tile.shureShowChannelName = newConfig.showChannelName
                    tile.shureShowIPPort = newConfig.showIPPort
                    tile.shureShowFrequency = newConfig.showFrequency
                    tile.shureShowBattery = newConfig.showBattery
                    tile.shureShowRFStrength = newConfig.showRFStrength
                }
            },

            onCommitModuleChange: { moduleID, actionName, change in
                commitModuleEdit(moduleID, actionName, change)
            },

            onSuppressUndoRegistration: { duration in
                undoCoalescing.coalescer.suppressRegistrations(until: Date().addingTimeInterval(duration))
            },

            initialShowsTitle: tileValue.showsTitle,

            onSaveShowsTitle: { newValue in
                pushUndoSnapshot("Toggle Tile Title")

                if isMultiTileEdit {
                    guard tabs.indices.contains(selectedTabIndex) else { return }
                    for id in selectedTileIDs {
                        if let idx = tabs[selectedTabIndex].tiles.firstIndex(where: { $0.id == id }) {
                            tabs[selectedTabIndex].tiles[idx].showsTitle = newValue
                        }
                    }
                } else {
                    var tile = tileBinding.wrappedValue
                    tile.showsTitle = newValue
                    tileBinding.wrappedValue = tile
                }

                markUnsavedAndScheduleSave()
            },

            initialShureShowDeviceName: tileValue.shureShowDeviceName,
            initialShureShowChannelName: tileValue.shureShowChannelName,
            initialShureShowIPPort: tileValue.shureShowIPPort,
            initialShureShowFrequency: tileValue.shureShowFrequency,
            initialShureShowBattery: tileValue.shureShowBattery,
            initialShureShowRFStrength: tileValue.shureShowRFStrength,

            onSaveShureDisplayOptions: { showDevice, showChannel, showIP, showFreq, showBatt, showRF in
                pushUndoSnapshot("Update Shure Display Options")
                var tile = tileBinding.wrappedValue
                tile.shureShowDeviceName = showDevice
                tile.shureShowChannelName = showChannel
                tile.shureShowIPPort = showIP
                tile.shureShowFrequency = showFreq
                tile.shureShowBattery = showBatt
                tile.shureShowRFStrength = showRF
                tileBinding.wrappedValue = tile
                markUnsavedAndScheduleSave()
            },
            allPersonNames: allPersonNames
        )
        .onAppear {
            captureInitialTileSizeSnapshot(tileValue: tileValue)
        }
        .onChange(of: editingTileID, initial: false) { _, _ in
            captureInitialTileSizeSnapshot(tileValue: tileValue)
        }
        // After an undo/redo the step being coalesced is gone; the next edit must open a new one.
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidUndoChange)) { note in
            guard let manager = note.object as? UndoManager, manager === undoManager else { return }
            undoCoalescing.coalescer.reset()
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSUndoManagerDidRedoChange)) { note in
            guard let manager = note.object as? UndoManager, manager === undoManager else { return }
            undoCoalescing.coalescer.reset()
        }
        .tutorialAnchor("root.inspector")
        .frame(width: inspectorPanelWidth)
        .padding(.trailing, 12)
#if os(iOS)
        // iPad should stay dark in our app. This sets the panel's own appearance:
        // `.preferredColorScheme` only asks the window, and the app root's Appearance
        // setting overrides that ask (at System it cancels it), so the panel went
        // light on a light-mode iPad.
        .environment(\.colorScheme, .dark)
#endif
    }

    /// Applies `change` to the edited tile (or every selected tile), registering an
    /// undo step only when something actually changes and the change doesn't fold
    /// into the current one (see `InspectorUndoCoalescer`).
    /// Every person name on any tile in `tabs`, from Person tiles and Person modules,
    /// trimmed, without blanks or repeats, in document order.
    static func personNames(in tabs: [DashboardTab]) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        func add(_ raw: String) {
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, seen.insert(name).inserted { names.append(name) }
        }
        for tab in tabs {
            for tile in tab.tiles {
                if case .person(let model) = tile.kind { add(model.name) }
                for module in tile.modules ?? [] {
                    if case .person(let model) = module.kind { add(model.name) }
                }
            }
        }
        return names
    }

    private func commitTileEdit(
        _ actionName: String,
        coalescingKey: String? = nil,
        toSelection: Bool,
        _ change: (inout DashboardTileModel) -> Void
    ) {
        if toSelection {
            guard tabs.indices.contains(selectedTabIndex) else { return }
            var tab = tabs[selectedTabIndex]
            for idx in tab.tiles.indices where selectedTileIDs.contains(tab.tiles[idx].id) {
                change(&tab.tiles[idx])
            }
            guard tab != tabs[selectedTabIndex] else { return }
            registerUndoIfNeeded(actionName, coalescingKey: coalescingKey)
            tabs[selectedTabIndex] = tab
        } else {
            var tile = tileBinding.wrappedValue
            change(&tile)
            guard tile != tileBinding.wrappedValue else { return }
            registerUndoIfNeeded(actionName, coalescingKey: coalescingKey)
            tileBinding.wrappedValue = tile
        }
        markUnsavedAndScheduleSave()
    }

    /// A Formatting section's save. The inspector sends every value of the section, seeded
    /// from the one tile it shows; with several tiles selected, writing them all gave every
    /// tile that tile's values (changing opacity also copied its corner radius and colour).
    /// So copy only the fields the person changed (`changed`); one tile takes them all.
    private func commitFormattingEdit(
        _ actionName: String,
        changed: TileFieldSet,
        toSelection: Bool,
        _ change: (inout DashboardTileModel) -> Void
    ) {
        guard toSelection else {
            commitTileEdit(actionName, toSelection: false, change)
            return
        }
        var edited = tileBinding.wrappedValue
        change(&edited)
        commitTileEdit(actionName, toSelection: true) { tile in
            TileFieldEdit.copy(changed, from: edited, onto: &tile)
        }
    }

    /// Applies `change` to one module of the edited tile through the same coalescing
    /// undo path, so a drag or a burst of typing in its settings is one undo step.
    private func commitModuleEdit(
        _ moduleID: UUID,
        _ actionName: String,
        _ change: (inout DashboardModuleModel) -> Void
    ) {
        commitTileEdit(
            actionName,
            coalescingKey: InspectorUndoCoalescer.moduleKey(actionName: actionName, moduleID: moduleID),
            toSelection: false
        ) { tile in
            guard let idx = tile.modules?.firstIndex(where: { $0.id == moduleID }) else { return }
            change(&tile.modules![idx])
        }
    }

    private func registerUndoIfNeeded(_ actionName: String, coalescingKey: String? = nil) {
        guard undoCoalescing.coalescer.shouldRegisterUndo(actionName: coalescingKey ?? actionName) else { return }
        pushUndoSnapshot(actionName)
    }

    private func captureInitialTileSizeSnapshot(tileValue: DashboardTileModel) {
        guard tabs.indices.contains(selectedTabIndex) else {
            initialTileSizeWidthSnapshot = ""
            initialTileSizeHeightSnapshot = ""
            initialTileSizeSnapshot = nil
            return
        }

        let selectedIDs = selectedTileIDs.contains(tileValue.id) ? selectedTileIDs : [tileValue.id]
        let sizes = tabs[selectedTabIndex].tiles
            .filter { selectedIDs.contains($0.id) }
            .map { tile in
                DashboardTileMetrics.effectiveSize(
                    for: tile,
                    defaultTileSize: defaultTileSize
                )
            }
        let widths = Set(sizes.map { Int($0.width.rounded()) })
        let heights = Set(sizes.map { Int($0.height.rounded()) })

        if let first = sizes.first {
            let fallbackWidth = Int(first.width.rounded())
            let fallbackHeight = Int(first.height.rounded())
            // Sizes that differ start empty (shown as "Mixed"): an empty field leaves each
            // tile's own value, where the first tile's number would have been copied to all.
            initialTileSizeWidthSnapshot = widths.count == 1 ? String(widths.first ?? fallbackWidth) : ""
            initialTileSizeHeightSnapshot = heights.count == 1 ? String(heights.first ?? fallbackHeight) : ""

            if widths.count == 1, heights.count == 1,
               let width = widths.first, let height = heights.first {
                initialTileSizeSnapshot = CGSize(width: CGFloat(width), height: CGFloat(height))
            } else {
                initialTileSizeSnapshot = CGSize(width: CGFloat(fallbackWidth), height: CGFloat(fallbackHeight))
            }
        } else {
            initialTileSizeWidthSnapshot = ""
            initialTileSizeHeightSnapshot = ""
            initialTileSizeSnapshot = nil
        }
    }
}

/// Holds the inspector's `InspectorUndoCoalescer` by reference, so updating it
/// from edit callbacks doesn't invalidate the view.
private final class InspectorUndoCoalescingBox {
    var coalescer = InspectorUndoCoalescer()
}

extension View {
    /// Use on the content of a sheet or popover that opens from the inspector. On iPad the
    /// inspector is always dark, but a presentation's background follows the window (the
    /// Appearance setting), and for its first frame its content doesn't have the
    /// inspector's colours yet either: a light sheet that turns dark as it opens. This
    /// makes the presentation and its content dark from the first frame. It also gives
    /// the presentation a plain dark background: the system's default glass came out
    /// green-tinted over the inspector. On the Mac it changes nothing.
    @ViewBuilder
    func inspectorPresentationStaysDark() -> some View {
#if os(iOS)
        self
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            // iOS's dark secondarySystemBackground, fixed so it can't follow the window.
            .presentationBackground(Color(red: 28 / 255, green: 28 / 255, blue: 30 / 255))
#else
        self
#endif
    }
}

/// Tile fields a Formatting control changed, named by key path.
typealias TileFieldSet = Set<PartialKeyPath<DashboardTileModel>>

/// Which Formatting values differ between the selected tiles. Values are compared as the
/// inspector shows them: a setting left at its default (nil) matches the same value set
/// explicitly. The defaults here are the inspector's (`DashboardTileEditView` seeding).
struct TileFormattingMixedState: Equatable {
    var fields: TileFieldSet = []
    var isWidthMixed = false
    var isHeightMixed = false

    init() {}

    init(tiles: [DashboardTileModel], defaultTileSize: CGSize) {
        guard let first = tiles.first, tiles.count > 1 else { return }
        var mixed: TileFieldSet = []
        func check<V: Equatable>(_ keyPath: PartialKeyPath<DashboardTileModel>, _ value: (DashboardTileModel) -> V) {
            let shown = value(first)
            if tiles.dropFirst().contains(where: { value($0) != shown }) { mixed.insert(keyPath) }
        }
        check(\DashboardTileModel.backgroundOpacity) { $0.backgroundOpacity }
        check(\DashboardTileModel.cornerRadius) { $0.cornerRadius }
        // The colour as drawn: a custom colour, else the style's. Saving any appearance
        // change stores the style's colour as a custom one, so the two must compare equal.
        check(\DashboardTileModel.backgroundCustomColor) { tile in
            ShownColor(tile.backgroundCustomColor ?? CodableColor(tile.backgroundStyle.color))
        }
        check(\DashboardTileModel.backgroundGradient) { $0.backgroundGradient }
        check(\DashboardTileModel.showsTitle) { $0.showsTitle }
        check(\DashboardTileModel.collapse) { $0.collapse }
        check(\DashboardTileModel.border) { $0.border }
        check(\DashboardTileModel.glow) { $0.glow }
        // As drawn: no style is the default look.
        check(\DashboardTileModel.titleStyle) { $0.titleStyle ?? .standard }
        check(\DashboardTileModel.contentPadding) { $0.resolvedContentPadding }
        check(\DashboardTileModel.moduleSpacing) { $0.resolvedModuleSpacing }
        check(\DashboardTileModel.moduleLayout) { $0.moduleLayout }
        check(\DashboardTileModel.textFontSize) { $0.textFontSize ?? 24 }
        check(\DashboardTileModel.textFontWeight) { $0.textFontWeight ?? .semibold }
        check(\DashboardTileModel.textColor) { ShownColor($0.textColor ?? CodableColor(.white)) }
        check(\DashboardTileModel.textCapitalization) { $0.textCapitalization ?? .normal }
        check(\DashboardTileModel.textJustification) { $0.textJustification ?? .leading }
        check(\DashboardTileModel.textVerticalAlignment) { $0.textVerticalAlignment ?? .top }
        fields = mixed

        let sizes = tiles.map { DashboardTileMetrics.effectiveSize(for: $0, defaultTileSize: defaultTileSize) }
        isWidthMixed = Set(sizes.map { Int($0.width.rounded()) }).count > 1
        isHeightMixed = Set(sizes.map { Int($0.height.rounded()) }).count > 1
    }

    func contains(_ keyPath: PartialKeyPath<DashboardTileModel>) -> Bool {
        fields.contains(keyPath)
    }

    /// A colour rounded to what can be seen, so conversion noise doesn't read as Mixed.
    private struct ShownColor: Equatable {
        let components: [Int]

        init(_ color: CodableColor) {
            components = [color.red, color.green, color.blue, color.alpha].map { Int(($0 * 255).rounded()) }
        }
    }
}

/// The tile fields the Formatting controls write, for copying only the changed ones onto
/// the other selected tiles (see `commitFormattingEdit`).
enum TileFieldEdit {
    private struct Field {
        let keyPath: PartialKeyPath<DashboardTileModel>
        let copy: (DashboardTileModel, inout DashboardTileModel) -> Void

        static func value<V>(_ keyPath: WritableKeyPath<DashboardTileModel, V>) -> Field {
            Field(keyPath: keyPath, copy: { source, tile in tile[keyPath: keyPath] = source[keyPath: keyPath] })
        }
    }

    private static let fields: [Field] = [
        .value(\.backgroundStyle), .value(\.backgroundOpacity), .value(\.cornerRadius),
        .value(\.backgroundCustomColor), .value(\.backgroundGradient),
        .value(\.border), .value(\.glow), .value(\.titleStyle),
        .value(\.contentPadding), .value(\.moduleSpacing),
        .value(\.textFontSize), .value(\.textFontWeight), .value(\.textColor),
        .value(\.textCapitalization), .value(\.textJustification), .value(\.textVerticalAlignment)
    ]

    /// Copies each field in `changed` from `source` onto `tile`.
    static func copy(_ changed: TileFieldSet, from source: DashboardTileModel, onto tile: inout DashboardTileModel) {
        for field in fields where changed.contains(field.keyPath) {
            field.copy(source, &tile)
        }
    }
}
