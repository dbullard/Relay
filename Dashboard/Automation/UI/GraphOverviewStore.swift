//
//  GraphOverviewStore.swift
//  Relay Dashboard
//
//  Carries the Automation view's node list to the overview panel, and the panel's
//  requests back. The node list lives in `GraphDashboardView`'s private state; the
//  panel belongs to `DashboardRootView`. One store per dashboard window.
//

import Combine
import Foundation

/// Something the overview panel asks the graph to do. Each carries the tab it was
/// made for, so a request from a stale panel can't act on another tab's graph.
enum GraphOverviewCommand: Equatable {
    /// Select the nodes. `reveal` also centres the view on the first one.
    case select(nodeIds: Set<UUID>, reveal: Bool, tabId: UUID)
    case setHidden(nodeIds: Set<UUID>, hidden: Bool, tabId: UUID)
    case delete(nodeIds: Set<UUID>, tabId: UUID)

    var tabId: UUID {
        switch self {
        case .select(_, _, let tabId), .setHidden(_, _, let tabId), .delete(_, let tabId):
            return tabId
        }
    }
}

@MainActor
final class GraphOverviewStore: ObservableObject {
    /// The node list. Nil until a graph has published one (or when no graph is showing).
    @Published private(set) var snapshot: GraphNodeOverview.Snapshot?
    /// The graph's selected nodes, so the panel highlights the same rows.
    @Published private(set) var selectedNodeIds: Set<UUID> = []

    /// True while the panel shows nodes. The graph only builds the list then.
    @Published var isNodeListVisible: Bool = false

    let commands = PassthroughSubject<GraphOverviewCommand, Never>()

    func publish(_ newSnapshot: GraphNodeOverview.Snapshot?) {
        // The graph republishes on every relevant change; only a real change redraws the panel.
        guard snapshot != newSnapshot else { return }
        snapshot = newSnapshot
    }

    func publishSelection(_ ids: Set<UUID>) {
        guard selectedNodeIds != ids else { return }
        selectedNodeIds = ids
    }

    func send(_ command: GraphOverviewCommand) {
        commands.send(command)
    }
}
