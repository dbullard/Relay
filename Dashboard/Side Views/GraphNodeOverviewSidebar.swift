//
//  GraphNodeOverviewSidebar.swift
//  Relay Dashboard
//
//  The overview panel in Automation view: every node in the tab's graph, what it's
//  connected to, and which ones need attention. Selecting a row selects the node in the
//  graph and centres the view on it.
//

import SwiftUI

struct GraphNodeOverviewSidebar: View {
    let tabID: UUID
    @ObservedObject var store: GraphOverviewStore
    let isLiveMode: Bool
    let onCollapseSidebar: () -> Void

    @State private var searchText: String = ""

    var body: some View {
        List(selection: selectionBinding) {
            OverviewSidebarSearchHeader(
                placeholder: "Search nodes",
                searchText: $searchText,
                onCollapse: onCollapseSidebar
            )

            if let snapshot = currentSnapshot {
                let sections = GraphNodeOverview.filter(snapshot.sections, query: searchText)
                if snapshot.rows.isEmpty {
                    emptyState(
                        title: "No nodes yet",
                        message: emptyGraphMessage
                    )
                } else if sections.isEmpty {
                    emptyState(
                        title: "No results",
                        message: "No nodes match \u{201C}\(searchText.trimmingCharacters(in: .whitespacesAndNewlines))\u{201D}."
                    )
                } else {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.rows) { row in
                                nodeRow(row)
                            }
                        } header: {
                            sectionHeader(section)
                        }
                    }
                }
            }
        }
        .overviewSidebarPanelChrome {
            store.send(.select(nodeIds: [], reveal: false, tabId: tabID))
        }
    }

    /// The store's list, if it's this tab's. A list left from another tab never shows.
    private var currentSnapshot: GraphNodeOverview.Snapshot? {
        guard let snapshot = store.snapshot, snapshot.tabId == tabID else { return nil }
        return snapshot
    }

    private var emptyGraphMessage: String {
        #if os(macOS)
        "Double-click the canvas or use Add Node."
        #else
        "Double-tap the canvas or use Add Node."
        #endif
    }

    // MARK: - Selection

    /// Rows show the graph's selection; choosing rows selects those nodes in the graph.
    /// One row on its own also brings its node into view, so the arrow keys walk the graph.
    private var selectionBinding: Binding<Set<UUID>> {
        Binding(
            get: { store.selectedNodeIds },
            set: { ids in
                guard ids != store.selectedNodeIds else { return }
                store.send(.select(nodeIds: ids, reveal: ids.count == 1, tabId: tabID))
            }
        )
    }

    /// The nodes a row's controls act on: the whole selection when the row is part of
    /// it, otherwise just that row (as with tiles).
    private func targetIDs(for row: GraphNodeOverview.Row) -> Set<UUID> {
        store.selectedNodeIds.contains(row.id) && store.selectedNodeIds.count > 1
            ? store.selectedNodeIds
            : [row.id]
    }

    // MARK: - Rows

    @ViewBuilder
    private func sectionHeader(_ section: GraphNodeOverview.Section) -> some View {
        switch section.kind {
        case .needsAttention:
            OverviewSidebarSectionHeader(
                title: section.title,
                count: section.rows.count,
                systemImage: "exclamationmark.triangle.fill",
                tint: .yellow
            )
        case .category:
            OverviewSidebarSectionHeader(title: section.title, count: section.rows.count)
        }
    }

    @ViewBuilder
    private func nodeRow(_ row: GraphNodeOverview.Row) -> some View {
        let isSelected = store.selectedNodeIds.contains(row.id)

        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(row.category.accentColor)
                .frame(width: 3)
                .opacity(row.isHidden ? 0.30 : 0.95)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .font(.subheadline)
                    .foregroundStyle(row.isHidden ? .secondary : .primary)
                    .lineLimit(2)

                Text(typeLine(for: row))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                if let problem = problemLine(for: row) {
                    Text(problem)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let connections = row.connectionSummary {
                    Text(connections)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)

            statusIcon(for: row)

            Button(
                row.isHidden ? "Show Node" : "Hide Node",
                systemImage: row.isHidden ? "eye.slash" : "eye"
            ) {
                store.send(.setHidden(nodeIds: targetIDs(for: row), hidden: !row.isHidden, tabId: tabID))
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(row.isHidden ? .secondary : .tertiary)
            .frame(minWidth: DashboardTileMetrics.minWidth, minHeight: DashboardTileMetrics.minHeight)
            .contentShape(Rectangle())
            .help(row.isHidden ? "Show node in the graph" : "Hide node from the graph")
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
        .listRowBackground(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        .opacity(row.isHidden ? 0.80 : 1.0)
        #if os(macOS)
        // The List handles click, ⌘-click, ⇧-click and the arrow keys through the tag.
        .tag(row.id)
        #else
        .onTapGesture {
            store.send(.select(nodeIds: [row.id], reveal: true, tabId: tabID))
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(row.name))
        .accessibilityValue(Text(accessibilityValue(for: row, isSelected: isSelected)))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Show in Graph")) {
            store.send(.select(nodeIds: [row.id], reveal: true, tabId: tabID))
        }
        .accessibilityAction(named: Text(row.isHidden ? "Show Node" : "Hide Node")) {
            store.send(.setHidden(nodeIds: targetIDs(for: row), hidden: !row.isHidden, tabId: tabID))
        }
        .contextMenu {
            Button {
                store.send(.select(nodeIds: [row.id], reveal: true, tabId: tabID))
            } label: {
                Label("Show in Graph", systemImage: "scope")
            }
            .disabled(row.isHidden)

            Divider()

            let targets = targetIDs(for: row)
            Button {
                store.send(.setHidden(nodeIds: targets, hidden: !row.isHidden, tabId: tabID))
            } label: {
                Label(
                    hideTitle(hidden: row.isHidden, count: targets.count),
                    systemImage: row.isHidden ? "eye" : "eye.slash"
                )
            }

            if row.isDeletable {
                Divider()
                Button(role: .destructive) {
                    store.send(.delete(nodeIds: targets, tabId: tabID))
                } label: {
                    Label(targets.count > 1 ? "Delete Nodes" : "Delete Node", systemImage: "trash")
                }
                .disabled(isLiveMode)
            }
        }
    }

    private func typeLine(for row: GraphNodeOverview.Row) -> String {
        [row.typeLine, row.disabledLinksLine].compactMap { $0 }.joined(separator: " · ")
    }

    /// The error's words, or why a node with no input never runs.
    private func problemLine(for row: GraphNodeOverview.Row) -> String? {
        switch row.status {
        case .error(let message): return message
        case .noInput: return "No input: nothing is linked into it"
        case .ok, .notConnected: return nil
        }
    }

    @ViewBuilder
    private func statusIcon(for row: GraphNodeOverview.Row) -> some View {
        switch row.status {
        case .error(let message):
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .help(message)
                .accessibilityHidden(true)
        case .noInput:
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.yellow)
                .help("No input: nothing is linked into this node, so it never runs")
                .accessibilityHidden(true)
        case .ok, .notConnected:
            EmptyView()
        }
    }

    private func hideTitle(hidden: Bool, count: Int) -> String {
        switch (hidden, count > 1) {
        case (true, false): return "Show Node"
        case (true, true): return "Show Nodes"
        case (false, false): return "Hide Node"
        case (false, true): return "Hide Nodes"
        }
    }

    private func accessibilityValue(for row: GraphNodeOverview.Row, isSelected: Bool) -> String {
        var parts = [typeLine(for: row)]
        if let problem = problemLine(for: row) { parts.append(problem) }
        if let connections = row.connectionSummary { parts.append(connections) }
        if row.isHidden { parts.append("hidden") }
        if isSelected { parts.append("selected") }
        return parts.joined(separator: ", ")
    }

    private func emptyState(title: String, message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 8)
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
        .listRowBackground(Color.clear)
        .accessibilityElement(children: .combine)
    }
}
