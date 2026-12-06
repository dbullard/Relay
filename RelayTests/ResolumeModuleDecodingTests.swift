import XCTest
@testable import Relay

/// The Resolume tile's saved settings: the new layer choice, and older saved tiles still loading.
@MainActor
final class ResolumeModuleDecodingTests: XCTestCase {

    private func config(_ json: String) throws -> ResolumeModuleConfig {
        try JSONDecoder().decode(ResolumeModuleConfig.self, from: Data(json.utf8))
    }

    func test_oldConfigWithDisplayMode_loadsAsAllLayers() throws {
        let cfg = try config(#"{"displayMode":"clipList","pollIntervalSeconds":0.5,"endpoint":{"host":"10.0.0.9","port":8080}}"#)
        XCTAssertEqual(cfg.layerSelection, .all)
        XCTAssertEqual(cfg.clampedPollIntervalSeconds, 1)
        XCTAssertEqual(cfg.endpoint.host, "10.0.0.9")
        XCTAssertEqual(cfg.displayMode, .clipList)
    }

    func test_emptyConfigUsesDefaults() throws {
        let cfg = try config("{}")
        XCTAssertEqual(cfg.pollIntervalSeconds, 1.5)
        XCTAssertEqual(cfg.clampedPollIntervalSeconds, 1.5)
        XCTAssertTrue(cfg.showThumbnails)
        XCTAssertTrue(cfg.showTitle)
        XCTAssertEqual(cfg.layerSelection, .all)
    }

    func test_pollIntervalClamp() {
        var cfg = ResolumeModuleConfig()
        cfg.pollIntervalSeconds = 60
        XCTAssertEqual(cfg.clampedPollIntervalSeconds, 10)
        cfg.pollIntervalSeconds = .nan
        XCTAssertEqual(cfg.clampedPollIntervalSeconds, 1.5)
    }

    func test_layerSelectionRoundTrips() throws {
        var cfg = ResolumeModuleConfig()
        cfg.layerSelection = .layer(index: 3, name: "Countdown")
        let reloaded = try JSONDecoder().decode(ResolumeModuleConfig.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(reloaded.layerSelection, .layer(index: 3, name: "Countdown"))
        XCTAssertEqual(reloaded.resolvedLayerSelection(legacyLayerID: 2), .layer(index: 3, name: "Countdown"))
    }

    func test_legacyLayerIDBecomesSelection() throws {
        XCTAssertEqual(try config("{}").resolvedLayerSelection(legacyLayerID: 2), .layer(index: 2, name: nil))
        XCTAssertEqual(try config("{}").resolvedLayerSelection(legacyLayerID: nil), .all)
        let storedAll = try config(#"{"layerSelection":{"all":{}}}"#)
        XCTAssertEqual(storedAll.resolvedLayerSelection(legacyLayerID: 2), .all, "a stored choice wins over the old field")
    }

    func test_oldModelDecodes() throws {
        let model = try JSONDecoder().decode(ResolumeModuleModel.self, from: Data(#"{"displayMode":"timecode","layerID":2}"#.utf8))
        XCTAssertEqual(model.layerID, 2)
        XCTAssertEqual(model.displayMode, .timecode)
        XCTAssertNoThrow(try JSONDecoder().decode(ResolumeModuleModel.self, from: Data("{}".utf8)))
    }

    func test_wholeModuleStillDecodesAsResolume() throws {
        let json = """
        {"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","order":0,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"resolume","resolume":{}},"resolumeConfig":{}}
        """
        let module = try JSONDecoder().decode(DashboardModuleModel.self, from: Data(json.utf8))
        guard case .resolume = module.kind else {
            return XCTFail("expected .resolume, got \(module.kind)")
        }
        XCTAssertNotNil(module.resolumeConfig)
    }
}
