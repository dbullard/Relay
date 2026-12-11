import XCTest
import SwiftUI
@testable import Relay

/// Renders a tile's glow on the black canvas and reads the pixels: the glow must light the
/// area just outside the tile, and leave the tile's own area untouched (so a see-through
/// tile doesn't fill with the glow's color).
@MainActor
final class TileGlowRenderTests: XCTestCase {
    private let background = Color.black

    /// Brightness (0–255) of the pixel at (x, y) in points.
    private func brightness(of view: some View, at point: CGPoint) throws -> Int {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try XCTUnwrap(renderer.cgImage)
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let index = (Int(point.y) * width + Int(point.x)) * 4
        return Int(pixels[index])
    }

    private let white = TileGlow(strength: .strong, color: CodableColor(red: 1, green: 1, blue: 1))

    private func scene(_ glow: TileGlow?) -> some View {
        ZStack {
            background
            Color.clear
                .frame(width: 100, height: 100)
                .background {
                    if let glow {
                        DashboardTileGlow(glow: glow, cornerRadius: 12)
                    }
                }
        }
        .frame(width: 200, height: 200)
    }

    func test_glow_lightsAroundTheTile() throws {
        let below = CGPoint(x: 100, y: 156)
        let plain = try brightness(of: scene(nil), at: below)
        let glowing = try brightness(of: scene(white), at: below)

        XCTAssertGreaterThan(glowing, plain + 20, "plain \(plain), glowing \(glowing)")
    }

    func test_glow_leavesTheTileItselfClear() throws {
        let inside = CGPoint(x: 100, y: 100)
        let plain = try brightness(of: scene(nil), at: inside)
        let glowing = try brightness(of: scene(white), at: inside)

        XCTAssertEqual(glowing, plain, accuracy: 3)
    }
}
