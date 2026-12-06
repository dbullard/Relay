import XCTest
@testable import Relay

/// A module this build can't read used to decode as a Time module, and the next save wrote
/// the clock over it. It is now kept as `.unsupported` and saved back unchanged.
@MainActor
final class UnsupportedModulePreservationTests: XCTestCase {

    private let moduleID = "6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10"

    private func decodeModule(_ json: String) throws -> DashboardModuleModel {
        try JSONDecoder().decode(DashboardModuleModel.self, from: Data(json.utf8))
    }

    private func jsonObject(_ data: Data) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
    }

    func test_unknownKindFromNewerRelay_isKeptNotTurnedIntoAClock() throws {
        let json = """
        {"id":"\(moduleID)","order":2,"paddingTop":4,"paddingBottom":0,
         "kind":{"type":"lightingCue","lightingCue":{"universe":3,"cueList":["A","B"],"big":9007199254740993}},
         "lightingCueConfig":{"fade":1.5}}
        """
        let module = try decodeModule(json)

        guard case .unsupported(let payload) = module.kind else {
            return XCTFail("expected .unsupported, got \(module.kind)")
        }
        XCTAssertEqual(payload.typeName, "lightingCue")
        XCTAssertEqual(module.id.uuidString, moduleID)
        XCTAssertEqual(module.order, 2)
        XCTAssertEqual(module.paddingTop, 4)
        XCTAssertFalse(module.kind.isAvailableInCurrentBuild)
        XCTAssertTrue(module.kind.unavailableInCurrentBuildMessage.contains("lightingCue"))

        let saved = try JSONEncoder().encode(module)
        let original = try jsonObject(Data(json.utf8))
        XCTAssertEqual(try jsonObject(saved), original, "saving must write the module back unchanged")
        // Integers beyond Double precision survive exactly.
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("9007199254740993"))
    }

    func test_knownKindWithSettingsThatNoLongerDecode_isKept() throws {
        let json = """
        {"id":"\(moduleID)","order":0,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"webpage","webpage":{"urlString":42}}}
        """
        let module = try decodeModule(json)
        guard case .unsupported(let payload) = module.kind else {
            return XCTFail("expected .unsupported, got \(module.kind)")
        }
        XCTAssertEqual(payload.typeName, "webpage")
        XCTAssertEqual(try jsonObject(JSONEncoder().encode(module)), try jsonObject(Data(json.utf8)))
    }

    func test_brokenModuleConfig_isKeptInsteadOfDroppingTheModule() throws {
        // A module-level config that fails to decode used to drop the whole module.
        let json = """
        {"id":"\(moduleID)","order":1,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"time"},"timeConfig":{"modeRaw":7}}
        """
        let module = try decodeModule(json)
        guard case .unsupported = module.kind else {
            return XCTFail("expected .unsupported, got \(module.kind)")
        }
        XCTAssertEqual(try jsonObject(JSONEncoder().encode(module)), try jsonObject(Data(json.utf8)))
    }

    func test_layoutEditsOnAnUnsupportedModule_areSavedOverTheStoredCopy() throws {
        let json = """
        {"id":"\(moduleID)","order":0,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"lightingCue","lightingCue":{"universe":3}}}
        """
        var module = try decodeModule(json)
        module.order = 5
        module.paddingBottom = 12
        module.moduleHeightPoints = 140

        let saved = try jsonObject(JSONEncoder().encode(module))
        XCTAssertEqual(saved["order"] as? Int, 5)
        XCTAssertEqual(saved["paddingBottom"] as? Double, 12)
        XCTAssertEqual(saved["moduleHeightPoints"] as? Double, 140)
        let kind = try XCTUnwrap(saved["kind"] as? NSDictionary)
        XCTAssertEqual(kind, ["type": "lightingCue", "lightingCue": ["universe": 3]] as NSDictionary)

        let reloaded = try JSONDecoder().decode(DashboardModuleModel.self, from: JSONEncoder().encode(module))
        XCTAssertEqual(reloaded.order, 5)
        XCTAssertEqual(reloaded.paddingBottom, 12)
        XCTAssertEqual(reloaded.moduleHeightPoints, 140)
        guard case .unsupported(let payload) = reloaded.kind else { return XCTFail("expected .unsupported") }
        XCTAssertEqual(payload.typeName, "lightingCue")
    }

    func test_moduleWithNoKind_stillMeansTime() throws {
        let module = try decodeModule(#"{"id":"\#(moduleID)","order":0}"#)
        XCTAssertEqual(module.kind, .time)
    }

    func test_readableModules_areUnchanged() throws {
        let original = DashboardModuleModel(kind: .separator(SeparatorModuleModel()), order: 3, paddingTop: 2)
        let reloaded = try JSONDecoder().decode(DashboardModuleModel.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(reloaded, original)
    }

    func test_tileKeepsReadableAndUnreadableModulesTogether() throws {
        let json = """
        [{"id":"11111111-1111-1111-1111-111111111111","order":0,"paddingTop":0,"paddingBottom":0,"kind":{"type":"time"}},
         {"id":"\(moduleID)","order":1,"paddingTop":0,"paddingBottom":0,"kind":{"type":"lightingCue"}}]
        """
        let modules = try JSONDecoder().decode([DashboardModuleModel].self, from: Data(json.utf8))
        XCTAssertEqual(modules.count, 2)
        XCTAssertEqual(modules[0].kind, .time)
        guard case .unsupported = modules[1].kind else {
            return XCTFail("expected .unsupported")
        }
    }

    func test_preservedJSONValue_roundTripsEveryShape() throws {
        let json = #"{"s":"text","i":-12,"d":1.25,"t":true,"f":false,"n":null,"a":[1,"x",[2]],"o":{"k":{"deep":0}}}"#
        let value = try JSONDecoder().decode(PreservedJSONValue.self, from: Data(json.utf8))
        XCTAssertEqual(value["i"], .integer(-12))
        XCTAssertEqual(value["d"], .number(1.25))
        XCTAssertEqual(value["t"], .bool(true))
        XCTAssertEqual(value["n"], .null)
        let reencoded = try JSONEncoder().encode(value)
        XCTAssertEqual(try jsonObject(reencoded), try jsonObject(Data(json.utf8)))
    }
}
