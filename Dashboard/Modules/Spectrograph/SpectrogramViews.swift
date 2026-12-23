import SwiftUI

struct SpectrogramTileView: View {
    @Binding var tab: DashboardTab
    @Binding var tile: DashboardTileModel
    @Binding var module: DashboardModuleModel
    var isLiveMode: Bool

    @StateObject private var controller: SpectrogramController
    /// False while this side of the flip container is hidden (Automation view showing).
    @Environment(\.prodLinkIsWorkEnabled) private var isWorkEnabled
    /// Offscreen thumbnail / LAN snapshot renders must not start audio capture.
    @Environment(\.dashboardIsLANSnapshotRendering) private var isLANSnapshotRendering

    /// Cursor position within the waterfall image area, set while hovering/dragging.
    @State private var cursorLocation: CGPoint?
    /// How far labels and readouts stay from the module's edges (tile edge and corners).
    @Environment(\.moduleOverlayLayout) private var overlayLayout
    private var overlayInsets: EdgeInsets { overlayLayout.insets }

    init(tab: Binding<DashboardTab>, tile: Binding<DashboardTileModel>,
         module: Binding<DashboardModuleModel>, isLiveMode: Bool) {
        self._tab = tab; self._tile = tile; self._module = module
        self.isLiveMode = isLiveMode
        _controller = StateObject(wrappedValue: SpectrogramController(settings: Self.resolveModel(module: module.wrappedValue)))
    }

    var body: some View {
        let model = effectiveModel(Self.resolveModel(module: module))
        GeometryReader { geo in
            // With no input there is nothing to label: the axis and grid only framed the
            // "No input chosen" placeholder. The same goes for an input deleted in Settings
            // (a LAN snapshot is drawn from another computer's inputs, so it's taken as found).
            let inputIsMissing = !isLANSnapshotRendering
                && model.inputID.map { AudioInputsConfigStore.shared.input(for: $0) == nil } == true
            let hasInput = model.inputID != nil && !inputIsMissing
            let showsAxis = model.showFrequencyAxis && hasInput
            let axisH: CGFloat = showsAxis ? 20 : 0
            let imageH: CGFloat = max(1, geo.size.height - axisH)

            VStack(spacing: 0) {
                // ── Waterfall image ─────────────────────────────────
                ZStack {
                    if let img = controller.image {
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.none)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .opacity(model.opacity)
                    } else {
                        Color.black
                    }
                    // Frequency grid lines drawn over image
                    if hasInput {
                        frequencyGridOverlay(width: geo.size.width, height: imageH, model: model)
                    }

                    // Cursor crosshair / readout
                    cursorOverlay(width: geo.size.width, height: imageH, model: model)

                    if model.inputID == nil {
                        ModuleEmptyState(
                            "No input chosen",
                            systemImage: "mic.slash",
                            hint: "Choose an input in this tile's settings."
                        )
                        .padding(.horizontal, max(overlayInsets.leading, overlayInsets.trailing))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if inputIsMissing {
                        ModuleEmptyState(
                            "Input not available",
                            systemImage: "mic.slash",
                            hint: "Choose an input in this tile's settings."
                        )
                        .padding(.horizontal, max(overlayInsets.leading, overlayInsets.trailing))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if !controller.isRunning {
                        pausedOverlay(model: model)
                    }
                }
                .frame(height: imageH)
                .clipped()
                .modifier(SpectrogramCursorGestureModifier(isEnabled: isLiveMode, cursorLocation: $cursorLocation))

                // ── Frequency axis label strip ───────────────────────
                if showsAxis {
                    ZStack {
                        Color.black
                        frequencyAxisRow(width: geo.size.width, model: model)
                    }
                    .frame(height: axisH)
                }
            }
            .onAppear {
                guard !isLANSnapshotRendering else { return }
                controller.updateDisplaySize(CGSize(width: geo.size.width, height: imageH))
                controller.updateSettings(model)
                controller.setVisible(isWorkEnabled)
                controller.setTileActive(true)
                controller.setLiveMode(isLiveMode && model.isEnabled)
            }
            .onDisappear {
                controller.setTileActive(false)
            }
            .onChange(of: imageH) { _, newHeight in
                // One history row per point of height; keep it in step when the tile resizes.
                controller.updateDisplaySize(CGSize(width: geo.size.width, height: newHeight))
            }
        }
        .onChange(of: isWorkEnabled) { _, enabled in
            controller.setVisible(enabled)
        }
        .opacity(model.isEnabled ? 1 : 0.45)
        .onChange(of: module) { _, newValue in
            guard !isLANSnapshotRendering else { return }
            let m = effectiveModel(Self.resolveModel(module: newValue))
            controller.updateSettings(m)
        }
        .onChange(of: tab) { _, _ in
            guard !isLANSnapshotRendering else { return }
            let m = effectiveModel(Self.resolveModel(module: module))
            controller.updateSettings(m)
        }
        .onChange(of: model.rangeCalibrationDb) { _, _ in
            // Calibrated in Settings: neither the module nor the tab changes.
            guard !isLANSnapshotRendering else { return }
            controller.updateSettings(effectiveModel(Self.resolveModel(module: module)))
        }
        .onChange(of: isLiveMode) { _, newValue in
            guard !isLANSnapshotRendering else { return }
            let m = effectiveModel(Self.resolveModel(module: module))
            controller.setLiveMode(newValue && m.isEnabled)
            if !newValue { cursorLocation = nil }
        }
    }

    /// Finds the first RTA module configured anywhere in this dashboard tab.
    private func linkedRTAModel() -> RTAModuleModel? {
        for tile in tab.tiles {
            for module in tile.modules ?? [] {
                if case .rta(let m) = module.kind { return m.followingInputCalibration() }
            }
        }
        return nil
    }

    /// When `linkToRTA` is enabled and an RTA module exists in this tab, follow that RTA's
    /// primary input source and dB range so both modules show the same picture.
    private func effectiveModel(_ base: SpectrogramModuleModel) -> SpectrogramModuleModel {
        guard base.linkToRTA, let rta = linkedRTAModel() else { return base }
        var m = base
        if let id = rta.inputID { m.inputID = id }
        m.dBRangeLow = rta.dBRangeLow
        m.dBRangeHigh = rta.dBRangeHigh
        m.levelScale = rta.levelScale
        m.rangeCalibrationDb = rta.rangeCalibrationDb
        return m
    }

    // MARK: - Frequency grid lines
    //
    // The Canvas drawing closures and label row capture plain values and a weak controller
    // reference, never `self`. SwiftUI can keep a Canvas's event responder (and with it the
    // drawing closure) alive after the tile is gone — e.g. the last view hit-tested under
    // the pointer — and a closure capturing `self` kept the whole SpectrogramController
    // (history and pixel buffers) alive with it.

    private func frequencyGridOverlay(width: CGFloat, height: CGFloat, model: SpectrogramModuleModel) -> some View {
        let gridHz = [50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0]
        let range = controller.frequencyRange
        let scale = model.frequencyScale
        return Canvas { ctx, sz in
            for hz in gridHz {
                guard let xFrac = Self.axisFraction(forHz: hz, range: range, scale: scale) else { continue }
                let x = sz.width * CGFloat(xFrac)
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: sz.height))
                ctx.stroke(line, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
            }
        }
        .frame(width: width, height: height)
    }

    // MARK: - Cursor / readout

    /// Weak handle so a lingering Canvas closure can't keep the controller alive.
    private final class WeakController {
        weak var value: SpectrogramController?
        init(_ value: SpectrogramController) { self.value = value }
    }

    /// SMAART-style crosshair: vertical line follows cursor frequency, horizontal line follows
    /// cursor time-position, and a label shows the frequency + level sampled at that point.
    /// The waterfall keeps scrolling live, so the sampled value updates each frame.
    private func cursorOverlay(width: CGFloat, height: CGFloat, model: SpectrogramModuleModel) -> some View {
        let cursorLocation = self.cursorLocation
        let range = controller.frequencyRange
        let scale = model.frequencyScale
        let weakController = WeakController(controller)
        let unit = model.levelScale.unitLabel
        let insets = overlayInsets
        return Canvas { ctx, sz in
            guard let cursor = cursorLocation, sz.width > 0, sz.height > 0,
                  cursor.x >= 0, cursor.x <= sz.width, cursor.y >= 0, cursor.y <= sz.height else { return }

            let xFrac = max(0, min(1, cursor.x / sz.width))
            let yFrac = max(0, min(1, cursor.y / sz.height))
            guard let db = weakController.value?.sample(atNormalizedX: xFrac, normalizedY: yFrac) else { return }
            let hz = Self.frequency(atFraction: xFrac, range: range, scale: scale)

            var vLine = Path()
            vLine.move(to: CGPoint(x: cursor.x, y: 0))
            vLine.addLine(to: CGPoint(x: cursor.x, y: sz.height))
            ctx.stroke(vLine, with: .color(.white.opacity(0.5)), lineWidth: 0.75)

            var hLine = Path()
            hLine.move(to: CGPoint(x: 0, y: cursor.y))
            hLine.addLine(to: CGPoint(x: sz.width, y: cursor.y))
            ctx.stroke(hLine, with: .color(.white.opacity(0.5)), lineWidth: 0.75)

            let text = "\(AudioReadoutFormatting.formatHz(hz))  \(AudioReadoutFormatting.formatDb(Double(db), unit: unit))"
            let charWidth: CGFloat = 6.7
            let labelW = CGFloat(text.count) * charWidth + 8
            let labelH: CGFloat = 16

            var labelX = cursor.x + 6
            var labelY = cursor.y - labelH - 4
            if labelX + labelW > sz.width { labelX = cursor.x - labelW - 6 }
            if labelY < 0 { labelY = cursor.y + 4 }
            // Keep the readout clear of the tile's edge and rounded corners.
            labelX = max(insets.leading, min(sz.width - insets.trailing - labelW, labelX))
            labelY = max(insets.top, min(sz.height - labelH, labelY))

            let bgRect = CGRect(x: labelX, y: labelY, width: labelW, height: labelH)
            ctx.fill(Path(roundedRect: bgRect, cornerRadius: 3), with: .color(.black.opacity(0.55)))
            ctx.draw(Text(text).font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(.white),
                     at: CGPoint(x: bgRect.midX, y: bgRect.midY), anchor: .center)
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }

    /// Inverts `axisFraction`: the frequency under a normalized x position.
    private static func frequency(atFraction xFrac: Double, range: ClosedRange<Double>,
                                  scale: FrequencyScale) -> Double {
        let fMin = range.lowerBound, fMax = range.upperBound
        return scale == .logarithmic
            ? fMin * pow(fMax / fMin, xFrac)
            : fMin + xFrac * (fMax - fMin)
    }

    /// Normalized x position of a frequency, using the span the controller actually draws
    /// (it follows the input's sample rate), or nil if the frequency is off the image.
    private static func axisFraction(forHz hz: Double, range: ClosedRange<Double>,
                                     scale: FrequencyScale) -> Double? {
        let fMin = range.lowerBound, fMax = range.upperBound
        guard fMax > fMin, hz >= fMin, hz <= fMax else { return nil }
        if scale == .logarithmic {
            guard fMin > 0 else { return nil }
            return log(hz / fMin) / log(fMax / fMin)
        }
        return (hz - fMin) / (fMax - fMin)
    }

    // MARK: - Axis label row

    private func frequencyAxisRow(width: CGFloat, model: SpectrogramModuleModel) -> some View {
        let range = controller.frequencyRange
        let scale = model.frequencyScale
        let labels: [(hz: Double, label: String, xFrac: Double)] = [
            (50,"50"),(100,"100"),(200,"200"),(500,"500"),
            (1000,"1k"),(2000,"2k"),(5000,"5k"),(10000,"10k")
        ].compactMap { entry in
            Self.axisFraction(forHz: entry.0, range: range, scale: scale).map { (entry.0, entry.1, $0) }
        }
        // 11pt where the labels have room ("10k" needs ~22pt); smaller on narrow tiles.
        let labelSize: CGFloat = width / CGFloat(max(1, labels.count)) >= 26 ? 11 : 9
        // The labels' lowest point is about 3 pt above the bottom (centred in a 20 pt strip),
        // where a rounded bottom corner reaches furthest in.
        let rowInsets = overlayLayout.bottomRowInsets(lowestPointAbove: Self.axisLabelLowestPoint)
        let placed = Self.axisLabelLayout(
            labels: labels.map { (label: $0.label, fraction: $0.xFrac) },
            width: width,
            leadingInset: rowInsets.leading,
            trailingInset: rowInsets.trailing,
            fontSize: labelSize
        )
        return ZStack {
            ForEach(placed, id: \.label) { entry in
                Text(entry.label)
                    .font(.system(size: labelSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.75))
                    .position(x: entry.x, y: 10)
            }
        }
        .frame(width: width, height: 20)
    }

    /// How far above the module's bottom edge the axis labels' lowest point is, rounded down.
    static let axisLabelLowestPoint: CGFloat = 3

    /// Where each axis label is drawn: at its frequency, but moved in so the whole label
    /// stays between the insets (clear of the tile's edge and corners), and left out when it
    /// would overlap the label before it. `fraction` is 0…1 across the width.
    static func axisLabelLayout(
        labels: [(label: String, fraction: Double)],
        width: CGFloat,
        leadingInset: CGFloat,
        trailingInset: CGFloat,
        fontSize: CGFloat,
        minimumGap: CGFloat = 4
    ) -> [(label: String, x: CGFloat)] {
        guard width.isFinite, width > 0 else { return [] }
        // SF Mono's advance is 0.6 em; a little extra so the estimate never runs short.
        let charWidth = fontSize * 0.62
        let left = max(0, leadingInset.isFinite ? leadingInset : 0)
        let right = width - max(0, trailingInset.isFinite ? trailingInset : 0)
        var placed: [(label: String, x: CGFloat)] = []
        var lastRightEdge = -CGFloat.infinity
        for entry in labels {
            let half = CGFloat(entry.label.count) * charWidth / 2
            guard right - left >= half * 2 else { continue }
            let wanted = width * CGFloat(entry.fraction)
            let x = min(max(wanted, left + half), right - half)
            guard x - half >= lastRightEdge + minimumGap else { continue }
            placed.append((entry.label, x))
            lastRightEdge = x + half
        }
        return placed
    }

    // MARK: - Helpers

    private func pausedOverlay(model: SpectrogramModuleModel) -> some View {
        Text("Paused")
            .font(.caption).foregroundStyle(.white.opacity(0.7))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(.black.opacity(0.35))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static func resolveModel(module: DashboardModuleModel) -> SpectrogramModuleModel {
        if case .spectrograph(let m) = module.kind { return m.followingInputCalibration() }
        return SpectrogramModuleModel()
    }
}

/// Attaches the hover/drag cursor-tracking gestures only while `isEnabled` (live mode),
/// so edit-mode interactions like double-click-to-edit aren't intercepted.
private struct SpectrogramCursorGestureModifier: ViewModifier {
    let isEnabled: Bool
    @Binding var cursorLocation: CGPoint?

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        cursorLocation = location
                    case .ended:
                        cursorLocation = nil
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in cursorLocation = value.location }
                        .onEnded { _ in cursorLocation = nil }
                )
        } else {
            content
        }
    }
}
