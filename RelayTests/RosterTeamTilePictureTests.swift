#if os(macOS)
import XCTest
import SwiftUI
@testable import Relay

/// Other computers see a picture of a shared tab. The picture-taker draws scrolling lists
/// empty, so a team tile showed its title and no people (found on two computers, 2026-12-21).
@MainActor
final class RosterTeamTilePictureTests: XCTestCase {
    private func teamTile() -> some View {
        let name = DashboardRosterColumn(title: "Name")
        let position = DashboardRosterColumn(title: "Position")
        let people = ["Ann Example", "Bob Example", "Cleo Example"].map { person in
            DashboardRosterRow(values: [name.id.uuidString: person, position.id.uuidString: "Vocals"])
        }
        let roster = DashboardRoster(name: "Band", kind: .people, columns: [name, position], rows: people)
        var config = RosterTeamAssignmentsConfig()
        config.selectedRosterID = roster.id

        return RosterTeamAssignmentsModuleView(
            config: .constant(config),
            tab: DashboardTab(name: "Show me", tiles: []),
            sharedRosters: [roster]
        )
        .frame(width: 260, height: 220)
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .environment(\.dashboardIsLANSnapshotRendering, true)
    }

    /// Pixels bright enough to be text.
    private func brightPixels(in view: some View) throws -> Int {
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
        return stride(from: 0, to: pixels.count, by: 4).filter { pixels[$0] > 160 }.count
    }

    func testThePictureOfATeamTileShowsItsPeople() throws {
        XCTAssertGreaterThan(try brightPixels(in: teamTile()), 200)
    }
}
#endif
