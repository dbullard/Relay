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
    @State private var showingExplanation = false

    private var isHolding: Bool {
        !isLive && (OutsideActionPolicy(rawValue: policyRaw) ?? .holdOutsideLiveMode) == .holdOutsideLiveMode
    }

    var body: some View {
        if isHolding {
            Button {
                showingExplanation = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pause.circle.fill")
                        .imageScale(.small)
                        .foregroundStyle(Color.orange)
                    Text("Held")
                        .font(font.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                .frame(height: height)
                .contentShape(Capsule(style: .continuous))
                .fixedSize()
            }
            .buttonStyle(.plain)
            .help("Automations are running; sends to consoles and other devices wait for Live Mode")
            .accessibilityLabel("Automation sends held until Live Mode")
            .popover(isPresented: $showingExplanation, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Sends Wait for Live Mode")
                        .font(.headline)
                    Text("Automations are running, but sends to consoles, wireless, OSC, MIDI, lights and other apps are held while you edit. Fire buttons and Button tiles still send.")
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
                }
                .padding(14)
                .frame(width: 300)
            }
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
