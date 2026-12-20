//
//  SyncedTabViewMode.swift
//  Relay
//
//  Edit or View, chosen on each computer for each shared tab.
//

import Combine
import Foundation

/// The shared tabs this computer only watches.
///
/// The choice is kept in this computer's settings, never in the tab, so it can't travel to
/// another computer or into a dashboard file.
@MainActor
final class SyncedTabViewModes: ObservableObject {
    static let shared = SyncedTabViewModes()
    static let defaultsKey = "view_only_shared_tabs"

    @Published private(set) var groupIDs: Set<String>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        groupIDs = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    func isViewOnly(_ tab: DashboardTab) -> Bool {
        tab.syncGroupID.map(groupIDs.contains) ?? false
    }

    func setViewOnly(_ viewOnly: Bool, groupID: String) {
        guard viewOnly != groupIDs.contains(groupID) else { return }
        if viewOnly { groupIDs.insert(groupID) } else { groupIDs.remove(groupID) }
        defaults.set(groupIDs.sorted(), forKey: Self.defaultsKey)
    }

    /// Whether a change to `tab` here is an edit the other computers should get. The host's
    /// always is: they get the tab from it.
    func countsChanges(to tab: DashboardTab) -> Bool {
        tab.syncIsOwner || !isViewOnly(tab)
    }

    /// Whether this computer may send its copy of `tab`. An edit made before View was chosen
    /// still goes out.
    func sends(_ tab: DashboardTab, thisDeviceID: String) -> Bool {
        countsChanges(to: tab) || tab.syncLastEditedByDeviceID == thisDeviceID
    }
}
