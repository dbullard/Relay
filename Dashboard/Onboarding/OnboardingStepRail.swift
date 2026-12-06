import SwiftUI

/// The Setup Wizard's left rail: every step with a live one-line summary of what's set up
/// so far ("1 of 2 connected", "3 devices added"), joined by a line (U12, U26). It mirrors
/// Home's sidebar so the wizard reads as part of the same app. Any step can be opened
/// from here; Continue and Back still walk them in order.
struct OnboardingStepRail: View {
    struct Item: Identifiable {
        let step: OnboardingStep
        let summary: String
        var id: OnboardingStep { step }
    }

    let items: [Item]
    let current: OnboardingStep
    let onSelect: (OnboardingStep) -> Void

    private var currentIndex: Int {
        items.firstIndex { $0.step == current } ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Same mark and size as Home's sidebar.
            HStack(spacing: 10) {
                Image("relay_icon_white copy")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                Text("Setup")
                    .font(.title3.weight(.semibold))
            }
            .padding(.bottom, 24)

            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                stepRow(item, index: index, isLast: index == items.count - 1)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .frame(width: 200, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
    }

    private enum State { case done, current, upcoming }

    private func state(at index: Int) -> State {
        if index < currentIndex { return .done }
        if index == currentIndex { return .current }
        return .upcoming
    }

    private func stepRow(_ item: Item, index: Int, isLast: Bool) -> some View {
        let state = state(at: index)
        return Button {
            onSelect(item.step)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                marker(number: index + 1, state: state)

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.step.shortTitle)
                        .font(.subheadline.weight(state == .current ? .semibold : .medium))
                        .foregroundStyle(state == .upcoming ? .secondary : .primary)
                    Text(item.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 3)
                .padding(.bottom, isLast ? 0 : 18)

                Spacer(minLength: 0)
            }
            // The connector spans this row's own height, from under the marker to the
            // next step's marker, so steps keep their natural spacing.
            .background(alignment: .topLeading) {
                if !isLast {
                    Rectangle()
                        .fill(state == .done ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.1))
                        .frame(width: 2)
                        .padding(.top, 30)
                        .padding(.bottom, 2)
                        .padding(.leading, 11)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Step \(index + 1), \(item.step.shortTitle), \(item.summary)")
        .accessibilityAddTraits(state == .current ? .isSelected : [])
        .help("Go to \(item.step.shortTitle)")
    }

    @ViewBuilder
    private func marker(number: Int, state: State) -> some View {
        ZStack {
            Circle()
                .fill(state == .upcoming ? Color.primary.opacity(0.08) : Color.accentColor)
            if state == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            } else {
                Text("\(number)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(state == .current ? Color.white : Color.secondary)
            }
        }
        .frame(width: 24, height: 24)
        .overlay {
            if state == .current {
                Circle()
                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 3)
                    .padding(-4)
            }
        }
    }
}
