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

    /// The red value of every pixel, 0 to 255.
    private func redValues(in view: some View) throws -> [UInt8] {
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
        return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
    }

    func testThePictureOfATeamTileShowsItsPeople() throws {
        // Bright enough to be text.
        XCTAssertGreaterThan(try redValues(in: teamTile()).filter { $0 > 160 }.count, 200)
    }

    /// The picture-taker draws a material light grey, so the name cards came out light on a
    /// dark dashboard (found on two computers, 2026-12-21).
    func testThePictureOfATeamTileKeepsItsCardsDark() throws {
        let values = try redValues(in: teamTile())
        let light = values.filter { $0 > 100 }.count
        let card = values.filter { (20...100).contains($0) }.count
        XCTAssertLessThan(Double(light) / Double(values.count), 0.15, "Only the text is light")
        XCTAssertGreaterThan(Double(card) / Double(values.count), 0.3, "The cards still show on the tile")
    }

    /// Planning Center team tiles use the same background for their cards and position chips.
    func testTheCardBackgroundInAPictureFollowsTheAppearance() throws {
        func middle(_ scheme: ColorScheme) throws -> UInt8 {
            let values = try redValues(in: Color.clear
                .frame(width: 20, height: 20)
                .teamCardMaterial()
                .background(scheme == .dark ? Color.black : Color.white)
                .environment(\.colorScheme, scheme)
                .environment(\.dashboardIsLANSnapshotRendering, true))
            return values[values.count / 2 + 10]
        }
        XCTAssertLessThan(try middle(.dark), 80)
        XCTAssertGreaterThan(try middle(.light), 200)
    }

    /// On a black tile with the host in Light, the cards came out much lighter than on the host
    /// and the white position labels vanished (found with two copies, 2026-12-23). The host
    /// draws a card at about 132 and a position chip on top of it at about 194.
    func testTheLightCardBackgroundInAPictureMatchesTheHostOnABlackTile() throws {
        func middle(_ view: some View) throws -> UInt8 {
            let values = try redValues(in: view
                .background(Color.black)
                .environment(\.colorScheme, .light)
                .environment(\.dashboardIsLANSnapshotRendering, true))
            return values[values.count / 2 + 10]
        }
        let card = Color.clear.frame(width: 20, height: 20).teamCardMaterial()
        XCTAssertEqual(Double(try middle(card)), 132, accuracy: 12)
        XCTAssertEqual(Double(try middle(card.teamCardMaterial())), 194, accuracy: 12)
    }
}
#endif
