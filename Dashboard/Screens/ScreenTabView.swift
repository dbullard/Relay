//
//  ScreenTabView.swift
//  Relay
//
//  A tab drawn full screen on another display: its canvas fitted to the display with its
//  proportions kept, centered on black. Tiles are always live; taps work as in Live Mode
//  through the screen's coordinator, and nothing can be edited.
//

#if os(macOS)
import SwiftUI

struct ScreenTabView: View {
    @ObservedObject var feed: ScreenTabFeed
    let actions: DashboardCanvasActionCoordinator
    let foldState: TileFoldState

    @State private var interactionSession = DashboardTileInteractionSession()

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color.black
                if let tab = feed.tab {
                    let canvas = tab.canvasSize ?? feed.context.defaultCanvasSize
                    let scale = Self.fitScale(canvas: canvas, in: proxy.size)
                    canvasView(tab: tab, canvas: canvas)
                        .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
                        .scaleEffect(scale, anchor: .topLeading)
                        .frame(width: canvas.width * scale, height: canvas.height * scale, alignment: .topLeading)
                        .clipped()
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .overlay(alignment: .bottomTrailing) {
                if feed.mainIsInEditMode {
                    Text("Edit mode on main screen")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.black.opacity(0.6)))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
        }
        .ignoresSafeArea()
        .environment(\.dashboardScreenID, feed.screenID)
    }

    /// The largest scale that fits `canvas` inside `available`, proportions kept.
    static func fitScale(canvas: CGSize, in available: CGSize) -> CGFloat {
        guard canvas.width > 0, canvas.height > 0, available.width > 0, available.height > 0 else { return 1 }
        return min(available.width / canvas.width, available.height / canvas.height)
    }

    private func canvasView(tab: DashboardTab, canvas: CGSize) -> some View {
        DashboardTileCanvas(
            interactionSession: interactionSession,
            tab: tab,
            selectedTileIDs: .constant([]),
            editingTileID: .constant(nil),
            isInspectorVisible: .constant(false),
            pendingFirstModuleSelectTileID: .constant(nil),
            isDraggingTilesOnCanvas: .constant(false),
            selectionSource: .constant(.canvas),
            groupSelectionColor: .constant(nil),
            sharedRosters: feed.context.sharedRosters,
            isLiveMode: true,
            liveModeReloadToken: Self.reloadToken,
            allowTileOverlap: feed.context.allowTileOverlap,
            snapToGridEnabled: false,
            canvasSize: canvas,
            canvasGuides: [],
            showGuidesEnabled: false,
            gridSizeSetting: feed.context.gridSize,
            showGridEnabled: false,
            gridLineOpacity: 0,
            isPCORefreshing: false,
            viewportZoom: 1,
            defaultTileSize: feed.context.defaultTileSize,
            disableDragging: true,
            actions: actions,
            foldState: foldState
        )
    }

    /// Fixed, so tiles aren't rebuilt on every redraw.
    private static let reloadToken = UUID()
}
#endif
