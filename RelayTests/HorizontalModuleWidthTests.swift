import XCTest
import SwiftUI
@testable import Relay

/// Horizontal tiles: modules get at least their minimum width while there's room, and a
/// tile too narrow for them says so. Spectrograph axis labels stay clear of the tile's
/// edge and rounded corners.
final class HorizontalModuleWidthTests: XCTestCase {

    private func module(_ kind: DashboardModuleKind, order: Int) -> DashboardModuleModel {
        DashboardModuleModel(kind: kind, order: order)
    }

    private func plan(
        _ modules: [DashboardModuleModel],
        width: CGFloat,
        height: CGFloat = 300,
        edges: CGFloat = 0,
        gap: CGFloat = 8,
        layout: TileModuleLayout = .horizontal
    ) -> DashboardModuleLayoutPlan {
        DashboardModuleLayoutPlan(
            modules: modules,
            layout: layout,
            tileSize: CGSize(width: width, height: height),
            contentPadding: edges,
            spacing: gap
        )
    }

    private func widths(_ plan: DashboardModuleLayoutPlan) -> [CGFloat] {
        plan.modules.map { plan.horizontalWidth(for: $0) ?? 0 }
    }

    private var textKind: DashboardModuleKind { .text(TextModuleModel(header: nil, content: AttributedString("Hi"))) }

    // MARK: Widths

    func test_modulesThatFit_shareTheWidthEqually_asBefore() {
        let p = plan([module(.time, order: 0), module(.time, order: 1)], width: 400)
        XCTAssertEqual(widths(p)[0], 196, accuracy: 0.001)
        XCTAssertEqual(widths(p)[1], 196, accuracy: 0.001)
        XCTAssertFalse(p.isWidthOverflowing)
    }

    func test_aModuleWhoseShareIsTooNarrow_getsItsMinimum_andTheRestShareWhatsLeft() {
        // Equal shares would be 146 pt, less than DAW Transport's minimum.
        let p = plan([module(textKind, order: 0), module(.dawTransport, order: 1)], width: 300)
        let w = widths(p)
        XCTAssertEqual(w[1], DashboardModuleSizing.minimumWidth(for: .dawTransport), accuracy: 0.001)
        XCTAssertEqual(w[0], 300 - 8 - w[1], accuracy: 0.001)
        XCTAssertFalse(p.isWidthOverflowing)
    }

    /// The tile from the bug report: DAW Transport, Time, Timecode and Text side by side in
    /// 260 pt. They can't fit, so the tile says so. Every minimum is above an equal share,
    /// so they split the width equally, as before.
    func test_fourModulesIn260pt_overflow_andShareTheWidth() {
        let kinds: [DashboardModuleKind] = [.dawTransport, .time, .timecode, textKind]
        let p = plan(kinds.enumerated().map { module($1, order: $0) }, width: 260)
        XCTAssertTrue(p.isWidthOverflowing)

        let minimums = kinds.map { DashboardModuleSizing.minimumWidth(for: $0) }
        XCTAssertEqual(p.minimumTotalWidth, minimums.reduce(0, +) + 3 * 8, accuracy: 0.001)
        XCTAssertEqual(p.horizontalRoom, 260, accuracy: 0.001)
        for width in widths(p) {
            XCTAssertEqual(width, (260 - 3 * 8) / 4, accuracy: 0.001)
        }
    }

    /// Too narrow for everything: the Text module still gets its whole minimum, and the
    /// two wide modules share what's left equally rather than squeezing the Text too.
    func test_whenOverflowing_smallModulesKeepTheirMinimum_andWideOnesShareTheRest() {
        let kinds: [DashboardModuleKind] = [textKind, .dawTransport, .pcoRundown]
        let p = plan(kinds.enumerated().map { module($1, order: $0) }, width: 300)
        XCTAssertTrue(p.isWidthOverflowing)
        let w = widths(p)
        XCTAssertEqual(w[0], DashboardModuleSizing.minimumWidth(for: textKind), accuracy: 0.001)
        XCTAssertEqual(w[1], (300 - 16 - w[0]) / 2, accuracy: 0.001)
        XCTAssertEqual(w[2], w[1], accuracy: 0.001)
        XCTAssertEqual(w.reduce(0, +), 300 - 16, accuracy: 0.001)
    }

    func test_separatorsKeepTheirOwnWidth() {
        let separator = module(.separator(SeparatorModuleModel()), order: 1)
        let p = plan([module(.time, order: 0), separator, module(.time, order: 2)], width: 400)
        guard case .separator(let model) = separator.kind else { return XCTFail() }
        XCTAssertEqual(p.horizontalWidth(for: separator) ?? 0, max(6, CGFloat(model.thickness) + 8), accuracy: 0.001)
    }

    func test_verticalTiles_neverReportAWidthProblem() {
        let kinds: [DashboardModuleKind] = [.dawTransport, .pcoRundown, .liveTranscription(LiveTranscriptionModuleModel())]
        let p = plan(kinds.enumerated().map { module($1, order: $0) }, width: 120, height: 900, layout: .vertical)
        XCTAssertFalse(p.isWidthOverflowing)
    }

    /// Whatever the tile, horizontal widths never add up to more than there is room for,
    /// and while the tile isn't overflowing nobody is below its minimum.
    func test_widthsNeverExceedTheRoom_andRespectMinimumsWhenTheyFit() {
        let pool: [DashboardModuleKind] = [
            .time, .timecode, .dawTransport, textKind, .resolume(ResolumeModuleModel()), .rta(RTAModuleModel()), .spectrograph(SpectrogramModuleModel()),
            .separator(SeparatorModuleModel()), .button(ButtonModuleModel()), .pcoRundown,
        ]
        for count in 1...5 {
            for start in 0..<pool.count {
                let modules = (0..<count).map { module(pool[(start + $0) % pool.count], order: $0) }
                for width in stride(from: CGFloat(40), through: 1200, by: 37) {
                    for edges: CGFloat in [0, 12, 20] {
                        let p = plan(modules, width: width, edges: edges)
                        let w = widths(p)
                        XCTAssertLessThanOrEqual(w.reduce(0, +), p.availableWidth + 0.01)
                        XCTAssertTrue(w.allSatisfy { $0 >= 0 && $0.isFinite })
                        for m in p.modules {
                            if case .separator = m.kind { continue }
                            let width = p.horizontalWidth(for: m) ?? 0
                            let minimum = DashboardModuleSizing.minimumWidth(for: m.kind)
                            if p.isWidthOverflowing {
                                // Nobody gets more than it needs while others go short.
                                XCTAssertLessThanOrEqual(width, minimum + 0.01)
                            } else {
                                XCTAssertGreaterThanOrEqual(width, minimum - 0.01)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Spectrograph labels

    /// The labels the spectrograph draws, at their log-scale positions for 20 Hz–24 kHz.
    private var logLabels: [(label: String, fraction: Double)] {
        let range = 20.0...24_000.0
        return [(50.0, "50"), (100, "100"), (200, "200"), (500, "500"),
                (1000, "1k"), (2000, "2k"), (5000, "5k"), (10000, "10k")].map {
            (label: $0.1, fraction: log($0.0 / range.lowerBound) / log(range.upperBound / range.lowerBound))
        }
    }

    func test_spectrographLabels_inAWideTileWithoutInsets_stayAtTheirFrequencies() {
        let placed = SpectrogramTileView.axisLabelLayout(
            labels: logLabels, width: 600, leadingInset: 0, trailingInset: 0, fontSize: 11
        )
        XCTAssertEqual(placed.map(\.label), logLabels.map(\.label))
        for (entry, wanted) in zip(placed, logLabels) {
            XCTAssertEqual(entry.x, 600 * CGFloat(wanted.fraction), accuracy: 0.001)
        }
    }

    /// A 160 pt spectrograph with 40 pt corners at Compact: "50" and "10k" used to sit under
    /// the curve. Every label drawn is now fully inside the insets and none overlap.
    func test_spectrographLabels_stayInsideTheInsets_andNeverOverlap() {
        let fontSize: CGFloat = 11
        for width in stride(from: CGFloat(60), through: 800, by: 7) {
            for inset in stride(from: CGFloat(0), through: 20, by: 2.5) {
                let placed = SpectrogramTileView.axisLabelLayout(
                    labels: logLabels, width: width, leadingInset: inset, trailingInset: inset, fontSize: fontSize
                )
                var lastRight = -CGFloat.infinity
                for entry in placed {
                    let half = CGFloat(entry.label.count) * fontSize * 0.62 / 2
                    XCTAssertGreaterThanOrEqual(entry.x - half, inset - 0.001, "\(entry.label) at width \(width)")
                    XCTAssertLessThanOrEqual(entry.x + half, width - inset + 0.001, "\(entry.label) at width \(width)")
                    XCTAssertGreaterThan(entry.x - half, lastRight, "\(entry.label) overlaps at width \(width)")
                    lastRight = entry.x + half
                }
            }
        }
    }

    /// A linear scale bunches 50 Hz–1 kHz at the left edge. They used to be drawn on top of
    /// each other and half off the tile; now the first is moved in and the rest left out.
    func test_spectrographLabels_bunchedAtTheEdge_areMovedInAndThinnedOut() {
        let linear = logLabels.map { entry -> (label: String, fraction: Double) in
            let hz: Double = ["50": 50, "100": 100, "200": 200, "500": 500, "1k": 1000,
                              "2k": 2000, "5k": 5000, "10k": 10000][entry.label]!
            return (entry.label, (hz - 20) / (24_000 - 20))
        }
        let placed = SpectrogramTileView.axisLabelLayout(
            labels: linear, width: 300, leadingInset: 8, trailingInset: 8, fontSize: 11
        )
        XCTAssertEqual(placed.first?.label, "50")
        XCTAssertFalse(placed.contains { $0.label == "100" })
        XCTAssertTrue(placed.contains { $0.label == "10k" })
    }

    func test_spectrographLabels_withNoRoom_drawNothing() {
        XCTAssertTrue(SpectrogramTileView.axisLabelLayout(
            labels: logLabels, width: 0, leadingInset: 0, trailingInset: 0, fontSize: 11
        ).isEmpty)
        XCTAssertTrue(SpectrogramTileView.axisLabelLayout(
            labels: logLabels, width: 20, leadingInset: 10, trailingInset: 10, fontSize: 11
        ).isEmpty)
    }

    /// The curve inset is measured on the real corner: the point it gives is inside.
    func test_cornerInset_landsInsideTheRealCorner() {
        for radius in stride(from: CGFloat(1), through: 60, by: 0.5) {
            let side = max(radius * 6, 40)
            let rect = CGRect(x: 0, y: 0, width: side, height: side)
            let shape = ModuleCorners(radius: radius, style: .single).path(in: rect)
            for height: CGFloat in [1, 3, 6, 10] {
                let inset = DashboardModuleSizing.cornerInset(radius: radius, atDistanceFromEdge: height)
                // Half a point in, so a 0 inset (past the curve) isn't a point on the edge itself.
                XCTAssertTrue(shape.contains(CGPoint(x: max(inset, 0.5), y: rect.height - height)), "r \(radius) h \(height)")
                XCTAssertLessThanOrEqual(inset, radius * 2)
            }
        }
        XCTAssertEqual(DashboardModuleSizing.cornerInset(radius: 0, atDistanceFromEdge: 3), 0)
        XCTAssertEqual(DashboardModuleSizing.cornerInset(radius: .nan, atDistanceFromEdge: 3), 0)
    }

    /// A spectrograph alone in a tile at Compact, every width and corner radius: each axis
    /// label drawn is inside the module's real rounded shape, down to its lowest point.
    func test_spectrographLabels_areInsideTheRealCorner_atEveryWidthAndRadius() {
        let spectrograph = module(.spectrograph(SpectrogramModuleModel()), order: 0)
        let height: CGFloat = 220
        for width in stride(from: CGFloat(60), through: 400, by: 11) {
            let p = plan([spectrograph], width: width, height: height, edges: 0, layout: .vertical)
            for radius in stride(from: CGFloat(0), through: 40, by: 2) {
                let overlay = p.overlayLayout(for: spectrograph, tileCornerRadius: radius)
                let row = overlay.bottomRowInsets(lowestPointAbove: SpectrogramTileView.axisLabelLowestPoint)
                let fontSize: CGFloat = width / 8 >= 26 ? 11 : 9
                let placed = SpectrogramTileView.axisLabelLayout(
                    labels: logLabels, width: width,
                    leadingInset: row.leading, trailingInset: row.trailing, fontSize: fontSize
                )
                let shape = ModuleCorners(radius: overlay.cornerRadius, style: .single)
                    .path(in: CGRect(x: 0, y: 0, width: width, height: height))
                let lowest = height - SpectrogramTileView.axisLabelLowestPoint
                for entry in placed {
                    let half = CGFloat(entry.label.count) * fontSize * 0.62 / 2
                    for x in [entry.x - half, entry.x + half] {
                        XCTAssertTrue(
                            shape.contains(CGPoint(x: x, y: lowest)),
                            "\(entry.label) at width \(width), radius \(radius)"
                        )
                    }
                }
            }
        }
    }

    /// A middle module in a stack has square corners, so its labels only keep the side inset.
    func test_squareCorneredModule_labelsOnlyKeepTheSideInset() {
        let modules = [module(.time, order: 0), module(.spectrograph(SpectrogramModuleModel()), order: 1), module(.time, order: 2)]
        let p = plan(modules, width: 300, height: 600, edges: 0, layout: .vertical)
        let overlay = p.overlayLayout(for: modules[1], tileCornerRadius: 40)
        XCTAssertFalse(overlay.bottomLeadingIsRounded)
        XCTAssertFalse(overlay.bottomTrailingIsRounded)
        let row = overlay.bottomRowInsets(lowestPointAbove: 3)
        XCTAssertEqual(row.leading, DashboardModuleSizing.minimumContentInset)
    }

    /// The spectrograph's picture still runs to the edge (no content inset), but its labels
    /// are told how far to keep from a rounded corner.
    func test_spectrographOverlayInsets_clearTheCorner_whileThePictureStaysEdgeToEdge() {
        let spectrograph = module(.spectrograph(SpectrogramModuleModel()), order: 0)
        let p = plan([spectrograph], width: 160, height: 220, edges: 0, layout: .vertical)
        let content = p.contentInsets(for: spectrograph, tileCornerRadius: 40)
        XCTAssertEqual(content.leading, 0)
        XCTAssertEqual(content.trailing, 0)

        let overlay = p.overlayInsets(for: spectrograph, tileCornerRadius: 40)
        let clearance = DashboardModuleSizing.cornerClearance(radius: 40)
        XCTAssertEqual(overlay.leading, clearance)
        XCTAssertEqual(overlay.trailing, clearance)
        XCTAssertEqual(overlay.bottom, clearance)
    }
}
