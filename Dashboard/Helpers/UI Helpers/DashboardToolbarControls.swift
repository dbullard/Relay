import SwiftUI

/// Labeled "Canvas | Automation" switch for the dashboard toolbar.
///
/// Replaces the old single icon that showed the view you'd switch *to*: this always shows
/// where you are, and both destinations are one click away.
/// How much the iPad floating toolbar has to give up to fit its width.
///
/// The bar sits beside the tile overview when that is open, so a 13-inch iPad in
/// portrait has ~810 pt and an 11-inch ~610 pt. Widths come from the bar's parts:
/// leading cluster 455 pt (5 icons, the 176 pt Canvas/Automation switch, Undo, Redo),
/// trailing 141 pt, gaps and margins 84 pt, and a centre pill that needs ~240 pt in
/// Automation (~150 pt once the tab name truncates).
enum DashboardIPadToolbarDensity: Equatable {
    /// Everything at full size.
    case regular
    /// The view switch shows icons instead of words (saves ~90 pt).
    case compact
    /// Also drops the Command Palette button, which the More menu still lists (~50 pt).
    case tight

    static let regularMinWidth: CGFloat = 920
    static let compactMinWidth: CGFloat = 740

    /// `availableWidth` is the width the bar is laid out in; 0 means not measured yet.
    static func forAvailableWidth(_ availableWidth: CGFloat) -> DashboardIPadToolbarDensity {
        guard availableWidth > 0 else { return .regular }
        if availableWidth >= regularMinWidth { return .regular }
        if availableWidth >= compactMinWidth { return .compact }
        return .tight
    }

    var showsViewSwitchIcons: Bool { self != .regular }
    var showsCommandPaletteButton: Bool { self != .tight }
}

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
                Text("Live")
                    .font(font.weight(.semibold))
                    .foregroundStyle(isLive ? Color.white : Color.primary)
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
        .help(isLive ? "Exit Live Mode (⌘L)" : "Enter Live Mode (⌘L)")
        .accessibilityLabel(isLive ? "Exit Live Mode" : "Enter Live Mode")
        .accessibilityValue(isLive ? "On air" : "")
        .accessibilityAddTraits(isLive ? .isSelected : [])
    }
}

/// Beside the Live button while Live Mode is off and the "Actions" setting holds sends
/// outside this computer (`OutsideActionPolicy`): says automations are running but their
/// sends wait. Opens a short explanation with a way to the setting. Hidden otherwise.
struct HeldActionsBadge: View {
    let isLive: Bool
    var height: CGFloat = 28
    var font: Font = .subheadline
    let openSettings: () -> Void

    @AppStorage(OutsideActionPolicy.storageKey) private var policyRaw: String = OutsideActionPolicy.holdOutsideLiveMode.rawValue
    @ObservedObject private var runner = AutomationRunnerCoordinator.shared
    @State private var showingExplanation = false

    private typealias Reason = HeldActionsBadgeReason

    private var reason: Reason? {
        Reason.make(
            decision: runner.decision,
            isLive: isLive,
            policy: OutsideActionPolicy(rawValue: policyRaw) ?? .holdOutsideLiveMode,
            handOffProblem: runner.handOffProblem,
            differentVersionOn: runner.differentVersionOn
        )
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
                    Text(title(for: reason))
                        .font(font.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: height)
                .contentShape(Capsule(style: .continuous))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help(help(for: reason))
            .accessibilityLabel(help(for: reason))
            .popover(isPresented: $showingExplanation, arrowEdge: .bottom) {
                explanation(for: reason)
                    .padding(14)
                    .frame(width: 300)
            }
        }
    }

    private func icon(for reason: Reason) -> String {
        switch reason {
        case .alsoOpenOn: return "desktopcomputer"
        case .triggersNotReaching, .differentVersion: return "exclamationmark.triangle.fill"
        default: return "pause.circle.fill"
        }
    }

    private func iconColor(for reason: Reason) -> Color {
        switch reason {
        case .alsoOpenOn: return .secondary
        case .triggersNotReaching: return .red
        default: return .orange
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
                Text("\(name) Runs the Automations")
                    .font(.headline)
                Text("This dashboard is also open on \(name), which runs its automations. Sends to consoles and other devices from this computer are held so they don\u{2019}t go out twice. Triggers only this computer gets (trigger words, OSC, MIDI, dB levels, keystrokes) are passed to \(name), which sends them. Fire buttons and Button tiles still send.")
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
                Text("Looking for Other Computers")
                    .font(.headline)
                Text("Relay is checking whether another computer on the network already runs this dashboard\u{2019}s automations, so nothing goes out twice. Sends start in a few seconds if none does. Fire buttons and Button tiles still send.")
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
            case .editing(let others):
                Text("Sends Wait for Live Mode")
                    .font(.headline)
                Text("Automations are running, but sends to consoles, wireless, OSC, MIDI, lights and other apps are held while you edit. Fire buttons and Button tiles still send.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !others.isEmpty {
                    Label {
                        Text(HeldActionsBadgeReason.alsoOpenSentence(others))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Change in Settings\u{2026}") {
                        showingExplanation = false
                        openSettings()
                    }
                }
            case .alsoOpenOn(let names):
                let list = ListFormatter.localizedString(byJoining: names)
                Text("Also Open on \(list)")
                    .font(.headline)
                Text("This computer runs the dashboard\u{2019}s automations. \(list) \(names.count == 1 ? "has" : "have") it open and \(names.count == 1 ? "holds its" : "hold their") sends, so nothing goes out twice. To run them there instead, choose Run Automations Here on that computer.")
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
    /// Live mode is off and the Actions setting holds sends. This computer runs the
    /// automations; the computers named also have the dashboard open and are holding.
    case editing(alsoOpenOn: [String])
    /// This computer runs them; these computers have the dashboard open and are holding.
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
            if !isLive && policy == .holdOutsideLiveMode {
                return .editing(alsoOpenOn: others)
            }
            return others.isEmpty ? nil : .alsoOpenOn(others)
        }
    }

    /// The badge's label. Only another computer running the automations says "Held": Live
    /// Mode being off said "Held" too, which read as Linked Computers holding this one even
    /// with sharing off and no other computer around.
    var title: String {
        switch self {
        case .otherComputerRuns(let name): return "Held by \(name)"
        case .looking: return "Checking Network"
        case .editing: return "Waiting for Live"
        case .triggersNotReaching(let name, _): return "Not Reaching \(name)"
        case .differentVersion(let names, _): return "Differs on \(names[0])"
        case .alsoOpenOn(let names): return "Also on \(names[0])"
        }
    }

    /// The badge's tooltip and accessibility label.
    var help: String {
        switch self {
        case .otherComputerRuns(let name):
            return "\(name) runs this dashboard\u{2019}s automations; sends from here are held"
        case .triggersNotReaching(let name, let problem):
            return "Triggers heard here aren\u{2019}t reaching \(name): \(problem)"
        case .differentVersion(let names, _):
            return "A different version of this dashboard is open on \(ListFormatter.localizedString(byJoining: names))"
        case .looking:
            return "Checking whether another computer runs this dashboard\u{2019}s automations"
        case .editing(let others):
            if others.isEmpty { return "Live Mode is off: automation sends wait until it\u{2019}s on" }
            return "Live Mode is off: automation sends wait until it\u{2019}s on; also open on \(ListFormatter.localizedString(byJoining: others)), which \(others.count == 1 ? "holds its" : "hold their") sends"
        case .alsoOpenOn(let names):
            return "Also open on \(ListFormatter.localizedString(byJoining: names)), which holds its sends"
        }
    }

    /// The editing explanation's note that other computers have the dashboard open.
    static func alsoOpenSentence(_ names: [String]) -> String {
        let list = ListFormatter.localizedString(byJoining: names)
        return "Also open on \(list), which \(names.count == 1 ? "holds its" : "hold their") sends. This computer runs the automations."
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
