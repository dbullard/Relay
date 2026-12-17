import XCTest
@testable import Relay

@MainActor
final class AIAccessSettingsTests: XCTestCase {
    private struct Source: AIFactsSource {
        func facts(policy: AIAccessPolicy, parts: Set<AIFactsPart>) -> AIFacts { AIFacts() }
    }

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testEverythingIsOffForANewUser() throws {
        let suite = "AIAccessSettingsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let access = AIAccessController(defaults: defaults, socketURL: nil, source: Source(), history: nil)
        XCTAssertFalse(access.isOn)
        XCTAssertEqual(access.policy, AIAccessPolicy())
        XCTAssertFalse(access.policy.showsPeople || access.policy.showsAddresses || access.policy.showsText)
        access.policy.showsPeople = true
        let again = AIAccessController(defaults: defaults, socketURL: nil, source: Source(), history: nil)
        XCTAssertEqual(again.policy, AIAccessPolicy(showsPeople: true), "remembered")
    }

    /// Opening someone else's dashboard must never turn this on.
    func testTheSettingsAreNotSavedInADashboardFile() throws {
        for file in ["Dashboard/Helpers/File Helpers/DashboardDocument.swift", "Dashboard/DashboardRootView.swift"] {
            let text = try source(file)
            XCTAssertFalse(text.contains("ai_access") || text.contains("AIAccess"), file)
        }
    }

    func testSetupTextQuotesAPathWithSpaces() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let plain = AIAccessSetup(appURL: URL(fileURLWithPath: "/Applications/Relay.app"), home: home)
        XCTAssertEqual(plain.claudeCodeCommand, "claude mcp add --scope user --transport stdio relay -- /Applications/Relay.app/Contents/Helpers/relay-mcp")
        XCTAssertFalse(plain.hasToMove)
        let spaced = AIAccessSetup(appURL: URL(fileURLWithPath: "/Applications/Sunday's Apps/Relay 2.app"), home: home)
        XCTAssertEqual(spaced.claudeCodeCommand,
                       "claude mcp add --scope user --transport stdio relay -- '/Applications/Sunday'\\''s Apps/Relay 2.app/Contents/Helpers/relay-mcp'")
        let settings = try? JSONSerialization.jsonObject(with: Data(spaced.claudeDesktopJSON.utf8)) as? [String: [String: [String: String]]]
        XCTAssertEqual(settings?["mcpServers"]?["relay"]?["command"], spaced.helperPath)
    }

    func testARelayOutsideApplicationsIsToldToMove() {
        let home = URL(fileURLWithPath: "/Users/someone")
        func hasToMove(_ path: String) -> Bool { AIAccessSetup(appURL: URL(fileURLWithPath: path), home: home).hasToMove }
        XCTAssertTrue(hasToMove("/private/var/folders/xy/AppTranslocation/ABC/d/Relay.app"))
        XCTAssertTrue(hasToMove("/Users/someone/Downloads/Relay.app"))
        XCTAssertTrue(hasToMove("/Volumes/Relay/Relay.app"))
        XCTAssertFalse(hasToMove("/Users/someone/Applications/Relay.app"))
    }

    /// The iPad app is built from the files on this list.
    func testThePageIsMacOnly() throws {
        let project = try source("Relay.xcodeproj/project.pbxproj")
        let start = try XCTUnwrap(project.range(of: #"/* Exceptions for "Dashboard" folder in "Relay Mobile" target */ = {"#))
        let list = project[start.upperBound...].prefix(while: { $0 != "}" })
        XCTAssertTrue(list.contains("Settings/"))
        XCTAssertFalse(list.contains("AIAccess"))
        XCTAssertFalse(project.contains(#"Exceptions for "RelayMCPShared""#))
    }
}
