import XCTest
@testable import Relay

/// An App Control node set to a command an older Relay doesn't know must not stop that Relay
/// opening the dashboard, or make the node do something else there.
final class AppControlOlderRelayTests: XCTestCase {
    private typealias Config = DashboardGraph.AppControlActionConfig

    /// Every command 2.3.3 knows. It can't open a dashboard that has any other.
    private let knownTo233: Set<String> = [
        "selectFirstTab", "selectPreviousTab", "selectNextTab", "selectLastTab", "refreshPCO", "resyncDeviceNames",
        "clearSplMeters", "clearLiveTranscript", "switchToCanvasView", "switchToAutomationView", "enterLiveMode",
        "exitLiveMode", "toggleLiveMode", "saveDashboard", "saveDashboardAs", "startSplLogging", "stopSplLogging",
        "toggleSplLogging",
    ]

    private func saved(_ config: Config) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as? [String: Any])
    }

    func testEveryCommandIsSavedAsOneAnOlderRelayKnows() throws {
        for kind in Config.ActionKind.allCases {
            let name = try XCTUnwrap(saved(Config(actionKind: kind))["actionKind"] as? String)
            XCTAssertTrue(knownTo233.contains(name), "\(kind) is saved as \(name), which 2.3.3 can't open")
        }
    }

    /// Refreshing the names of no devices only shows a notice.
    func testAHoldCommandDoesNothingInAnOlderRelay() throws {
        for kind in Config.ActionKind.allCases where kind.holdsOrResumes {
            let json = try saved(Config(actionKind: kind))
            XCTAssertEqual(json["actionKind"] as? String, "resyncDeviceNames")
            let options = try XCTUnwrap(json["refreshDeviceOptions"] as? [String: Any])
            XCTAssertEqual(options["targetScope"] as? String, "selectedDevices")
            XCTAssertEqual(options["selectedDeviceIDs"] as? [String], [])
        }
    }

    func testEveryCommandComesBackAsItWas() throws {
        let options = AppControlRefreshDeviceOptions(targetScope: .selectedDevices, selectedDeviceIDs: [UUID()])
        for kind in Config.ActionKind.allCases {
            let config = Config(actionKind: kind, refreshDeviceOptions: options)
            let decoded = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
            XCTAssertEqual(decoded.actionKind, kind)
            XCTAssertEqual(decoded.id, config.id)
            if !kind.holdsOrResumes { XCTAssertEqual(decoded, config) }
        }
    }

    /// Dashboards saved by test builds before this.
    func testAHoldCommandSavedByItsOwnNameStillOpens() throws {
        let decoded = try JSONDecoder().decode(Config.self, from: Data(#"{"actionKind":"holdAutomations"}"#.utf8))
        XCTAssertEqual(decoded.actionKind, .holdAutomations)
    }

    /// The same problem the other way round: a command from a Relay newer than this one.
    func testACommandFromANewerRelayOpensAndDoesNothing() throws {
        let decoded = try JSONDecoder().decode(Config.self, from: Data(#"{"actionKind":"somethingNew"}"#.utf8))
        XCTAssertEqual(decoded.actionKind, .resyncDeviceNames)
        XCTAssertEqual(decoded.refreshDeviceOptions, AppControlRefreshDeviceOptions(targetScope: .selectedDevices))
    }
}
