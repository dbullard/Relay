#if os(macOS)
import XCTest
import SwiftUI
import AppKit
@testable import Relay

/// A module's view gets the width of its column and is clipped to it. A view whose
/// narrowest layout is wider than that is laid out wider and cut off at the column's edge
/// ("DAW Tra", "Transport: HU"), so each module has to fit whatever width it's given.
@MainActor
final class NarrowModuleLayoutTests: XCTestCase {

    /// The width the view takes when offered `width` (more than `width` means it overflows).
    private func widthTaken<V: View>(_ view: V, offered width: CGFloat) -> CGFloat {
        NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: width, height: 4000))
            .width
    }

    private func dawTransport(_ configure: (inout DAWTransportModuleConfiguration) -> Void = { _ in }) -> some View {
        var config = DAWTransportModuleConfiguration.default()
        configure(&config)
        return DAWTransportTileView(moduleId: UUID(), config: .constant(config), isLiveMode: false)
            .environment(\.colorScheme, .dark)
    }

    /// Everything shown (header, status, timer, buttons, the Live Mode note and the debug
    /// lines): the view fits every column width from 60 pt up.
    func test_dawTransport_fitsNarrowColumns() {
        let view = dawTransport { $0.showDebugUI = true }
        for width: CGFloat in [60, 75, 90, 110, 130, 150, 180, 220, 300] {
            XCTAssertLessThanOrEqual(widthTaken(view, offered: width), width + 0.5, "offered \(width)")
        }
    }

    func test_dawTransport_fitsNarrowColumns_withoutTheExtras() {
        let view = dawTransport { $0.showDebugUI = false; $0.showHeader = false }
        for width: CGFloat in [60, 90, 120] {
            XCTAssertLessThanOrEqual(widthTaken(view, offered: width), width + 0.5, "offered \(width)")
        }
    }

    /// The side-by-side minimum is where the module still looks as designed: the labelled
    /// transport buttons need to fit inside it, less the content inset on each side.
    func test_dawTransportMinimumWidth_leavesRoomForTheLabelledButtons() {
        let labelledRow = HStack(spacing: 8) {
            ForEach(DAWTransportCommand.allCases) { command in
                Button {} label: {
                    VStack(spacing: 4) {
                        Image(systemName: command.systemImage).font(.system(size: 17, weight: .semibold))
                        Text(command.title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(.bordered)
            }
        }
        let needed = widthTaken(labelledRow, offered: 1)
        let minimum = DashboardModuleSizing.minimumWidth(for: .dawTransport)
        XCTAssertLessThanOrEqual(needed + 2 * DashboardModuleSizing.minimumContentInset, minimum, "labelled row needs \(needed)")
    }

    /// Modules left out of the sweep: hosting them would open an audio input, the
    /// microphone, NDI or a web view inside the test run.
    private static let unmeasured: Set<String> = ["transcription", "dbReader", "rta", "spectrograph", "webpage", "ndi"]

    /// The narrowest each module's view can lay out at, offered almost no width.
    private func narrowestWidths() -> [(item: DashboardModuleCatalogItem, width: CGFloat)] {
        let tileID = UUID()
        return DashboardModuleCatalog.all(initialPerson: nil, tileID: tileID)
            .filter { !Self.unmeasured.contains($0.id) }
            .compactMap { item -> (item: DashboardModuleCatalogItem, width: CGFloat)? in
                guard let plugin = DashboardModuleRegistry.plugin(for: item.kind) else { return nil }
                let module = DashboardModuleModel.newModule(kind: item.kind, order: 0)
                var tile = DashboardTileModel(id: tileID, kind: .empty, offset: .zero, size: CGSize(width: 260, height: 400))
                tile.modules = [module]
                let tab = DashboardTab(name: "T", tiles: [tile])
                let view = plugin.tileView(
                    tab: .constant(tab), tile: .constant(tile), module: .constant(module), isLiveMode: false
                )
                .environment(\.colorScheme, .dark)
                return (item, widthTaken(view, offered: 1))
            }
    }

    /// Each module's side-by-side minimum leaves room for its narrowest layout plus the
    /// content inset on both sides, so a module at its minimum is never cut off. Measured
    /// as a new module shows before it's set up. (A separator has no content to inset.)
    func test_minimumWidths_coverEachModulesNarrowestLayout() {
        let measured = narrowestWidths()
        XCTAssertGreaterThan(measured.count, 15)
        var report: [String] = []
        for (item, narrowest) in measured where item.id != "separator" {
            let minimum = DashboardModuleSizing.minimumWidth(for: item.kind)
            report.append("\(item.id): narrowest \(narrowest), minimum \(minimum)")
            XCTAssertLessThanOrEqual(
                narrowest + 2 * DashboardModuleSizing.minimumContentInset, minimum,
                "\(item.id) can't lay out narrower than \(narrowest) pt"
            )
        }
        XCTContext.runActivity(named: "Narrowest widths") { activity in
            activity.add(XCTAttachment(string: report.joined(separator: "\n")))
        }
    }

    // MARK: - Overflow keeps the top

    private func height<V: View>(_ view: V, offeredHeight: CGFloat) -> CGFloat {
        NSHostingController(rootView: view)
            .sizeThatFits(in: CGSize(width: 120, height: offeredHeight))
            .height
    }

    /// A module taller than its space is capped at that space (and clipped from the bottom).
    func test_topAnchoredOverflow_capsATallModule() {
        let tall = Color.red.frame(height: 300).modifier(TopAnchoredOverflow(maxHeight: 100))
        XCTAssertEqual(height(tall, offeredHeight: 400), 100, accuracy: 0.5)
    }

    /// A module that fits keeps its own height rather than filling the space, so the tile's
    /// vertical alignment still decides where it sits.
    func test_topAnchoredOverflow_leavesAShortModuleItsOwnHeight() {
        let short = Color.red.frame(height: 40).modifier(TopAnchoredOverflow(maxHeight: 100))
        XCTAssertEqual(height(short, offeredHeight: 400), 40, accuracy: 0.5)
        let unbounded = Color.red.frame(height: 40).modifier(TopAnchoredOverflow(maxHeight: nil))
        XCTAssertEqual(height(unbounded, offeredHeight: 400), 40, accuracy: 0.5)
    }

    /// Text that shrinks to fit is still offered the capped height, so it shrinks as before.
    func test_topAnchoredOverflow_letsTextShrinkToTheCap() {
        let text = Text("12:34:56:78")
            .font(.system(size: 200))
            .lineLimit(1)
            .minimumScaleFactor(0.1)
            .modifier(TopAnchoredOverflow(maxHeight: 60))
        XCTAssertLessThanOrEqual(height(text, offeredHeight: 400), 60.5)
    }

    /// DAW Transport offered less height than it needs keeps its full height (so nothing is
    /// squeezed above its top), and the tile's cap then clips it from the bottom.
    func test_dawTransport_keepsItsFullHeight_whenShort() {
        let view = dawTransport { $0.showDebugUI = true }
        let natural = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 110, height: 4000)).height
        let short = NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: 110, height: 200)).height
        XCTAssertEqual(short, natural, accuracy: 0.5)
        let capped = NSHostingController(rootView: view.modifier(TopAnchoredOverflow(maxHeight: 200)))
            .sizeThatFits(in: CGSize(width: 110, height: 4000)).height
        XCTAssertEqual(capped, 200, accuracy: 0.5)
    }
}
#endif
