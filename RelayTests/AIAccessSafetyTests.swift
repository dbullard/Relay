import XCTest
@testable import Relay

/// What keeps AI Access read-only and private. If one of these fails, fix the code and not the test.
@MainActor
final class AIAccessSafetyTests: XCTestCase {
    private typealias F = AIFactsFixture

    func testTheToolListIsExactlyTheseTen() {
        XCTAssertEqual(AIToolCatalog.tools.map(\.name), [
            "relay_status", "list_tabs", "get_tab", "list_automations", "get_automation", "find_problems",
            "list_devices", "search_variables", "explain_trigger", "get_history"
        ])
    }

    func testNoToolNameSuggestsControl() {
        for tool in AIToolCatalog.tools {
            for word in ["set", "fire", "press", "run", "send", "mute", "recall", "start", "stop", "delete", "edit"] {
                XCTAssertFalse(tool.name.contains(word), "\(tool.name) contains \(word)")
            }
        }
    }

    func testEveryToolSaysWhatItTakes() throws {
        for tool in AIToolCatalog.tools {
            let schema = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(tool.inputSchemaJSON.utf8)) as? [String: Any])
            XCTAssertEqual(schema["type"] as? String, "object")
            XCTAssertEqual(Set((schema["properties"] as? [String: Any] ?? [:]).keys), Set(tool.inputs.map(\.name)))
            XCTAssertEqual(schema["additionalProperties"] as? Bool, false)
        }
    }

    func testAIFilesNeverTouchControlOrSecrets() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let banned = [
            "GraphActionExecutor", "handleTriggerFired", "executeGraphFlow", "TriggerNodeNotifications", "prodlinkGraphSendAllToConsoles",
            "relayLiveModeDidChange", "setLiveMode", "ShureWirelessService.shared", "setManualValue", "NWConnection", "NWListener", "URLSession",
            "Keychain", "PairingSecretStore", "TokenStore", "KeychainStore", "lan_pairing_code", "proPresenterPassword", "consoleTLSPassword",
            "JSONEncoder().encode(tab"
        ]
        var read = 0
        for folder in ["Dashboard/AIAccess", "RelayMCPShared", "RelayMCPHelper"] {
            let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            for case let file as URL in files ?? .init() where file.pathExtension == "swift" {
                let source = try String(contentsOf: file, encoding: .utf8)
                read += 1
                for word in banned { XCTAssertFalse(source.contains(word), "\(file.lastPathComponent) uses \(word)") }
            }
        }
        XCTAssertGreaterThan(read, 6, "the files moved, so this checked nothing")
    }

    func testTheLiveSourceReadsTheOpenDashboardAndStartsNothing() {
        let open = SharedValueSourceCoordinator.shared
        open.updateTabs(F.tabs(), disconnectedGroupIDs: [])
        open.updateUniversalGraph(F.graph())
        defer {
            open.updateTabs([], disconnectedGroupIDs: [])
            open.updateUniversalGraph(nil)
        }

        let facts = LiveAIFactsSource().facts(policy: AIAccessPolicy(), parts: Set(AIFactsPart.allCases))

        XCTAssertEqual(facts.tabs.map(\.name), ["Wireless", "Lobby"])
        XCTAssertTrue(facts.nodes.contains { $0.id == F.battery && $0.isTrigger })
        XCTAssertNotNil(facts.app.dashboardID)
        XCTAssertNil(ShureWirelessService.existing(for: F.shure))
    }

    private func replies(_ policy: AIAccessPolicy) -> [String: String] {
        let facts = F.facts(policy), now = Date(), run = UUID()
        let history: [AutomationHistoryRecord] = [
            .init(at: now.addingTimeInterval(-600), kind: .fired, nodeID: F.battery, runID: run),
            .init(at: now.addingTimeInterval(-599), kind: .action, nodeID: F.http, runID: run, outcome: .failed, detail: "Timed out")
        ]
        let questions: [(String, String)] = [
            ("relay_status", "{}"), ("list_tabs", "{}"), ("get_tab", #"{"tab_id":"\#(facts.tabs[0].id)"}"#), ("list_automations", "{}"),
            ("find_problems", "{}"), ("list_devices", "{}"), ("search_variables", #"{"query":"_"}"#), ("get_history", "{}"),
            ("explain_trigger", #"{"id":"\#(F.battery)"}"#), ("explain_trigger", #"{"id":"\#(F.overview)"}"#)
        ] + facts.nodes.filter(\.isTrigger).map { ("get_automation", #"{"trigger_id":"\#($0.id)"}"#) }
        var replies: [String: String] = [:]
        for (tool, arguments) in questions {
            let reply = AIToolResponder.respond(tool: tool, argumentsJSON: Data(arguments.utf8), facts: facts, history: { _, _ in history }, now: now)
            guard case .success(let data) = reply else {
                XCTFail("\(tool) \(arguments): \(reply)")
                continue
            }
            replies["\(tool) \(arguments)"] = String(decoding: data, as: UTF8.self)
        }
        XCTAssertEqual(Set(replies.keys.map { $0.prefix { $0 != " " } }).count, 10, "every tool")
        return replies
    }

    func testNoReplyContainsASecret() {
        for (question, reply) in replies(.init(showsPeople: true, showsAddresses: true, showsText: true)) {
            XCTAssertEqual(F.markers(in: reply).intersection(F.secrets), [], question)
        }
    }

    func testNoReplyContainsNamesAddressesOrTextByDefault() {
        for (question, reply) in replies(.init()) { XCTAssertEqual(F.markers(in: reply), [], question) }
    }
}
