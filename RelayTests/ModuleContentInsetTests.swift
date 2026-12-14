import XCTest
import SwiftUI
@testable import Relay

/// A module's content must never be clipped by the tile's edge or rounded corners, at any
/// spacing preset or corner radius. These cover the extra inset the layout adds inside a
/// module and the radius a module's own corners are clipped with.
final class ModuleContentInsetTests: XCTestCase {

    private let tileSize = CGSize(width: 300, height: 420)

    private func plan(
        _ kinds: [DashboardModuleKind],
        edges: CGFloat,
        layout: TileModuleLayout = .vertical
    ) -> DashboardModuleLayoutPlan {
        let modules = kinds.enumerated().map { DashboardModuleModel(kind: $0.element, order: $0.offset) }
        return DashboardModuleLayoutPlan(modules: modules, layout: layout, tileSize: tileSize, contentPadding: edges)
    }

    private func insets(_ plan: DashboardModuleLayoutPlan, at index: Int, radius: CGFloat) -> EdgeInsets {
        plan.contentInsets(for: plan.modules[index], tileCornerRadius: radius)
    }

    // MARK: The reported tile: DAW Transport over Live Transcription, Compact, 12 pt corners

    func test_dawTransportAtCompact_isKeptOffTheEdgeAndClearOfTheCorner() {
        let p = plan([.dawTransport, .liveTranscription(LiveTranscriptionModuleModel())], edges: 0)
        let daw = insets(p, at: 0, radius: 12)

        XCTAssertEqual(daw.leading, DashboardModuleSizing.minimumContentInset)
        XCTAssertEqual(daw.trailing, DashboardModuleSizing.minimumContentInset)
        XCTAssertEqual(daw.top, DashboardModuleSizing.cornerClearance(radius: 12))
        XCTAssertEqual(daw.bottom, 0, "The bottom of the first module has no corner and no tile edge")
    }

    func test_liveTranscriptionAtCompact_alreadyInsetsItself_soGetsNothingExtra() {
        let p = plan([.dawTransport, .liveTranscription(LiveTranscriptionModuleModel())], edges: 0)
        let live = insets(p, at: 1, radius: 12)
        XCTAssertEqual(live, EdgeInsets())
    }

    func test_regularAndRoomy_addNothingForTextModules_atTheDefaultRadius() {
        for edges: CGFloat in [12, 20] {
            let p = plan([.dawTransport, .time, .timecode], edges: edges)
            for index in p.modules.indices {
                XCTAssertEqual(insets(p, at: index, radius: 12), EdgeInsets(), "edges \(edges), module \(index)")
            }
        }
    }

    func test_largeRadius_topsUpEvenModulesWithTheirOwnInset() {
        let p = plan([.liveTranscription(LiveTranscriptionModuleModel())], edges: 0)
        let live = insets(p, at: 0, radius: 40)
        let clearance = DashboardModuleSizing.cornerClearance(radius: 40)
        XCTAssertGreaterThan(clearance, 10)
        XCTAssertEqual(live.leading, clearance - 10)
        XCTAssertEqual(live.top, clearance - 10)
        XCTAssertEqual(live.bottom, clearance - 10)
    }

    func test_middleModule_hasNoCorners_soOnlyTheSidesAreInset() {
        let p = plan([.time, .dawTransport, .timecode], edges: 0)
        let middle = insets(p, at: 1, radius: 40)
        XCTAssertEqual(middle.top, 0)
        XCTAssertEqual(middle.bottom, 0)
        XCTAssertEqual(middle.leading, DashboardModuleSizing.minimumContentInset)
        XCTAssertEqual(middle.trailing, DashboardModuleSizing.minimumContentInset)
    }

    func test_edgeToEdgeModules_areNeverInset() {
        let kinds: [DashboardModuleKind] = [
            .image(ImageModuleModel()), .webpage(WebpageModuleModel()), .button(ButtonModuleModel()),
            .separator(SeparatorModuleModel()), .spectrograph(SpectrogramModuleModel()),
        ]
        for kind in kinds {
            XCTAssertNil(DashboardModuleSizing.ownContentInset(for: kind), "\(kind)")
            let p = plan([kind], edges: 0)
            XCTAssertEqual(insets(p, at: 0, radius: 40), EdgeInsets(), "\(kind)")
        }
    }

    func test_horizontalLayout_insetsOnlyTheOuterSides() {
        let p = plan([.time, .dawTransport, .timecode], edges: 0, layout: .horizontal)
        let clearance = DashboardModuleSizing.cornerClearance(radius: 12)

        let first = insets(p, at: 0, radius: 12)
        XCTAssertEqual(first.leading, DashboardModuleSizing.minimumContentInset)
        XCTAssertEqual(first.trailing, 0)
        XCTAssertEqual(first.top, clearance)
        XCTAssertEqual(first.bottom, clearance)

        let middle = insets(p, at: 1, radius: 12)
        XCTAssertEqual(middle, EdgeInsets())

        let last = insets(p, at: 2, radius: 12)
        XCTAssertEqual(last.leading, 0)
        XCTAssertEqual(last.trailing, DashboardModuleSizing.minimumContentInset)
    }

    // MARK: Concentric module corners

    func test_moduleCornerRadius_isConcentricWithTheTile() {
        XCTAssertEqual(DashboardModuleSizing.moduleCornerRadius(tileRadius: 12, edgePadding: 0), 12)
        XCTAssertEqual(DashboardModuleSizing.moduleCornerRadius(tileRadius: 12, edgePadding: 12), 0)
        XCTAssertEqual(DashboardModuleSizing.moduleCornerRadius(tileRadius: 40, edgePadding: 20), 20)
        XCTAssertEqual(DashboardModuleSizing.moduleCornerRadius(tileRadius: 8, edgePadding: 20), 0)
        XCTAssertEqual(DashboardModuleSizing.moduleCornerRadius(tileRadius: .nan, edgePadding: 0), 0)

        let p = plan([.time], edges: 20)
        XCTAssertEqual(p.moduleCornerRadius(tileCornerRadius: 40), 20)
    }

    func test_cornerClearance() {
        XCTAssertEqual(DashboardModuleSizing.cornerClearance(radius: 0), 0)
        XCTAssertEqual(DashboardModuleSizing.cornerClearance(radius: -5), 0)
        XCTAssertEqual(DashboardModuleSizing.cornerClearance(radius: .infinity), 0)
        XCTAssertEqual(DashboardModuleSizing.cornerClearance(radius: 12), 5)
        XCTAssertEqual(DashboardModuleSizing.cornerClearance(radius: 40), 15)
    }

    // MARK: Geometry: content never under the clip, for every kind, preset and radius

    /// Every corner of the area a module's content may use, given its own inset plus the
    /// layout's extra inset, lies inside the shape the module is clipped with (the same
    /// continuous-corner shape the tile draws), and at least the minimum inset from the
    /// tile's side edges.
    func test_contentAreaIsInsideTheModuleClip_forEveryKindPresetAndRadius() {
        let kinds: [DashboardModuleKind] = [
            .dawTransport, .time, .timecode, .text(TextModuleModel(header: nil, content: AttributedString("x"))),
            .liveTranscription(LiveTranscriptionModuleModel()), .proPresenter, .resolume(ResolumeModuleModel()),
            .person(PersonTileModel(name: "A", role: "", initials: "A")), .pcoRundown, .pcoTeamAssignments,
            .rosterTeamAssignments, .rosterPicker(RosterPickerModuleModel()), .shureWireless, .shureOverview,
            .sennheiserWireless, .dbReader(DbReaderModuleModel()), .rta(RTAModuleModel()),
            .consoleMeters(ConsoleMetersModuleModel()), .klangCue(KLANGCueModuleModel()),
            .musicPlayer(MusicPlayerModuleModel()),
            .youtubeStreamMonitor(YouTubeStreamMonitorModuleModel()), .document(DocumentModuleModel()),
        ]
        let edgeValues = TileSpacingPreset.allCases.compactMap { $0.values?.edges } + [4]

        for kind in kinds {
            guard let own = DashboardModuleSizing.ownContentInset(for: kind) else {
                XCTFail("\(kind) should keep text off the edge"); continue
            }
            for layout in TileModuleLayout.allCases {
                for edges in edgeValues {
                    // The kind in each position: alone, first, middle and last.
                    let arrangements: [[DashboardModuleKind]] = [[kind], [kind, .time], [.time, kind, .time], [.time, kind]]
                    for (arrangementIndex, kinds) in arrangements.enumerated() {
                        let p = plan(kinds, edges: edges, layout: layout)
                        let index = arrangementIndex < 2 ? 0 : 1
                        let module = p.modules[index]
                        let style = DashboardTileModuleMetadata.cornerStyle(for: module, modulesSorted: p.modules, layout: layout)

                        for radius in stride(from: CGFloat(0), through: 40, by: 1) {
                            let extra = p.contentInsets(for: module, tileCornerRadius: radius)
                            let moduleRect = CGRect(x: 0, y: 0, width: 200, height: 160)
                            let clip = ModuleCorners(radius: p.moduleCornerRadius(tileCornerRadius: radius), style: style)
                                .path(in: moduleRect)
                            let content = CGRect(
                                x: own.horizontal + extra.leading,
                                y: own.vertical + extra.top,
                                width: moduleRect.width - 2 * own.horizontal - extra.leading - extra.trailing,
                                height: moduleRect.height - 2 * own.vertical - extra.top - extra.bottom
                            ).insetBy(dx: 0.5, dy: 0.5) // a point on the clip's own straight edge counts as outside
                            let label = "\(kind) \(layout) edges \(edges) arrangement \(arrangementIndex) radius \(radius)"
                            for corner in [
                                CGPoint(x: content.minX, y: content.minY), CGPoint(x: content.maxX, y: content.minY),
                                CGPoint(x: content.minX, y: content.maxY), CGPoint(x: content.maxX, y: content.maxY),
                            ] {
                                XCTAssertTrue(clip.contains(corner), "content corner \(corner) clipped: \(label)")
                            }

                            // Sides that are the tile's edge keep the minimum distance from it.
                            let touchesLeading = layout == .vertical || index == 0
                            let touchesTrailing = layout == .vertical || index == p.modules.count - 1
                            if touchesLeading {
                                XCTAssertGreaterThanOrEqual(p.contentPadding + own.horizontal + extra.leading,
                                                            DashboardModuleSizing.minimumContentInset, label)
                            }
                            if touchesTrailing {
                                XCTAssertGreaterThanOrEqual(p.contentPadding + own.horizontal + extra.trailing,
                                                            DashboardModuleSizing.minimumContentInset, label)
                            }
                        }
                    }
                }
            }
        }
    }

    /// The clearance rule against the real clip shape: a point that far in from both edges of
    /// a continuous corner is inside it.
    func test_cornerClearance_clearsTheRealContinuousCorner() {
        let rect = CGRect(x: 0, y: 0, width: 300, height: 300)
        for radius in stride(from: CGFloat(1), through: 60, by: 0.5) {
            let shape = ModuleCorners(radius: radius, style: .single).path(in: rect)
            let d = DashboardModuleSizing.cornerClearance(radius: radius)
            XCTAssertTrue(shape.contains(CGPoint(x: d, y: d)), "radius \(radius), clearance \(d)")
        }
    }
}
