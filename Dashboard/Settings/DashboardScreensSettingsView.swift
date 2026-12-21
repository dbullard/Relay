//
//  DashboardScreensSettingsView.swift
//  Relay
//
//  Settings › Screens: choose a tab to show full screen on each other display. Mac only.
//

#if os(macOS)
import AppKit
import SwiftUI

struct DashboardScreensSettingsView: View {
    @ObservedObject private var screens: ScreensController
    @ObservedObject private var store: ScreenAssignmentStore

    init(screens: ScreensController = .shared) {
        self.screens = screens
        self.store = screens.store
    }

    private var rows: [ScreensSettingsRow] {
        ScreensSettingsRows.make(
            connected: screens.connectedDisplays,
            assignments: store.assignments,
            mainWindowDisplay: screens.mainWindowDisplay,
            tabIDs: screens.tabIDs)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("Screens")
                        .font(.title2.bold())
                    PreviewBadgeView(fontSize: 10)
                }

                Text("Show a tab full screen on another display. Taps work like Live Mode.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GroupBox {
                    VStack(alignment: .leading, spacing: 0) {
                        let rows = rows
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider().padding(.vertical, 8) }
                            rowView(row)
                        }
                        if screens.connectedDisplays.count < 2 {
                            if !rows.isEmpty { Divider().padding(.vertical, 8) }
                            Text(ScreensSettingsRows.noDisplaysNote)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(4)
                }

                Text("Relay keeps displays awake while a screen is showing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .onAppear { screens.displaysChanged() }
    }

    @ViewBuilder
    private func rowView(_ row: ScreensSettingsRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(row.isConnected ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if row.canChoose {
                    tabPicker(for: row)
                    if row.isConnected {
                        Button("Identify") { screens.identify(row.display) }
                        if let tabID = row.chosenTabID, screens.tabIDs.contains(tabID) {
                            Button("Size Tab to Fit") { sizeTab(tabID, toFit: row.display) }
                                .help("Sets this tab's canvas to the display's size, so it fills the screen.")
                        }
                    }
                }
            }
            if let note = row.note {
                Text(note)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func tabPicker(for row: ScreensSettingsRow) -> some View {
        Picker("Show", selection: Binding(
            get: { row.chosenTabID },
            set: { screens.assign(tabID: $0, to: row.display) }
        )) {
            Text("None").tag(UUID?.none)
            ForEach(screens.tabChoices) { choice in
                Text(choice.name.isEmpty ? "Untitled Tab" : choice.name).tag(UUID?.some(choice.id))
            }
            // A remembered tab that isn't in this dashboard still shows as chosen.
            if let chosen = row.chosenTabID, !screens.tabChoices.contains(where: { $0.id == chosen }) {
                Text("Other Tab").tag(UUID?.some(chosen))
            }
        }
        .fixedSize()
    }

    private func sizeTab(_ tabID: UUID, toFit display: ScreenDisplayIdentity) {
        guard let screen = LiveScreenDisplays.screen(for: display) else { return }
        screens.sizeTabToFit?(tabID, screen.frame.size)
    }
}
#endif
