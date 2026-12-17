import AppKit
import SwiftUI
import XCTest
@testable import Relay

@MainActor
final class TileFoldViewTests: XCTestCase {
    private let size = CGSize(width: 260, height: 200)

    private final class Probe {
        var appeared = 0
        var disappeared = 0
        var sizes: [CGSize] = []
    }

    private struct ProbeView: View {
        let probe: Probe
        var body: some View {
            Color.clear
                .onAppear { probe.appeared += 1 }
                .onDisappear { probe.disappeared += 1 }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { probe.sizes.append($0) }
        }
    }

    private func tile(_ collapse: TileCollapse?) -> DashboardTileModel {
        var tile = DashboardTileModel(name: "Stream", kind: .empty, offset: .zero, size: size)
        tile.collapse = collapse
        return tile
    }

    private func shell(_ tile: DashboardTileModel, isFolded: Bool, probe: Probe = Probe()) -> some View {
        DashboardTileShell(
            tile: tile,
            titleText: "Stream",
            size: size,
            cornerRadius: 12,
            activeSnapEdges: [],
            isLiveMode: true,
            isFolded: isFolded,
            onToggleFold: {}
        ) { ProbeView(probe: probe) }
    }

    private func settle(_ view: NSView) {
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    // MARK: Stacking

    func test_stacking_inLiveMode() {
        func z(selected: Bool = false, open: Int? = nil) -> Double {
            DashboardTileCanvas.hostZIndex(isLiveMode: true, isEditing: false, isSelected: selected, openIndex: open, openCount: 2)
        }
        XCTAssertEqual(z(), 1)
        XCTAssertEqual(z(selected: true), 1, "a tile still selected from Edit mode must not cover an open one")
        XCTAssertGreaterThan(z(open: 0), 1)
        XCTAssertGreaterThan(z(open: 1), z(open: 0))
        XCTAssertLessThan(z(open: 1), 2)
    }

    func test_stacking_inEditMode() {
        func z(editing: Bool = false, selected: Bool = false, open: Int? = nil) -> Double {
            DashboardTileCanvas.hostZIndex(isLiveMode: false, isEditing: editing, isSelected: selected, openIndex: open, openCount: 1)
        }
        XCTAssertEqual(z(editing: true, selected: true, open: 0), 3)
        XCTAssertEqual(z(selected: true, open: 0), 2)
        XCTAssertGreaterThan(z(open: 0), 1)
        XCTAssertLessThan(z(open: 0), 2)
        XCTAssertEqual(z(), 1)
    }

    // MARK: Folding

    func test_folding_keepsTheModuleMountedAndTheSameSize() {
        for collapse in TileCollapse.allCases {
            let probe = Probe()
            let host = NSHostingView(rootView: shell(tile(collapse), isFolded: true, probe: probe))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            settle(host)
            for folded in [false, true, false, true] {
                host.rootView = shell(tile(collapse), isFolded: folded, probe: probe)
                settle(host)
            }
            XCTAssertEqual(probe.appeared, 1, "\(collapse)")
            XCTAssertEqual(probe.disappeared, 0, "\(collapse)")
            XCTAssertEqual(probe.sizes, [CGSize(width: 260, height: 156)], "\(collapse)")
            window.close()
        }
    }

    func test_shellSize() {
        func height(_ collapse: TileCollapse?, folded: Bool) -> CGFloat {
            NSHostingView(rootView: shell(tile(collapse), isFolded: folded)).fittingSize.height
        }
        XCTAssertEqual(height(.down, folded: true), 44)
        XCTAssertEqual(height(.up, folded: true), 44)
        XCTAssertEqual(height(.down, folded: false), 200)
        XCTAssertEqual(height(nil, folded: false), 200)
    }

    // MARK: Renaming

    /// The rename field is partly see-through, so a name under it would show behind the typing.
    func test_renaming_hidesTheNameUnderTheField() throws {
        func picture(_ tile: DashboardTileModel, name: String, folded: Bool, renaming: Bool) throws -> Data {
            let view = DashboardTileShell(
                tile: tile, titleText: name, size: size, cornerRadius: 12, activeSnapEdges: [],
                isLiveMode: false, isFolded: folded, isRenaming: renaming, onToggleFold: {}
            ) { Color.clear }
            let image = try XCTUnwrap(ImageRenderer(content: view).cgImage)
            return try XCTUnwrap(image.dataProvider?.data) as Data
        }
        var named = tile(nil)
        named.showsTitle = true
        for (tile, folded) in [(named, false), (tile(.down), true), (tile(.up), false)] {
            XCTAssertNotEqual(
                try picture(tile, name: "Lights", folded: folded, renaming: false),
                try picture(tile, name: "Stream", folded: folded, renaming: false)
            )
            XCTAssertEqual(
                try picture(tile, name: "Lights", folded: folded, renaming: true),
                try picture(tile, name: "Stream", folded: folded, renaming: true)
            )
        }
    }

    // MARK: Bar

    /// The message shrinks a little before it's cut, and the long name gives way first.
    func test_narrowBar_keepsTheFailureReadable() {
        let font = NSFont.systemFont(ofSize: TileFoldBarFace.messageSize, weight: .bold)
        let message = NSAttributedString(string: "Stream Slate didn't run", attributes: [.font: font]).size().width
        let room = 200 - TileFoldBarFace.chromeWidth
        XCTAssertLessThanOrEqual(message * TileFoldBarFace.messageMinimumScale, room)

        let face = TileFoldBarFace(
            name: "Sunday Morning Quick Commands", style: .standard,
            status: .failure("Stream Slate didn't run"), isPlaying: false
        )
        let host = NSHostingView(rootView: face.frame(width: 200 - TileFoldBarFace.chromeWidth))
        XCTAssertLessThanOrEqual(host.fittingSize.height, 44, "two lines still fit the bar")
    }

    func test_chevron_pointsTheWayTheTileWillMove() {
        XCTAssertFalse(TileFoldBar.chevronPointsUp(collapse: .down, isFolded: true))
        XCTAssertTrue(TileFoldBar.chevronPointsUp(collapse: .down, isFolded: false))
        XCTAssertTrue(TileFoldBar.chevronPointsUp(collapse: .up, isFolded: true))
        XCTAssertFalse(TileFoldBar.chevronPointsUp(collapse: .up, isFolded: false))
    }

    // MARK: Escape

    func test_escape_goesOnWhenNothingIsOpen() {
        XCTAssertTrue(DeleteKeyCatcher.handlesEscape(keyCode: 53, onEscape: { true }))
        XCTAssertFalse(DeleteKeyCatcher.handlesEscape(keyCode: 53, onEscape: { false }))
        var called = false
        XCTAssertFalse(DeleteKeyCatcher.handlesEscape(keyCode: 51, onEscape: { called = true; return true }))
        XCTAssertFalse(called)
    }

    /// With nothing open, AppKit turns Escape into `cancelOperation` on the canvas. NSView has
    /// no such method of its own, so passing it to `super` raised an exception.
    func test_escapeWithNothingOpen_raisesNothing() throws {
        let window = canvasWindow()
        DeleteKeyCatcher.takeKeyboard(in: [window])
        let canvas = try XCTUnwrap(window.firstResponder as? NSView)
        XCTAssertTrue(canvas.responds(to: #selector(NSResponder.cancelOperation(_:))), "the canvas has the keyboard")
        _ = canvas.perform(#selector(NSResponder.cancelOperation(_:)), with: nil)
    }

    private func canvasWindow() -> NSWindow {
        let catcher = DeleteKeyCatcher(
            isTutorialPresented: false, onTutorialArrow: { _ in }, onTutorialEscape: {},
            onEscape: { false }, onDelete: {}, onSelectAll: {}, onArrowKey: { _, _ in },
            isTextInputActive: true
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.contentView = NSHostingView(rootView: catcher)
        window.contentView?.layoutSubtreeIfNeeded()
        return window
    }

    /// A tile can fold while Settings is in front, or Relay isn't. The dashboard must still
    /// take the keyboard from the hidden page, and a box being typed in elsewhere keeps it.
    func test_folding_takesTheKeyboardOnTheDashboardEvenBehindAnotherWindow() {
        let dashboard = canvasWindow()
        let page = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        dashboard.contentView?.addSubview(page)
        XCTAssertTrue(dashboard.makeFirstResponder(page))
        let settings = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let field = NSTextView(frame: NSRect(x: 0, y: 0, width: 50, height: 50))
        settings.contentView?.addSubview(field)
        XCTAssertTrue(settings.makeFirstResponder(field))

        DeleteKeyCatcher.takeKeyboard(in: [settings, dashboard])

        XCTAssertFalse(dashboard.firstResponder === page)
        XCTAssertFalse(dashboard.firstResponder === dashboard, "the canvas has the keyboard, so Escape works")
        XCTAssertTrue(settings.firstResponder === field)
    }
}
