//
//  ButtonModule.swift
//  Relay
//
//  Created by Codex on 3/8/26.
//

import SwiftUI

// MARK: - Model

struct ButtonActionEntry: Identifiable, Equatable, Codable {
    var id: UUID
    var action: ButtonModuleAction
    var appControlRefreshDeviceOptions: AppControlRefreshDeviceOptions

    init(
        id: UUID = UUID(),
        action: ButtonModuleAction = .internalCommand(.resetSpl),
        appControlRefreshDeviceOptions: AppControlRefreshDeviceOptions = AppControlRefreshDeviceOptions()
    ) {
        self.id = id
        self.action = action
        self.appControlRefreshDeviceOptions = appControlRefreshDeviceOptions
    }

    enum CodingKeys: String, CodingKey {
        case id
        case action
        case appControlRefreshDeviceOptions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        action = try container.decodeIfPresent(ButtonModuleAction.self, forKey: .action) ?? .internalCommand(.resetSpl)
        appControlRefreshDeviceOptions = try container.decodeIfPresent(AppControlRefreshDeviceOptions.self, forKey: .appControlRefreshDeviceOptions)
            ?? AppControlRefreshDeviceOptions()
    }
}

struct ButtonModuleModel: Identifiable, Equatable, Codable {
    var id: UUID
    var buttons: [ButtonConfig]
    var sharedStyle: ButtonGroupSharedStyle
    var layout: ButtonGroupLayout

    init(
        id: UUID = UUID(),
        buttons: [ButtonConfig] = [ButtonConfig()],
        sharedStyle: ButtonGroupSharedStyle = ButtonGroupSharedStyle(),
        layout: ButtonGroupLayout = ButtonGroupLayout()
    ) {
        self.id = id
        self.buttons = buttons
        self.sharedStyle = sharedStyle
        self.layout = layout
    }

    enum CodingKeys: String, CodingKey {
        case id, buttons, sharedStyle, layout
        // Legacy flat-button keys (pre-multi-button)
        case title, subtitle, actions, action, appControlRefreshDeviceOptions
        case icon, behavior, availability, feedback, statePresentation, style
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        sharedStyle = try container.decodeIfPresent(ButtonGroupSharedStyle.self, forKey: .sharedStyle) ?? ButtonGroupSharedStyle()
        layout = try container.decodeIfPresent(ButtonGroupLayout.self, forKey: .layout) ?? ButtonGroupLayout()

        if let decodedButtons = try container.decodeIfPresent([ButtonConfig].self, forKey: .buttons) {
            buttons = decodedButtons
        } else {
            // Legacy migration: decode old flat single-button fields
            let legacyStyle = try container.decodeIfPresent(ButtonModuleStyle.self, forKey: .style) ?? ButtonModuleStyle.default
            // NOTE: legacy ButtonModuleStyle fields useTileTextFormatting, textAlignment,
            // titleFontSize/Weight, subtitleFontSize/Weight, and borderWidth are not migrated —
            // they are superseded by per-button color/behavior settings in the new model.
            let legacyColor = ButtonConfigColor(
                backgroundColor: legacyStyle.backgroundColor,
                borderColor: legacyStyle.borderColor,
                titleColor: legacyStyle.titleColor,
                subtitleColor: legacyStyle.subtitleColor,
                iconColor: nil
            )
            let legacyTitle = try container.decodeIfPresent(String.self, forKey: .title) ?? "Button"
            let legacySubtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
            let legacyIcon = try container.decodeIfPresent(ButtonModuleIcon.self, forKey: .icon) ?? ButtonModuleIcon()
            let legacyBehavior = try container.decodeIfPresent(ButtonModuleBehavior.self, forKey: .behavior) ?? ButtonModuleBehavior()
            let legacyAvailability = try container.decodeIfPresent(ButtonModuleAvailability.self, forKey: .availability) ?? ButtonModuleAvailability()
            let legacyFeedback = try container.decodeIfPresent(ButtonModuleFeedback.self, forKey: .feedback) ?? ButtonModuleFeedback()
            let legacyStatePresentation = try container.decodeIfPresent(ButtonModuleStatePresentation.self, forKey: .statePresentation) ?? ButtonModuleStatePresentation()

            var legacyActions: [ButtonActionEntry]
            if let entries = try container.decodeIfPresent([ButtonActionEntry].self, forKey: .actions) {
                legacyActions = entries
            } else if let a = try container.decodeIfPresent(ButtonModuleAction.self, forKey: .action) {
                let o = try container.decodeIfPresent(AppControlRefreshDeviceOptions.self, forKey: .appControlRefreshDeviceOptions) ?? AppControlRefreshDeviceOptions()
                legacyActions = [ButtonActionEntry(action: a, appControlRefreshDeviceOptions: o)]
            } else {
                legacyActions = []
            }

            // CRITICAL: use the module's id as the config id to preserve existing canvas wiring
            buttons = [ButtonConfig(
                id: id,
                title: legacyTitle,
                subtitle: legacySubtitle,
                actions: legacyActions,
                icon: legacyIcon,
                behavior: legacyBehavior,
                availability: legacyAvailability,
                feedback: legacyFeedback,
                statePresentation: legacyStatePresentation,
                color: legacyColor
            )]

            // Migrate sharedStyle from legacy style shape fields
            sharedStyle = ButtonGroupSharedStyle(
                cornerRadius: legacyStyle.cornerRadius,
                horizontalPadding: legacyStyle.horizontalPadding,
                verticalPadding: legacyStyle.verticalPadding,
                buttonSpacing: 8
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(buttons, forKey: .buttons)
        try container.encode(sharedStyle, forKey: .sharedStyle)
        try container.encode(layout, forKey: .layout)
    }
}

struct ButtonModuleBehavior: Codable, Equatable {
    var interactionMode: ButtonModuleInteractionMode
    var requiresConfirmation: Bool
    var confirmationTitle: String
    var confirmationMessage: String
    var cooldownSeconds: Double
    var allowsTriggerWhileEditing: Bool
    var commandDelayMilliseconds: Int

    init(
        interactionMode: ButtonModuleInteractionMode = .momentary,
        requiresConfirmation: Bool = false,
        confirmationTitle: String = "",
        confirmationMessage: String = "",
        cooldownSeconds: Double = 0,
        allowsTriggerWhileEditing: Bool = false,
        commandDelayMilliseconds: Int = 0
    ) {
        self.interactionMode = interactionMode
        self.requiresConfirmation = requiresConfirmation
        self.confirmationTitle = confirmationTitle
        self.confirmationMessage = confirmationMessage
        self.cooldownSeconds = cooldownSeconds
        self.allowsTriggerWhileEditing = allowsTriggerWhileEditing
        self.commandDelayMilliseconds = commandDelayMilliseconds
    }
}

enum ButtonModuleInteractionMode: String, CaseIterable, Identifiable, Codable {
    case momentary
    case toggle

    var id: String { rawValue }

    var title: String {
        switch self {
        case .momentary: return "Momentary"
        case .toggle: return "Toggle"
        }
    }
}

struct ButtonModuleAvailability: Codable, Equatable {
    var liveModeRequirement: ButtonModuleLiveModeRequirement
    var stateRequirement: ButtonModuleStateRequirement
    var disablesWhileRunning: Bool
    var disablesDuringCooldown: Bool

    init(
        liveModeRequirement: ButtonModuleLiveModeRequirement = .liveOnly,
        stateRequirement: ButtonModuleStateRequirement = .any,
        disablesWhileRunning: Bool = true,
        disablesDuringCooldown: Bool = true
    ) {
        self.liveModeRequirement = liveModeRequirement
        self.stateRequirement = stateRequirement
        self.disablesWhileRunning = disablesWhileRunning
        self.disablesDuringCooldown = disablesDuringCooldown
    }
}

extension ButtonModuleAvailability {
    /// Why the button can't be pressed right now, or nil when it can.
    /// Shown on the tile and read by VoiceOver, so keep it short.
    func unavailableReason(
        isLiveMode: Bool,
        allowsTriggerWhileEditing: Bool,
        isStateActive: Bool,
        isRunning: Bool,
        isCoolingDown: Bool
    ) -> String? {
        switch liveModeRequirement {
        case .liveOnly:
            if !isLiveMode && !allowsTriggerWhileEditing { return "Live Mode only" }
        case .editOnly:
            if isLiveMode { return "Edit mode only" }
        case .always:
            break
        }
        switch stateRequirement {
        case .any: break
        case .active: if !isStateActive { return "Waiting for active state" }
        case .inactive: if isStateActive { return "Unavailable while active" }
        }
        if disablesWhileRunning && isRunning { return "Running" }
        if disablesDuringCooldown && isCoolingDown { return "Cooling down" }
        return nil
    }
}

enum ButtonModuleLiveModeRequirement: String, CaseIterable, Identifiable, Codable {
    case liveOnly
    case editOnly
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .liveOnly: return "Live Mode only"
        case .editOnly: return "Edit mode only"
        case .always: return "Always"
        }
    }
}

enum ButtonModuleStateRequirement: String, CaseIterable, Identifiable, Codable {
    case any
    case active
    case inactive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .any: return "Any time"
        case .active: return "Only when active"
        case .inactive: return "Only when inactive"
        }
    }
}

struct ButtonModuleFeedback: Codable, Equatable {
    var animatePress: Bool
    var showsRunningIndicator: Bool
    var showsResultBadge: Bool
    var resultBadgeDurationSeconds: Double
    /// No longer used: every event ran the linked automations again. Kept so older saved
    /// dashboards still load, and older versions of Relay can open new ones.
    var emitsDetailedEvents: Bool

    init(
        animatePress: Bool = true,
        showsRunningIndicator: Bool = true,
        showsResultBadge: Bool = true,
        resultBadgeDurationSeconds: Double = 1.5,
        emitsDetailedEvents: Bool = true
    ) {
        self.animatePress = animatePress
        self.showsRunningIndicator = showsRunningIndicator
        self.showsResultBadge = showsResultBadge
        self.resultBadgeDurationSeconds = resultBadgeDurationSeconds
        self.emitsDetailedEvents = emitsDetailedEvents
    }
}

struct ButtonConfigColor: Codable, Equatable {
    var backgroundColor: CodableColor
    var borderColor: CodableColor
    var titleColor: CodableColor
    var subtitleColor: CodableColor
    var iconColor: CodableColor?

    static var `default`: ButtonConfigColor {
        ButtonConfigColor(
            backgroundColor: CodableColor(Color.white.opacity(0.12)),
            borderColor: CodableColor(Color.white.opacity(0.18)),
            titleColor: CodableColor(Color.white),
            subtitleColor: CodableColor(Color.white.opacity(0.7)),
            iconColor: nil
        )
    }

    enum CodingKeys: String, CodingKey {
        case backgroundColor, borderColor, titleColor, subtitleColor, iconColor
    }

    init(
        backgroundColor: CodableColor = CodableColor(Color.white.opacity(0.12)),
        borderColor: CodableColor = CodableColor(Color.white.opacity(0.18)),
        titleColor: CodableColor = CodableColor(Color.white),
        subtitleColor: CodableColor = CodableColor(Color.white.opacity(0.7)),
        iconColor: CodableColor? = nil
    ) {
        self.backgroundColor = backgroundColor
        self.borderColor = borderColor
        self.titleColor = titleColor
        self.subtitleColor = subtitleColor
        self.iconColor = iconColor
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backgroundColor = try container.decodeIfPresent(CodableColor.self, forKey: .backgroundColor) ?? CodableColor(Color.white.opacity(0.12))
        borderColor = try container.decodeIfPresent(CodableColor.self, forKey: .borderColor) ?? CodableColor(Color.white.opacity(0.18))
        titleColor = try container.decodeIfPresent(CodableColor.self, forKey: .titleColor) ?? CodableColor(Color.white)
        subtitleColor = try container.decodeIfPresent(CodableColor.self, forKey: .subtitleColor) ?? CodableColor(Color.white.opacity(0.7))
        iconColor = try container.decodeIfPresent(CodableColor.self, forKey: .iconColor)
    }
}

struct ButtonConfig: Identifiable, Equatable, Codable {
    var id: UUID
    var title: String
    var subtitle: String
    var actions: [ButtonActionEntry]
    var icon: ButtonModuleIcon
    var behavior: ButtonModuleBehavior
    var availability: ButtonModuleAvailability
    var feedback: ButtonModuleFeedback
    var statePresentation: ButtonModuleStatePresentation
    var color: ButtonConfigColor

    init(
        id: UUID = UUID(),
        title: String = "Button",
        subtitle: String = "",
        // A new button does nothing until a command is chosen: pressing a fresh one used to
        // clear the SPL meters.
        actions: [ButtonActionEntry] = [],
        icon: ButtonModuleIcon = ButtonModuleIcon(),
        behavior: ButtonModuleBehavior = ButtonModuleBehavior(),
        availability: ButtonModuleAvailability = ButtonModuleAvailability(),
        feedback: ButtonModuleFeedback = ButtonModuleFeedback(),
        statePresentation: ButtonModuleStatePresentation = ButtonModuleStatePresentation(),
        color: ButtonConfigColor = .default
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.actions = actions
        self.icon = icon
        self.behavior = behavior
        self.availability = availability
        self.feedback = feedback
        self.statePresentation = statePresentation
        self.color = color
    }

    enum CodingKeys: String, CodingKey {
        case id, title, subtitle, actions
        case icon, behavior, availability, feedback, statePresentation, color
        // Legacy single-action keys (pre-multi-button).
        case action
        case appControlRefreshDeviceOptions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? "Button"
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        icon = try container.decodeIfPresent(ButtonModuleIcon.self, forKey: .icon) ?? ButtonModuleIcon()
        behavior = try container.decodeIfPresent(ButtonModuleBehavior.self, forKey: .behavior) ?? ButtonModuleBehavior()
        availability = try container.decodeIfPresent(ButtonModuleAvailability.self, forKey: .availability) ?? ButtonModuleAvailability()
        feedback = try container.decodeIfPresent(ButtonModuleFeedback.self, forKey: .feedback) ?? ButtonModuleFeedback()
        statePresentation = try container.decodeIfPresent(ButtonModuleStatePresentation.self, forKey: .statePresentation) ?? ButtonModuleStatePresentation()
        color = try container.decodeIfPresent(ButtonConfigColor.self, forKey: .color) ?? .default
        if let entries = try container.decodeIfPresent([ButtonActionEntry].self, forKey: .actions) {
            actions = entries
        } else if let legacyAction = try container.decodeIfPresent(ButtonModuleAction.self, forKey: .action) {
            let legacyOptions = try container.decodeIfPresent(AppControlRefreshDeviceOptions.self, forKey: .appControlRefreshDeviceOptions) ?? AppControlRefreshDeviceOptions()
            actions = [ButtonActionEntry(action: legacyAction, appControlRefreshDeviceOptions: legacyOptions)]
        } else {
            // No saved command at all: none, rather than an invented one.
            actions = []
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(title, forKey: .title)
        try container.encode(subtitle, forKey: .subtitle)
        try container.encode(actions, forKey: .actions)
        try container.encode(icon, forKey: .icon)
        try container.encode(behavior, forKey: .behavior)
        try container.encode(availability, forKey: .availability)
        try container.encode(feedback, forKey: .feedback)
        try container.encode(statePresentation, forKey: .statePresentation)
        try container.encode(color, forKey: .color)
    }
}

extension ButtonConfig {
    /// Where the button works, as one choice. Older buttons could be "Live Mode only" and
    /// also "Allow while editing", which together mean always.
    var worksIn: ButtonModuleLiveModeRequirement {
        get {
            availability.liveModeRequirement == .liveOnly && behavior.allowsTriggerWhileEditing
                ? .always
                : availability.liveModeRequirement
        }
        set {
            availability.liveModeRequirement = newValue
            behavior.allowsTriggerWhileEditing = false
        }
    }
}

struct ButtonGroupSharedStyle: Codable, Equatable {
    var cornerRadius: Double
    var horizontalPadding: Double
    var verticalPadding: Double
    var buttonSpacing: Double

    init(
        cornerRadius: Double = 12,
        horizontalPadding: Double = 12,
        verticalPadding: Double = 10,
        buttonSpacing: Double = 8
    ) {
        self.cornerRadius = cornerRadius
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.buttonSpacing = buttonSpacing
    }

    static var `default`: ButtonGroupSharedStyle {
        ButtonGroupSharedStyle()
    }

    enum CodingKeys: String, CodingKey {
        case cornerRadius, horizontalPadding, verticalPadding, buttonSpacing
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cornerRadius = try container.decodeIfPresent(Double.self, forKey: .cornerRadius) ?? 12
        horizontalPadding = try container.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? 12
        verticalPadding = try container.decodeIfPresent(Double.self, forKey: .verticalPadding) ?? 10
        buttonSpacing = try container.decodeIfPresent(Double.self, forKey: .buttonSpacing) ?? 8
    }
}

struct ButtonGroupLayout: Codable, Equatable {
    var columnsPerRow: Int?  // nil = auto-wrap

    init(columnsPerRow: Int? = nil) {
        self.columnsPerRow = columnsPerRow
    }

    enum CodingKeys: String, CodingKey { case columnsPerRow }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        columnsPerRow = try container.decodeIfPresent(Int.self, forKey: .columnsPerRow)
    }
}

struct ButtonModuleIcon: Codable, Equatable {
    var source: ButtonModuleIconSource
    var preset: ButtonModulePresetIcon
    var systemName: String
    var placement: ButtonModuleIconPlacement
    var size: Double
    var color: CodableColor?

    init(
        source: ButtonModuleIconSource = .none,
        preset: ButtonModulePresetIcon = .play,
        systemName: String = "",
        placement: ButtonModuleIconPlacement = .leading,
        size: Double = 18,
        color: CodableColor? = nil
    ) {
        self.source = source
        self.preset = preset
        self.systemName = systemName
        self.placement = placement
        self.size = size
        self.color = color
    }

    enum CodingKeys: String, CodingKey {
        case source
        case preset
        case systemName
        case placement
        case size
        case color
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacySystemName = try container.decodeIfPresent(String.self, forKey: .systemName) ?? ""
        let rawSource = try container.decodeIfPresent(ButtonModuleIconSource.self, forKey: .source)
        let legacyPreset = try container.decodeIfPresent(ButtonModulePresetIcon.self, forKey: .preset) ?? .play

        switch rawSource {
        case .preset:
            source = .symbol
            systemName = legacyPreset.systemName
        case .customSymbol:
            source = .symbol
            systemName = legacySystemName
        case .symbol:
            source = .symbol
            systemName = legacySystemName
        case .some(.none):
            source = .none
            systemName = legacySystemName
        case nil:
            let trimmed = legacySystemName.trimmingCharacters(in: .whitespacesAndNewlines)
            source = trimmed.isEmpty ? .none : .symbol
            systemName = legacySystemName
        }

        preset = legacyPreset
        placement = try container.decodeIfPresent(ButtonModuleIconPlacement.self, forKey: .placement) ?? .leading
        size = try container.decodeIfPresent(Double.self, forKey: .size) ?? 18
        color = try container.decodeIfPresent(CodableColor.self, forKey: .color)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let writtenSource: ButtonModuleIconSource = (source == .preset || source == .customSymbol) ? .symbol : source
        try container.encode(writtenSource, forKey: .source)
        try container.encode(systemName, forKey: .systemName)
        try container.encode(placement, forKey: .placement)
        try container.encode(size, forKey: .size)
        try container.encodeIfPresent(color, forKey: .color)
        // preset field intentionally not encoded — it is legacy only
    }

    fileprivate var resolvedContent: ButtonModuleResolvedIconContent? {
        switch source {
        case .none:
            return nil
        case .symbol, .customSymbol:
            let trimmed = systemName.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : .symbol(trimmed)
        case .preset:
            return .symbol(preset.systemName)
        }
    }
}

enum ButtonModuleIconSource: String, CaseIterable, Identifiable, Codable {
    case none
    case symbol
    // Legacy decode-only — never written, never shown in UI
    case preset
    case customSymbol

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None"
        case .symbol, .preset, .customSymbol: return "Symbol"
        }
    }
}

enum ButtonModulePresetIcon: String, CaseIterable, Identifiable, Codable {
    case play
    case stop
    case pause
    case live
    case record
    case microphone
    case transcript
    case waveform
    case refresh
    case save
    case next
    case previous
    case automation
    case light
    case power
    case warning

    var id: String { rawValue }

    var title: String {
        switch self {
        case .play: return "Play"
        case .stop: return "Stop"
        case .pause: return "Pause"
        case .live: return "Live"
        case .record: return "Record"
        case .microphone: return "Microphone"
        case .transcript: return "Transcript"
        case .waveform: return "Waveform"
        case .refresh: return "Refresh"
        case .save: return "Save"
        case .next: return "Next"
        case .previous: return "Previous"
        case .automation: return "Automation"
        case .light: return "Light"
        case .power: return "Power"
        case .warning: return "Warning"
        }
    }

    var systemName: String {
        switch self {
        case .play: return "play.fill"
        case .stop: return "stop.fill"
        case .pause: return "pause.fill"
        case .live: return "dot.radiowaves.left.and.right"
        case .record: return "record.circle.fill"
        case .microphone: return "mic.fill"
        case .transcript: return "text.bubble.fill"
        case .waveform: return "waveform"
        case .refresh: return "arrow.clockwise"
        case .save: return "square.and.arrow.down.fill"
        case .next: return "forward.fill"
        case .previous: return "backward.fill"
        case .automation: return "bolt.fill"
        case .light: return "lightbulb.fill"
        case .power: return "power"
        case .warning: return "exclamationmark.triangle.fill"
        }
    }
}

enum ButtonModuleIconPlacement: String, CaseIterable, Identifiable, Codable {
    case leading
    case top

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leading: return "Beside the label"
        case .top: return "Above the label"
        }
    }
}

struct ButtonModuleStatePresentation: Codable, Equatable {
    var source: ButtonModuleStateSource
    var showsBadge: Bool
    var selectedTabIndex: Int
    var activeTitle: String
    var inactiveTitle: String
    var activeSubtitle: String
    var inactiveSubtitle: String
    var activeIconToken: String
    var inactiveIconToken: String

    init(
        source: ButtonModuleStateSource = .none,
        showsBadge: Bool = true,
        selectedTabIndex: Int = 1,
        activeTitle: String = "",
        inactiveTitle: String = "",
        activeSubtitle: String = "",
        inactiveSubtitle: String = "",
        activeIconToken: String = "",
        inactiveIconToken: String = ""
    ) {
        self.source = source
        self.showsBadge = showsBadge
        self.selectedTabIndex = selectedTabIndex
        self.activeTitle = activeTitle
        self.inactiveTitle = inactiveTitle
        self.activeSubtitle = activeSubtitle
        self.inactiveSubtitle = inactiveSubtitle
        self.activeIconToken = activeIconToken
        self.inactiveIconToken = inactiveIconToken
    }

    enum CodingKeys: String, CodingKey {
        case source
        case showsBadge
        case selectedTabIndex
        case activeTitle
        case inactiveTitle
        case activeSubtitle
        case inactiveSubtitle
        case activeIconToken
        case inactiveIconToken
        case activeSystemImage
        case inactiveSystemImage
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        source = try container.decodeIfPresent(ButtonModuleStateSource.self, forKey: .source) ?? .none
        showsBadge = try container.decodeIfPresent(Bool.self, forKey: .showsBadge) ?? true
        selectedTabIndex = max(1, try container.decodeIfPresent(Int.self, forKey: .selectedTabIndex) ?? 1)
        activeTitle = try container.decodeIfPresent(String.self, forKey: .activeTitle) ?? ""
        inactiveTitle = try container.decodeIfPresent(String.self, forKey: .inactiveTitle) ?? ""
        activeSubtitle = try container.decodeIfPresent(String.self, forKey: .activeSubtitle) ?? ""
        inactiveSubtitle = try container.decodeIfPresent(String.self, forKey: .inactiveSubtitle) ?? ""
        activeIconToken = try container.decodeIfPresent(String.self, forKey: .activeIconToken)
            ?? container.decodeIfPresent(String.self, forKey: .activeSystemImage)
            ?? ""
        inactiveIconToken = try container.decodeIfPresent(String.self, forKey: .inactiveIconToken)
            ?? container.decodeIfPresent(String.self, forKey: .inactiveSystemImage)
            ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(source, forKey: .source)
        try container.encode(showsBadge, forKey: .showsBadge)
        try container.encode(selectedTabIndex, forKey: .selectedTabIndex)
        try container.encode(activeTitle, forKey: .activeTitle)
        try container.encode(inactiveTitle, forKey: .inactiveTitle)
        try container.encode(activeSubtitle, forKey: .activeSubtitle)
        try container.encode(inactiveSubtitle, forKey: .inactiveSubtitle)
        try container.encode(activeIconToken, forKey: .activeIconToken)
        try container.encode(inactiveIconToken, forKey: .inactiveIconToken)
    }
}

enum ButtonModuleStateSource: String, CaseIterable, Identifiable, Codable {
    case none
    case liveMode
    case splLogging
    case toggle
    case running
    case error
    case success
    case failure
    case selectedTab

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None"
        case .liveMode: return "Live Mode"
        case .splLogging: return "SPL logging"
        case .toggle: return "Toggle state"
        case .running: return "Running"
        case .error: return "Error state"
        case .success: return "Last result: success"
        case .failure: return "Last result: failure"
        case .selectedTab: return "Selected tab"
        }
    }
}

struct ButtonModuleStyle: Codable, Equatable {
    var useTileTextFormatting: Bool
    var textAlignment: TextJustificationStyle
    var titleFontSize: Double
    var titleFontWeight: PersonFontWeight
    var titleColor: CodableColor
    var subtitleFontSize: Double
    var subtitleFontWeight: PersonFontWeight
    var subtitleColor: CodableColor
    var backgroundColor: CodableColor
    var borderColor: CodableColor
    var borderWidth: Double
    var cornerRadius: Double
    var horizontalPadding: Double
    var verticalPadding: Double

    static var `default`: ButtonModuleStyle {
        ButtonModuleStyle(
            useTileTextFormatting: true,
            textAlignment: .center,
            titleFontSize: 16,
            titleFontWeight: .semibold,
            titleColor: CodableColor(Color.white),
            subtitleFontSize: 12,
            subtitleFontWeight: .regular,
            subtitleColor: CodableColor(Color.white.opacity(0.7)),
            backgroundColor: CodableColor(Color.white.opacity(0.12)),
            borderColor: CodableColor(Color.white.opacity(0.18)),
            borderWidth: 1,
            cornerRadius: 12,
            horizontalPadding: 12,
            verticalPadding: 10
        )
    }
}

enum ButtonModuleAction: Equatable, Codable {
    case internalCommand(InternalButtonCommand)
    case osc(OSCButtonAction)
    case midi(MIDIButtonAction)
    /// A command for a KLANG processor (cue, mute, level, snapshot).
    case klang(KLANGActionConfig)
    /// A command for the music app on this Mac (play, pause, volume, fade).
    case music(MusicActionConfig)
    /// Press a Companion button or set a Companion variable. Relay 2.2.0 to 2.3.1 can't read
    /// this command and keep its tile as a placeholder.
    case companion(CompanionActionConfig)

    enum CodingKeys: String, CodingKey {
        case type
        case internalCommand
        case osc
        case midi
        case klang
        case music
        case companion
    }

    enum Kind: String, Codable {
        case internalCommand
        case osc
        case midi
        case klang
        case music
        case companion
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .type)
        switch kind {
        case .internalCommand:
            let command = try container.decode(InternalButtonCommand.self, forKey: .internalCommand)
            self = .internalCommand(command)
        case .osc:
            let action = try container.decode(OSCButtonAction.self, forKey: .osc)
            self = .osc(action)
        case .midi:
            let action = try container.decode(MIDIButtonAction.self, forKey: .midi)
            self = .midi(action)
        case .klang:
            let action = try container.decode(KLANGActionConfig.self, forKey: .klang)
            self = .klang(action)
        case .music:
            let action = try container.decode(MusicActionConfig.self, forKey: .music)
            self = .music(action)
        case .companion:
            let action = try container.decode(CompanionActionConfig.self, forKey: .companion)
            self = .companion(action)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .internalCommand(let command):
            try container.encode(Kind.internalCommand, forKey: .type)
            try container.encode(command, forKey: .internalCommand)
        case .osc(let action):
            try container.encode(Kind.osc, forKey: .type)
            try container.encode(action, forKey: .osc)
        case .midi(let action):
            try container.encode(Kind.midi, forKey: .type)
            try container.encode(action, forKey: .midi)
        case .klang(let action):
            try container.encode(Kind.klang, forKey: .type)
            try container.encode(action, forKey: .klang)
        case .music(let action):
            try container.encode(Kind.music, forKey: .type)
            try container.encode(action, forKey: .music)
        case .companion(let action):
            try container.encode(Kind.companion, forKey: .type)
            try container.encode(action, forKey: .companion)
        }
    }
}

/// What came of starting one command on a Button tile.
enum ButtonActionOutcome {
    /// Already known. The failure is the message to show, or nil when it was sent.
    case finished(failure: String?)
    /// The answer is still on its way.
    case waiting(Task<String?, Never>)

    /// The messages of the commands that failed, in the order they were started.
    static func failures(in outcomes: [ButtonActionOutcome]) async -> [String] {
        var failures: [String] = []
        for outcome in outcomes {
            switch outcome {
            case .finished(let failure): if let failure { failures.append(failure) }
            case .waiting(let answer): if let failure = await answer.value { failures.append(failure) }
            }
        }
        return failures
    }
}

enum InternalButtonCommand: String, CaseIterable, Identifiable, Codable {
    case resetSpl
    case clearLiveTranscription
    case selectFirstTab
    case selectPreviousTab
    case selectNextTab
    case selectLastTab
    case refreshPCO
    case resyncDeviceNames
    case switchToCanvasView
    case switchToAutomationView
    case enterLiveMode
    case exitLiveMode
    case toggleLiveMode
    case holdAutomations
    case resumeAutomations
    case toggleHoldAutomations
    case saveDashboard
    case saveDashboardAs
    case startSplLogging
    case stopSplLogging
    case toggleSplLogging

    var id: String { rawValue }

    var title: String {
        switch self {
        case .resetSpl: return "Clear SPL meters"
        case .clearLiveTranscription: return "Clear live transcript"
        case .selectFirstTab: return "Select first tab"
        case .selectPreviousTab: return "Select previous tab"
        case .selectNextTab: return "Select next tab"
        case .selectLastTab: return "Select last tab"
        case .refreshPCO: return "Refresh Planning Center"
        case .resyncDeviceNames: return "Resync console and wireless names"
        case .switchToCanvasView: return "Switch to Canvas View"
        case .switchToAutomationView: return "Switch to Automation View"
        case .enterLiveMode: return "Enter Live Mode"
        case .exitLiveMode: return "Exit Live Mode"
        case .toggleLiveMode: return "Toggle Live Mode"
        case .holdAutomations: return "Hold automations"
        case .resumeAutomations: return "Resume automations"
        case .toggleHoldAutomations: return "Toggle Hold Automations"
        case .saveDashboard: return "Save dashboard"
        case .saveDashboardAs: return "Save dashboard as"
        case .startSplLogging:  return "Start SPL logging"
        case .stopSplLogging:   return "Stop SPL logging"
        case .toggleSplLogging: return "Toggle SPL logging"
        }
    }

    var appControlActionKind: DashboardGraph.AppControlActionConfig.ActionKind {
        switch self {
        case .resetSpl:
            return .clearSplMeters
        case .clearLiveTranscription:
            return .clearLiveTranscript
        case .selectFirstTab:
            return .selectFirstTab
        case .selectPreviousTab:
            return .selectPreviousTab
        case .selectNextTab:
            return .selectNextTab
        case .selectLastTab:
            return .selectLastTab
        case .refreshPCO:
            return .refreshPCO
        case .resyncDeviceNames:
            return .resyncDeviceNames
        case .switchToCanvasView:
            return .switchToCanvasView
        case .switchToAutomationView:
            return .switchToAutomationView
        case .enterLiveMode:
            return .enterLiveMode
        case .exitLiveMode:
            return .exitLiveMode
        case .toggleLiveMode:
            return .toggleLiveMode
        case .holdAutomations:
            return .holdAutomations
        case .resumeAutomations:
            return .resumeAutomations
        case .toggleHoldAutomations:
            return .toggleHoldAutomations
        case .saveDashboard:
            return .saveDashboard
        case .saveDashboardAs:
            return .saveDashboardAs
        case .startSplLogging:
            return .startSplLogging
        case .stopSplLogging:
            return .stopSplLogging
        case .toggleSplLogging:
            return .toggleSplLogging
        }
    }
}

struct OSCButtonAction: Equatable, Codable {
    var endpoint: OSCEndpoint
    var address: String
    var argument: OSCButtonArgument?

    init(
        endpoint: OSCEndpoint = OSCEndpoint(host: "127.0.0.1", port: 8000),
        address: String = "/relay/button",
        argument: OSCButtonArgument? = nil
    ) {
        self.endpoint = endpoint
        self.address = address
        self.argument = argument
    }
}

enum OSCButtonArgument: Equatable, Codable {
    case int(Int)
    case float(Double)
    case string(String)
    case bool(Bool)

    enum CodingKeys: String, CodingKey {
        case type
        case int
        case float
        case string
        case bool
    }

    enum Kind: String, Codable {
        case int
        case float
        case string
        case bool
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .type)
        switch kind {
        case .int:
            self = .int(try container.decode(Int.self, forKey: .int))
        case .float:
            self = .float(try container.decode(Double.self, forKey: .float))
        case .string:
            self = .string(try container.decode(String.self, forKey: .string))
        case .bool:
            self = .bool(try container.decode(Bool.self, forKey: .bool))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .int(let value):
            try container.encode(Kind.int, forKey: .type)
            try container.encode(value, forKey: .int)
        case .float(let value):
            try container.encode(Kind.float, forKey: .type)
            try container.encode(value, forKey: .float)
        case .string(let value):
            try container.encode(Kind.string, forKey: .type)
            try container.encode(value, forKey: .string)
        case .bool(let value):
            try container.encode(Kind.bool, forKey: .type)
            try container.encode(value, forKey: .bool)
        }
    }
}

struct MIDIButtonAction: Equatable, Codable {
    var destinationID: Int32?
    var kind: MIDIMessageKind
    var channel: Int
    var note: Int
    var velocity: Int
    var control: Int
    var value: Int
    var program: Int

    init(
        destinationID: Int32? = nil,
        kind: MIDIMessageKind = .noteOn,
        channel: Int = 1,
        note: Int = 60,
        velocity: Int = 100,
        control: Int = 1,
        value: Int = 127,
        program: Int = 0
    ) {
        self.destinationID = destinationID
        self.kind = kind
        self.channel = channel
        self.note = note
        self.velocity = velocity
        self.control = control
        self.value = value
        self.program = program
    }
}

// MARK: - Tile Rendering

/// Decides whether Button modules draw interactive Liquid Glass or a flat fill.
///
/// Each glass button is a live blur layer, and a dashboard can hold dozens of them,
/// which older Intel GPUs struggle with. The flat fill is the look Relay already
/// uses before macOS 26 and in LAN snapshots.
enum ButtonModuleBackgroundStyle {
    /// UserDefaults key for the "Reduce glass effects on buttons" setting.
    static let reduceGlassKey = "dashboard_reduceButtonGlass"

    /// Intel Macs start with the flat fill; everything else starts with glass.
    static var reducesGlassByDefault: Bool {
        #if os(macOS) && arch(x86_64)
        return true
        #else
        return false
        #endif
    }

    /// Glass only when transparency is allowed, the setting is off and the
    /// button isn't being rendered into a LAN snapshot.
    static func usesGlass(
        reduceTransparency: Bool,
        reduceGlassSetting: Bool,
        isLANSnapshotRendering: Bool
    ) -> Bool {
        !reduceTransparency && !reduceGlassSetting && !isLANSnapshotRendering
    }
}

/// What a button is showing right now. One look at a time, the most urgent first.
enum ButtonTileLook: Equatable {
    case idle, active, running, succeeded, failed

    static func resolve(hasError: Bool, failed: Bool, succeeded: Bool, running: Bool, active: Bool) -> ButtonTileLook {
        if hasError || failed { return .failed }
        if succeeded { return .succeeded }
        if running { return .running }
        return active ? .active : .idle
    }
}

/// Draws a button and its press: the whole button sinks a little and lightens the moment
/// it's pressed, and lets go if the pointer slides off. The lighter fill stays with Reduce
/// Motion or "Animate press" off, so a press always shows.
private struct ButtonTileStyle: ButtonStyle {
    let look: ButtonTileLook
    let color: ButtonConfigColor
    let cornerRadius: Double
    let isDimmed: Bool
    let animatesPress: Bool
    let usesGlass: Bool

    func makeBody(configuration: Configuration) -> some View {
        ButtonTileBody(configuration: configuration, style: self)
    }

    private struct ButtonTileBody: View {
        let configuration: ButtonStyleConfiguration
        let style: ButtonTileStyle
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovering = false

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: style.cornerRadius, style: .continuous)
        }

        private var highlight: Double {
            if configuration.isPressed { return 0.16 }
            return isHovering && isEnabled ? 0.05 : 0
        }

        var body: some View {
            configuration.label
                .background {
                    ZStack {
                        surface
                        shape.fill(style.color.titleColor.swiftUIColor.opacity(highlight))
                        shape.strokeBorder(border, lineWidth: borderWidth)
                    }
                }
                .contentShape(shape)
                .opacity(style.isDimmed ? 0.55 : 1)
                .scaleEffect(configuration.isPressed && style.animatesPress && !reduceMotion ? 0.96 : 1)
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: isHovering)
                .onHover { isHovering = $0 }
        }

        @ViewBuilder
        private var surface: some View {
            // Not `.interactive()`: the press above is the one press effect, and it can be turned off.
            if style.usesGlass, #available(macOS 26.0, iOS 26.0, *) {
                Color.clear.glassEffect(.regular.tint(fill), in: shape)
            } else {
                shape.fill(fill)
            }
        }

        private var fill: Color {
            switch style.look {
            case .failed: return .red.opacity(0.22)
            case .succeeded: return .green.opacity(0.20)
            case .running: return .orange.opacity(0.18)
            case .active:
                var color = style.color.backgroundColor
                color.alpha = min(1, color.alpha + 0.18)
                return color.swiftUIColor
            case .idle: return style.color.backgroundColor.swiftUIColor
            }
        }

        private var border: Color {
            switch style.look {
            case .failed: return .red.opacity(0.85)
            case .succeeded: return .green.opacity(0.78)
            case .running: return .orange.opacity(0.72)
            case .active: return style.color.titleColor.swiftUIColor.opacity(0.75)
            case .idle:
                return contrast == .increased
                    ? style.color.titleColor.swiftUIColor.opacity(0.75)
                    : style.color.borderColor.swiftUIColor
            }
        }

        private var borderWidth: CGFloat {
            style.look == .active || style.look == .failed || contrast == .increased ? 1.5 : 1
        }
    }
}

/// The small label in a button's corner. `isCompact` drops the words, for buttons too small
/// to show them beside the label.
private struct ButtonStatusBadge: View {
    let style: ButtonModuleStatusBadgeStyle
    let isActive: Bool
    let isCompact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPulsedDown = false

    /// Dark green: white on system green is ~2:1 contrast; this is ~5:1.
    private static let activeGreen = Color(red: 0.08, green: 0.45, blue: 0.22)
    private static let backing = Color.black.opacity(0.6)

    var body: some View {
        content
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(isCompact ? 4 : 0)
            .padding(.horizontal, isCompact ? 0 : 8)
            .padding(.vertical, isCompact ? 0 : 3)
            .background(background, in: Capsule(style: .continuous))
    }

    private var background: Color {
        if case .capsule = style, isActive { return Self.activeGreen }
        return Self.backing
    }

    @ViewBuilder
    private var content: some View {
        switch style {
        case .capsule(let activeLabel, let inactiveLabel):
            if isCompact {
                dot(isActive ? .white : .white.opacity(0.45))
            } else {
                Text(isActive ? activeLabel : inactiveLabel).opacity(isActive ? 1 : 0.8)
            }
        case .pulse(let activeLabel, let inactiveLabel):
            HStack(spacing: 5) {
                dot(isActive ? .red : .white.opacity(0.45))
                    .opacity(isActive && isPulsedDown ? 0.3 : 1)
                    // Reduce Motion: a steady dot; the "REC" word still carries the state.
                    .animation(
                        isActive && !reduceMotion ? .easeInOut(duration: 0.8).repeatForever(autoreverses: true) : nil,
                        value: isPulsedDown
                    )
                if !isCompact { Text(isActive ? activeLabel : inactiveLabel).opacity(isActive ? 1 : 0.8) }
            }
            .onAppear { isPulsedDown = isActive && !reduceMotion }
            .onChange(of: isActive && !reduceMotion) { _, pulses in isPulsedDown = pulses }
        case .success(let label):
            symbol("checkmark.circle.fill", .green, label)
        case .failure(let label):
            symbol("xmark.octagon.fill", .red, label)
        case .unavailable(let label):
            symbol("nosign", .white, label)
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: 8, height: 8)
    }

    private func symbol(_ name: String, _ color: Color, _ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: name).foregroundStyle(color)
            if !isCompact { Text(label) }
        }
    }
}

struct ButtonItemView: View {
    @Environment(\.tileTextFormatting) private var tileTextFormatting
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering
    @AppStorage(ButtonModuleBackgroundStyle.reduceGlassKey)
    private var reduceGlassSetting: Bool = ButtonModuleBackgroundStyle.reducesGlassByDefault
    let config: ButtonConfig
    let sharedStyle: ButtonGroupSharedStyle
    let moduleNodeId: UUID
    let buttonCount: Int
    let isLiveMode: Bool
    let onInternalCommand: (InternalButtonCommand, AppControlRefreshDeviceOptions, UUID) -> Void
    /// Has the computer that shares this tab run what the button starts there. Nil when nothing
    /// was passed on; otherwise the answer is what went wrong, or nil.
    var pressOnHost: (ButtonConfig) -> Task<String?, Never>? = { _ in nil }

    @State private var splLoggingManager = SPLLoggingManager.shared
    @State private var selectedTabIndex: Int = 0
    @State private var showsConfirmation = false
    @State private var showsErrorDetail = false

    /// On, running and failed. Kept outside the view so it survives a tab change.
    private var runtime: ButtonRuntimeState {
        ButtonRuntimeStore.shared.state(moduleNodeId: moduleNodeId, buttonId: config.id)
    }

    var body: some View {
        let look = resolvedLook
        let unavailableReason = resolvedUnavailableReason

        Button(action: handlePrimaryAction) {
            label
                .padding(.vertical, sharedStyle.verticalPadding)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: frameAlignment)
        }
        .buttonStyle(ButtonTileStyle(
            look: look,
            color: config.color,
            cornerRadius: sharedStyle.cornerRadius,
            // A running or just-finished button can't be pressed for a moment, but that's
            // when it has something to say: only a waiting button dims.
            isDimmed: unavailableReason != nil && (look == .idle || look == .active),
            animatesPress: config.feedback.animatePress,
            usesGlass: ButtonModuleBackgroundStyle.usesGlass(
                reduceTransparency: reduceTransparency,
                reduceGlassSetting: reduceGlassSetting,
                isLANSnapshotRendering: isLANSnapshotRendering
            )
        ))
        .disabled(unavailableReason != nil)
        // Taps on a disabled tile still fall through to the canvas (tile selection).
        .allowsHitTesting(unavailableReason == nil)
        .accessibilityLabel(accessibilityLabelText(title: resolvedTitle, subtitle: resolvedSubtitle, icon: resolvedIconContent))
        .accessibilityValue(accessibilityValueText(isStateActive: resolvedStateIsActive, unavailableReason: unavailableReason))
        .overlay(alignment: .bottom) { footnote(look: look, unavailableReason: unavailableReason) }
        .overlay(alignment: .topTrailing) { cornerStatus(look: look, unavailableReason: unavailableReason) }
        .animation(.easeOut(duration: 0.18), value: look)
        .onChange(of: runtime.errorMessage) { _, message in
            // Cleared elsewhere (e.g. the next run starting): drop the popover request
            // too, so the next failure doesn't pop it open by itself.
            if message == nil { showsErrorDetail = false }
        }
        .task(id: runtime.cooldownUntil) {
            // Nothing else redraws the button when its cooldown runs out.
            let runtime = self.runtime
            guard let cooldownUntil = runtime.cooldownUntil else { return }
            try? await Task.sleep(for: .seconds(max(0, cooldownUntil.timeIntervalSinceNow)))
            if !Task.isCancelled, runtime.cooldownUntil == cooldownUntil { runtime.cooldownUntil = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: .relayTabDidChange)) { note in
            if let index = note.userInfo?["tabIndex"] as? Int {
                selectedTabIndex = index
            }
        }
        .confirmationDialog(
            Self.confirmationTitle(custom: config.behavior.confirmationTitle, buttonName: resolvedTitle),
            isPresented: $showsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Run") { executeConfiguredAction() }
            Button("Cancel", role: .cancel) {}
        } message: {
            if !confirmationMessage.isEmpty { Text(confirmationMessage) }
        }
    }

    // MARK: - State resolution

    private var resolvedStateIsActive: Bool {
        switch config.statePresentation.source {
        case .none: return false
        case .liveMode: return isLiveMode
        case .splLogging: return splLoggingManager.settings.isLogging
        case .toggle: return runtime.isToggleOn
        case .running: return runtime.isRunning
        case .error: return runtime.errorMessage != nil
        case .success: return runtime.succeededRecently
        case .failure: return runtime.failedRecently
        case .selectedTab: return (selectedTabIndex + 1) == config.statePresentation.selectedTabIndex
        }
    }

    private var resolvedLook: ButtonTileLook {
        .resolve(
            hasError: runtime.errorMessage != nil,
            failed: runtime.failedRecently,
            succeeded: runtime.succeededRecently,
            running: runtime.isRunning && config.feedback.showsRunningIndicator,
            active: resolvedStateIsActive
        )
    }

    private var isCoolingDown: Bool {
        if let cooldownUntil = runtime.cooldownUntil { return cooldownUntil > Date() }
        return false
    }

    private var resolvedUnavailableReason: String? {
        var availability = config.availability
        // A press during a cooldown is always refused, so always say so. (Older buttons could
        // turn this off, and then ignored presses without a word.)
        availability.disablesDuringCooldown = true
        return availability.unavailableReason(
            isLiveMode: isLiveMode,
            allowsTriggerWhileEditing: config.behavior.allowsTriggerWhileEditing,
            isStateActive: resolvedStateIsActive,
            isRunning: runtime.isRunning,
            isCoolingDown: isCoolingDown
        )
    }

    // MARK: - Status on the tile

    #if os(iOS)
    private static let minimumHitTarget: CGFloat = 44
    #else
    private static let minimumHitTarget: CGFloat = 28
    #endif

    static func firstLine(of message: String) -> String {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmed
    }

    /// A spoken name for an SF Symbol, e.g. "play.circle.fill" -> "play circle".
    static func spokenSymbolName(_ systemName: String) -> String {
        systemName
            .split(separator: ".")
            .map(String.init)
            .filter { $0 != "fill" }
            .joined(separator: " ")
    }

    /// The question asked before a button runs. It names the button unless the owner wrote their own.
    static func confirmationTitle(custom: String, buttonName: String) -> String {
        let custom = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { return custom }
        let name = buttonName.split(whereSeparator: \.isNewline).joined(separator: " ")
        return name.isEmpty ? "Run this button?" : "Run “\(name)”?"
    }

    /// As many lines as there are words, so a long word shrinks to fit instead of
    /// breaking in the middle ("Worshi-p").
    static func titleLineLimit(_ title: String) -> Int {
        max(1, title.split(whereSeparator: \.isWhitespace).count)
    }

    @ViewBuilder
    private func cornerStatus(look: ButtonTileLook, unavailableReason: String?) -> some View {
        if runtime.errorMessage != nil {
            errorBadgeButton
        } else {
            Group {
                if look == .running {
                    ProgressView()
                        .controlSize(.small)
                        .padding(8)
                } else if let badge = statusBadgeStyle {
                    cornerBadge(badge)
                } else if let unavailableReason, !isLANSnapshotRendering {
                    reasonWithoutRoomForFootnote(unavailableReason)
                }
            }
            // Part of the button: a press goes through, and VoiceOver reads the button's value.
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }

    /// The badge with its words where they clear the label, above or beside it; otherwise
    /// just its symbol. Laid out rather than measured, so browser pictures get it right too.
    private func cornerBadge(_ style: ButtonModuleStatusBadgeStyle) -> some View {
        let full = ButtonStatusBadge(style: style, isActive: resolvedStateIsActive, isCompact: false)
            .padding(.top, 5)
            .padding(.horizontal, 6)
        return ViewThatFits(in: .vertical) {
            VStack(alignment: .trailing, spacing: 0) {
                full
                labelSpace.frame(maxWidth: .infinity)
                full.hidden()
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 0) {
                    full.hidden()
                    labelSpace
                    full
                }
                ButtonStatusBadge(style: style, isActive: resolvedStateIsActive, isCompact: true).padding(5)
            }
        }
    }

    /// A one-line note under the label, only where there's room for it.
    @ViewBuilder
    private func footnote(look: ButtonTileLook, unavailableReason: String?) -> some View {
        Group {
            if let runtimeErrorMessage = runtime.errorMessage {
                ViewThatFits(in: .vertical) {
                    aboveFootnote(statusFootnote(
                        Self.firstLine(of: runtimeErrorMessage),
                        systemImage: "exclamationmark.triangle.fill",
                        tint: Color(red: 0.75, green: 0.1, blue: 0.1)
                    ))
                    // The corner button still opens the full message.
                    Color.clear.frame(width: 0, height: 0)
                }
            } else if let unavailableReason, look == .idle || look == .active, !isLANSnapshotRendering {
                ViewThatFits(in: .vertical) {
                    aboveFootnote(reasonFootnote(unavailableReason))
                    Color.clear.frame(width: 0, height: 0)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func reasonFootnote(_ reason: String) -> some View {
        statusFootnote(reason, systemImage: "nosign", tint: Color.black.opacity(0.6))
    }

    private func aboveFootnote(_ note: some View) -> some View {
        VStack(spacing: 0) {
            note.hidden()
            labelSpace
            note
        }
    }

    /// The corner symbol for a button too short for its footnote. Empty when the footnote fits.
    private func reasonWithoutRoomForFootnote(_ reason: String) -> some View {
        ViewThatFits(in: .vertical) {
            aboveFootnote(reasonFootnote(reason)).hidden()
            ButtonStatusBadge(style: .unavailable(label: reason), isActive: false, isCompact: true).padding(5)
        }
    }

    /// The label's own size with nothing drawn, to keep badges and notes clear of it.
    private var labelSpace: some View {
        label.hidden()
    }

    private var errorBadgeButton: some View {
        Button {
            showsErrorDetail = true
        } label: {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.red)
                .padding(5)
                .background(Color.black.opacity(0.6), in: Circle())
                .frame(minWidth: Self.minimumHitTarget, minHeight: Self.minimumHitTarget)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(2)
        .help(runtime.errorMessage ?? "Action failed")
        .accessibilityLabel("Action failed")
        .accessibilityValue(runtime.errorMessage ?? "")
        .accessibilityHint("Shows the error")
        .popover(isPresented: $showsErrorDetail, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Action failed", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Text(runtime.errorMessage ?? "")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("Close") { showsErrorDetail = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Dismiss Warning") {
                        showsErrorDetail = false
                        runtime.errorMessage = nil
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(minWidth: 240, idealWidth: 300, maxWidth: 360)
            .presentationCompactAdaptation(.popover)
        }
    }

    private func statusFootnote(_ text: String, systemImage: String, tint: Color) -> some View {
        Label(text, systemImage: systemImage)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(tint, in: Capsule(style: .continuous))
            .padding(.horizontal, 6)
            .padding(.bottom, 5)
    }

    private func accessibilityLabelText(title: String, subtitle: String, icon: ButtonModuleResolvedIconContent?) -> String {
        let text = [title, subtitle].filter { !$0.isEmpty }.joined(separator: ", ")
        if !text.isEmpty { return text }
        if case .symbol(let systemName)? = icon {
            let spoken = Self.spokenSymbolName(systemName)
            if !spoken.isEmpty { return spoken }
        }
        return "Button"
    }

    private func accessibilityValueText(isStateActive: Bool, unavailableReason: String?) -> String {
        var parts: [String] = []
        if let badge = statusBadgeStyle {
            switch badge {
            case .capsule(let activeLabel, let inactiveLabel), .pulse(let activeLabel, let inactiveLabel):
                parts.append(isStateActive ? activeLabel : inactiveLabel)
            case .success(let label), .failure(let label), .unavailable(let label):
                parts.append(label)
            }
        } else if config.statePresentation.source != .none {
            parts.append(isStateActive ? "On" : "Off")
        }
        if runtime.isRunning { parts.append("Running") }
        if let runtimeErrorMessage = runtime.errorMessage { parts.append("Error: \(Self.firstLine(of: runtimeErrorMessage))") }
        if let unavailableReason, unavailableReason != "Running" { parts.append(unavailableReason) }
        return parts.joined(separator: ", ")
    }

    private var statusBadgeStyle: ButtonModuleStatusBadgeStyle? {
        guard config.statePresentation.showsBadge else { return nil }
        if config.feedback.showsResultBadge && runtime.succeededRecently { return .success(label: "Done") }
        if config.feedback.showsResultBadge && runtime.failedRecently { return .failure(label: "Failed") }
        switch config.statePresentation.source {
        case .none: return nil
        case .liveMode: return .capsule(activeLabel: "LIVE", inactiveLabel: "OFF")
        case .splLogging: return .pulse(activeLabel: "REC", inactiveLabel: "IDLE")
        case .toggle: return .capsule(activeLabel: "ON", inactiveLabel: "OFF")
        case .running: return .capsule(activeLabel: "BUSY", inactiveLabel: "IDLE")
        // A result shows once there is one: a button that has never run hasn't failed.
        case .error: return resolvedStateIsActive ? .failure(label: "Error") : nil
        case .success: return resolvedStateIsActive ? .success(label: "Done") : nil
        case .failure: return resolvedStateIsActive ? .failure(label: "Failed") : nil
        case .selectedTab: return .capsule(activeLabel: "TAB \(config.statePresentation.selectedTabIndex)", inactiveLabel: "OFF")
        }
    }

    private var confirmationMessage: String {
        config.behavior.confirmationMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Label

    private var resolvedTitle: String {
        Self.title(for: config, isActive: resolvedStateIsActive)
    }

    /// The title a button shows, with its wording for the state it's in.
    static func title(for config: ButtonConfig, isActive: Bool) -> String {
        let override = isActive ? config.statePresentation.activeTitle : config.statePresentation.inactiveTitle
        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty { return trimmedOverride }
        return config.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedSubtitle: String {
        let override = resolvedStateIsActive ? config.statePresentation.activeSubtitle : config.statePresentation.inactiveSubtitle
        let trimmedOverride = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty { return trimmedOverride }
        return config.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var resolvedIconContent: ButtonModuleResolvedIconContent? {
        let token = resolvedStateIsActive ? config.statePresentation.activeIconToken : config.statePresentation.inactiveIconToken
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? config.icon.resolvedContent : .symbol(trimmed)
    }

    private var justification: TextJustificationStyle { tileTextFormatting?.justification ?? .center }

    private var stackAlignment: HorizontalAlignment {
        switch justification { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }

    private var frameAlignment: Alignment {
        switch justification { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }

    private var textAlignment: TextAlignment {
        switch justification { case .leading: return .leading; case .center: return .center; case .trailing: return .trailing }
    }

    /// The icon, title and subtitle at their natural size, inset from the button's sides.
    private var label: some View {
        let layout = config.icon.placement == .top
            ? AnyLayout(VStackLayout(alignment: stackAlignment, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 10))
        return layout {
            if let resolvedIconContent { iconView(resolvedIconContent) }
            if !resolvedTitle.isEmpty || !resolvedSubtitle.isEmpty { textContent }
        }
        .padding(.horizontal, sharedStyle.horizontalPadding)
    }

    @ViewBuilder
    private func iconView(_ content: ButtonModuleResolvedIconContent) -> some View {
        switch content {
        case .symbol(let systemName):
            Image(systemName: systemName)
                // The title's weight, so the two read as one label; filled while active.
                .font(.system(size: config.icon.size, weight: titleWeight))
                .symbolVariant(resolvedStateIsActive ? .fill : .none)
                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                .foregroundStyle((config.color.iconColor ?? config.color.titleColor).swiftUIColor)
        }
    }

    private var titleWeight: Font.Weight {
        (tileTextFormatting?.fontWeight ?? .semibold).swiftUIFontWeight
    }

    private var textContent: some View {
        let titleSize = tileTextFormatting?.fontSize ?? 16
        return VStack(alignment: stackAlignment, spacing: 4) {
            if !resolvedTitle.isEmpty {
                Text(resolvedTitle)
                    .font(.system(size: CGFloat(titleSize), weight: titleWeight))
                    .foregroundStyle(config.color.titleColor.swiftUIColor)
                    .lineLimit(Self.titleLineLimit(resolvedTitle))
                    .minimumScaleFactor(0.6)
            }
            if !resolvedSubtitle.isEmpty {
                Text(resolvedSubtitle)
                    .font(.system(size: CGFloat(max(10, titleSize * 0.75))))
                    .foregroundStyle(config.color.subtitleColor.swiftUIColor)
                    .minimumScaleFactor(0.8)
            }
        }
        .multilineTextAlignment(textAlignment)
    }

    // MARK: - Actions

    private func handlePrimaryAction() {
        guard resolvedUnavailableReason == nil else { return }
        if config.behavior.requiresConfirmation { showsConfirmation = true } else { executeConfiguredAction() }
    }

    private func executeConfiguredAction() {
        // Taken now, so a late result lands on this dashboard's state and not the next one's.
        let runtime = self.runtime
        if config.behavior.interactionMode == .toggle { runtime.isToggleOn.toggle() }
        // Once per press, here: after the finger lifts and any confirmation. Every event a
        // button posts runs the automations linked to it, so it must not post more than one.
        emitPressEvent()
        let hostAnswer = pressOnHost(config)
        // Taken now, so turning sandbox mode off can't send the rest of this press.
        let isSandboxed = AutomationSandbox.shared.isOn
        let delayNs = UInt64(max(0, config.behavior.commandDelayMilliseconds)) * 1_000_000
        let hasInternalAction = config.actions.contains { if case .internalCommand = $0.action { return true }; return false }
        if config.behavior.cooldownSeconds > 0 { runtime.cooldownUntil = Date().addingTimeInterval(config.behavior.cooldownSeconds) }
        runtime.begin(
            // Relay's own commands report when they start and finish.
            showsRunning: hasInternalAction ? runtime.isRunning : config.feedback.showsRunningIndicator,
            badgeSeconds: resultSeconds
        )
        Task {
            var outcomes: [ButtonActionOutcome] = hostAnswer.map { [.waiting($0)] } ?? []
            for (index, entry) in config.actions.enumerated() {
                outcomes.append(execute(entry: entry, isSandboxed: isSandboxed))
                if delayNs > 0 && index < (config.actions.count - 1) {
                    try? await Task.sleep(nanoseconds: delayNs)
                }
            }
            let failures = await ButtonActionOutcome.failures(in: outcomes)
            await MainActor.run {
                if !failures.isEmpty {
                    // Show the failure even when an internal command also ran.
                    runtime.finish(failure: failures.joined(separator: "\n"))
                } else if !hasInternalAction {
                    runtime.finish(failure: nil)
                }
            }
        }
    }

    /// Starts one command. A command that has to wait for an answer doesn't hold up the next.
    private func execute(entry: ButtonActionEntry, isSandboxed: Bool) -> ButtonActionOutcome {
        if isSandboxed || AutomationSandbox.shared.isOn, let text = entry.action.sandboxText {
            AutomationSandbox.shared.log(.notSent, title: "Button tile", detail: text)
            return .finished(failure: nil)
        }
        guard case .companion(let action) = entry.action else { return .finished(failure: send(entry)) }
        let run = CompanionActionRunner.run(action, fill: { GraphRuntime.interpolateSharedValues(in: $0) })
        return .waiting(Task {
            if case .failed(let message) = await run.value { return message }
            return nil
        })
    }

    /// Runs one action. Returns a message when it couldn't be sent; nil otherwise.
    /// Internal commands report their own result through the action-node notifications.
    private func send(_ entry: ButtonActionEntry) -> String? {
        switch entry.action {
        case .companion:
            return nil // `execute(entry:)` sends these.
        case .internalCommand(let command):
            onInternalCommand(command, entry.appControlRefreshDeviceOptions, config.id)
            return nil
        case .osc(let action):
            let message = OSCMessage(address: action.address, args: action.argument.map { [$0.oscValue] } ?? [])
            guard OSCManager.shared.send(to: action.endpoint, message: message) else {
                return "OSC \(action.address) wasn't sent: check the address, host and port."
            }
            return nil
        case .midi(let action):
            guard MIDISendManager.shared.send(bytes: action.midiBytes, to: action.destinationID) else {
                return "MIDI wasn't sent: the destination isn't available."
            }
            return nil
        case .klang(let action):
            if case .failure(let refusal) = KLANGProcessorHub.shared.perform(action.command, deviceID: action.deviceId, source: "Button") {
                return refusal.localizedDescription
            }
            return nil
        case .music(let action):
            switch action.command {
            case .failure(let error):
                return error.localizedDescription
            case .success(let command):
                let hub = MusicPlayerHub.hub(for: action.app)
                if let problem = hub.immediateProblem { return problem.localizedDescription }
                hub.send(command, source: "Button")
                return nil
            }
        }
    }

    /// How long a result shows. With the badge off, a button that follows its last result
    /// keeps it until the next press; any other one just flashes its color.
    private var resultSeconds: Double? {
        let followsResult = config.statePresentation.source == .success || config.statePresentation.source == .failure
        guard config.feedback.showsResultBadge || !followsResult else { return nil }
        return config.feedback.resultBadgeDurationSeconds
    }

    private func emitPressEvent() {
        var userInfo: [AnyHashable: Any] = [
            TriggerNodeUserInfoKeys.triggerNodeId: moduleNodeId,
            TriggerNodeUserInfoKeys.source: "canvas.button",
            TriggerNodeUserInfoKeys.timestamp: Date(),
            "eventKind": "button.press"
        ]
        // For multi-button modules, include which button fired so the runtime
        // can route to the correct output port.
        if buttonCount > 1 {
            userInfo["buttonConfigId"] = config.id
        }
        NotificationCenter.default.post(
            name: TriggerNodeNotifications.fired,
            object: nil,
            userInfo: userInfo
        )
    }
}

struct ButtonModuleView: View {
    let model: ButtonModuleModel
    let moduleNodeId: UUID
    let isLiveMode: Bool
    let onInternalCommand: (InternalButtonCommand, AppControlRefreshDeviceOptions, UUID) -> Void
    var pressOnHost: (ButtonConfig) -> Task<String?, Never>? = { _ in nil }

    var body: some View {
        // Rows of equal buttons that fill the tile. Auto puts them all in one row.
        let columns = max(1, model.layout.columnsPerRow ?? model.buttons.count)
        let rows = stride(from: 0, to: model.buttons.count, by: columns).map {
            Array(model.buttons[$0..<min($0 + columns, model.buttons.count)])
        }
        VStack(spacing: model.sharedStyle.buttonSpacing) {
            ForEach(rows, id: \.first?.id) { row in
                HStack(spacing: model.sharedStyle.buttonSpacing) {
                    ForEach(row) { config in
                        buttonItem(config)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    // Keep a short last row in line with the columns above it.
                    ForEach(row.count..<max(row.count, columns), id: \.self) { _ in
                        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func buttonItem(_ config: ButtonConfig) -> some View {
        ButtonItemView(
            config: config,
            sharedStyle: model.sharedStyle,
            moduleNodeId: moduleNodeId,
            buttonCount: model.buttons.count,
            isLiveMode: isLiveMode,
            onInternalCommand: onInternalCommand,
            pressOnHost: pressOnHost
        )
    }
}

fileprivate enum ButtonModuleResolvedIconContent {
    case symbol(String)
}

fileprivate enum ButtonModuleStatusBadgeStyle {
    case capsule(activeLabel: String, inactiveLabel: String)
    case pulse(activeLabel: String, inactiveLabel: String)
    case success(label: String)
    case failure(label: String)
    case unavailable(label: String)
}

// MARK: - Settings

struct ButtonModuleSettingsView: View {
    @Binding var model: ButtonModuleModel
    let onPersist: () -> Void

    @State private var midiDestinations: [MIDIDestinationOption] = []
    @State private var persistDebounceTask: Task<Void, Never>? = nil
    /// The button whose settings show under the list. Falls back to the first button.
    @State private var selectedButtonID: UUID? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedCommandIDs: Set<String> = []  // "configId:actionId"
    @State private var expandedActiveOverrideIDs: Set<UUID> = []
    @State private var expandedInactiveOverrideIDs: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ModuleSettingsSection(
                "Buttons",
                footnote: model.buttons.count > 1 ? "Select a button to edit it below." : nil
            ) {
                buttonsSection
            }

            if let index = selectedButtonIndex {
                buttonSettingsBody(for: buttonBinding(at: index))
            }

            ModuleSettingsSection("Layout", footnote: "Shared by every button in this tile.") {
                moduleLayoutSection
            }

            if let index = selectedButtonIndex {
                ModuleSettingsAdvancedSection(footnote: model.buttons.count > 1 ? "For the selected button." : nil) {
                    buttonAdvancedSection(for: buttonBinding(at: index))
                }
            }
        }
        .onAppear {
            midiDestinations = MIDIDestinationDiscovery.currentDestinations()
        }
        .onChange(of: model) { _, _ in
            persistDebounceTask?.cancel()
            persistDebounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                onPersist()
            }
        }
    }

    // MARK: - Layout Section

    private var moduleLayoutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Fixed columns per row", isOn: Binding(
                get: { model.layout.columnsPerRow != nil },
                set: { enabled in
                    model.layout.columnsPerRow = enabled ? 2 : nil
                    onPersist()
                }
            ))

            if let columns = model.layout.columnsPerRow {
                ModuleSettingsRow("Columns") {
                    HStack(spacing: 8) {
                        Text("\(columns)")
                            .font(.body.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Stepper("Columns", value: Binding(
                            get: { columns },
                            set: { model.layout.columnsPerRow = max(1, $0); onPersist() }
                        ), in: 1...8)
                        .labelsHidden()
                    }
                }
            }

            numberSliderRow("Button spacing", value: $model.sharedStyle.buttonSpacing, in: 0...24)
            numberSliderRow("Corner radius", value: $model.sharedStyle.cornerRadius, in: 0...40)
            numberSliderRow("Horizontal padding", value: $model.sharedStyle.horizontalPadding, in: 0...40)
            numberSliderRow("Vertical padding", value: $model.sharedStyle.verticalPadding, in: 0...30)
        }
    }

    // MARK: - Buttons Section

    private var selectedButtonIndex: Int? {
        guard !model.buttons.isEmpty else { return nil }
        if let selectedButtonID, let index = model.buttons.firstIndex(where: { $0.id == selectedButtonID }) {
            return index
        }
        return 0
    }

    private var buttonsSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(model.buttons.enumerated()), id: \.element.id) { index, button in
                buttonListRow(button, at: index)
            }

            Button {
                addButton()
            } label: {
                Label("Add button", systemImage: "plus")
            }
            .dashboardLinkButtonStyle()
            .padding(.top, 6)
        }
    }

    private func buttonListRow(_ button: ButtonConfig, at index: Int) -> some View {
        let isSelected = index == selectedButtonIndex
        let trimmedTitle = button.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmedTitle.isEmpty ? "Button \(index + 1)" : trimmedTitle

        return HStack(spacing: 0) {
            Button {
                selectedButtonID = button.id
            } label: {
                HStack(spacing: 8) {
                    Text("\(index + 1)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 14, alignment: .trailing)
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: InspectorGlyphButtonLabel.minimumHitSize)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            Button {
                moveButton(at: index, direction: -1)
            } label: {
                InspectorGlyphButtonLabel(systemImage: "chevron.up", font: .caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .help("Move up")
            .accessibilityLabel("Move \(name) up")
            .disabled(index == 0)

            Button {
                moveButton(at: index, direction: 1)
            } label: {
                InspectorGlyphButtonLabel(systemImage: "chevron.down", font: .caption.weight(.semibold))
            }
            .buttonStyle(.borderless)
            .help("Move down")
            .accessibilityLabel("Move \(name) down")
            .disabled(index == model.buttons.count - 1)

            Button {
                removeButton(at: index)
            } label: {
                InspectorGlyphButtonLabel(systemImage: "minus.circle", font: .body)
            }
            .buttonStyle(.borderless)
            .help("Remove button")
            .accessibilityLabel("Remove \(name)")
            .disabled(model.buttons.count <= 1)
        }
        .padding(.leading, 8)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
    }

    private func buttonBinding(at index: Int) -> Binding<ButtonConfig> {
        Binding(
            get: {
                guard model.buttons.indices.contains(index) else { return ButtonConfig() }
                return model.buttons[index]
            },
            set: { newValue in
                guard model.buttons.indices.contains(index) else { return }
                model.buttons[index] = newValue
            }
        )
    }

    private func addButton() {
        let button = ButtonConfig(title: "Button \(model.buttons.count + 1)")
        model.buttons.append(button)
        selectedButtonID = button.id
        onPersist()
    }

    private func moveButton(at index: Int, direction: Int) {
        let target = index + direction
        guard model.buttons.indices.contains(index), model.buttons.indices.contains(target) else { return }
        model.buttons.swapAt(index, target)
        onPersist()
    }

    private func removeButton(at index: Int) {
        guard model.buttons.count > 1, model.buttons.indices.contains(index) else { return }
        let wasSelected = index == selectedButtonIndex
        model.buttons.remove(at: index)
        if wasSelected {
            selectedButtonID = model.buttons[min(index, model.buttons.count - 1)].id
        }
        onPersist()
    }

    // MARK: - Selected Button

    @ViewBuilder
    private func buttonSettingsBody(for entry: Binding<ButtonConfig>) -> some View {
        ModuleSettingsSection(
            "Commands",
            footnote: entry.wrappedValue.actions.isEmpty
                ? "No commands. Pressing this button runs only the automations linked to it."
                : "Commands run in order when the button is pressed."
        ) {
            buttonCommandsSection(for: entry)
        }
        ModuleSettingsSection("Label and icon") {
            buttonBasicsSection(for: entry)
        }
        ModuleSettingsSection("Colors") {
            buttonColorSection(for: entry)
        }
        ModuleSettingsSection(
            "State display",
            footnote: entry.wrappedValue.statePresentation.source == .none
                ? "The button keeps the same label and icon all the time."
                : nil
        ) {
            buttonStateSection(for: entry)
        }
        ModuleSettingsSection("Behavior") {
            buttonBehaviorSection(for: entry)
        }
    }

    // MARK: - Commands Section

    private func buttonCommandsSection(for entry: Binding<ButtonConfig>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(entry.wrappedValue.actions.enumerated()), id: \.element.id) { index, _ in
                buttonCommandEditorCard(entry: entry, at: index)
            }

            // Pick the command as it's added, so a new one never starts as a command the
            // owner didn't choose (it used to start as Clear SPL meters).
            Menu {
                Menu(ButtonModuleActionKind.internalCommand.title) {
                    ForEach(InternalButtonCommand.allCases) { command in
                        Button(command.title) {
                            addButtonCommand(.internalCommand(command), entry: entry)
                        }
                    }
                }
                Button("OSC message") {
                    addButtonCommand(.osc(OSCButtonAction()), entry: entry)
                }
                Button("MIDI message") {
                    addButtonCommand(.midi(MIDIButtonAction()), entry: entry)
                }
                #if os(macOS)
                Button("Music Player") {
                    addButtonCommand(.music(MusicActionConfig()), entry: entry)
                }
                #endif
                if !CompanionProfilesStore.shared.profiles.isEmpty {
                    Button("Companion (Preview)") {
                        addButtonCommand(.companion(CompanionProfilesStore.shared.newAction()), entry: entry)
                    }
                }
                if !Self.klangDevices.isEmpty {
                    Button("KLANG") {
                        let devices = Self.klangDevices
                        addButtonCommand(
                            .klang(KLANGActionConfig(deviceId: devices.count == 1 ? devices.first?.id : nil, kind: .cue)),
                            entry: entry
                        )
                    }
                }
            } label: {
                Label("Add command", systemImage: "plus")
            }
            #if os(macOS)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .foregroundStyle(.link)
            #endif
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Add command")
        }
    }

    private func addButtonCommand(_ action: ButtonModuleAction, entry: Binding<ButtonConfig>) {
        let action = ButtonActionEntry(action: action)
        entry.wrappedValue.actions.append(action)
        expandedCommandIDs.insert("\(entry.wrappedValue.id):\(action.id)")
        onPersist()
    }

    private func removeButtonCommand(entry: Binding<ButtonConfig>, at index: Int) {
        guard entry.wrappedValue.actions.indices.contains(index) else { return }
        entry.wrappedValue.actions.remove(at: index)
        onPersist()
    }

    @ViewBuilder
    private func buttonCommandEditorCard(entry: Binding<ButtonConfig>, at index: Int) -> some View {
        let actionEntry = buttonActionBinding(entry: entry, at: index)
        let expandedKey = "\(entry.wrappedValue.id):\(actionEntry.wrappedValue.id)"
        let isExpanded = Binding<Bool>(
            get: { expandedCommandIDs.contains(expandedKey) },
            set: { newValue in
                if newValue { expandedCommandIDs.insert(expandedKey) }
                else { expandedCommandIDs.remove(expandedKey) }
            }
        )

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { isExpanded.wrappedValue.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Text("\(index + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(commandSummary(for: actionEntry.wrappedValue))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                    }
                    .frame(minHeight: InspectorGlyphButtonLabel.minimumHitSize)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Command \(index + 1): \(commandSummary(for: actionEntry.wrappedValue))")
                .accessibilityValue(isExpanded.wrappedValue ? "Expanded" : "Collapsed")

                Button {
                    removeButtonCommand(entry: entry, at: index)
                } label: {
                    InspectorGlyphButtonLabel(systemImage: "minus.circle", font: .body)
                }
                .buttonStyle(.borderless)
                .help("Remove command")
                .accessibilityLabel("Remove command \(index + 1)")
            }

            if isExpanded.wrappedValue {
                VStack(alignment: .leading, spacing: 10) {
                    ModuleSettingsRow("Type") {
                        Picker("Type", selection: buttonCommandKindBinding(for: actionEntry)) {
                            ForEach(ButtonModuleActionKind.allCases) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }

                    buttonActionDetailSection(for: actionEntry)
                }
                .padding(.trailing, 10)
                .padding(.bottom, 6)
            }
        }
        .padding(.leading, 10)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func buttonActionBinding(entry: Binding<ButtonConfig>, at index: Int) -> Binding<ButtonActionEntry> {
        Binding(
            get: {
                guard entry.wrappedValue.actions.indices.contains(index) else { return ButtonActionEntry() }
                return entry.wrappedValue.actions[index]
            },
            set: { newValue in
                guard entry.wrappedValue.actions.indices.contains(index) else { return }
                entry.wrappedValue.actions[index] = newValue
                onPersist()
            }
        )
    }

    private func buttonCommandKindBinding(for actionEntry: Binding<ButtonActionEntry>) -> Binding<ButtonModuleActionKind> {
        Binding<ButtonModuleActionKind>(
            get: { actionEntry.wrappedValue.action.kind },
            set: { newValue in
                guard newValue != actionEntry.wrappedValue.action.kind else { return }
                var updated = actionEntry.wrappedValue
                switch newValue {
                case .internalCommand: updated.action = .internalCommand(.selectNextTab)
                case .osc: updated.action = .osc(OSCButtonAction())
                case .midi: updated.action = .midi(MIDIButtonAction())
                case .klang:
                    let devices = Self.klangDevices
                    updated.action = .klang(KLANGActionConfig(deviceId: devices.count == 1 ? devices.first?.id : nil, kind: .cue))
                case .music: updated.action = .music(MusicActionConfig())
                case .companion: updated.action = .companion(CompanionProfilesStore.shared.newAction())
                }
                actionEntry.wrappedValue = updated
            }
        )
    }

    @ViewBuilder
    private func buttonActionDetailSection(for actionEntry: Binding<ButtonActionEntry>) -> some View {
        switch actionEntry.wrappedValue.action {
        case .internalCommand(let command):
            ModuleSettingsRow("Command") {
                Picker("Command", selection: buttonInternalCommandBinding(actionEntry)) {
                    ForEach(InternalButtonCommand.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .labelsHidden()
            }
            if command == .resyncDeviceNames {
                NameRefreshDeviceOptionsEditor(options: buttonRefreshOptionsBinding(actionEntry))
            }
        case .osc:
            buttonOscSettingsSection(actionEntry)
        case .midi:
            buttonMidiSettingsSection(actionEntry)
        case .klang:
            KLANGActionSettingsView(
                config: Binding(
                    get: { if case .klang(let a) = actionEntry.wrappedValue.action { return a }; return KLANGActionConfig() },
                    set: { var u = actionEntry.wrappedValue; u.action = .klang($0); actionEntry.wrappedValue = u }
                ),
                devices: Self.klangDevices,
                showsHeader: false
            )
        case .music:
            MusicActionSettingsView(
                config: Binding(
                    get: { if case .music(let a) = actionEntry.wrappedValue.action { return a }; return MusicActionConfig() },
                    set: { var u = actionEntry.wrappedValue; u.action = .music($0); actionEntry.wrappedValue = u }
                )
            )
        case .companion:
            CompanionActionSettingsView(
                config: Binding(
                    get: { if case .companion(let a) = actionEntry.wrappedValue.action { return a }; return CompanionActionConfig() },
                    set: { var u = actionEntry.wrappedValue; u.action = .companion($0); actionEntry.wrappedValue = u }
                )
            )
        }
    }

    private static var klangDevices: [ExternalDeviceConfig] {
        ExternalDevicesStore.shared.devices.filter { $0.kind == .klangProcessor }
    }

    private func buttonInternalCommandBinding(_ entry: Binding<ButtonActionEntry>) -> Binding<InternalButtonCommand> {
        Binding(
            get: { if case .internalCommand(let c) = entry.wrappedValue.action { return c }; return .resetSpl },
            set: { var u = entry.wrappedValue; u.action = .internalCommand($0); entry.wrappedValue = u }
        )
    }

    private func buttonRefreshOptionsBinding(_ entry: Binding<ButtonActionEntry>) -> Binding<AppControlRefreshDeviceOptions> {
        Binding(
            get: { entry.wrappedValue.appControlRefreshDeviceOptions },
            set: { var u = entry.wrappedValue; u.appControlRefreshDeviceOptions = $0; entry.wrappedValue = u }
        )
    }

    // MARK: - OSC Settings

    @ViewBuilder
    private func buttonOscSettingsSection(_ entry: Binding<ButtonActionEntry>) -> some View {
        let binding = buttonOscActionBinding(entry)
        ModuleSettingsRow("Host") {
            TextField("Host", text: Binding(
                get: { binding.wrappedValue.endpoint.host },
                set: { var u = binding.wrappedValue; u.endpoint.host = $0; binding.wrappedValue = u }
            ), prompt: Text("IP address"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 160)
        }

        ModuleSettingsRow("Port") {
            DeferredNumberField("Port", value: Binding<Int>(
                get: { Int(binding.wrappedValue.endpoint.port) },
                set: { var u = binding.wrappedValue; u.endpoint.port = UInt16(max(1, min(65535, $0))); binding.wrappedValue = u }
            ), formatter: Self.oscPortFormatter)
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .multilineTextAlignment(.trailing)
            .frame(width: 72)
        }

        ModuleSettingsRow("Address") {
            TextField("Address", text: Binding(
                get: { binding.wrappedValue.address },
                set: { var u = binding.wrappedValue; u.address = $0; binding.wrappedValue = u }
            ), prompt: Text("/path"))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: 160)
        }

        ModuleSettingsRow("Argument") {
            Picker("Argument", selection: buttonOscArgumentKindBinding(binding)) {
                ForEach(OSCButtonArgumentKind.allCases) { kind in Text(kind.title).tag(kind) }
            }
            .labelsHidden()
            .fixedSize()
        }

        buttonOscArgumentEditor(for: binding)
    }

    private func buttonOscActionBinding(_ entry: Binding<ButtonActionEntry>) -> Binding<OSCButtonAction> {
        Binding(
            get: { if case .osc(let a) = entry.wrappedValue.action { return a }; return OSCButtonAction() },
            set: { var u = entry.wrappedValue; u.action = .osc($0); entry.wrappedValue = u }
        )
    }

    private func buttonOscArgumentKindBinding(_ binding: Binding<OSCButtonAction>) -> Binding<OSCButtonArgumentKind> {
        Binding(
            get: {
                switch binding.wrappedValue.argument {
                case .int: return .int
                case .float: return .float
                case .string: return .string
                case .bool: return .bool
                case .none: return .none
                }
            },
            set: { newKind in
                var u = binding.wrappedValue
                switch newKind {
                case .none: u.argument = nil
                case .int: u.argument = .int(0)
                case .float: u.argument = .float(0)
                case .string: u.argument = .string("")
                case .bool: u.argument = .bool(false)
                }
                binding.wrappedValue = u
            }
        )
    }

    @ViewBuilder
    private func buttonOscArgumentEditor(for binding: Binding<OSCButtonAction>) -> some View {
        switch binding.wrappedValue.argument {
        case .int(let v):
            ModuleSettingsRow("Value") {
                DeferredNumberField("Value", value: Binding(get: { v }, set: { var u = binding.wrappedValue; u.argument = .int($0); binding.wrappedValue = u }), formatter: Self.oscArgumentIntFormatter)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 96)
            }
        case .float(let v):
            ModuleSettingsRow("Value") {
                DeferredNumberField("Value", value: Binding(get: { v }, set: { var u = binding.wrappedValue; u.argument = .float($0); binding.wrappedValue = u }), formatter: Self.oscArgumentFloatFormatter)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 96)
            }
        case .string(let v):
            ModuleSettingsRow("Value") {
                TextField("Value", text: Binding(get: { v }, set: { var u = binding.wrappedValue; u.argument = .string($0); binding.wrappedValue = u }))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 160)
            }
        case .bool(let v):
            Toggle("Value", isOn: Binding(get: { v }, set: { var u = binding.wrappedValue; u.argument = .bool($0); binding.wrappedValue = u }))
        case .none:
            EmptyView()
        }
    }

    // MARK: - MIDI Settings

    @ViewBuilder
    private func buttonMidiSettingsSection(_ entry: Binding<ButtonActionEntry>) -> some View {
        let binding = buttonMidiActionBinding(entry)
        ModuleSettingsRow("Destination") {
            Picker("Destination", selection: Binding<Int32?>(
                get: { binding.wrappedValue.destinationID },
                set: { var u = binding.wrappedValue; u.destinationID = $0; binding.wrappedValue = u }
            )) {
                Text("Default").tag(Int32?.none)
                ForEach(midiDestinations) { dest in Text(dest.name).tag(Optional(dest.id)) }
            }
            .labelsHidden()
        }

        ModuleSettingsRow("Message") {
            Picker("Message", selection: Binding<MIDIMessageKind>(
                get: { binding.wrappedValue.kind },
                set: { var u = binding.wrappedValue; u.kind = $0; binding.wrappedValue = u }
            )) {
                ForEach(MIDIMessageKind.allCases, id: \.self) { kind in Text(kind.label).tag(kind) }
            }
            .labelsHidden()
            .fixedSize()
        }

        midiStepperRow("Channel", value: Binding<Int>(
            get: { binding.wrappedValue.channel },
            set: { var u = binding.wrappedValue; u.channel = $0; binding.wrappedValue = u }
        ), in: 1...16)

        switch binding.wrappedValue.kind {
        case .noteOn, .noteOff:
            midiStepperRow("Note", value: Binding<Int>(get: { binding.wrappedValue.note }, set: { var u = binding.wrappedValue; u.note = $0; binding.wrappedValue = u }), in: 0...127)
            midiStepperRow("Velocity", value: Binding<Int>(get: { binding.wrappedValue.velocity }, set: { var u = binding.wrappedValue; u.velocity = $0; binding.wrappedValue = u }), in: 0...127)
        case .controlChange:
            midiStepperRow("Control", value: Binding<Int>(get: { binding.wrappedValue.control }, set: { var u = binding.wrappedValue; u.control = $0; binding.wrappedValue = u }), in: 0...127)
            midiStepperRow("Value", value: Binding<Int>(get: { binding.wrappedValue.value }, set: { var u = binding.wrappedValue; u.value = $0; binding.wrappedValue = u }), in: 0...127)
        case .programChange:
            midiStepperRow("Program", value: Binding<Int>(get: { binding.wrappedValue.program }, set: { var u = binding.wrappedValue; u.program = $0; binding.wrappedValue = u }), in: 0...127)
        case .sysex:
            ModuleSettingsFootnote("Buttons can't send SysEx messages yet.")
        }
    }

    private func midiStepperRow(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>) -> some View {
        ModuleSettingsNumberRow(title, value: value, in: range)
    }

    private func buttonMidiActionBinding(_ entry: Binding<ButtonActionEntry>) -> Binding<MIDIButtonAction> {
        Binding(
            get: { if case .midi(let a) = entry.wrappedValue.action { return a }; return MIDIButtonAction() },
            set: { var u = entry.wrappedValue; u.action = .midi($0); entry.wrappedValue = u }
        )
    }

    // MARK: - Label & Icon Section

    private func buttonBasicsSection(for entry: Binding<ButtonConfig>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleSettingsTextFieldRow("Label", text: entry.title)
            ModuleSettingsTextFieldRow("Subtitle", text: entry.subtitle, prompt: "Optional")

            ModuleSettingsRow("Icon") {
                Picker("Icon", selection: iconSourceBinding(for: entry)) {
                    ForEach(visibleIconSources) { source in Text(source.title).tag(source) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            if iconSourceBinding(for: entry).wrappedValue != .none {
                SymbolPickerRow(title: "Symbol", symbolName: entry.wrappedValue.icon.systemName) { name in
                    var updatedIcon = entry.wrappedValue.icon
                    updatedIcon.systemName = name
                    updatedIcon.source = .symbol
                    entry.wrappedValue.icon = updatedIcon
                }

                ModuleSettingsRow("Placement") {
                    Picker("Placement", selection: entry.icon.placement) {
                        ForEach(ButtonModuleIconPlacement.allCases) { p in Text(p.title).tag(p) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                IconSizeSlider(size: entry.icon.size)
            }
        }
    }

    // MARK: - Color Section

    @ViewBuilder
    private func buttonColorSection(for entry: Binding<ButtonConfig>) -> some View {
        let config = entry.wrappedValue
        let state = config.statePresentation
        VStack(alignment: .leading, spacing: 10) {
            colorRow("Background", color: entry.color.backgroundColor, default: ButtonConfigColor.default.backgroundColor)
            colorRow("Border", color: entry.color.borderColor, default: ButtonConfigColor.default.borderColor)
            colorRow("Label", color: entry.color.titleColor, default: ButtonConfigColor.default.titleColor)
            // Only what the button can show: no subtitle or icon, no color for one.
            if !(config.subtitle + state.activeSubtitle + state.inactiveSubtitle).isEmpty {
                colorRow("Subtitle", color: entry.color.subtitleColor, default: ButtonConfigColor.default.subtitleColor)
            }
            if config.icon.source != .none || !(state.activeIconToken + state.inactiveIconToken).isEmpty {
                colorRow(
                    "Icon",
                    color: Binding(
                        get: { entry.wrappedValue.color.iconColor ?? entry.wrappedValue.color.titleColor },
                        set: { entry.wrappedValue.color.iconColor = $0 }
                    ),
                    isCustom: config.color.iconColor != nil,
                    reset: { entry.wrappedValue.color.iconColor = nil }
                )
            }
        }
    }

    // MARK: - State Section

    private func buttonStateSection(for entry: Binding<ButtonConfig>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleSettingsRow("Follow") {
                Picker("Follow", selection: entry.statePresentation.source) {
                    ForEach(ButtonModuleStateSource.allCases) { source in
                        Text(source.title).tag(source)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }

            if entry.wrappedValue.statePresentation.source != .none {
                if entry.wrappedValue.statePresentation.source == .selectedTab {
                    ModuleSettingsNumberRow("Tab number", value: entry.statePresentation.selectedTabIndex, in: 1...128)
                }
                Toggle("Show state badge", isOn: entry.statePresentation.showsBadge)

                stateOverride(
                    "Customize active state",
                    buttonID: entry.wrappedValue.id,
                    expanded: $expandedActiveOverrideIDs,
                    title: entry.statePresentation.activeTitle,
                    subtitle: entry.statePresentation.activeSubtitle,
                    icon: entry.statePresentation.activeIconToken
                )
                stateOverride(
                    "Customize inactive state",
                    buttonID: entry.wrappedValue.id,
                    expanded: $expandedInactiveOverrideIDs,
                    title: entry.statePresentation.inactiveTitle,
                    subtitle: entry.statePresentation.inactiveSubtitle,
                    icon: entry.statePresentation.inactiveIconToken
                )
            }
        }
    }

    /// The label, subtitle and icon used instead of the button's own while a state holds.
    /// Empty fields keep the button's own value.
    @ViewBuilder
    private func stateOverride(
        _ toggleTitle: String,
        buttonID: UUID,
        expanded: Binding<Set<UUID>>,
        title: Binding<String>,
        subtitle: Binding<String>,
        icon: Binding<String>
    ) -> some View {
        let isOn = expanded.wrappedValue.contains(buttonID)
            || [title, subtitle, icon].contains { !$0.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        Toggle(toggleTitle, isOn: Binding(
            get: { isOn },
            set: { newValue in
                if newValue {
                    expanded.wrappedValue.insert(buttonID)
                } else {
                    expanded.wrappedValue.remove(buttonID)
                    title.wrappedValue = ""
                    subtitle.wrappedValue = ""
                    icon.wrappedValue = ""
                    onPersist()
                }
            }
        ))
        if isOn {
            VStack(alignment: .leading, spacing: 10) {
                ModuleSettingsTextFieldRow("Label", text: title, prompt: "Same as button")
                ModuleSettingsTextFieldRow("Subtitle", text: subtitle, prompt: "Same as button")
                SymbolPickerRow(title: "Symbol", symbolName: icon.wrappedValue, emptyText: "Same as button") { name in
                    icon.wrappedValue = name
                }
            }
            .padding(.leading, 12)
        }
    }

    // MARK: - Behavior Section

    private func buttonBehaviorSection(for entry: Binding<ButtonConfig>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ModuleSettingsRow("Press type") {
                Picker("Press type", selection: entry.behavior.interactionMode) {
                    ForEach(ButtonModuleInteractionMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }

            ModuleSettingsRow("Works in") {
                Picker("Works in", selection: entry.worksIn) {
                    ForEach(ButtonModuleLiveModeRequirement.allCases) { r in Text(r.title).tag(r) }
                }
                .labelsHidden()
                .fixedSize()
            }

            Toggle("Ask before running", isOn: entry.behavior.requiresConfirmation)
            if entry.wrappedValue.behavior.requiresConfirmation {
                VStack(alignment: .leading, spacing: 10) {
                    ModuleSettingsTextFieldRow(
                        "Question",
                        text: entry.behavior.confirmationTitle,
                        prompt: ButtonItemView.confirmationTitle(
                            custom: "",
                            buttonName: entry.wrappedValue.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                    )
                    ModuleSettingsTextFieldRow("Message", text: entry.behavior.confirmationMessage, prompt: "Optional")
                }
                .padding(.leading, 12)
            }

            numberSliderRow("Cooldown", value: entry.behavior.cooldownSeconds, in: 0...10, roundedTo: 0.25, unit: "sec")
        }
    }

    // MARK: - Advanced Section

    /// The selected button's rarely changed settings.
    private func buttonAdvancedSection(for entry: Binding<ButtonConfig>) -> some View {
        let config = entry.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            // Each of these shows only where it does something, or is already set.
            if config.statePresentation.source != .none || config.availability.stateRequirement != .any {
                ModuleSettingsRow("Can be pressed") {
                    Picker("Can be pressed", selection: entry.availability.stateRequirement) {
                        ForEach(ButtonModuleStateRequirement.allCases) { r in Text(r.title).tag(r) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            if config.actions.count > 1 || config.behavior.commandDelayMilliseconds > 0 {
                ModuleSettingsNumberRow(
                    "Delay between commands",
                    value: entry.behavior.commandDelayMilliseconds,
                    in: 0...2000, step: 50, unit: "ms"
                )
            }
            Toggle("Ignore presses while running", isOn: entry.availability.disablesWhileRunning)
            Toggle("Animate press", isOn: entry.feedback.animatePress)
            Toggle("Show running indicator", isOn: entry.feedback.showsRunningIndicator)
            Toggle("Show result badge", isOn: entry.feedback.showsResultBadge)
            if config.feedback.showsResultBadge {
                numberSliderRow("Result badge duration", value: entry.feedback.resultBadgeDurationSeconds, in: 0.25...5, roundedTo: 0.25, unit: "sec")
            }
        }
    }

    // MARK: - Command Summary

    private func commandSummary(for entry: ButtonActionEntry) -> String {
        switch entry.action {
        case .internalCommand(let command): return command.title
        case .osc(let action):
            let address = action.address.trimmingCharacters(in: .whitespacesAndNewlines)
            return address.isEmpty ? "OSC command" : "OSC \(address)"
        case .midi(let action): return "MIDI \(action.kind.label)"
        case .klang(let action):
            switch action.kind {
            case .cue, .mute, .setLevel, .nudgeLevel, .setMixLevel, .nudgeMix:
                let mix = action.mixName.isEmpty ? "Mix \(action.mix)" : action.mixName
                return "KLANG \(action.kind.title) \u{00B7} \(mix)"
            default:
                return "KLANG \(action.kind.title)"
            }
        case .music(let action):
            return action.summary
        case .companion(let action):
            return "Companion \u{00B7} \(action.summary)"
        }
    }

    // MARK: - Helper Views

    /// A slider with its label and a typed value on the row above it.
    @ViewBuilder
    private func numberSliderRow(
        _ title: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        roundedTo step: Double? = nil,
        unit: String? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ModuleSettingsRow(title) {
                HStack(spacing: 4) {
                    DeferredNumberField(title, value: value, formatter: numberFormatter)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                    if let unit {
                        Text(unit).foregroundStyle(.secondary)
                    }
                }
            }
            // Rounded here rather than with the slider's own step, which draws a row of ticks.
            Slider(value: Binding(
                get: { value.wrappedValue },
                set: { newValue in value.wrappedValue = step.map { (newValue / $0).rounded() * $0 } ?? newValue }
            ), in: range)
        }
    }

    private func colorRow(_ title: String, color: Binding<CodableColor>, default defaultColor: CodableColor) -> some View {
        colorRow(title, color: color, isCustom: color.wrappedValue != defaultColor, reset: { color.wrappedValue = defaultColor })
    }

    private func colorRow(_ title: String, color: Binding<CodableColor>, isCustom: Bool, reset: @escaping () -> Void) -> some View {
        ModuleSettingsRow(title) {
            HStack(spacing: 2) {
                ColorPicker(
                    title,
                    selection: Binding(
                        get: { color.wrappedValue.swiftUIColor },
                        set: { color.wrappedValue = CodableColor($0); onPersist() }
                    ),
                    supportsOpacity: true
                )
                .labelsHidden()
                ModuleSettingsResetButton("\(title.lowercased()) color", isVisible: isCustom) {
                    reset()
                    onPersist()
                }
            }
        }
    }

    private var numberFormatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 2
        formatter.decimalSeparator = "."
        return formatter
    }

    private static let oscPortFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.usesGroupingSeparator = false
        formatter.minimum = 1
        formatter.maximum = 65535
        return formatter
    }()

    private static let oscArgumentIntFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.usesGroupingSeparator = false
        return formatter
    }()

    private static let oscArgumentFloatFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        return formatter
    }()

    private var visibleIconSources: [ButtonModuleIconSource] {
        [.none, .symbol]
    }

    private func iconSourceBinding(for entry: Binding<ButtonConfig>) -> Binding<ButtonModuleIconSource> {
        Binding<ButtonModuleIconSource>(
            get: {
                switch entry.wrappedValue.icon.source {
                case .none: return .none
                default: return .symbol
                }
            },
            set: { newValue in
                entry.wrappedValue.icon.source = newValue
            }
        )
    }
}

// MARK: - Symbol Picker Row

/// A symbol setting: the chosen symbol and a button that opens the picker. With `emptyText`,
/// no symbol is a choice too, and ↺ goes back to it.
private struct SymbolPickerRow: View {
    let title: String
    var symbolName: String
    var emptyText: String? = nil
    var onSelect: (String) -> Void

    @State private var showsPicker = false
    @State private var liveSymbolName: String = ""

    private var displayedSymbol: String {
        (showsPicker ? liveSymbolName : symbolName).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ModuleSettingsRow(title) {
            HStack(spacing: 2) {
                Button {
                    liveSymbolName = symbolName
                    showsPicker = true
                } label: {
                    HStack(spacing: 8) {
                        if !displayedSymbol.isEmpty {
                            Image(systemName: displayedSymbol)
                                .imageScale(.large)
                                .frame(minWidth: 20)
                        }
                        Text(displayedSymbol.isEmpty ? (emptyText ?? "Choose…") : "Change…")
                    }
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(title)
                .accessibilityValue(
                    displayedSymbol.isEmpty ? (emptyText ?? "None") : ButtonItemView.spokenSymbolName(displayedSymbol)
                )
                .popover(isPresented: $showsPicker) {
                    SFSymbolPickerView(selectedSymbolName: $liveSymbolName) { name in
                        liveSymbolName = name
                        onSelect(name)
                        showsPicker = false
                    }
                    .inspectorPresentationStaysDark()
                }

                if emptyText != nil {
                    ModuleSettingsResetButton("symbol", isVisible: !symbolName.isEmpty) { onSelect("") }
                }
            }
        }
    }
}

// MARK: - Icon Size Slider

private struct IconSizeSlider: View {
    @Binding var size: Double

    private static let defaultSize: Double = 18

    private static let formatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ModuleSettingsRow("Icon size") {
                HStack(spacing: 2) {
                    DeferredNumberField("Icon size", value: $size, formatter: Self.formatter)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                    ModuleSettingsResetButton("icon size", isVisible: abs(size - Self.defaultSize) > 0.5) {
                        size = Self.defaultSize
                    }
                }
            }
            Slider(value: $size, in: 8...72)
        }
    }
}

// MARK: - Helpers

enum ButtonModuleActionKind: String, CaseIterable, Identifiable {
    case internalCommand
    case osc
    case midi
    case klang
    case music
    case companion

    var id: String { rawValue }

    var title: String {
        switch self {
        case .internalCommand: return "Relay command"
        case .osc: return "OSC"
        case .midi: return "MIDI"
        case .klang: return "KLANG"
        case .music: return "Music Player"
        case .companion: return "Companion"
        }
    }
}

enum OSCButtonArgumentKind: String, CaseIterable, Identifiable {
    case none
    case int
    case float
    case string
    case bool

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "None"
        case .int: return "Int"
        case .float: return "Float"
        case .string: return "String"
        case .bool: return "Bool"
        }
    }
}

extension ButtonModuleAction {
    /// What sandbox mode logs instead of sending it. Nil for Relay's own commands, which stay on
    /// this computer and still run.
    var sandboxText: String? {
        switch self {
        case .internalCommand:
            return nil
        case .osc(let action):
            let value = action.argument.map { " " + GraphActionExecutor.sandboxText(of: $0.oscValue) } ?? ""
            return "\(action.address)\(value) to \(action.endpoint.host):\(action.endpoint.port)"
        case .midi(let action):
            return GraphActionExecutor.sandboxText(ofMIDI: action.midiBytes)
        case .klang(let action):
            return GraphActionExecutor.sandboxText(of: action)
        case .music(let action):
            return GraphActionExecutor.sandboxText(of: action)
        case .companion(let action):
            return GraphActionExecutor.sandboxText(of: action, fill: { GraphRuntime.interpolateSharedValues(in: $0) })
        }
    }

    var kind: ButtonModuleActionKind {
        switch self {
        case .internalCommand:
            return .internalCommand
        case .osc:
            return .osc
        case .midi:
            return .midi
        case .klang:
            return .klang
        case .music:
            return .music
        case .companion:
            return .companion
        }
    }
}

extension OSCButtonArgument {
    var oscValue: OSCValue {
        switch self {
        case .int(let value):
            return .int32(Int32(value))
        case .float(let value):
            return .float32(Float(value))
        case .string(let value):
            return .string(value)
        case .bool(let value):
            return .bool(value)
        }
    }
}

extension MIDIMessageKind {
    var label: String {
        switch self {
        case .noteOn: return "Note On"
        case .noteOff: return "Note Off"
        case .programChange: return "Program Change"
        case .controlChange: return "Control Change"
        case .sysex: return "SysEx"
        }
    }
}

extension MIDIButtonAction {
    var midiBytes: [UInt8] {
        let channelByte = UInt8(max(0, min(15, channel - 1)))
        switch kind {
        case .noteOn:
            return [0x90 | channelByte, UInt8(clamp(note)), UInt8(clamp(velocity))]
        case .noteOff:
            return [0x80 | channelByte, UInt8(clamp(note)), UInt8(clamp(velocity))]
        case .controlChange:
            return [0xB0 | channelByte, UInt8(clamp(control)), UInt8(clamp(value))]
        case .programChange:
            return [0xC0 | channelByte, UInt8(clamp(program))]
        case .sysex:
            return []
        }
    }

    private func clamp(_ value: Int) -> Int {
        max(0, min(127, value))
    }
}

// MARK: - Plugin Glue

enum ButtonModulePlugin: DashboardModulePlugin {
    static var kind: DashboardModuleKind { .button(ButtonModuleModel()) }

    static func tileView(
        tab: Binding<DashboardTab>,
        tile: Binding<DashboardTileModel>,
        module: Binding<DashboardModuleModel>,
        isLiveMode: Bool
    ) -> AnyView {
        let model: ButtonModuleModel
        if case .button(let m) = module.wrappedValue.kind {
            model = m
        } else {
            model = ButtonModuleModel()
        }
        let handleInternalCommand: (InternalButtonCommand, AppControlRefreshDeviceOptions, UUID) -> Void = { command, refreshDeviceOptions, buttonConfigId in
            var userInfo: [String: Any] = [
                ActionNodeUserInfoKeys.nodeId: module.wrappedValue.id,
                ActionNodeUserInfoKeys.appActionKind: command.appControlActionKind.rawValue,
                "buttonConfigId": buttonConfigId
            ]
            if command == .resyncDeviceNames {
                userInfo[ActionNodeUserInfoKeys.refreshTargetScope] = refreshDeviceOptions.targetScope.rawValue
                userInfo[ActionNodeUserInfoKeys.selectedDeviceIDs] = refreshDeviceOptions.selectedDeviceIDs.map(\.uuidString)
            }

            NotificationCenter.default.post(
                name: ActionNodeNotifications.appControl,
                object: nil,
                userInfo: userInfo
            )
        }
        return AnyView(
            ButtonModuleView(
                model: model,
                moduleNodeId: module.wrappedValue.id,
                isLiveMode: isLiveMode,
                onInternalCommand: handleInternalCommand,
                pressOnHost: { button in
                    AutomationRunnerCoordinator.shared.pressOnHost(tab.wrappedValue, moduleID: module.wrappedValue.id, button: button)
                }
            )
            .id(module.wrappedValue.id)
        )
    }
}
