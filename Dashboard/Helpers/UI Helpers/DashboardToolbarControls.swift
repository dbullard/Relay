import SwiftUI

/// What the iPad floating toolbar shows in the width it has.
///
/// The bar sits beside the tile overview when that is open, so a 13-inch iPad in portrait has
/// ~810 pt and an 11-inch ~610 pt. It gives things up in steps until the tab in the middle has
/// room. The pause and Live buttons are never given up, and whatever else goes is listed at the
/// top of the More menu.
struct DashboardIPadToolbarLayout: Equatable {
    /// What the bar has to hold.
    struct Contents: Equatable {
        /// The status labels before the pause button, such as "1 offline". Usually none.
        var labels: [String] = []
        var hasOtherComputers = false
        var isAutomation = false
        var isOverviewOpen = false
        /// The Send All to Consoles button, in Automation.
        var hasSendAll = false
    }

    /// Canvas and Automation as icons instead of words.
    private(set) var showsViewSwitchIcons = false
    /// Status labels as an icon, or a dot and a number, instead of words.
    private(set) var shortensLabels = false
    private(set) var showsCommandPaletteButton = true
    private(set) var showsOverviewButton = true
    private(set) var showsUndoButtons = true
    private(set) var showsInspectorButton = true
    private(set) var showsSendAllButton = true
    /// Less space between the groups of buttons.
    private(set) var tightensGaps = false
    private(set) var showsNewTabButton = true
    private(set) var showsOtherComputersButton = true
    private(set) var showsViewSwitch = true
    /// Less space inside the groups and at the edges.
    private(set) var tightensGroups = false
    private(set) var showsTabs = true
    /// The word beside the Live button's symbol.
    private(set) var showsLiveText = true

    // Widths in points. Leading: five icons, the 176 pt switch, Undo and Redo. Trailing: pause,
    // Live and the inspector. An icon button is 42 pt and its 8 pt gap.
    private static let leadingWidth: CGFloat = 455
    private static let trailingWidth: CGFloat = 187
    private static let gapsAndMargins: CGFloat = 84
    private static let otherComputersWidth: CGFloat = 60
    private static let iconButtonWidth: CGFloat = 50
    private static let undoButtonsWidth: CGFloat = 108
    private static let sendAllWidth: CGFloat = 62
    private static let switchWordsWidth: CGFloat = 92
    private static let shortLabelWidth: CGFloat = 48
    private static let newTabWidth: CGFloat = 50
    /// What tight gaps save: 18 pt on each side of the middle.
    private static let tightGapsSaving: CGFloat = 36
    /// The icon switch and its gap.
    private static let viewSwitchWidth: CGFloat = 92
    private static let tightGroupsSaving: CGFloat = 32
    private static let liveTextWidth: CGFloat = 36
    private static let gapBesideTabs: CGFloat = 12

    // The middle: room for the Automation tab name, for a short tab name, and for a few letters.
    // In Canvas it holds the New Tab button too.
    private static let roomyMiddle: CGFloat = 240
    private static let comfortableMiddle: CGFloat = 150
    static let smallestMiddle: CGFloat = 120
    /// Enough of a tab name to know it by: "Das…d 1".
    static let smallestTabName: CGFloat = 48
    /// What the middle holds around the tab name: its margins and padding, and in Automation
    /// a chevron.
    private static let canvasTabMargins: CGFloat = 40
    private static let automationTabMargins: CGFloat = 58
    private static let tightGroupsTabMargins: CGFloat = 8

    /// On the wide side, so a long computer name shortens the label early instead of overflowing.
    private static func width(ofLabel label: String) -> CGFloat {
        CGFloat(label.count) * 7.5 + 36
    }

    /// `availableWidth` is the width the bar is laid out in; 0 means not measured yet.
    static func fitting(_ availableWidth: CGFloat, _ contents: Contents) -> DashboardIPadToolbarLayout {
        var layout = DashboardIPadToolbarLayout()
        guard availableWidth > 0 else { return layout }
        // Other Computers may take from the roomy middle, but not from what the tab name needs.
        let otherComputers = contents.hasOtherComputers ? otherComputersWidth : 0
        if layout.middleWidth(in: availableWidth, contents) + otherComputers < roomyMiddle {
            layout.showsViewSwitchIcons = true
        }
        if !contents.labels.isEmpty, layout.middleWidth(in: availableWidth, contents) < comfortableMiddle {
            layout.shortensLabels = true
        }
        func isTooNarrow() -> Bool { layout.middleWidth(in: availableWidth, contents) < smallestMiddle }
        if isTooNarrow() { layout.showsCommandPaletteButton = false }
        // It does nothing in Automation, so there it goes before anything that works.
        if contents.isAutomation, isTooNarrow() { layout.showsInspectorButton = false }
        // While the overview is open, this button is how it closes.
        if !contents.isOverviewOpen, isTooNarrow() { layout.showsOverviewButton = false }
        if isTooNarrow() { layout.showsUndoButtons = false }
        if isTooNarrow() { layout.showsInspectorButton = false }
        if isTooNarrow() { layout.showsOverviewButton = false }
        if contents.hasSendAll, isTooNarrow() { layout.showsSendAllButton = false }
        // An iPad mini beside the overview, or Split View. In Canvas the tab name shares the
        // middle with New Tab, so it needs more.
        let middleNeeded = contents.isAutomation ? smallestMiddle : comfortableMiddle
        func isTight() -> Bool { layout.middleWidth(in: availableWidth, contents) < middleNeeded }
        if isTight() { layout.tightensGaps = true }
        if !contents.isAutomation, isTight() { layout.showsNewTabButton = false }
        func isTabNameCutShort() -> Bool { layout.tabNameWidth(in: availableWidth, contents) < smallestTabName }
        if contents.hasOtherComputers, isTooNarrow() || isTabNameCutShort() { layout.showsOtherComputersButton = false }
        // A phone-width window. The More button stays, because everything else is in its menu.
        if isTabNameCutShort() { layout.tightensGroups = true }
        if isTabNameCutShort() { layout.showsViewSwitch = false }
        if isTabNameCutShort() { layout.showsTabs = false }
        // Without the tabs only the More button and the status side are left.
        if !layout.showsTabs, layout.spareWidth(in: availableWidth, contents) < 0 { layout.showsLiveText = false }
        return layout
    }

    /// What's left for the text of the tab name.
    func tabNameWidth(in availableWidth: CGFloat, _ contents: Contents) -> CGFloat {
        var width = middleWidth(in: availableWidth, contents)
        if contents.isAutomation {
            width -= Self.automationTabMargins
        } else {
            // The middle counts the New Tab button's place, whether it shows or not.
            width -= Self.newTabWidth + Self.canvasTabMargins
        }
        return tightensGroups ? width + Self.tightGroupsTabMargins : width
    }

    /// With the tabs in the More menu: what's left between the two groups.
    func spareWidth(in availableWidth: CGFloat, _ contents: Contents) -> CGFloat {
        // The gap on one side of the tabs goes with them.
        middleWidth(in: availableWidth, contents) - (contents.isAutomation ? 0 : Self.newTabWidth) + Self.gapBesideTabs
    }

    /// What's left for the tab strip or tab name. Negative when the bar doesn't fit.
    func middleWidth(in availableWidth: CGFloat, _ contents: Contents) -> CGFloat {
        var used = Self.leadingWidth + Self.trailingWidth + Self.gapsAndMargins
        used += contents.labels.reduce(0) { $0 + (shortensLabels ? Self.shortLabelWidth : Self.width(ofLabel: $1)) }
        if contents.hasOtherComputers, showsOtherComputersButton { used += Self.otherComputersWidth }
        if tightensGaps { used -= Self.tightGapsSaving }
        if !showsNewTabButton { used -= Self.newTabWidth }
        if !showsViewSwitch { used -= Self.viewSwitchWidth }
        if tightensGroups { used -= Self.tightGroupsSaving }
        if !showsLiveText { used -= Self.liveTextWidth }
        if contents.hasSendAll, showsSendAllButton { used += Self.sendAllWidth }
        if showsViewSwitchIcons { used -= Self.switchWordsWidth }
        if !showsCommandPaletteButton { used -= Self.iconButtonWidth }
        if !showsOverviewButton { used -= Self.iconButtonWidth }
        if !showsInspectorButton { used -= Self.iconButtonWidth }
        if !showsUndoButtons { used -= Self.undoButtonsWidth }
        return availableWidth - used
    }

    var hidesAnything: Bool {
        !(showsOverviewButton && showsUndoButtons && showsInspectorButton && showsSendAllButton
          && showsNewTabButton && showsOtherComputersButton && showsViewSwitch && showsTabs)
    }

    /// How far the bar moves right to clear iPadOS's window buttons, which float over the top
    /// left corner of a window. The corner insets include the window's rounded corners, so only
    /// a left corner bigger than the right one means buttons. `barMinX` is past them while the
    /// tile overview is open.
    static func windowButtonsInset(leadingCorner: CGFloat, trailingCorner: CGFloat, barMinX: CGFloat) -> CGFloat {
        guard leadingCorner > trailingCorner + 1 else { return 0 }
        return max(0, leadingCorner - max(0, barMinX))
    }
}

/// Watches the status labels beside the pause button for the iPad toolbar, which has to know
/// how much room they take. Draws nothing.
struct ToolbarStatusLabelsReader: View {
    let isLive: Bool
    let onChange: ([String]) -> Void

    @AppStorage(OutsideActionPolicy.storageKey) private var policyRaw: String = OutsideActionPolicy.holdOutsideLiveMode.rawValue
    @ObservedObject private var runner = AutomationRunnerCoordinator.shared
    @ObservedObject private var connections = ConnectionHealthCenter.shared

    private var labels: [String] {
        [
            ConnectionHealthCenter.pillText(
                problemCount: connections.problems.count, failureCount: connections.recentFailures.count),
            HeldActionsBadgeReason.current(isLive: isLive, policyRaw: policyRaw, runner: runner)?.title
        ].compactMap { $0 }
    }

    var body: some View {
        Color.clear
            .onChange(of: labels, initial: true) { _, labels in onChange(labels) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Labeled "Canvas | Automation" switch for the dashboard toolbar.
///
/// Replaces the old single icon that showed the view you'd switch *to*: this always shows
/// where you are, and both destinations are one click away.
struct DashboardViewModeSwitch: View {
    let isGraphMode: Bool
    var isEnabled: Bool = true
    /// Control height; the segments fill it.
    var height: CGFloat = 28
    var font: Font = .subheadline
    /// Icons instead of words, for a narrow toolbar. Names and tooltips are unchanged.
    var showsIcons: Bool = false
    let onSelectCanvas: () -> Void
    let onSelectAutomation: () -> Void

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            segment(
                "Canvas",
                symbol: "square.grid.2x2",
                isSelected: !isGraphMode,
                help: "Canvas View (⌘1)",
                action: onSelectCanvas
            )
            segment(
                "Automation",
                symbol: "point.3.connected.trianglepath.dotted",
                isSelected: isGraphMode,
                help: "Automation View (⌘2)",
                action: onSelectAutomation
            )
        }
        .padding(2)
        .frame(height: height)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.07)))
        .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: isGraphMode)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    private func segment(
        _ title: String,
        symbol: String,
        isSelected: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !isSelected else { return }
            action()
        } label: {
            Group {
                if showsIcons {
                    DashboardSymbolImage(symbol)
                } else {
                    Text(title)
                        .lineLimit(1)
                }
            }
                .font(font.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background {
                    if isSelected {
                        Capsule(style: .continuous)
                            .fill(Color.primary.opacity(0.14))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
                            )
                            .matchedGeometryEffect(id: "viewModeSelection", in: selection)
                    }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel("\(title) View")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The Live Mode button, shared by the edit toolbar and the Live Mode toolbar.
///
/// Off: an outlined capsule with a red play icon ("go live"). On: a filled red capsule with
/// a dot ("on air"); pressing it again leaves Live Mode. The same control in the same place
/// enters and exits, and doubles as the on-air indicator.
struct LiveModePill: View {
    let isLive: Bool
    var height: CGFloat = 28
    /// Lets the Live Mode bar guarantee a finger-sized target whatever the label's width.
    var minWidth: CGFloat = 0
    var font: Font = .subheadline
    /// Off in a phone-width window: the symbol and color alone.
    var showsText = true
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isLive {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 7, height: 7)
                } else {
                    Image(systemName: "play.fill")
                        .imageScale(.small)
                        .foregroundStyle(Color.red)
                }
                if showsText {
                    Text("Live")
                        .font(font.weight(.semibold))
                        .foregroundStyle(isLive ? Color.white : Color.primary)
                }
            }
            .padding(.horizontal, 12)
            .frame(minWidth: minWidth)
            .frame(height: height)
            .background {
                if isLive {
                    Capsule(style: .continuous).fill(Color.red)
                } else {
                    Capsule(style: .continuous).fill(Color.primary.opacity(0.07))
                }
            }
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isLive ? Color.clear : Color.primary.opacity(0.14), lineWidth: 0.5)
            )
            .contentShape(Capsule(style: .continuous))
            .fixedSize()
        }
        .buttonStyle(LiveModePillButtonStyle(reduceMotion: reduceMotion))
        .help(isLive ? "Leave Live Mode: automations stop sending to your gear (⌘L)"
                     : "Go Live: automations send to your gear (⌘L)")
        .accessibilityLabel(isLive ? "Exit Live Mode" : "Enter Live Mode")
        .accessibilityValue(isLive ? "On air" : "")
        .accessibilityAddTraits(isLive ? .isSelected : [])
    }
}

extension Edge {
    /// The `arrowEdge` that opens a popover below a button in a bar at the top of the screen.
    /// macOS takes the button's edge; iPadOS takes the popover's, so `.bottom` there opens it
    /// upward, off the screen.
    static var belowTopBar: Edge {
        #if os(iOS)
        .top
        #else
        .bottom
        #endif
    }
}

/// The pause button beside the Live button. It opens a short menu: Hold Automations or Sandbox
/// Mode. Solid orange while automations are held, purple with a test tube in Sandbox Mode.
/// ⌃⌘H still holds in one step.
struct HoldAutomationsButton: View {
    var size: CGFloat = 28
    var font: Font = .subheadline
    /// So a toolbar that hides itself stays up while the menu is open.
    var onMenuPresentedChange: (Bool) -> Void = { _ in }

    @ObservedObject private var runner = AutomationRunnerCoordinator.shared
    @ObservedObject private var sandbox = AutomationSandbox.shared
    @State private var showsMenu = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Held wins: then nothing runs, in Sandbox Mode either.
    private var fill: Color? {
        if runner.isHeld { return .orange }
        return sandbox.isOn ? .purple : nil
    }

    private var foreground: Color {
        if runner.isHeld { return .black }
        return sandbox.isOn ? .white : .primary
    }

    private var status: String {
        switch (runner.isHeld, sandbox.isOn) {
        case (true, true): return "Automations held, Sandbox Mode on"
        case (true, false): return "Automations held"
        case (false, true): return "Sandbox Mode on"
        case (false, false): return "Running normally"
        }
    }

    /// Finger-sized on iPad and in Live Mode, which runs on touch monitors.
    private var rowHeight: CGFloat? {
        #if os(iOS)
        return max(size, 44)
        #else
        return size > 36 ? size : nil
        #endif
    }

    // A Button and popover rather than a Menu, which is unreliable inside the toolbar pill.
    var body: some View {
        Button {
            showsMenu.toggle()
        } label: {
            Image(systemName: sandbox.isOn && !runner.isHeld ? "testtube.2" : "pause.fill")
                .imageScale(.small)
                .font(font.weight(.semibold))
                .foregroundStyle(foreground)
                .frame(width: size, height: size)
                .background(Circle().fill(fill ?? Color.primary.opacity(0.07)))
                .overlay(
                    Circle().strokeBorder(fill == nil ? Color.primary.opacity(0.14) : Color.clear, lineWidth: 0.5)
                )
                .contentShape(Circle())
        }
        .buttonStyle(LiveModePillButtonStyle(reduceMotion: reduceMotion))
        .help("Hold Automations (⌃⌘H) or Sandbox Mode")
        .accessibilityLabel("Hold Automations or Sandbox Mode")
        .accessibilityValue(status)
        .popover(isPresented: $showsMenu, arrowEdge: .belowTopBar) {
            menu
                // Never squeezed when there's little room.
                .fixedSize()
                .presentationCompactAdaptation(.popover)
        }
        .onChange(of: showsMenu, initial: false) { _, isPresented in onMenuPresentedChange(isPresented) }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ToolbarPopoverMenuRow(
                title: runner.isHeld ? "Resume Automations" : "Hold Automations",
                systemImage: runner.isHeld ? "play.fill" : "pause.fill",
                shortcut: "⌃⌘H",
                minHeight: rowHeight
            ) {
                showsMenu = false
                runner.toggleHeld()
            }
            ToolbarPopoverMenuRow(
                title: sandbox.isOn ? "Turn Off Sandbox Mode" : "Turn On Sandbox Mode",
                systemImage: "testtube.2",
                minHeight: rowHeight
            ) {
                showsMenu = false
                sandbox.setOn(!sandbox.isOn)
            }
        }
        .padding(6)
        .frame(minWidth: 240)
    }
}

/// Always on screen while automations are held, so nobody forgets: the toolbar and the Live Mode
/// bar can both be hidden. Also says when a hold didn't reach the computer that runs them.
struct AutomationHoldBanner: View {
    let isLiveMode: Bool
    /// Finger-sized in Live Mode, which runs on touch monitors.
    var buttonHeight: CGFloat = 28

    @ObservedObject private var runner = AutomationRunnerCoordinator.shared

    var body: some View {
        VStack(spacing: 8) {
            if let problem = runner.holdProblem {
                problemCard(problem)
            }
            AutomationSandboxBanner(isLiveMode: isLiveMode, buttonHeight: buttonHeight)
            if runner.isHeld {
                heldCapsule
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 14)
    }

    private var heldCapsule: some View {
        HStack(spacing: 10) {
            Label("Automations Held", systemImage: "pause.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.black)
                .fixedSize()
            Button {
                runner.setHeld(false)
            } label: {
                Text("Resume")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12)
                    .frame(height: buttonHeight)
                    .background(Capsule(style: .continuous).fill(Color.black.opacity(0.8)))
                    .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Resume Automations")
        }
        .padding(.leading, 14)
        .padding(.trailing, 5)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(Color.orange))
        .compositingGroup()
        .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
        .help("Automations don\u{2019}t send. Fire buttons and Button tiles still do.")
        .accessibilityElement(children: .contain)
    }

    private func problemCard(_ problem: AutomationHoldProblem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(problem.title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.red)
            Text(problem.explanation)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                cardButton("Dismiss") { runner.dismissHoldProblem() }
                    .buttonStyle(.bordered)
                if problem.wantedHeld {
                    cardButton("Hold Here Instead") { runner.takeOverAndHold() }
                        .buttonStyle(.borderedProminent)
                } else {
                    cardButton("Try Again") { runner.setHeld(false) }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .frame(width: 360)
        .background(.ultraThickMaterial, in: .rect(cornerRadius: 12, style: .continuous))
        .compositingGroup()
        .shadow(radius: 8)
        .accessibilityElement(children: .contain)
    }

    private func cardButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).frame(minHeight: buttonHeight - 8)
        }
    }
}

/// Beside the Live button, only when where sends come from isn't what the Live button says:
/// another computer sends this dashboard's automations (or this one does while others have it
/// open), triggers can't reach the computer that sends, copies differ, or edit mode is set to
/// send anyway. Edit mode on its own shows nothing: the Live button already says nothing goes
/// out. Opens a short explanation with what to do.
struct HeldActionsBadge: View {
    let isLive: Bool
    var height: CGFloat = 28
    var font: Font = .subheadline
    /// Off where there's no room: just the icon, which still opens the explanation.
    var showsText = true
    let openSettings: () -> Void

    @AppStorage(OutsideActionPolicy.storageKey) private var policyRaw: String = OutsideActionPolicy.holdOutsideLiveMode.rawValue
    @ObservedObject private var runner = AutomationRunnerCoordinator.shared
    @State private var showingExplanation = false

    private typealias Reason = HeldActionsBadgeReason

    private var reason: Reason? {
        Reason.current(isLive: isLive, policyRaw: policyRaw, runner: runner)
    }

    var body: some View {
        if let reason {
            Button {
                showingExplanation = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: icon(for: reason))
                        .imageScale(.small)
                        .foregroundStyle(iconColor(for: reason))
                    if showsText {
                        Text(title(for: reason))
                            .font(font.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: height)
                .contentShape(Capsule(style: .continuous))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(help(for: reason))
            .accessibilityLabel(help(for: reason))
            .popover(isPresented: $showingExplanation, arrowEdge: .belowTopBar) {
                explanation(for: reason)
                    .padding(14)
                    .frame(width: 300)
            }
        }
    }

    private func icon(for reason: Reason) -> String {
        switch reason {
        case .otherComputerRuns, .alsoOpenOn: return "desktopcomputer"
        case .looking: return "dot.radiowaves.left.and.right"
        case .sendingWhileEditing: return "antenna.radiowaves.left.and.right"
        case .triggersNotReaching, .differentVersion: return "exclamationmark.triangle.fill"
        }
    }

    private func iconColor(for reason: Reason) -> Color {
        switch reason {
        case .otherComputerRuns, .alsoOpenOn, .looking: return .secondary
        case .triggersNotReaching: return .red
        case .differentVersion, .sendingWhileEditing: return .orange
        }
    }

    private func title(for reason: Reason) -> String {
        reason.title
    }

    private func help(for reason: Reason) -> String {
        reason.help
    }

    @ViewBuilder
    private func explanation(for reason: Reason) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch reason {
            case .otherComputerRuns(let name):
                Text("\(name) Sends")
                    .font(.headline)
                Text("This dashboard is also open on \(name), which runs its automations and sends to consoles and other devices. This computer doesn\u{2019}t, so nothing goes out twice. Triggers only this computer gets (trigger words, OSC, MIDI, dB levels, keystrokes) are passed to \(name), which sends them. Fire buttons and Button tiles still send.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Run Automations Here") {
                        showingExplanation = false
                        runner.runHere()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .differentVersion(let names, let thisComputerRuns):
                let list = ListFormatter.localizedString(byJoining: names)
                Text("Different Version on \(list)")
                    .font(.headline)
                Text("\(list) \(names.count == 1 ? "has" : "have") this dashboard open, but \(names.count == 1 ? "its" : "their") automations differ from this computer\u{2019}s: nodes were added, removed or rewired since the copy. \(thisComputerRuns ? "This computer runs the automations and \(list) \(names.count == 1 ? "holds" : "hold")" : "\(list) \(names.count == 1 ? "runs" : "run") the automations and this computer holds"), so nothing goes out twice, but only one version\u{2019}s automations run.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("If they\u{2019}re meant to be different dashboards, make this one separate and each computer runs its own. If not, open the same version on both.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    if let makeSeparate = runner.makeSeparate {
                        Button("Make This a Separate Dashboard") {
                            showingExplanation = false
                            makeSeparate()
                        }
                    }
                    if !thisComputerRuns {
                        Button("Run Automations Here") {
                            showingExplanation = false
                            runner.runHere()
                        }
                    }
                }
            case .triggersNotReaching(let name, let problem):
                Text("Triggers Heard Here Aren\u{2019}t Reaching \(name)")
                    .font(.headline)
                Text(problem)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(name) runs this dashboard\u{2019}s automations, so sends from this computer are held. Trigger words, OSC, MIDI, dB levels and keystrokes only this computer gets are passed to \(name) to send; until that works they aren\u{2019}t sent anywhere. To send from this computer instead, run the automations here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Run Automations Here") {
                        showingExplanation = false
                        runner.runHere()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            case .looking:
                Text("Finding Linked Computers")
                    .font(.headline)
                Text("Relay is checking whether a linked computer already sends this dashboard\u{2019}s automations, so nothing goes out twice. This computer starts sending in a few seconds if none does. Fire buttons and Button tiles still send.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Run Automations Here") {
                        showingExplanation = false
                        runner.runHere()
                    }
                }
            case .sendingWhileEditing:
                Text("Sending While Editing")
                    .font(.headline)
                Text("Live Mode is off, but When Not Live is set to Send Anyway, so automations send to consoles, wireless, OSC, MIDI, lights and other apps while you edit.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Change in Settings\u{2026}") {
                        showingExplanation = false
                        openSettings()
                    }
                }
            case .alsoOpenOn(let names):
                let list = ListFormatter.localizedString(byJoining: names)
                Text("Sends from Here")
                    .font(.headline)
                Text("This computer runs the dashboard\u{2019}s automations and sends them. \(list) \(names.count == 1 ? "has" : "have") it open but doesn\u{2019}t send, so nothing goes out twice. To run them there instead, choose Run Automations Here on that computer.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What `HeldActionsBadge` says, from who runs the dashboard's automations and whether sends
/// wait for Live mode.
enum HeldActionsBadgeReason: Equatable {
    /// Another computer runs this dashboard's automations.
    case otherComputerRuns(String)
    /// Another computer runs them, but triggers heard here aren't reaching it (why).
    case triggersNotReaching(String, problem: String)
    /// These linked computers have a different version of this dashboard open (its automations
    /// were added to, removed or rewired since the copy).
    case differentVersion([String], thisComputerRuns: Bool)
    /// Just opened: checking whether another computer runs them.
    case looking
    /// Live Mode is off but When Not Live is set to Send Anyway: automations send while you
    /// edit. The one edit-mode state worth a badge; the default, not sending, is what the Live
    /// button already shows.
    case sendingWhileEditing
    /// This computer runs them, in Live Mode; these computers have the dashboard open and
    /// don't send.
    case alsoOpenOn([String])

    static func make(decision: AutomationRunnerDecision, isLive: Bool, policy: OutsideActionPolicy,
                     handOffProblem: String? = nil, differentVersionOn: [String] = []) -> HeldActionsBadgeReason? {
        if !differentVersionOn.isEmpty {
            switch decision {
            case .heldBy: return .differentVersion(differentVersionOn, thisComputerRuns: false)
            case .runs: return .differentVersion(differentVersionOn, thisComputerRuns: true)
            case .looking: break
            }
        }
        switch decision {
        case .heldBy(let name):
            if let handOffProblem { return .triggersNotReaching(name, problem: handOffProblem) }
            return .otherComputerRuns(name)
        case .looking:
            return .looking
        case .runs(let others):
            if !isLive {
                // Not sending while you edit is the default and the Live button shows it.
                return policy == .alwaysSend ? .sendingWhileEditing : nil
            }
            return others.isEmpty ? nil : .alsoOpenOn(others)
        }
    }

    @MainActor
    static func current(isLive: Bool, policyRaw: String, runner: AutomationRunnerCoordinator) -> HeldActionsBadgeReason? {
        make(
            decision: runner.decision,
            isLive: isLive,
            policy: OutsideActionPolicy(rawValue: policyRaw) ?? .holdOutsideLiveMode,
            handOffProblem: runner.handOffProblem,
            differentVersionOn: runner.differentVersionOn
        )
    }

    /// The badge's label: where sends come from, at a glance. No state says "Held": it meant
    /// both "Live Mode is off" and "another computer sends", and read as Linked Computers
    /// holding this one even with sharing off and no other computer around.
    var title: String {
        switch self {
        case .otherComputerRuns(let name): return "\(name) Sends"
        case .alsoOpenOn: return "Sends from Here"
        case .looking: return "Finding Linked Computers\u{2026}"
        case .sendingWhileEditing: return "Sending While Editing"
        case .triggersNotReaching(let name, _): return "Not Reaching \(name)"
        case .differentVersion(let names, _): return "Differs on \(names[0])"
        }
    }

    /// The badge's tooltip and accessibility label.
    var help: String {
        switch self {
        case .otherComputerRuns(let name):
            return "\(name) sends this dashboard\u{2019}s automations; this computer doesn\u{2019}t"
        case .triggersNotReaching(let name, let problem):
            return "Triggers heard here aren\u{2019}t reaching \(name): \(problem)"
        case .differentVersion(let names, _):
            return "A different version of this dashboard is open on \(ListFormatter.localizedString(byJoining: names))"
        case .looking:
            return "Checking whether a linked computer already sends this dashboard\u{2019}s automations"
        case .sendingWhileEditing:
            return "Live Mode is off, but automations still send to your gear"
        case .alsoOpenOn(let names):
            return "This computer sends this dashboard\u{2019}s automations; \(ListFormatter.localizedString(byJoining: names)) \(names.count == 1 ? "doesn\u{2019}t" : "don\u{2019}t")"
        }
    }
}

private struct LiveModePillButtonStyle: ButtonStyle {
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1.0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .animation(.spring(duration: 0.2, bounce: 0), value: configuration.isPressed)
    }
}

/// One row of a toolbar popover menu (icon, title, optional shortcut), with a hover
/// highlight so it reads like a native menu item.
struct ToolbarPopoverMenuRow: View {
    let title: String
    var systemImage: String? = nil
    var shortcut: String? = nil
    var isEnabled: Bool = true
    /// Set for touch-first menus (Live Mode) so each row is a finger-sized target.
    var minHeight: CGFloat? = nil
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    DashboardSymbolImage(systemImage)
                        .frame(width: 18, alignment: .center)
                }
                Text(title)
                Spacer(minLength: 16)
                if let shortcut {
                    Text(shortcut)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isHovering && isEnabled ? Color.primary.opacity(0.08) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
        .onHover { isHovering = $0 }
    }
}
