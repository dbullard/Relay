import SwiftUI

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
    let onSelectCanvas: () -> Void
    let onSelectAutomation: () -> Void

    @Namespace private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 2) {
            segment(
                "Canvas",
                isSelected: !isGraphMode,
                help: "Canvas View (⌘1)",
                action: onSelectCanvas
            )
            segment(
                "Automation",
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
        isSelected: Bool,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            guard !isSelected else { return }
            action()
        } label: {
            Text(title)
                .font(font.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .lineLimit(1)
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
            .frame(maxWidth: .infinity, alignment: .leading)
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
