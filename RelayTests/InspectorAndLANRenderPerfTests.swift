import XCTest
import CoreGraphics
import ImageIO
@testable import Relay

@MainActor
final class InspectorAndLANRenderPerfTests: XCTestCase {

    private func person(_ name: String) -> PersonTileModel {
        PersonTileModel(name: name, role: "", initials: "")
    }

    // MARK: Person names (Shure Overview settings)

    func testPersonNamesComeFromPersonTilesAndModulesInEveryTab() {
        var personTile = DashboardTileModel(id: UUID(), kind: .person(person("Jane Doe")), offset: .zero, size: nil)
        personTile.modules = nil
        var moduleTile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero, size: nil)
        moduleTile.modules = [DashboardModuleModel(kind: .person(person("Sam Lee")), order: 0)]
        var otherTabTile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero, size: nil)
        otherTabTile.modules = [DashboardModuleModel(kind: .person(person("Alex Kim")), order: 0)]

        let tabs = [
            DashboardTab(name: "One", tiles: [personTile, moduleTile]),
            DashboardTab(name: "Two", tiles: [otherTabTile]),
        ]
        XCTAssertEqual(DashboardInspectorPanelView.personNames(in: tabs), ["Jane Doe", "Sam Lee", "Alex Kim"])
    }

    func testPersonNamesAreTrimmedWithoutBlanksOrRepeats() {
        var tile = DashboardTileModel(id: UUID(), kind: .person(person("  Jane Doe ")), offset: .zero, size: nil)
        tile.modules = [
            DashboardModuleModel(kind: .person(person("Jane Doe")), order: 0),
            DashboardModuleModel(kind: .person(person("   ")), order: 1),
            DashboardModuleModel(kind: .person(person("Sam Lee")), order: 2),
        ]
        let tabs = [DashboardTab(name: "One", tiles: [tile])]
        XCTAssertEqual(DashboardInspectorPanelView.personNames(in: tabs), ["Jane Doe", "Sam Lee"])
    }

    // MARK: Browser-view render encode

    func testLANRenderEncodeProducesAJPEGOffTheMainThread() async throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 20))
        let image = try XCTUnwrap(context.makeImage())

        let encoded = await DashboardRootView.encodeLANRender(image)
        let data = try XCTUnwrap(encoded)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG start-of-image marker")
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 32)
    }

    func testLANRenderEncodeOfAFailedRenderIsNil() async {
        let data = await DashboardRootView.encodeLANRender(nil)
        XCTAssertNil(data)
    }
}
