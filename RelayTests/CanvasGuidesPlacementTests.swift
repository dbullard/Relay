#if os(macOS)
import XCTest
import SwiftUI
import AppKit
import Combine
@testable import Relay

/// Draws guides and a tile inside the canvas viewport host, the way the dashboard does, and
/// reads the pixels: a guide must cross the tile it was placed on at any pan and zoom.
///
/// The guides used to be a separate layer moved by the dashboard's copy of the pan and zoom,
/// which the host updates only about 8 times a second while the canvas moves. While panning,
/// the guides trailed the tiles by up to 150 points (seen on screen on 2026-12-20) and caught
/// up when the canvas stopped. Drawn in the host's content, they share the tiles' transform.
@MainActor
final class CanvasGuidesPlacementTests: XCTestCase {
    private let viewport = CGSize(width: 800, height: 600)
    private let canvas = CGSize(width: 1920, height: 1080)
    /// A 10×10 red "tile" at canvas (100, 50); the guides run through its middle.
    private let tile = CGRect(x: 100, y: 50, width: 10, height: 10)
    private var window: NSWindow!

    override func setUp() async throws {
        _ = NSApplication.shared
    }

    override func tearDown() async throws {
        window?.orderOut(nil)
        window = nil
    }

    private func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private final class Viewport: ObservableObject {
        @Published var pan: CGSize
        @Published var zoom: CGFloat
        init(pan: CGSize, zoom: CGFloat) { self.pan = pan; self.zoom = zoom }
    }

    private struct Scene: View {
        @ObservedObject var viewport: Viewport
        let viewportSize: CGSize
        let canvas: CGSize
        let tile: CGRect

        var body: some View {
            DashboardCanvasViewportHost(
                pan: $viewport.pan,
                zoom: $viewport.zoom,
                isInteracting: .constant(false),
                contentSize: viewportSize
            ) { _ in
                ZStack(alignment: .topLeading) {
                    Color.red
                        .frame(width: tile.width, height: tile.height)
                        .offset(x: tile.minX, y: tile.minY)
                    CanvasGuidesLayer(
                        guides: .constant([
                            CanvasGuide(orientation: .vertical, position: tile.midX),
                            CanvasGuide(orientation: .horizontal, position: tile.midY),
                        ]),
                        canvasSize: canvas,
                        gridSize: 20,
                        snapToGrid: false,
                        viewportZoom: viewport.zoom,
                        viewportPan: viewport.pan
                    )
                }
            }
            .background(Color.black)
        }
    }

    private func show(_ viewport: Viewport) {
        let view = Scene(viewport: viewport, viewportSize: self.viewport, canvas: canvas, tile: tile)
            .frame(width: self.viewport.width, height: self.viewport.height)
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: self.viewport),
            styleMask: .borderless, backing: .buffered, defer: false
        )
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        wait(0.3)
    }

    private struct Snapshot {
        let rep: NSBitmapImageRep
        let scale: CGFloat

        /// Red, green and blue (0–255) at a point in window points (top-left origin).
        func rgb(_ x: CGFloat, _ y: CGFloat) -> (r: Int, g: Int, b: Int) {
            let color = rep.colorAt(x: Int(x * scale), y: Int(y * scale))!.usingColorSpace(.deviceRGB)!
            return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
        }

        func isGuide(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let c = rgb(x, y)
            return c.b > 120 && c.b - c.r > 60
        }
    }

    private func snapshot() -> Snapshot {
        let view = window.contentView!
        let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: rep)
        return Snapshot(rep: rep, scale: CGFloat(rep.pixelsWide) / viewport.width)
    }

    /// Where a canvas point lands on screen at this pan and zoom.
    private func screen(_ canvasPoint: CGPoint, _ viewport: Viewport) -> CGPoint {
        CGPoint(x: viewport.pan.width + canvasPoint.x * viewport.zoom,
                y: viewport.pan.height + canvasPoint.y * viewport.zoom)
    }

    /// Asserts the tile is where the canvas transform puts it, and each guide crosses it.
    private func assertGuidesCrossTheTile(_ viewport: Viewport, file: StaticString = #filePath, line: UInt = #line) {
        let shot = snapshot()
        let center = screen(CGPoint(x: tile.midX, y: tile.midY), viewport)
        let corner = screen(CGPoint(x: tile.minX + 1, y: tile.minY + 1), viewport)

        let red = shot.rgb(corner.x, corner.y)
        XCTAssertTrue(red.r > 200 && red.r - red.g > 100, "the tile is at \(corner): \(red)", file: file, line: line)

        // The dashed lines leave gaps, so look along a stretch of each line, clear of the tile.
        let verticalHits = stride(from: center.y + 40, to: center.y + 120, by: 1)
            .filter { y in (-1...1).contains { dx in shot.isGuide(center.x + CGFloat(dx), y) } }.count
        let horizontalHits = stride(from: center.x + 40, to: center.x + 120, by: 1)
            .filter { x in (-1...1).contains { dy in shot.isGuide(x, center.y + CGFloat(dy)) } }.count
        XCTAssertGreaterThan(verticalHits, 20, "the vertical guide runs through x = \(center.x)", file: file, line: line)
        XCTAssertGreaterThan(horizontalHits, 20, "the horizontal guide runs through y = \(center.y)", file: file, line: line)
    }

    func testGuidesCrossTheirTileWhenPannedAndZoomed() {
        let viewport = Viewport(pan: CGSize(width: 150, height: 80), zoom: 2)
        show(viewport)
        assertGuidesCrossTheTile(viewport)
    }

    func testGuidesStayOnTheirTileWhenTheViewChanges() {
        let viewport = Viewport(pan: .zero, zoom: 1)
        show(viewport)
        assertGuidesCrossTheTile(viewport)

        // What Zoom In, Fit to Window or leaving Live Mode do: set a new pan and zoom.
        viewport.zoom = 1.5
        viewport.pan = CGSize(width: -60, height: 120)
        wait(0.3)
        assertGuidesCrossTheTile(viewport)
    }
}
#endif
