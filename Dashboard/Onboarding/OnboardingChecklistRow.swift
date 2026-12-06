import SwiftUI

/// One row of an `OnboardingGroupedList`: an icon tile in the row's kind colour (or a
/// neutral chip without one), a title and subtitle, and a caller-supplied trailing view
/// (status, Add button, checkbox). Purely presentational: callers wrap it in whatever
/// control fits (Button for a checkbox row, plain for an Add row).
struct OnboardingChecklistRow<Trailing: View>: View {
    let icon: String
    let title: String
    let subtitle: String
    let tint: Color?
    let trailing: () -> Trailing

    init(
        icon: String,
        title: String,
        subtitle: String,
        tint: Color? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 12) {
            if let tint {
                OnboardingIconTile(systemImage: icon, tint: tint, size: 30)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Color.primary.opacity(0.07))
                    )
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            trailing()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }
}

/// A row's checkbox, drawn from the row's checked state.
struct OnboardingCheckmark: View {
    let isChecked: Bool

    var body: some View {
        Image(systemName: isChecked ? "checkmark.square.fill" : "square")
            .font(.system(size: 15))
            .foregroundStyle(isChecked ? Color.accentColor : Color.secondary)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
    }
}

extension View {
    /// Exposes a checklist row's checked state to VoiceOver. Apply it to the control
    /// that wraps an `OnboardingChecklistRow` (the checkbox glyph alone is not read).
    func onboardingChecklistCheckedState(_ isChecked: Bool) -> some View {
        self
            .accessibilityValue(isChecked ? "Checked" : "Unchecked")
            .accessibilityAddTraits(isChecked ? .isSelected : [])
            .accessibilityHint(isChecked ? "Double-tap to leave it out." : "Double-tap to include it.")
    }
}
