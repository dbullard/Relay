import XCTest
@testable import Relay

/// Tile spacing and module heights: clamping, defaults, migration of saved values and the
/// layout rules (Fixed heights, Auto minimums, shrinking to fit).
final class ModuleSpacingLayoutTests: XCTestCase {

    private func module(
        _ kind: DashboardModuleKind = .time,
        order: Int,
        height: CGFloat? = nil,
        top: CGFloat = 0,
        bottom: CGFloat = 0
    ) -> DashboardModuleModel {
        DashboardModuleModel(kind: kind, order: order, paddingTop: top, paddingBottom: bottom, moduleHeightPoints: height)
    }

    private func plan(
        _ modules: [DashboardModuleModel],
        size: CGSize,
        edges: CGFloat = 0,
        gap: CGFloat = 8,
        layout: TileModuleLayout = .vertical
    ) -> DashboardModuleLayoutPlan {
        DashboardModuleLayoutPlan(modules: modules, layout: layout, tileSize: size, contentPadding: edges, spacing: gap)
    }

    private func totalHeight(_ plan: DashboardModuleLayoutPlan) -> CGFloat {
        plan.modules.reduce(0) { $0 + (plan.verticalHeight(for: $1) ?? 0) }
    }

    // MARK: Migration: saved dashboards look the same

    /// The owner's Sunday dashboard: three Fixed modules adding up to more than the tile.
    /// They must still be drawn at the same heights as before (all shrunk by one factor).
    func test_allFixedOverflowingTile_drawsExactlyAsBefore() {
        let modules = [
            module(.person(PersonTileModel(name: "Lead", role: "", initials: "L")), order: 0, height: 700.9821157094594),
            module(.shureWireless, order: 1, height: 199.5953072212838),
            module(.shureWireless, order: 2, height: 170.33496423669766),
        ]
        let p = plan(modules, size: CGSize(width: 190, height: 855))

        // The previous layout: available = tile − gaps, every fixed height × available / total.
        let available: CGFloat = 855 - 2 * 8
        let total = modules.compactMap(\.moduleHeightPoints).reduce(0, +)
        for m in modules {
            XCTAssertEqual(p.verticalHeight(for: m) ?? 0, m.moduleHeightPoints! * available / total, accuracy: 0.001)
        }
        XCTAssertTrue(p.isOverflowing)
        XCTAssertEqual(totalHeight(p), available, accuracy: 0.001)
    }

    func test_fixedHeightsThatFit_areDrawnAtTheirHeight_andAutoGetsTheRest() {
        let fixed = module(order: 0, height: 120)
        let auto = module(.shureWireless, order: 1)
        let p = plan([fixed, auto], size: CGSize(width: 300, height: 408))

        XCTAssertFalse(p.isOverflowing)
        XCTAssertEqual(p.verticalHeight(for: fixed), 120)
        XCTAssertEqual(p.verticalHeight(for: auto) ?? 0, 408 - 8 - 120, accuracy: 0.001)
        XCTAssertEqual(p.renderedHeight(for: auto), p.verticalHeight(for: auto))
    }

    func test_tileSavedWithoutEdgePadding_isDrawnAndShownWith12pt() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","kind":{"type":"empty"},"offset":[0,0]}"#
        let tile = try JSONDecoder().decode(DashboardTileModel.self, from: Data(json.utf8))
        XCTAssertNil(tile.contentPadding)
        XCTAssertEqual(tile.resolvedContentPadding, 12)
        XCTAssertNil(tile.moduleSpacing)
        XCTAssertEqual(tile.resolvedModuleSpacing, 8)

        // Saving doesn't invent a gap value, so older Relay builds read the file unchanged.
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tile)) as? [String: Any])
        XCTAssertNil(saved["moduleSpacing"])
    }

    func test_newTile_defaultsToCompactSpacing() {
        let tile = DashboardTileModel(kind: .empty, offset: .zero)
        XCTAssertEqual(tile.resolvedContentPadding, 0)
        XCTAssertEqual(tile.resolvedModuleSpacing, 8)
        XCTAssertEqual(TileSpacingPreset.matching(edges: tile.resolvedContentPadding, gap: tile.resolvedModuleSpacing), .compact)
    }

    func test_moduleSpacing_survivesSaveAndReload() throws {
        var tile = DashboardTileModel(kind: .empty, offset: .zero, contentPadding: 20)
        tile.moduleSpacing = 16
        let reloaded = try JSONDecoder().decode(DashboardTileModel.self, from: JSONEncoder().encode(tile))
        XCTAssertEqual(reloaded.contentPadding, 20)
        XCTAssertEqual(reloaded.moduleSpacing, 16)
        XCTAssertEqual(reloaded, tile)
    }

    // MARK: Clamping

    func test_outOfRangeModuleValuesFromAFile_arePulledIntoRange() throws {
        let json = """
        {"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","order":0,"kind":{"type":"time"},
         "paddingTop":-20,"paddingBottom":1000000000,"moduleHeightPoints":-5}
        """
        let m = try JSONDecoder().decode(DashboardModuleModel.self, from: Data(json.utf8))
        XCTAssertEqual(m.paddingTop, 0)
        XCTAssertEqual(m.paddingBottom, DashboardModuleSizing.modulePaddingRange.upperBound)
        XCTAssertNil(m.moduleHeightPoints, "a height that isn't positive means Auto")

        let huge = try JSONDecoder().decode(
            DashboardModuleModel.self,
            from: Data(#"{"order":0,"kind":{"type":"time"},"moduleHeightPoints":99999}"#.utf8)
        )
        XCTAssertEqual(huge.moduleHeightPoints, DashboardModuleSizing.maximumModuleHeight)
    }

    func test_outOfRangeTileValuesFromAFile_arePulledIntoRange() throws {
        let json = #"{"kind":{"type":"empty"},"offset":[0,0],"contentPadding":-3,"moduleSpacing":900}"#
        let tile = try JSONDecoder().decode(DashboardTileModel.self, from: Data(json.utf8))
        XCTAssertEqual(tile.contentPadding, 0)
        XCTAssertEqual(tile.moduleSpacing, DashboardModuleSizing.moduleGapRange.upperBound)

        let wide = try JSONDecoder().decode(
            DashboardTileModel.self,
            from: Data(#"{"kind":{"type":"empty"},"offset":[0,0],"contentPadding":500}"#.utf8)
        )
        XCTAssertEqual(wide.resolvedContentPadding, DashboardModuleSizing.edgePaddingRange.upperBound)
    }

    func test_clamp_treatsNonNumbersAsTheLowerBound() {
        XCTAssertEqual(DashboardModuleSizing.clamp(.nan, to: 4...10), 4)
        XCTAssertEqual(DashboardModuleSizing.clamp(.infinity, to: 4...10), 4)
        XCTAssertEqual(DashboardModuleSizing.clamp(7, to: 4...10), 7)
        XCTAssertNil(DashboardModuleSizing.sanitizedHeight(.nan))
        XCTAssertNil(DashboardModuleSizing.sanitizedHeight(0))
    }

    func test_edgePaddingNeverExceedsHalfTheTile() {
        let m = module(order: 0)
        let p = plan([m], size: CGSize(width: 300, height: 60), edges: 100)
        XCTAssertEqual(p.contentPadding, 30)
        XCTAssertEqual(p.availableHeight, 0)
        XCTAssertGreaterThanOrEqual(p.verticalHeight(for: m) ?? -1, 0)
    }

    func test_modulePaddingTooBigForTheTile_shrinksToFit() {
        let a = module(order: 0, top: 200, bottom: 200)
        let b = module(order: 1, top: 200)
        let p = plan([a, b], size: CGSize(width: 300, height: 208))
        let paddingTotal = p.paddingTop(for: a) + p.paddingBottom(for: a) + p.paddingTop(for: b) + p.paddingBottom(for: b)
        // 200 pt of room after the gap; the two clocks want 120, so padding gets half (100).
        XCTAssertEqual(paddingTotal, 100, accuracy: 0.001)
        XCTAssertEqual(p.paddingTop(for: a) / p.paddingTop(for: b), 1, accuracy: 0.001, "shrunk in proportion")
        XCTAssertEqual(totalHeight(p), 100, accuracy: 0.001, "the modules keep the other half")
    }

    func test_paddingThatFits_keepsItsSize() {
        let spaced = module(order: 0, top: 16.55)
        let p = plan([spaced, module(order: 1)], size: CGSize(width: 300, height: 400))
        XCTAssertEqual(p.paddingTop(for: spaced), 16.55, accuracy: 0.001)
    }

    func test_paddingTooBigForASingleModule_neverHidesIt() {
        let m = module(order: 0, top: 200)
        let p = plan([m], size: CGSize(width: 300, height: 100))
        XCTAssertEqual(p.paddingTop(for: m), 50, accuracy: 0.001)
        XCTAssertEqual(p.verticalHeight(for: m) ?? 0, 50, accuracy: 0.001)
    }

    func test_gapTooBigForTheTile_shrinksToFit() {
        let modules = (0..<3).map { module(order: $0) }
        let p = plan(modules, size: CGSize(width: 300, height: 40), gap: 60)
        XCTAssertEqual(p.spacing, 20)
    }

    // MARK: Auto minimums

    func test_autoModuleNextToOverflowingFixed_neverVanishes() {
        // Before, a Fixed height taller than the tile left the Auto module 0 pt high.
        let fixed = module(order: 0, height: 500)
        let auto = module(.shureWireless, order: 1)
        let p = plan([fixed, auto], size: CGSize(width: 300, height: 400))

        XCTAssertTrue(p.isOverflowing)
        let available: CGFloat = 400 - 8
        let factor = available / (500 + 110)
        XCTAssertEqual(p.verticalHeight(for: auto) ?? 0, 110 * factor, accuracy: 0.001)
        XCTAssertEqual(p.verticalHeight(for: fixed) ?? 0, 500 * factor, accuracy: 0.001)
        XCTAssertEqual(totalHeight(p), available, accuracy: 0.001)
    }

    func test_autoModules_getAtLeastTheirMinimum_andShareTheRest() {
        let time = module(.time, order: 0)              // 60 pt minimum
        let shure = module(.shureWireless, order: 1)    // 110 pt minimum
        let p = plan([time, shure], size: CGSize(width: 300, height: 208))  // 200 pt for modules

        XCTAssertFalse(p.isOverflowing)
        XCTAssertEqual(p.verticalHeight(for: shure), 110)
        XCTAssertEqual(p.verticalHeight(for: time) ?? 0, 90, accuracy: 0.001)
    }

    func test_minimumHeights_areSharedWithTheInspector() {
        XCTAssertEqual(DashboardModuleSizing.minimumHeight(for: .separator(SeparatorModuleModel())), 6)
        XCTAssertEqual(DashboardModuleSizing.minimumHeight(for: .shureWireless), 110)
        let p = plan([module(.pcoRundown, order: 0)], size: CGSize(width: 300, height: 300))
        XCTAssertEqual(p.minimumHeight(for: p.modules[0]), 96)
    }

    // MARK: Inspector readouts

    func test_largestFixedHeight_isTheRoomLeftAfterOthers() {
        let fixed = module(order: 0, height: 100)
        let auto = module(.shureWireless, order: 1)
        let editing = module(.time, order: 2, height: 80)
        let p = plan([fixed, auto, editing], size: CGSize(width: 300, height: 416))  // 400 pt for modules
        XCTAssertEqual(p.largestFixedHeight(for: editing), 400 - 100 - 110)
        // Never less than the module's own minimum.
        let tiny = plan([fixed, auto, editing], size: CGSize(width: 300, height: 100))
        XCTAssertEqual(tiny.largestFixedHeight(for: editing), 60)
    }

    func test_fitToTile_makesAnOverflowingTileFit_keepingProportions() {
        let a = module(order: 0, height: 701)
        let b = module(.shureWireless, order: 1, height: 200)
        let auto = module(.shureWireless, order: 2)
        let modules = [a, b, auto]
        let before = plan(modules, size: CGSize(width: 190, height: 600))
        XCTAssertTrue(before.isOverflowing)

        let fitted = before.fittedFixedHeights
        XCTAssertEqual(Set(fitted.keys), [a.id, b.id])
        XCTAssertEqual(fitted[a.id]! / fitted[b.id]!, 701.0 / 200.0, accuracy: 0.02)

        let after = plan(
            modules.map { m in
                var m = m
                if let h = fitted[m.id] { m.moduleHeightPoints = h }
                return m
            },
            size: CGSize(width: 190, height: 600)
        )
        XCTAssertFalse(after.isOverflowing)
        XCTAssertEqual(after.verticalHeight(for: a), fitted[a.id])
        XCTAssertGreaterThanOrEqual(after.verticalHeight(for: auto) ?? 0, 110)
    }

    func test_fitToTile_isEmptyWhenNothingOverflows() {
        let p = plan([module(order: 0, height: 100)], size: CGSize(width: 300, height: 300))
        XCTAssertTrue(p.fittedFixedHeights.isEmpty)
    }

    func test_horizontalLayout_fixedHeightClipsToTheTile() {
        let fixed = module(order: 0, height: 500)
        let auto = module(order: 1)
        let p = plan([fixed, auto], size: CGSize(width: 400, height: 200), edges: 10, layout: .horizontal)
        XCTAssertEqual(p.horizontalHeight(for: fixed), 180)
        XCTAssertEqual(p.horizontalHeight(for: auto), 180)
        XCTAssertFalse(p.isOverflowing)
    }

    // MARK: Presets

    func test_presetsMatchTheirValues_andAnythingElseIsCustom() {
        XCTAssertEqual(TileSpacingPreset.matching(edges: 0, gap: 8), .compact)
        XCTAssertEqual(TileSpacingPreset.matching(edges: 12, gap: 8), .regular)
        XCTAssertEqual(TileSpacingPreset.matching(edges: 20, gap: 16), .roomy)
        XCTAssertEqual(TileSpacingPreset.matching(edges: 0.3, gap: 8), .compact, "matches to the nearest point")
        XCTAssertEqual(TileSpacingPreset.matching(edges: 11.212784204727564, gap: 8), .custom)
        XCTAssertNil(TileSpacingPreset.custom.values)
    }
}
