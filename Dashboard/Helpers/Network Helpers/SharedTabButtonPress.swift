//
//  SharedTabButtonPress.swift
//  Relay
//
//  A Button tile on a tab joined from another computer. The automation it starts is on the host's
//  board, which isn't part of the tab, so the host runs it.
//

import Foundation

/// A press passed to the computer that shares the tab (`POST /automation/buttonPress/v1`).
struct ForwardedButtonPress: Codable, Equatable {
    let groupID: String
    let moduleID: UUID
    let buttonID: UUID
    /// Set by the computer that receives it, from its list of linked computers.
    var fromDeviceName = ""
}

/// What the host did with a press.
enum ButtonPressAnswer: Equatable {
    case ran
    /// The host has no automation on this button.
    case nothingLinked
    /// The host doesn't share this tab, or the button isn't on it.
    case refused
}

enum SharedTabButtonPress {
    enum Result: Equatable {
        case ran, nothingLinked
        /// Why, as a whole sentence.
        case notDelivered(String)
    }

    /// Whether a press on `tab` belongs to its host: the tab was joined, its automation is the
    /// host's, and this computer's own board has nothing on the button.
    static func goesToHost(_ tab: DashboardTab, hasAutomationHere: Bool) -> Bool {
        tab.syncGroupID != nil && !tab.syncIsOwner && tab.automationMode == .universal && !hasAutomationHere
    }

    /// What to show on the button, or nil. `isAutomatedOnHost` is what the host last said about
    /// the button; nil when it never said.
    static func message(
        for result: Result, hostName: String, hasOwnCommands: Bool, isAutomatedOnHost: Bool?
    ) -> String? {
        guard case .notDelivered(let reason) = result, isAutomatedOnHost ?? !hasOwnCommands else { return nil }
        return "\(reason) This button\u{2019}s automation runs there, so it didn\u{2019}t run."
    }

    /// What the host's answer means; `status` is nil when it didn't answer.
    static func result(status: Int?, hostName: String, onNetwork: Bool = true) -> Result {
        switch status {
        case 202 where onNetwork: return .ran
        case 200 where onNetwork: return .nothingLinked
        case 409 where onNetwork: return .notDelivered("\(hostName) isn\u{2019}t sharing this tab right now.")
        default:
            return .notDelivered(LANSharedTabsService.handOffProblem(
                status: status, runnerName: hostName, onNetwork: onNetwork) ?? "\(hostName) didn\u{2019}t answer.")
        }
    }
}
