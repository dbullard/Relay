import SwiftUI

/// A grouped list for the Setup Wizard: rows share one quiet card, separated by hairline
/// dividers, the same fill and alpha ring as Home's Guided card (S2, S9). Grouping comes
/// from the shared region rather than a border per row (U10).
struct OnboardingGroupedList<Content: View>: View {
    @ViewBuilder var content: Content

    static var cornerRadius: CGFloat { 12 }

    var body: some View {
        VStack(spacing: 0) {
            Group(subviews: content) { rows in
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 {
                        Divider().padding(.leading, 54)
                    }
                    row
                }
            }
        }
        // Rows' hover highlights stop at the card's corners.
        .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        .onboardingCardStyle(cornerRadius: Self.cornerRadius)
    }
}

extension View {
    /// The wizard's card surface: Home's quiet fill and alpha ring, continuous corners.
    func onboardingCardStyle(cornerRadius: CGFloat = 12) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// Small caption heading above a group, matching Home's section labels.
struct OnboardingSectionLabel: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}
