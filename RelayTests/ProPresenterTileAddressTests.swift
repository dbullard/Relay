import XCTest
@testable import Relay

/// The tile's "Show IP and Port" option and its address line.
final class ProPresenterTileAddressTests: XCTestCase {
    func testNewTilesHideTheAddress() {
        XCTAssertFalse(ProPresenterModuleConfig().showHostAndPort)
    }

    func testSavedTilesWithoutTheKeyDecodeWithTheAddressHidden() throws {
        // A tile saved before this option existed: no showHostAndPort key.
        let json = #"{"id":"11111111-2222-3333-4444-555555555555","dataMode":"slideCurrentNext","showPresentationName":true}"#
        let config = try JSONDecoder().decode(ProPresenterModuleConfig.self, from: Data(json.utf8))
        XCTAssertFalse(config.showHostAndPort)
        XCTAssertEqual(config.dataMode, .slideCurrentNext)
        XCTAssertTrue(config.showPresentationName)
    }

    func testOptionRoundTrips() throws {
        var config = ProPresenterModuleConfig()
        config.showHostAndPort = true
        let data = try JSONEncoder().encode(config)
        let decoded = try JSONDecoder().decode(ProPresenterModuleConfig.self, from: data)
        XCTAssertTrue(decoded.showHostAndPort)
        XCTAssertEqual(decoded, config)
    }

    func testAddressText() {
        XCTAssertEqual(ProPresenterModuleConfig.addressText(host: "192.0.2.10", port: 1025), "192.0.2.10:1025")
        XCTAssertEqual(ProPresenterModuleConfig.addressText(host: "  pp-main.local ", port: 50001), "pp-main.local:50001")
        XCTAssertEqual(ProPresenterModuleConfig.addressText(host: "http://192.0.2.10:1025/", port: 1025), "192.0.2.10:1025")
        XCTAssertEqual(ProPresenterModuleConfig.addressText(host: "192.0.2.10:4031", port: 1025), "192.0.2.10:4031")
        XCTAssertEqual(ProPresenterModuleConfig.addressText(host: "fe80::1", port: 1025), "[fe80::1]:1025")
        XCTAssertNil(ProPresenterModuleConfig.addressText(host: "   ", port: 1025))
    }
}
