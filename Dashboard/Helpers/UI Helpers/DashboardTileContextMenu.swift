import SwiftUI

struct DashboardTileContextMenu: View {
    let tile: DashboardTileModel
    let isEmptyTile: Bool
    let isLiveMode: Bool
    let gridSize: CGFloat
    let selectedTileIDs: Set<UUID>
    let onEditRequested: (Bool) -> Void
    let onDelete: () -> Void

    /// Tiles the menu acts on: the selection when this tile is part of it, otherwise just
    /// this tile (right-clicking a tile doesn't change the selection).
    private var targetTileIDs: Set<UUID> {
        selectedTileIDs.contains(tile.id) ? selectedTileIDs : [tile.id]
    }

    var body: some View {
        let targetCount = DashboardMenuTitles.targetTileCount(tileID: tile.id, selectedTileIDs: selectedTileIDs)

        if !isEmptyTile {
            Button {
                onEditRequested(false)
            } label: {
                Label(DashboardMenuTitles.editTiles(count: targetCount), systemImage: "slider.horizontal.3")
            }
        }

        if !isLiveMode && targetCount == 1 {
            Button {
                NotificationCenter.default.post(name: .renameTileRequested, object: tile.id)
            } label: {
                Label("Rename Tile…", systemImage: "pencil")
            }
        }

        if !isLiveMode {
            if !isEmptyTile {
                Divider()
            }

            Button {
                NotificationCenter.default.post(
                    name: .dashboardTileClipboardRequested,
                    object: DashboardTileClipboardRequest(command: .cut, tileIDs: targetTileIDs)
                )
            } label: {
                Label("Cut", systemImage: "scissors")
            }

            Button {
                NotificationCenter.default.post(
                    name: .dashboardTileClipboardRequested,
                    object: DashboardTileClipboardRequest(command: .copy, tileIDs: targetTileIDs)
                )
            } label: {
                Label("Copy", systemImage: "doc.on.doc")
            }

            // Copy Style takes one tile's look; Paste Style gives it to this menu's tiles.
            if targetCount == 1 {
                Button {
                    NotificationCenter.default.post(name: .copyTileStyleRequested, object: tile.id)
                } label: {
                    Label("Copy Style", systemImage: "paintbrush")
                }
            }

            DashboardPasteMenuItem(
                title: DashboardMenuTitles.pasteStyle(count: targetCount),
                systemImage: "paintbrush.pointed",
                isAvailable: { DashboardClipboard.hasTileStyle }
            ) {
                NotificationCenter.default.post(name: .pasteTileStyleRequested, object: targetTileIDs)
            }

            Button {
                NotificationCenter.default.post(name: .resetTileStyleRequested, object: targetTileIDs)
            } label: {
                Label(DashboardMenuTitles.resetStyle(count: targetCount), systemImage: "arrow.counterclockwise")
            }

            if targetCount == 1 {
                Button {
                    NotificationCenter.default.post(name: .setDefaultTileStyleRequested, object: tile.id)
                } label: {
                    Label("Set as Default Style", systemImage: "star")
                }
            }

            Button {
                // Same path as Edit ▸ Duplicate (⌘D), so copies land in a free spot beside
                // the originals; this menu's targets, since right-clicking keeps the selection.
                NotificationCenter.default.post(name: .duplicateTileRequested, object: targetTileIDs)
            } label: {
                Label(DashboardMenuTitles.duplicateTiles(count: targetCount), systemImage: "square.on.square")
            }

            if targetCount >= 2 {
                Button {
                    NotificationCenter.default.post(name: .createTileGroupRequested, object: nil)
                } label: {
                    DashboardSymbolLabel(DashboardMenuTitles.groupTiles(count: targetCount), preferred: "square.grid.2x2")
                }
            }

            Button {
                NotificationCenter.default.post(name: .dashboardHideTilesRequested, object: targetTileIDs)
            } label: {
                Label("Hide", systemImage: "eye.slash")
            }

            Divider()

            Menu {
                arrangeItems(targetCount: targetCount)
            } label: {
                Label("Arrange", systemImage: "rectangle.3.group")
            }

            Divider()
        }

        Button(role: .destructive) {
            onDelete()
        } label: {
            Label(DashboardMenuTitles.deleteTiles(count: targetCount), systemImage: "trash")
        }
    }

    /// Edit ▸ Arrange, for the tiles this menu acts on. Align, Match Size and Distribute
    /// need two or more, which means this tile is in the selection and they act on it.
    @ViewBuilder
    private func arrangeItems(targetCount: Int) -> some View {
        let canArrangeGroup = targetCount >= 2

        Menu("Align") {
            ForEach(ArrangeAlignment.allCases, id: \.self) { alignment in
                Button(alignment.title) {
                    NotificationCenter.default.post(name: .dashboardAlignSelectionRequested, object: alignment)
                }
                if alignment == .right {
                    Divider()
                }
            }
        }
        .disabled(!canArrangeGroup)

        Menu("Match Size") {
            ForEach(ArrangeMatchDimension.allCases, id: \.self) { dimension in
                Button(dimension.title) {
                    NotificationCenter.default.post(name: .dashboardMatchTileSizeRequested, object: dimension)
                }
            }
        }
        .disabled(!canArrangeGroup)

        Divider()

        Button("Distribute Horizontally") {
            NotificationCenter.default.post(name: .dashboardDistributeSelectedTilesRequested, object: DistributeAxis.horizontal)
        }
        .disabled(!canArrangeGroup)

        Button("Distribute Vertically") {
            NotificationCenter.default.post(name: .dashboardDistributeSelectedTilesRequested, object: DistributeAxis.vertical)
        }
        .disabled(!canArrangeGroup)

        Button("Fill Horizontally") {
            NotificationCenter.default.post(name: .dashboardFillSelectedTilesRequested, object: DistributeAxis.horizontal)
        }
        .disabled(!canArrangeGroup)

        Button("Fill Vertically") {
            NotificationCenter.default.post(name: .dashboardFillSelectedTilesRequested, object: DistributeAxis.vertical)
        }
        .disabled(!canArrangeGroup)

        if gridSize > 0 {
            Divider()

            Button("Align to Grid") {
                NotificationCenter.default.post(name: .dashboardAlignSelectedTilesToGridRequested, object: targetTileIDs)
            }

            Button("Resolve Overlaps") {
                NotificationCenter.default.post(name: .dashboardResolveTileOverlapsRequested, object: targetTileIDs)
            }
        }
    }
}
