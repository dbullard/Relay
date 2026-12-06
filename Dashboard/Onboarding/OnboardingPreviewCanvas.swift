import SwiftUI

/// The Build step's preview: the canvas at its real aspect ratio with a ghost tile for each
/// pick, placed where Create will put it. Tiles are drawn at preview scale but their labels
/// at a fixed readable size, so the preview names what's on it (W1). Shows an empty state
/// when nothing is picked and a warning when the picks don't fit the canvas.
struct OnboardingPreviewCanvas: View {
    let plan: OnboardingBuildPlan

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var canvasSize: CGSize {
        plan.canvasSize.width > 0 && plan.canvasSize.height > 0 ? plan.canvasSize : CGSize(width: 16, height: 9)
    }

    var body: some View {
        let included = plan.includedCandidates
        let frames = plan.frames
        Color.clear
            .aspectRatio(canvasSize.width / canvasSize.height, contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 230)
            .overlay {
                GeometryReader { proxy in
                    let scale = min(proxy.size.width / canvasSize.width, proxy.size.height / canvasSize.height)
                    ZStack(alignment: .topLeading) {
                        ForEach(included, id: \.key) { candidate in
                            if let rect = frames[candidate.id] {
                                ghost(candidate)
                                    .frame(
                                        width: max(rect.width * scale - 4, 8),
                                        height: max(rect.height * scale - 4, 8)
                                    )
                                    .offset(x: rect.minX * scale + 2, y: rect.minY * scale + 2)
                                    .transition(.opacity)
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                }
                .padding(4)
            }
            .overlay { message(included: included) }
            .background(grid)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onboardingCardStyle(cornerRadius: 10)
            .frame(maxWidth: .infinity)
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: included.map(\.key))
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0), value: plan.canvasSize)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilitySummary(included: included))
    }

    /// Each tile in its kind's colour, matching its card in the list.
    private func ghost(_ candidate: OnboardingTileCandidate) -> some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        let tint = OnboardingTint.tile(candidate)
        return VStack(spacing: 3) {
            Image(systemName: candidate.systemImage)
                .font(.system(size: 12, weight: .medium))
            Text(candidate.title)
                .font(.caption2.weight(.medium))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(tint)
        .padding(4)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(shape.fill(tint.opacity(0.16)))
        .overlay(shape.strokeBorder(tint.opacity(0.5), lineWidth: 1))
    }

    @ViewBuilder
    private func message(included: [OnboardingTileCandidate]) -> some View {
        if included.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text("Pick tiles to see them here.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if !plan.fits {
            Label("Too many tiles for this canvas. Pick fewer, or a larger size.", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.orange)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(12)
        }
    }

    private var grid: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color.primary.opacity(0.03)))
            let spacing: CGFloat = 14
            var path = Path()
            var x: CGFloat = spacing
            while x < size.width {
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: size.height))
                x += spacing
            }
            var y: CGFloat = spacing
            while y < size.height {
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: size.width, y: y))
                y += spacing
            }
            context.stroke(path, with: .color(Color.primary.opacity(0.05)), lineWidth: 1)
        }
    }

    private func accessibilitySummary(included: [OnboardingTileCandidate]) -> String {
        if included.isEmpty { return "Preview: no tiles picked" }
        if !plan.fits { return "Preview: too many tiles for this canvas size" }
        return "Preview: " + included.map(\.title).joined(separator: ", ")
    }
}
