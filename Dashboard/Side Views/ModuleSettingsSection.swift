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
        .modifier(ModuleSettingsCard())
    }
}

/// The card behind a settings section.
private struct ModuleSettingsCard: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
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

/// The Advanced section, the same in every module: the last card in the settings, closed
/// until opened. It holds what is rarely changed: publish rates, buffers, polling and
/// diagnostics. Never a sheet.
struct ModuleSettingsAdvancedSection<Content: View>: View {
    private let footnote: String?
    private let content: Content

    @State private var isExpanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.footnote = footnote
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                if reduceMotion {
                    isExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.2)) { isExpanded.toggle() }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                    Text("Advanced")
                        .font(.caption)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)

            if isExpanded {
                content
                    .toggleStyle(ModuleSettingsSwitchStyle())
                if let footnote, !footnote.isEmpty {
                    ModuleSettingsFootnote(footnote)
                }
            }
        }
        .modifier(ModuleSettingsCard())
    }
}

/// A glyph button in the settings (↺, remove, move up): small to look at, with a full-size
/// hit target (28pt on macOS, 44pt on iPad).
struct InspectorGlyphButtonLabel: View {
    let systemImage: String
    let font: Font

    static var minimumHitSize: CGFloat {
        #if os(iOS)
        return 44
        #else
        return 28
        #endif
    }

    var body: some View {
        Image(systemName: systemImage)
            .font(font)
            .frame(minWidth: Self.minimumHitSize, minHeight: Self.minimumHitSize)
            .contentShape(Rectangle())
    }
}

/// The ↺ glyph for reset buttons.
struct InspectorResetButtonLabel: View {
    let font: Font

    var body: some View {
        InspectorGlyphButtonLabel(systemImage: "arrow.counterclockwise", font: font)
    }
}

/// The one reset control in module settings: ↺ beside a value, shown only while the value
/// is off its default. Hidden, it keeps its space, so the row doesn't shift when it appears.
struct ModuleSettingsResetButton: View {
    private let settingName: String
    private let isVisible: Bool
    private let action: () -> Void

    /// `settingName` is lower case, as it reads after "Reset": "icon size", "color".
    init(_ settingName: String, isVisible: Bool = true, action: @escaping () -> Void) {
        self.settingName = settingName
        self.isVisible = isVisible
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            InspectorResetButtonLabel(font: .caption)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("Reset \(settingName) to its default")
        .accessibilityLabel("Reset \(settingName)")
        .opacity(isVisible ? 1 : 0)
        .disabled(!isVisible)
        .accessibilityHidden(!isVisible)
    }
}

/// A whole-number setting: a field to type it, its unit, and a stepper for small nudges.
/// Use it instead of a bare stepper whenever the range is long (more than about 20 steps).
struct ModuleSettingsNumberRow: View {
    private let title: String
    @Binding private var value: Int
    private let range: ClosedRange<Int>
    private let step: Int
    private let unit: String?

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1, unit: String? = nil) {
        self.title = title
        self._value = value
        self.range = range
        self.step = step
        self.unit = unit
    }

    private var clampedValue: Binding<Int> {
        Binding(
            get: { value },
            set: { value = min(max($0, range.lowerBound), range.upperBound) }
        )
    }

    private var formatter: NumberFormatter {
        let formatter = NumberFormatter()
        formatter.numberStyle = .none
        formatter.minimum = NSNumber(value: range.lowerBound)
        formatter.maximum = NSNumber(value: range.upperBound)
        formatter.maximumFractionDigits = 0
        return formatter
    }

    var body: some View {
        ModuleSettingsRow(title) {
            HStack(spacing: 6) {
                DeferredNumberField(title, value: clampedValue, formatter: formatter)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 64)
                if let unit {
                    Text(unit)
                        .foregroundStyle(.secondary)
                }
                Stepper(title, value: clampedValue, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
}

/// A length of time: typed as minutes and seconds ("5:30"), or as plain minutes ("5"),
/// with a stepper for small nudges. The value is in seconds.
struct ModuleSettingsDurationRow: View {
    private let title: String
    @Binding private var seconds: Int
    private let range: ClosedRange<Int>
    private let step: Int

    init(_ title: String, seconds: Binding<Int>, in range: ClosedRange<Int>, step: Int = 60) {
        self.title = title
        self._seconds = seconds
        self.range = range
        self.step = step
    }

    private var clampedSeconds: Binding<Int> {
        Binding(
            get: { seconds },
            set: { seconds = min(max($0, range.lowerBound), range.upperBound) }
        )
    }

    var body: some View {
        ModuleSettingsRow(title) {
            HStack(spacing: 6) {
                DeferredNumberField(durationTitle: title, seconds: clampedSeconds)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 72)
                    .help("Minutes and seconds, like 5:30")
                Stepper(title, value: clampedSeconds, in: range, step: step)
                    .labelsHidden()
            }
        }
    }
}

/// Reading and writing durations as text: "m:ss", or "h:mm:ss" from an hour up.
enum ModuleSettingsDuration {
    static func format(_ seconds: Int) -> String {
        let total = max(0, seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    /// "5:30" and "1:05:00" are minutes:seconds and hours:minutes:seconds; a plain number
    /// ("5", "1.5") is minutes. Anything else, or a part out of range, is nil.
    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1 {
            guard let minutes = Double(trimmed), minutes >= 0, minutes.isFinite else { return nil }
            return Int((minutes * 60).rounded())
        }
        guard parts.count <= 3 else { return nil }
        let numbers = parts.map { Int($0) }
        guard numbers.allSatisfy({ $0 != nil && $0! >= 0 }) else { return nil }
        let values = numbers.map { $0! }
        // Every part after the first is 0–59.
        guard values.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
        return values.reduce(0) { $0 * 60 + $1 }
    }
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

/// A text setting: its label on the left and the field on the right, so the field keeps
/// saying what it is for once it's filled in. `prompt` is the hint shown while it's empty.
struct ModuleSettingsTextFieldRow: View {
    private let title: String
    @Binding private var text: String
    private let prompt: String?

    init(_ title: String, text: Binding<String>, prompt: String? = nil) {
        self.title = title
        self._text = text
        self.prompt = prompt
    }

    var body: some View {
        ModuleSettingsRow(title) {
            TextField(title, text: $text, prompt: prompt.map { Text($0) })
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 200)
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
/// label for VoiceOver. A toggle marked `.labelsHidden()` is just the switch, sized to fit,
/// so it can sit inside a row of its own (a colour, a name, then the switch).
struct ModuleSettingsSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        ModuleSettingsSwitchRow(configuration: configuration)
    }
}

private struct ModuleSettingsSwitchRow: View {
    let configuration: ToggleStyleConfiguration
    @Environment(\.labelsVisibility) private var labelsVisibility

    var body: some View {
        if labelsVisibility == .hidden {
            plainSwitch
        } else {
            HStack(spacing: 12) {
                configuration.label
                Spacer(minLength: 0)
                plainSwitch
            }
        }
    }

    private var plainSwitch: some View {
        Toggle(isOn: configuration.$isOn) { configuration.label }
            .labelsHidden()
            .toggleStyle(.switch)
    }
}

/// Where a module's source is set up: the page the link under its source picker opens.
enum ModuleSourceSettingsPage {
    case externalDevices
    case proPresenter
    case resolume
    case music
    case audioInputs
    case rosters

    var linkTitle: String {
        switch self {
        case .externalDevices: return "Open External Devices…"
        case .proPresenter: return "Open ProPresenter Settings…"
        case .resolume: return "Open Resolume Settings…"
        case .music: return "Open Music Settings…"
        case .audioInputs: return "Configure Inputs…"
        case .rosters: return "Open Rosters…"
        }
    }

    func open() {
        let pageValue: String
        switch self {
        case .audioInputs:
            NotificationCenter.default.post(name: .showAudioInputsConfigRequested, object: nil)
            return
        case .rosters:
            NotificationCenter.default.post(name: .dashboardShowRostersRequested, object: nil)
            return
        case .externalDevices: pageValue = DashboardSettingsInitialSelection.externalDevicesPageValue
        case .proPresenter: pageValue = DashboardSettingsInitialSelection.proPresenterPageValue
        case .resolume: pageValue = DashboardSettingsInitialSelection.resolumePageValue
        case .music: pageValue = DashboardSettingsInitialSelection.musicPageValue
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
