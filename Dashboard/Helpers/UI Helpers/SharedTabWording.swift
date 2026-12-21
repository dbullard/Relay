//
//  SharedTabWording.swift
//  Relay
//
//  What Relay says about tabs shared between linked computers.
//

import Foundation

/// Why another computer's shared tab couldn't be fetched.
enum SyncedTabFetchProblem: Error, Equatable {
    /// The computer isn't there, or Relay isn't open on it.
    case notOnNetwork
    /// The computer is switched off in this computer's Linked Computers list.
    case turnedOffHere
    case notLinked
    case notShared
    case noAnswer
    /// It came, but this Relay can't read it.
    case unreadable

    static func from(status: Int) -> SyncedTabFetchProblem {
        switch status {
        case 401, 403: return .notLinked
        case 404: return .notShared
        default: return .noAnswer
        }
    }

    func message(hostName: String) -> String {
        let host = SharedTabWording.computer(hostName)
        let atStart = host.prefix(1).uppercased() + host.dropFirst()
        switch self {
        case .notOnNetwork: return "\(atStart) isn’t on the network, or Relay isn’t open on it."
        case .turnedOffHere: return "\(atStart) is turned off here in Settings › Linked Computers."
        case .notLinked: return "This computer isn’t linked with \(host). Link them in Settings › Linked Computers."
        case .notShared: return "\(atStart) isn’t sharing it any more."
        case .noAnswer: return "\(atStart) didn’t answer. Try again in a moment."
        case .unreadable: return "Relay couldn’t read it. Check that both computers have the same version of Relay."
        }
    }
}

/// A question, or a message with nothing to choose.
struct SharedTabPrompt: Equatable {
    let title: String
    let message: String
}

enum SharedTabWording {
    /// A computer's name, or words to use when it isn't known.
    static func computer(_ name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "the other computer" : name
    }

    /// When another computer's change to the same tile won (finding E3).
    static func replacedTitle(by name: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? "Another computer" : name) + "\u{2019}s change replaced yours"
    }

    /// What was replaced, named from this computer's version of the tab.
    static func replacedDetail(_ replaced: SyncedTabMerge.Replaced, in tab: DashboardTab) -> String {
        let tabName = tab.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let theTab = tabName.isEmpty ? "this tab" : "the \(tabName) tab"
        func capitalized(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
        if replaced.isWholeTab { return capitalized(theTab) }
        guard !replaced.tileIDs.isEmpty else { return capitalized(theTab) + "\u{2019}s settings" }
        var tiles: String
        if replaced.tileIDs.count == 1 {
            let name = tab.tiles.first { $0.id == replaced.tileIDs[0] }?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            tiles = name.isEmpty ? "A tile" : "\u{201C}\(name)\u{201D}"
        } else {
            tiles = "\(replaced.tileIDs.count) tiles"
        }
        if replaced.tabSettings { tiles += " and the settings" }
        return "\(tiles) on \(theTab)"
    }

    /// "BOH", "BOH and Lobby", "BOH, Kids and Lobby".
    static func names(_ names: [String]) -> String {
        guard let last = names.last else { return "" }
        guard names.count > 1 else { return last }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }

    /// The short label on a tab, next to its icon: colour alone isn't enough.
    static func badge(
        isOwner: Bool, hostName: String, state: SyncMirrorPresentation.SyncBadgeState, isViewOnly: Bool
    ) -> String? {
        let viewOnly = "View only"
        let connection: String
        switch state {
        case .owner: return isViewOnly ? viewOnly : nil
        case .subscriber:
            if isViewOnly { return viewOnly }
            let name = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
            return "From \(name.isEmpty ? "another computer" : name)"
        case .orphaned: connection = "Not connected"
        case .stale: connection = "Not updating"
        }
        return isViewOnly ? "\(connection) · \(viewOnly)" : connection
    }

    static func stopSharing(tabName: String, openOn: [String]) -> SharedTabPrompt {
        SharedTabPrompt(title: "Stop sharing “\(tabName)”?", message: whatTheOthersKeep(openOn))
    }

    static func deleteShared(tabName: String, openOn: [String]) -> SharedTabPrompt {
        SharedTabPrompt(title: "Delete “\(tabName)”?", message: "\(whatTheOthersKeep(openOn)) You can undo this.")
    }

    static func leave(tabName: String, hostName: String) -> SharedTabPrompt {
        let host = computer(hostName)
        return SharedTabPrompt(
            title: "Leave “\(tabName)”?",
            message: "It’s \(host)’s tab. Keep a copy that no longer updates, or remove it from this computer. Nothing changes on \(host).")
    }

    /// Nil when nobody has a tab of this computer open, so there's nothing to ask.
    static func turnOffSharing(openTabs: [(tabName: String, openOn: [String])]) -> SharedTabPrompt? {
        let open = openTabs.filter { !$0.openOn.isEmpty }
        guard !open.isEmpty else { return nil }
        let computers = Array(Set(open.flatMap(\.openOn))).sorted()
        let tabNames = names(open.map { "“\($0.tabName)”" })
        let (have, keep) = computers.count == 1 ? ("has", "It keeps") : ("have", "They keep")
        return SharedTabPrompt(
            title: "Stop working with other computers?",
            message: "\(names(computers)) \(have) \(tabNames) open from this computer. \(keep) a copy but won’t get changes until you turn this on again.")
    }

    static func tabCounts(toEdit: Int, toView: Int) -> String? {
        func count(_ n: Int, _ use: String) -> String? { n > 0 ? "\(n) \(n == 1 ? "tab" : "tabs") \(use)" : nil }
        let parts = [count(toEdit, "to edit together"), count(toView, "to view")].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func whatTheOthersKeep(_ openOn: [String]) -> String {
        switch openOn.count {
        case 0: return "No other computer has it open now. One that joined it keeps a copy but won’t get changes."
        case 1: return "\(openOn[0]) has it open. It keeps a copy but won’t get changes."
        default: return "\(names(openOn)) have it open. They keep a copy but won’t get changes."
        }
    }
}

/// What the Other Computers button lists.
struct OtherComputersMenu {
    struct Computer: Identifiable {
        let id: String
        let name: String
        let toEdit: [SyncedTabManifest]
        let toView: [LANSharedTabManifest]
        /// Why there's nothing to open, when there isn't.
        let note: String?
    }

    let computers: [Computer]
    /// Shown instead of a list.
    let note: String?

    /// `onNetwork` and `joinedFrom` are device ids: computers that are there now, and ones with a
    /// shared tab already open here.
    static func make(
        linked: [(id: String, name: String)], onNetwork: Set<String>,
        toEdit: [SyncedTabManifest], toView: [LANSharedTabManifest], joinedFrom: Set<String>
    ) -> OtherComputersMenu {
        var names = Dictionary(linked.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        // A computer can offer tabs without being linked yet: opening one asks to link.
        for tab in toEdit where names[tab.deviceID] == nil { names[tab.deviceID] = tab.deviceName }
        for tab in toView where names[tab.deviceId] == nil { names[tab.deviceId] = tab.deviceName }

        func inOrder(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        func computer(_ id: String, _ name: String) -> Computer {
            let edit = toEdit.filter { $0.deviceID == id }.sorted { inOrder($0.tabName, $1.tabName) }
            let view = toView.filter { $0.deviceId == id }.sorted { inOrder($0.tabName, $1.tabName) }
            var note: String?
            if edit.isEmpty, view.isEmpty {
                if !onNetwork.contains(id) {
                    note = "Not on the network"
                } else {
                    note = joinedFrom.contains(id) ? "Its shared tabs are already open here" : "Not sharing any tabs"
                }
            }
            return Computer(id: id, name: SharedTabWording.computer(name), toEdit: edit, toView: view, note: note)
        }
        let computers = names.map { computer($0.key, $0.value) }
            .sorted { $0.name == $1.name ? $0.id < $1.id : inOrder($0.name, $1.name) }
        return OtherComputersMenu(
            computers: computers,
            note: computers.isEmpty ? "No linked computers yet. Link one in Settings › Linked Computers." : nil)
    }
}
