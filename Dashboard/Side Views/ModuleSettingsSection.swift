import SwiftUI

// The building blocks every module's settings (and empty tile) use, so they look and read the same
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

/// Where a module's source is set up: the page the link under its source picker opens.
enum ModuleSourceSettingsPage {
    case externalDevices
    case proPresenter
    case resolume
    case audioInputs

    var linkTitle: String {
        switch self {
        case .externalDevices: return "Open External Devices…"
        case .proPresenter: return "Open ProPresenter Settings…"
        case .resolume: return "Open Resolume Settings…"
        case .audioInputs: return "Configure Inputs…"
        }
    }

    func open() {
        let pageValue: String
        switch self {
        case .audioInputs:
            NotificationCenter.default.post(name: .showAudioInputsConfigRequested, object: nil)
            return
        case .externalDevices: pageValue = DashboardSettingsInitialSelection.externalDevicesPageValue
        case .proPresenter: pageValue = DashboardSettingsInitialSelection.proPresenterPageValue
        case .resolume: pageValue = DashboardSettingsInitialSelection.resolumePageValue
        }
        NotificationCenter.default.post(
            name: .openSettingsRequested,
            object: nil,
            userInfo: [DashboardSettingsInitialSelection.notificationPageKey: pageValue]
        )
    }
}

/// A link that opens the page where a module's source is set up.
struct ModuleSourceSettingsLink: View {
    let page: ModuleSourceSettingsPage

    var body: some View {
        Button(page.linkTitle) { page.open() }
            .dashboardLinkButtonStyle()
    }
}

/// One choice in a `ModuleSourcePicker`.
struct ModuleSourceOption<ID: Hashable>: Identifiable {
    let id: ID
    let name: String
    /// A colour dot before the name, as audio inputs have.
    var color: Color? = nil
}

/// The one way a module picks its source (a device, a connection profile or an audio input):
/// a pop-up row, any status or notes under it, then a link to the Settings page where sources
/// are set up. With nothing to pick, a line saying what to add takes the pop-up's place.
struct ModuleSourcePicker<ID: Hashable, Details: View>: View {
    private let title: String
    private let options: [ModuleSourceOption<ID>]
    @Binding private var selection: ID?
    private let allowsNone: Bool
    private let emptyMessage: String
    private let page: ModuleSourceSettingsPage
    private let details: Details

    init(
        _ title: String,
        options: [ModuleSourceOption<ID>],
        selection: Binding<ID?>,
        allowsNone: Bool = true,
        emptyMessage: String,
        page: ModuleSourceSettingsPage,
        @ViewBuilder details: () -> Details
    ) {
        self.title = title
        self.options = options
        self._selection = selection
        self.allowsNone = allowsNone
        self.emptyMessage = emptyMessage
        self.page = page
        self.details = details()
    }

    var body: some View {
        if options.isEmpty {
            ModuleSettingsFootnote(emptyMessage)
        } else {
            ModuleSettingsRow(title) {
                Picker(title, selection: $selection) {
                    if allowsNone || selection == nil {
                        Text("None").tag(ID?.none)
                    }
                    ForEach(options) { option in
                        optionLabel(option).tag(ID?.some(option.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(maxWidth: 220)
            }
            details
        }
        ModuleSourceSettingsLink(page: page)
    }

    @ViewBuilder
    private func optionLabel(_ option: ModuleSourceOption<ID>) -> some View {
        if let color = option.color {
            HStack {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(option.name)
            }
        } else {
            Text(option.name)
        }
    }
}

extension ModuleSourcePicker where Details == EmptyView {
    init(
        _ title: String,
        options: [ModuleSourceOption<ID>],
        selection: Binding<ID?>,
        allowsNone: Bool = true,
        emptyMessage: String,
        page: ModuleSourceSettingsPage
    ) {
        self.init(
            title,
            options: options,
            selection: selection,
            allowsNone: allowsNone,
            emptyMessage: emptyMessage,
            page: page,
            details: { EmptyView() }
        )
    }
}

// MARK: - Empty state on the tile

/// What a module's tile shows when it has nothing to show yet: a symbol, one line saying
/// what's missing and where to fix it, centred in the module's space. One look for every
/// module, so an empty tile reads as "set me up" rather than as broken.
struct ModuleEmptyState: View {
    private let title: String
    private let systemImage: String
    private let hint: String?

    init(_ title: String, systemImage: String, hint: String? = nil) {
        self.title = title
        self.systemImage = systemImage
        self.hint = hint
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.secondary.opacity(0.5))
                .accessibilityHidden(true)
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let hint {
                Text(hint)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}
