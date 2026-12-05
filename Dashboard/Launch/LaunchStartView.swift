import SwiftUI

/// Home's main area when there are no recent dashboards.
///
/// The sidebar already has New Dashboard… and Open File…, so this doesn't repeat them.
/// It offers the two real ways to begin: a blank canvas at a common size (one click
/// creates it) and the Setup Wizard, which builds a dashboard from what the user connects.
struct LaunchStartView: View {
    let onCreate: (CGSize) -> Void
    let onMoreSizes: () -> Void
    let onStartSetupWizard: (() -> Void)?

    @ObservedObject private var boundsStore = DashboardCanvasBoundsStore.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                blankCanvasSection
                if let onStartSetupWizard {
                    guidedSection(start: onStartSetupWizard)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 30)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Start a dashboard")
                .font(.title2.weight(.bold))
            Text("A dashboard is a canvas of tiles sized for one display: rundowns, clocks, wireless mic status, captions.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 460, alignment: .leading)
        }
    }

    // MARK: Blank canvas

    private struct SizeChoice: Identifiable {
        let id: String
        let title: String
        let detail: String
        let size: CGSize
        var isRecommended = false
    }

    private var sizeChoices: [SizeChoice] {
        let screen = boundsStore.currentScreenBoundsSize()
        return [
            SizeChoice(id: "screen", title: "This Display", detail: Self.sizeLabel(screen), size: screen, isRecommended: true),
            SizeChoice(id: "hd", title: "HD", detail: "1920 × 1080", size: CGSize(width: 1920, height: 1080)),
            SizeChoice(id: "4k", title: "4K", detail: "3840 × 2160", size: CGSize(width: 3840, height: 2160)),
        ]
    }

    private static func sizeLabel(_ size: CGSize) -> String {
        "\(Int(size.width)) × \(Int(size.height))"
    }

    private var blankCanvasSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Blank canvas")
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(minimum: 96), spacing: 12, alignment: .top), count: 4),
                alignment: .leading,
                spacing: 12
            ) {
                ForEach(sizeChoices) { choice in
                    Button {
                        onCreate(choice.size)
                    } label: {
                        LaunchCanvasTileLabel(
                            title: choice.title,
                            detail: choice.detail,
                            canvasSize: choice.size,
                            isRecommended: choice.isRecommended
                        )
                    }
                    .buttonStyle(LaunchTileButtonStyle(isAccented: choice.isRecommended))
                    .help("Create a blank \(choice.detail) dashboard")
                    .accessibilityLabel("New \(choice.title) dashboard, \(choice.detail)")
                }
                Button(action: onMoreSizes) {
                    LaunchCanvasTileLabel(
                        title: "More Sizes…",
                        detail: "All presets",
                        canvasSize: nil,
                        isRecommended: false
                    )
                }
                .buttonStyle(LaunchTileButtonStyle(isAccented: false, isOutlined: true))
                .accessibilityLabel("More sizes")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Guided

    /// The wizard's real steps (`OnboardingWizardController.start()`), minus the
    /// welcome and review pages that bracket them.
    private static let wizardSteps = ["Connections", "Devices", "Audio inputs", "Starter tiles"]

    private func guidedSection(start: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Guided")
            VStack(alignment: .leading, spacing: 10) {
                Text("The Setup Wizard builds a dashboard from what you connect. Every step is optional.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: 12) {
                        wizardStepsRow
                        Spacer(minLength: 0)
                        startSetupButton(start)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        wizardStepsRow
                        startSetupButton(start)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var wizardStepsRow: some View {
        HStack(spacing: 12) {
                ForEach(Array(Self.wizardSteps.enumerated()), id: \.offset) { index, step in
                    HStack(spacing: 5) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .frame(width: 16, height: 16)
                            .background(Circle().fill(Color.primary.opacity(0.10)))
                        Text(step)
                            .font(.caption)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Steps: \(Self.wizardSteps.joined(separator: ", "))")
    }

    private func startSetupButton(_ start: @escaping () -> Void) -> some View {
        // Bordered, not prominent: the sidebar's New Dashboard… is this screen's one primary (U14).
        Button("Start Setup…", action: start)
            .buttonStyle(.bordered)
            .fixedSize()
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Shared tile pieces (also used by the New Dashboard sheet's preset cards)

/// A canvas drawn to scale inside a fixed box, with a title and detail line under it.
/// `canvasSize == nil` draws a "more" glyph instead of a frame.
struct LaunchCanvasTileLabel: View {
    let title: String
    let detail: String
    let canvasSize: CGSize?
    var isRecommended: Bool = false
    var isSelected: Bool = false

    static let previewBox = CGSize(width: 72, height: 44)

    var body: some View {
        VStack(spacing: 8) {
            LaunchCanvasFrame(size: canvasSize, isHighlighted: isRecommended || isSelected)
                .frame(width: Self.previewBox.width, height: Self.previewBox.height)
            VStack(spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(detail)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

/// The to-scale outline of a canvas, fitted inside its container.
struct LaunchCanvasFrame: View {
    let size: CGSize?
    var isHighlighted: Bool = false

    var body: some View {
        GeometryReader { proxy in
            let box = proxy.size
            if let size, size.width > 0, size.height > 0 {
                let scale = min(box.width / size.width, box.height / size.height)
                let fitted = CGSize(width: size.width * scale, height: size.height * scale)
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(isHighlighted ? Color.accentColor.opacity(0.16) : Color.clear)
                    .overlay(
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(
                                isHighlighted ? Color.accentColor : Color.primary.opacity(0.30),
                                lineWidth: isHighlighted ? 1.5 : 1
                            )
                    )
                    .frame(width: fitted.width, height: fitted.height)
                    .frame(width: box.width, height: box.height)
            } else {
                Image(systemName: "ellipsis")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: box.width, height: box.height)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Card chrome for a canvas tile: a quiet fill and alpha ring (S2), concentric with
/// nothing inside it, continuous corners (S9), and a small press (M6) that Reduce
/// Motion turns into an opacity change (M13).
struct LaunchTileButtonStyle: ButtonStyle {
    var isAccented: Bool = false
    var isOutlined: Bool = false
    var isSelected: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        LaunchTileBody(
            configuration: configuration,
            isAccented: isAccented,
            isOutlined: isOutlined,
            isSelected: isSelected
        )
    }

    private struct LaunchTileBody: View {
        let configuration: ButtonStyleConfiguration
        let isAccented: Bool
        let isOutlined: Bool
        let isSelected: Bool

        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        private var shape: RoundedRectangle {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
        }

        private var fill: Color {
            if isSelected { return Color.accentColor.opacity(0.12) }
            if isOutlined { return isHovered ? Color.primary.opacity(0.04) : .clear }
            return Color.primary.opacity(isHovered ? 0.08 : 0.05)
        }

        private var ring: Color {
            if isSelected { return Color.accentColor }
            if isAccented { return Color.accentColor.opacity(isHovered ? 0.7 : 0.45) }
            return Color.primary.opacity(isHovered ? 0.18 : (isOutlined ? 0.14 : 0.08))
        }

        var body: some View {
            configuration.label
                .background(shape.fill(fill))
                .overlay(shape.strokeBorder(ring, lineWidth: isSelected ? 1.5 : 1))
                .contentShape(shape)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
                .opacity(configuration.isPressed && reduceMotion ? 0.7 : (isEnabled ? 1 : 0.5))
                .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .onHover { isHovered = $0 }
        }
    }
}
