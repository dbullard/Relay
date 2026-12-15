//
//  LiveModeBehavior.swift
//  Relay
//

import Foundation

/// Backs the "Canvas" setting in General settings' "Live Mode" group.
/// Stored as a raw `String` under `@AppStorage("dashboard_live_mode_canvas_behavior")`
/// and read by `DashboardRootView` when `isLiveMode` changes.
enum LiveModeCanvasBehavior: String, CaseIterable {
    case fitToScreen
    case keepCurrentView

    var label: String {
        switch self {
        case .fitToScreen: return "Fit to Screen"
        case .keepCurrentView: return "Keep Current View"
        }
    }
}

/// Backs the "Window" setting in General settings' "Live Mode" group.
/// Stored as a raw `String` under `@AppStorage("dashboard_live_mode_window_behavior")`
/// and read by `DashboardRootView` when `isLiveMode` changes. macOS only.
enum LiveModeWindowBehavior: String, CaseIterable {
    case fullScreen
    case keepCurrentSize

    var label: String {
        switch self {
        case .fullScreen: return "Full Screen"
        case .keepCurrentSize: return "Keep Current Size"
        }
    }
}

/// Backs the "When Not Live" setting in General settings' "Live Mode" group: whether automations
/// may send outside this computer (consoles, OSC/MIDI, lights, other apps) while Live mode is
/// off. Automations keep running either way; only those sends wait. Firing a trigger with its
/// Fire button or pressing a Button tile is on purpose and always sends.
/// Stored as a raw `String` under `@AppStorage(OutsideActionPolicy.storageKey)`.
enum OutsideActionPolicy: String, CaseIterable {
    case holdOutsideLiveMode
    case alwaysSend

    static let storageKey = "automation_outside_actions_policy"

    var label: String {
        switch self {
        case .holdOutsideLiveMode: return "Don\u{2019}t Send"
        case .alwaysSend: return "Send Anyway"
        }
    }

    /// The setting as stored, holding by default.
    static func current(defaults: UserDefaults = .standard) -> OutsideActionPolicy {
        defaults.string(forKey: storageKey).flatMap(OutsideActionPolicy.init(rawValue:)) ?? .holdOutsideLiveMode
    }

    /// Whether a firing may send outside this computer.
    func sendsOutside(isLiveMode: Bool, isDeliberate: Bool) -> Bool {
        switch self {
        case .alwaysSend: return true
        case .holdOutsideLiveMode: return isLiveMode || isDeliberate
        }
    }

    /// Where on-purpose fires come from: a canvas Button tile, and entering or leaving Live
    /// mode (Exit Live Mode triggers fire just after Live mode turns off).
    private static let deliberateSources: Set<String> = [
        "canvas.button", "runtime.appState.enterLiveMode", "runtime.appState.exitLiveMode"
    ]

    /// Whether a trigger fire was asked for on purpose: a trigger's Fire button, a canvas
    /// Button tile, or pressing Live. Spoken words, OSC, MIDI, shortcuts and schedules aren't.
    static func isDeliberate(userInfo: [AnyHashable: Any]) -> Bool {
        if (userInfo["eventKind"] as? String) == "manual.trigger" { return true }
        guard let source = userInfo[TriggerNodeUserInfoKeys.source] as? String else { return false }
        return deliberateSources.contains(source)
    }

    /// Whether a trigger was pressed itself, with its Fire button or a Button tile. Those still
    /// send during Hold Automations; pressing Live doesn't ask for a particular automation.
    static func isPress(userInfo: [AnyHashable: Any]) -> Bool {
        (userInfo["eventKind"] as? String) == "manual.trigger"
            || (userInfo[TriggerNodeUserInfoKeys.source] as? String) == "canvas.button"
    }

    /// Actions that only change this computer: graph variables and on-screen notices.
    private static let localActionKeys: Set<String> = ["action.setVariable", "action.notify"]

    /// Whether an action node sends outside this computer. An action this list doesn't know
    /// is assumed to, so a new kind of action is held until it's added here.
    static func leavesThisComputer(actionKey: String) -> Bool {
        !localActionKeys.contains(actionKey)
    }
}
