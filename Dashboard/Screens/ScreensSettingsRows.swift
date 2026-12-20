//
//  ScreensSettingsRows.swift
//  Relay
//
//  What Settings › Screens lists: each connected display, then each remembered display that
//  isn't connected, with what it shows and why it can't when it can't.
//

#if os(macOS)
import Foundation

struct ScreensSettingsRow: Equatable, Identifiable {
    var id: String { display.uuid }
    let display: ScreenDisplayIdentity
    let title: String
    let note: String?
    let isConnected: Bool
    /// False for the display holding Relay's main window.
    let canChoose: Bool
    let chosenTabID: UUID?
}

/// A tab a screen can show.
struct ScreenTabChoice: Equatable, Identifiable {
    let id: UUID
    let name: String
}

enum ScreensSettingsRows {
    static let mainWindowNote = "Relay's main window is here"
    static let missingNote = "Not connected. Will reopen when it's plugged in."
    static let tabDeletedNote = "Tab was deleted"
    static let notInDashboardNote = "Tab is not in this dashboard"
    static let noDisplaysNote = "Plug in a screen, or use an iPad as a display with Sidecar."

    static func make(
        connected: [ScreenDisplayIdentity],
        assignments: [ScreenAssignment],
        mainWindowDisplay: ScreenDisplayIdentity?,
        tabIDs: Set<UUID>
    ) -> [ScreensSettingsRow] {
        var rows: [ScreensSettingsRow] = []
        var matched = Set<String>()

        for display in connected {
            let assignment = assignment(for: display, in: assignments)
            if let assignment { matched.insert(assignment.display.uuid) }
            let isMain = display == mainWindowDisplay
            let state = assignment.map {
                ScreenResolver.state(for: $0, connected: connected, mainWindowDisplay: mainWindowDisplay, tabIDs: tabIDs)
            }
            rows.append(ScreensSettingsRow(
                display: display,
                title: "\(display.name) (\(display.pixelWidth)×\(display.pixelHeight))",
                note: isMain ? mainWindowNote : state.flatMap(note(for:)),
                isConnected: true,
                canChoose: !isMain,
                chosenTabID: assignment?.tabID))
        }

        for assignment in assignments where !matched.contains(assignment.display.uuid) {
            rows.append(ScreensSettingsRow(
                display: assignment.display,
                title: "\(assignment.display.name) (missing)",
                note: missingNote,
                isConnected: false,
                canChoose: true,
                chosenTabID: assignment.tabID))
        }
        return rows
    }

    private static func note(for state: ScreenState) -> String? {
        switch state {
        case .show, .displayMissing: return nil
        case .blockedByMainWindow: return mainWindowNote
        case .tabDeleted: return tabDeletedNote
        case .tabNotInDashboard: return notInDashboardNote
        }
    }

    /// The saved choice for a connected display, found the same way the store finds it.
    private static func assignment(for display: ScreenDisplayIdentity, in assignments: [ScreenAssignment]) -> ScreenAssignment? {
        if let byUUID = assignments.first(where: { $0.display.uuid == display.uuid }) { return byUUID }
        guard let saved = ScreenDisplayIdentity.match(display, in: assignments.map(\.display)) else { return nil }
        return assignments.first { $0.display == saved }
    }
}
#endif
