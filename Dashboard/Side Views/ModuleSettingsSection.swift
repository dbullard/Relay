import SwiftUI

// The building blocks every module's settings use, so they look and read the same
// (module settings audit, 2026-12-11): one card per section with a caption header, rows
// with the label on the left and the control on the right edge, and at most one footnote.

/// One section of a module's settings: a caption header over a card, and an optional
/// footnote under its rows. Switches inside it sit on the right edge of their row.
struct ModuleSettingsSection<Content: View>: View {
    private let title: String
    private let footnote: String?
    private let content: Content

    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String, footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            content
                .toggleStyle(ModuleSettingsSwitchStyle())
            if let footnote, !footnote.isEmpty {
                ModuleSettingsFootnote(footnote)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Self.sectionColor.opacity(colorScheme == .dark ? 0.55 : 0.9))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.06), lineWidth: 1)
                )
        )
    }

    #if os(macOS)
    private static var sectionColor: Color { Color(nsColor: .controlBackgroundColor) }
    #else
    private static var sectionColor: Color { Color(uiColor: .secondarySystemBackground) }
    #endif
}

/// A settings row: the label on the left, the control on the right edge. For pop-ups and
/// segmented pickers, hide the control's own label (`.labelsHidden()`); the row names it.
struct ModuleSettingsRow<Control: View>: View {
    private let title: String
    private let control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            // The label keeps its natural width first; a control that can shrink (a segmented
            // picker, a pop-up) gives way before the label wraps a letter per line.
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
            Spacer(minLength: 0)
            control
        }
    }
}

/// The one footnote style: caption, secondary colour, wrapping.
struct ModuleSettingsFootnote: View {
    private let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A switch on the right edge of its row, its label on the left. The switch keeps the
/// label for VoiceOver.
struct ModuleSettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 12) {
            configuration.label
            Spacer(minLength: 0)
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .labelsHidden()
                .toggleStyle(.switch)
        }
    }
}

/// A link that opens Settings at External Devices, where receivers and consoles are added.
/// Use it in a module's empty state instead of spelling out the Settings path.
struct ModuleSettingsOpenDevicesButton: View {
    var body: some View {
        Button("Open External Devices…") {
            NotificationCenter.default.post(
                name: .openSettingsRequested,
                object: nil,
                userInfo: [
                    DashboardSettingsInitialSelection.notificationPageKey:
                        DashboardSettingsInitialSelection.externalDevicesPageValue
                ]
            )
        }
        .dashboardLinkButtonStyle()
    }
}
