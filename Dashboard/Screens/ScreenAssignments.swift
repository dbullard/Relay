//
//  ScreenAssignments.swift
//  Relay
//
//  Screens: which display shows which tab. Choices belong to this Mac (its displays), so
//  they live in UserDefaults, never in the dashboard file. A display is found again by its
//  own UUID, then by name and size. Never by its number: macOS renumbers displays after a
//  reboot or a replug.
//

#if os(macOS)
import Foundation
import Combine

/// One display, as Relay remembers it.
struct ScreenDisplayIdentity: Codable, Hashable {
    var uuid: String
    var name: String
    var pixelWidth: Int
    var pixelHeight: Int

    /// `saved` among `connected`: the same UUID first, otherwise the only display with the
    /// same name and size. Nil when there is none, or more than one with that name and size.
    static func match(_ saved: ScreenDisplayIdentity, in connected: [ScreenDisplayIdentity]) -> ScreenDisplayIdentity? {
        if let same = connected.first(where: { $0.uuid == saved.uuid }) { return same }
        let lookalikes = connected.filter {
            $0.name == saved.name && $0.pixelWidth == saved.pixelWidth && $0.pixelHeight == saved.pixelHeight
        }
        return lookalikes.count == 1 ? lookalikes[0] : nil
    }
}

/// A tab chosen for a display.
struct ScreenAssignment: Codable, Equatable {
    var display: ScreenDisplayIdentity
    var tabID: UUID
    /// The tab was deleted from the dashboard. Kept so Settings can say so, and so undoing
    /// the delete puts the tab back on its screen.
    var tabDeleted: Bool = false
}

/// What a chosen display shows right now.
enum ScreenState: Equatable {
    case show(tabID: UUID)
    case blockedByMainWindow
    case tabDeleted
    case tabNotInDashboard
    case displayMissing
}

enum ScreenResolver {
    static func state(
        for assignment: ScreenAssignment,
        connected: [ScreenDisplayIdentity],
        mainWindowDisplay: ScreenDisplayIdentity?,
        tabIDs: Set<UUID>
    ) -> ScreenState {
        guard let display = ScreenDisplayIdentity.match(assignment.display, in: connected) else { return .displayMissing }
        if let mainWindowDisplay, display == mainWindowDisplay { return .blockedByMainWindow }
        if tabIDs.contains(assignment.tabID) { return .show(tabID: assignment.tabID) }
        return assignment.tabDeleted ? .tabDeleted : .tabNotInDashboard
    }
}

/// The saved choices, one per display.
@MainActor
final class ScreenAssignmentStore: ObservableObject {
    static let defaultsKey = "RelayScreenAssignments.v1"

    @Published private(set) var assignments: [ScreenAssignment]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode([ScreenAssignment].self, from: data) {
            assignments = saved
        } else {
            assignments = []
        }
    }

    /// The choice for `display`, found the same way a reconnected display is.
    func assignment(for display: ScreenDisplayIdentity) -> ScreenAssignment? {
        index(for: display).map { assignments[$0] }
    }

    /// Shows `tabID` on `display`, or nothing when nil. Remembers the display as it is now.
    func assign(tabID: UUID?, to display: ScreenDisplayIdentity) {
        let existing = index(for: display)
        switch (existing, tabID) {
        case let (index?, tabID?):
            assignments[index] = ScreenAssignment(display: display, tabID: tabID)
        case let (nil, tabID?):
            assignments.append(ScreenAssignment(display: display, tabID: tabID))
        case let (index?, nil):
            assignments.remove(at: index)
        case (nil, nil):
            return
        }
        save()
    }

    func markTabDeleted(_ tabID: UUID) {
        var changed = false
        for index in assignments.indices where assignments[index].tabID == tabID && !assignments[index].tabDeleted {
            assignments[index].tabDeleted = true
            changed = true
        }
        if changed { save() }
    }

    private func index(for display: ScreenDisplayIdentity) -> Int? {
        if let byUUID = assignments.firstIndex(where: { $0.display.uuid == display.uuid }) { return byUUID }
        guard let saved = ScreenDisplayIdentity.match(display, in: assignments.map(\.display)) else { return nil }
        return assignments.firstIndex { $0.display == saved }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(assignments) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }
}
#endif
