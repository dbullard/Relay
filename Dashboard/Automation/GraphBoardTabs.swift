import Foundation

/// A tab whose tiles give nodes on the dashboard's automation board.
struct GraphBoardTab: Equatable {
    let id: UUID
    let name: String
    let tiles: [DashboardTileModel]
}

/// A dashboard has one automation board, shared by its tabs. Nodes that come from tiles
/// (Word Trigger, dB Threshold, Time, People, ...) appear for every tab, each labelled with
/// the tab it comes from. Tabs synced from another computer and mirrored LAN tabs aren't
/// on it: their automation belongs to the computer they come from.
enum GraphBoardTabs {

    static func isOnSharedBoard(_ tab: DashboardTab) -> Bool {
        tab.automationMode == .universal
            && tab.lanMirrorShareId == nil
            && (tab.syncGroupID == nil || tab.syncIsOwner)
    }

    /// The board's tabs other than the selected one, in tab order. Empty when the selected
    /// tab keeps automation of its own (a tab synced from another computer).
    static func others(in tabs: [DashboardTab], selectedTabId: UUID) -> [GraphBoardTab] {
        if let selected = tabs.first(where: { $0.id == selectedTabId }), !isOnSharedBoard(selected) {
            return []
        }
        return tabs
            .filter { $0.id != selectedTabId && isOnSharedBoard($0) }
            .map { GraphBoardTab(id: $0.id, name: $0.name, tiles: $0.tiles) }
    }

    /// The tab whose Word Trigger node (from its Live Transcription tile) holds the rules that
    /// standalone Word Trigger nodes share: the first board tab with a Live Transcription
    /// tile, so it's the same node whichever tab is selected. Else the selected tab.
    static func wordTriggerConfigTabId(in tabs: [DashboardTab], selectedTabId: UUID) -> UUID {
        guard let selected = tabs.first(where: { $0.id == selectedTabId }), isOnSharedBoard(selected) else {
            return selectedTabId
        }
        let first = tabs.first { tab in
            isOnSharedBoard(tab) && tab.tiles.contains { tile in
                (tile.modules ?? []).contains { module in
                    if case .liveTranscription = module.kind { return true }
                    return false
                }
            }
        }
        return first?.id ?? selectedTabId
    }

    /// The shared graph with a Button trigger node for every canvas Button on the tabs that
    /// share it, and none for Buttons that are gone. Nil when nothing needs to change.
    static func reconciledButtonTriggers(tabs: [DashboardTab], universalGraph: DashboardGraph?) -> DashboardGraph? {
        var buttonIds: Set<UUID> = []
        for tab in tabs where tab.automationMode == .universal {
            buttonIds.formUnion(tab.currentButtonModuleIds())
        }
        if buttonIds.isEmpty && universalGraph == nil { return nil }
        var graph = universalGraph ?? DashboardGraph()
        guard graph.reconcileButtonTriggerNodes(buttonModuleIds: buttonIds) else { return nil }
        return graph
    }
}
