import XCTest
@testable import Relay

@MainActor
final class CompanionButtonTests: XCTestCase {
    private func json(_ value: some Encodable) throws -> NSDictionary {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? NSDictionary)
    }

    func testCompanionCommandRoundTrips() throws {
        let action = ButtonModuleAction.companion(CompanionActionConfig(kind: .holdDown, button: "1/0/3"))
        XCTAssertEqual(try json(action)["type"] as? String, "companion")
        let decoded = try JSONDecoder().decode(ButtonModuleAction.self, from: JSONEncoder().encode(action))
        XCTAssertEqual(decoded, action)
        XCTAssertEqual(decoded.kind, .companion)
    }

    func testExistingCommandsStillLoad() throws {
        let saved = #"{"type":"internalCommand","internalCommand":"selectNextTab"}"#
        XCTAssertEqual(try JSONDecoder().decode(ButtonModuleAction.self, from: Data(saved.utf8)), .internalCommand(.selectNextTab))
        for action in [ButtonModuleAction.osc(OSCButtonAction()), .midi(MIDIButtonAction()), .klang(KLANGActionConfig()), .music(MusicActionConfig())] {
            XCTAssertEqual(try JSONDecoder().decode(ButtonModuleAction.self, from: JSONEncoder().encode(action)), action)
        }
    }

    /// What an older Relay does with a Companion button: keeps the tile and saves it unchanged.
    func testATileWithAnUnknownCommandIsKept() throws {
        let button = ButtonConfig(actions: [ButtonActionEntry(action: .companion(CompanionActionConfig(button: "1/0/3")))])
        let module = DashboardModuleModel(kind: .button(ButtonModuleModel(buttons: [button])), order: 0)
        let text = try XCTUnwrap(String(data: JSONEncoder().encode(module), encoding: .utf8))
        let future = text.replacingOccurrences(of: #""type":"companion""#, with: #""type":"future""#)
        XCTAssertNotEqual(future, text)
        let decoded = try JSONDecoder().decode(DashboardModuleModel.self, from: Data(future.utf8))
        guard case .unsupported = decoded.kind else { return XCTFail("The tile should be kept as it is, not changed") }
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(future.utf8)) as? NSDictionary)
        XCTAssertEqual(try json(decoded)["kind"] as? NSDictionary, original["kind"] as? NSDictionary)
    }

    func testFailuresAreCollectedInOrder() async {
        let slow = Task<String?, Never> {
            try? await Task.sleep(for: .milliseconds(20))
            return "b"
        }
        let failures = await ButtonActionOutcome.failures(in: [
            .finished(failure: "a"), .waiting(slow), .finished(failure: nil), .waiting(Task { nil }), .finished(failure: "c"),
        ])
        XCTAssertEqual(failures, ["a", "b", "c"])
    }
}
