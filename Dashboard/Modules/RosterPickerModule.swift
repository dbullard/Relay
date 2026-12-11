//
//  RosterPickerModule.swift
//  Relay
//
//  Created by OpenAI Codex on 4/14/26.
//

import SwiftUI

struct RosterPickerModuleView: View {
    let model: RosterPickerModuleModel
    let tab: DashboardTab
    /// Live shared rosters. When the selected roster is here, the tile reads it directly
    /// so roster edits show up straight away; the cached copy is only a fallback
    /// (e.g. LAN snapshots or callers that don't pass rosters).
    var sharedRosters: [DashboardRoster] = []

    private var resolvedRoster: (columns: [DashboardRosterColumn], rows: [DashboardRosterRow]) {
        RosterPickerModuleView.resolveRoster(model: model, tab: tab, sharedRosters: sharedRosters)
    }

    static func resolveRoster(
        model: RosterPickerModuleModel,
        tab: DashboardTab,
        sharedRosters: [DashboardRoster]
    ) -> (columns: [DashboardRosterColumn], rows: [DashboardRosterRow]) {
        if let rosterID = model.selectedRosterID {
            if let live = sharedRosters.first(where: { $0.id == rosterID }) {
                return (live.columns, live.rows)
            }
            if let cols = model.cachedRosterColumns, let rows = model.cachedRosterRows {
                return (cols, rows)
            }
        }
        return (tab.rosterColumns, tab.rosterRows)
    }

    private var selectedColumn: DashboardRosterColumn? {
        let columns = resolvedRoster.columns
        guard let id = model.selectedColumnID else { return nil }
        return columns.first(where: { $0.id.uuidString == id })
    }

    private var selectedRow: DashboardRosterRow? {
        let rows = resolvedRoster.rows
        guard let id = model.selectedRowID else { return nil }
        return rows.first(where: { $0.id == id })
    }

    private var selectedValue: String? {
        guard let row = selectedRow, let columnID = model.selectedColumnID else { return nil }
        return row.values[columnID]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? row.values[columnID]
            : nil
    }

    private var rowIndex: Int? {
        guard let row = selectedRow else { return nil }
        guard let index = resolvedRoster.rows.firstIndex(where: { $0.id == row.id }) else { return nil }
        return index + 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header = model.header?.trimmingCharacters(in: .whitespacesAndNewlines), !header.isEmpty {
                headerView(header)
            }

            if let selectedValue, !selectedValue.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text(selectedValue)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)

                    if (model.showsColumnName && selectedColumn != nil) || (model.showsRowNumber && rowIndex != nil) {
                        VStack(alignment: .trailing, spacing: 4) {
                            if model.showsColumnName, let column = selectedColumn {
                                metaChip(column.title)
                            }
                            if model.showsRowNumber, let rowIndex {
                                metaChip("Row \(rowIndex)")
                                    .monospacedDigit()
                            }
                        }
                    }
                }
            } else {
                emptyState
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func headerView(_ text: String) -> some View {
        if model.showsHeaderBackground {
            Text(text)
                .font(.caption)
                .fontWeight(.semibold)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.black.opacity(0.35))
                )
        } else {
            Text(text)
                .font(.caption)
                .fontWeight(.semibold)
        }
    }

    private func metaChip(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }

    @ViewBuilder
    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(emptyTitle)
                .font(.headline)
                .foregroundStyle(.secondary)
            Text(emptySubtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var emptyTitle: String {
        if resolvedRoster.columns.isEmpty {
            return "No roster columns"
        }
        if resolvedRoster.rows.isEmpty {
            return "No roster rows"
        }
        if selectedColumn == nil {
            return "Choose a column"
        }
        if selectedRow == nil {
            return "Choose a row"
        }
        return "No value"
    }

    private var emptySubtitle: String {
        if resolvedRoster.columns.isEmpty || resolvedRoster.rows.isEmpty {
            return "Open Rosters to add columns and data."
        }
        if selectedColumn == nil || selectedRow == nil {
            return "Open the module settings and select which roster column and row this picker should display."
        }
        return "The selected row does not contain data for this column."
    }
}

struct RosterPickerModuleSettingsView: View {
    @Binding var model: RosterPickerModuleModel
    @Binding var tab: DashboardTab
    var sharedRosters: [DashboardRoster] = []
    let onPersist: () -> Void

    private func persistDeferred() {
        DispatchQueue.main.async {
            onPersist()
        }
    }

    private var resolvedColumns: [DashboardRosterColumn] {
        RosterPickerModuleView.resolveRoster(model: model, tab: tab, sharedRosters: sharedRosters).columns
    }

    private var resolvedRows: [DashboardRosterRow] {
        RosterPickerModuleView.resolveRoster(model: model, tab: tab, sharedRosters: sharedRosters).rows
    }

    /// Keeps the cached copy (the fallback when live rosters aren't available) current.
    private func refreshCachedRoster() {
        guard let rosterID = model.selectedRosterID,
              let roster = sharedRosters.first(where: { $0.id == rosterID }) else { return }
        guard model.cachedRosterColumns != roster.columns || model.cachedRosterRows != roster.rows else { return }
        model.cachedRosterColumns = roster.columns
        model.cachedRosterRows = roster.rows
        persistDeferred()
    }

    private var selectedColumn: DashboardRosterColumn? {
        guard let id = model.selectedColumnID else { return nil }
        return resolvedColumns.first(where: { $0.id.uuidString == id })
    }

    private var availableRows: [DashboardRosterRow] {
        guard let column = selectedColumn else { return resolvedRows }
        let key = column.id.uuidString
        return resolvedRows.filter { row in
            let value = row.values[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return !value.isEmpty
        }
    }

    private func rosterPickerLabel(_ roster: DashboardRoster) -> String {
        switch roster.kind {
        case .general:
            return roster.name
        case .people:
            return "\(roster.name) (People)"
        case .equipment:
            return "\(roster.name) (Equipment)"
        }
    }

    private func rowLabel(_ row: DashboardRosterRow, index: Int) -> String {
        if let column = selectedColumn {
            let value = row.values[column.id.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !value.isEmpty {
                return value
            }
        }

        for column in resolvedColumns {
            let value = row.values[column.id.uuidString]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !value.isEmpty {
                return value
            }
        }

        return "Row \(index + 1)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection("Title") {
                TextField("Optional title", text: Binding(
                    get: { model.header ?? "" },
                    set: { newValue in
                        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.header = trimmed.isEmpty ? nil : newValue
                        persistDeferred()
                    }
                ))
                .textFieldStyle(.roundedBorder)

                Toggle("Title background", isOn: Binding(
                    get: { model.showsHeaderBackground },
                    set: { newValue in
                        model.showsHeaderBackground = newValue
                        persistDeferred()
                    }
                ))
            }

            ModuleSettingsSection("Value") {
                ModuleSettingsRow("Roster") {
                    Picker("Roster", selection: Binding(
                        get: { model.selectedRosterID?.uuidString ?? "" },
                        set: { newValue in
                            let newID = UUID(uuidString: newValue)
                            if model.selectedRosterID != newID {
                                model.selectedRosterID = newID
                                model.selectedColumnID = nil
                                model.selectedRowID = nil
                                // Cache the selected roster's data so the tile view can use it
                                if let id = newID, let roster = sharedRosters.first(where: { $0.id == id }) {
                                    model.cachedRosterColumns = roster.columns
                                    model.cachedRosterRows = roster.rows
                                } else {
                                    model.cachedRosterColumns = nil
                                    model.cachedRosterRows = nil
                                }
                            }
                            persistDeferred()
                        }
                    )) {
                        Text("Tab default").tag("")
                        if sharedRosters.isEmpty {
                            Text("No shared rosters").tag("__none__")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(sharedRosters) { roster in
                                Text(rosterPickerLabel(roster)).tag(roster.id.uuidString)
                            }
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                if resolvedColumns.isEmpty {
                    ModuleSettingsFootnote("Add columns and rows in Rosters to choose a value here.")
                } else {
                    ModuleSettingsRow("Column") {
                        Picker("Column", selection: Binding(
                            get: { model.selectedColumnID ?? "" },
                            set: { newValue in
                                model.selectedColumnID = newValue.isEmpty ? nil : newValue
                                if !availableRows.contains(where: { $0.id == model.selectedRowID }) {
                                    model.selectedRowID = availableRows.first?.id
                                }
                                persistDeferred()
                            }
                        )) {
                            Text("Select…").tag("")
                            ForEach(resolvedColumns) { column in
                                Text(column.title).tag(column.id.uuidString)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }

                    ModuleSettingsRow("Row") {
                        Picker("Row", selection: Binding(
                            get: { model.selectedRowID?.uuidString ?? "" },
                            set: { newValue in
                                model.selectedRowID = UUID(uuidString: newValue)
                                persistDeferred()
                            }
                        )) {
                            Text("Select…").tag("")
                            ForEach(Array(availableRows.enumerated()), id: \.element.id) { index, row in
                                Text(rowLabel(row, index: index)).tag(row.id.uuidString)
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                    }
                    .disabled(model.selectedColumnID == nil || availableRows.isEmpty)

                    // One footnote: with no columns, the line above already says to open Rosters.
                    if sharedRosters.isEmpty {
                        ModuleSettingsFootnote("Create shared rosters in Rosters to choose one here.")
                    }
                }
            }

            ModuleSettingsSection("Display") {
                Toggle("Show column name", isOn: Binding(
                    get: { model.showsColumnName },
                    set: { newValue in
                        model.showsColumnName = newValue
                        persistDeferred()
                    }
                ))

                Toggle("Show row number", isOn: Binding(
                    get: { model.showsRowNumber },
                    set: { newValue in
                        model.showsRowNumber = newValue
                        persistDeferred()
                    }
                ))
            }
        }
        .task(id: "\(model.selectedRosterID?.uuidString ?? "")|\(resolvedColumns.count)|\(resolvedRows.count)|\(model.selectedColumnID ?? "")|\(model.selectedRowID?.uuidString ?? "")") {
            guard model.selectedColumnID == nil, let firstColumn = resolvedColumns.first else { return }
            await Task.yield()
            await MainActor.run {
                model.selectedColumnID = firstColumn.id.uuidString
                if model.selectedRowID == nil {
                    model.selectedRowID = availableRows.first?.id
                }
            }
            persistDeferred()
        }
        .onAppear {
            refreshCachedRoster()
        }
        .onChange(of: sharedRosters) { _, _ in
            refreshCachedRoster()
        }
    }
}

enum RosterPickerModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .rosterPicker(RosterPickerModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let model: RosterPickerModuleModel = {
            if case .rosterPicker(let model) = module.wrappedValue.kind {
                return model
            }
            return RosterPickerModuleModel()
        }()

        return AnyView(
            RosterPickerModuleView(model: model, tab: tab.wrappedValue)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        )
    }
}
