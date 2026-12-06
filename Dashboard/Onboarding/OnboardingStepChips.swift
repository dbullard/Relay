import SwiftUI

/// The Setup Wizard's steps as a numbered row: "1 Services  2 Devices  3 Build".
/// Home's Guided card shows it with no current step; the wizard's header shows where
/// you are, with finished steps tinted (U26) and the current one filled (U14).
struct OnboardingStepChips: View {
    var steps: [OnboardingStep] = OnboardingStep.allCases
    /// The step being shown, or nil when the row only lists the steps.
    var current: OnboardingStep?

    private var currentIndex: Int? {
        current.flatMap { steps.firstIndex(of: $0) }
    }

    var body: some View {
        HStack(spacing: 12) {
            ForEach(Array(steps.enumerated()), id: \.element) { index, step in
                chip(number: index + 1, title: step.shortTitle, state: state(at: index))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    private enum ChipState { case listed, done, current, upcoming }

    private func state(at index: Int) -> ChipState {
        guard let currentIndex else { return .listed }
        if index < currentIndex { return .done }
        if index == currentIndex { return .current }
        return .upcoming
    }

    private func chip(number: Int, title: String, state: ChipState) -> some View {
        HStack(spacing: 5) {
            Text("\(number)")
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(numberColor(state))
                .frame(width: 16, height: 16)
                .background(Circle().fill(circleFill(state)))
            Text(title)
                .font(.caption.weight(state == .current ? .semibold : .regular))
                .foregroundStyle(labelColor(state))
                .lineLimit(1)
        }
        .fixedSize()
    }

    private func circleFill(_ state: ChipState) -> Color {
        switch state {
        case .listed, .upcoming: return Color.primary.opacity(0.10)
        case .done: return Color.accentColor.opacity(0.18)
        case .current: return Color.accentColor
        }
    }

    private func numberColor(_ state: ChipState) -> Color {
        switch state {
        case .listed: return .primary
        case .upcoming: return .secondary
        case .done: return .accentColor
        case .current: return .white
        }
    }

    private func labelColor(_ state: ChipState) -> Color {
        switch state {
        case .listed, .current: return .primary
        case .done, .upcoming: return .secondary
        }
    }

    private var accessibilityText: String {
        let names = steps.map(\.shortTitle).joined(separator: ", ")
        guard let currentIndex, let current else { return "Steps: \(names)" }
        return "Step \(currentIndex + 1) of \(steps.count), \(current.shortTitle)"
    }
}
