import XCTest
@testable import Relay

/// Relay for Windows writes automations and Button tiles into the same `.relay` files. Its tests
/// keep `automation-made-on-windows.relay` equal to what it writes; these check that the Mac app
/// reads all of it.
@MainActor
final class WindowsAutomationContractTests: XCTestCase {
    private func fixture() throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle(for: Self.self).url(forResource: "automation-made-on-windows", withExtension: "relay")))
    }

    func testOpensAButtonTileMadeOnWindows() throws {
        let payload = try JSONDecoder().decode(DashboardDocument.Payload.self, from: fixture())
        guard case .button(let group) = try XCTUnwrap(payload.tabs[0].tiles[0].modules?.first).kind else { return XCTFail("expected a button") }
        XCTAssertEqual(group.buttons.map(\.title), ["Walk-in", "Stop"])
        XCTAssertEqual(group.buttons[0].actions.count, 3)
        guard case .osc(let osc) = group.buttons[0].actions[1].action, case .midi = group.buttons[0].actions[2].action else {
            return XCTFail("unexpected commands: \(group.buttons[0].actions)")
        }
        XCTAssertEqual(osc.address, "/relay/button")
        XCTAssertEqual(group.buttons[1].actions.count, 3)
        guard case .klang(let klang) = group.buttons[1].actions[0].action, case .music(let music) = group.buttons[1].actions[1].action else {
            return XCTFail("unexpected commands: \(group.buttons[1].actions)")
        }
        XCTAssertEqual(klang.kind, .cue)
        XCTAssertEqual(music.kind, .toggle)
        guard case .companion(let companion) = group.buttons[1].actions[2].action else { return XCTFail("expected a Companion command") }
        XCTAssertEqual(companion.kind, .press)
    }

    /// Settings a node can't read are dropped rather than failing the file, so this saves the
    /// board again and checks that nothing the Windows app wrote went missing or changed.
    func testKeepsEveryNodeSettingMadeOnWindows() throws {
        let data = try fixture()
        let graph = try XCTUnwrap(JSONDecoder().decode(DashboardDocument.Payload.self, from: data).universalGraph)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let written = try XCTUnwrap(root["universalGraph"] as? [String: Any])
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(graph)) as? [String: Any])

        XCTAssertEqual((kept["links"] as? [Any])?.count, (written["links"] as? [Any])?.count)
        XCTAssertEqual((kept["moduleGroupNodeInstances"] as? [Any])?.count, (written["moduleGroupNodeInstances"] as? [Any])?.count)
        var checked = 0
        for (table, value) in written {
            guard let nodes = value as? [String: [String: Any]] else {
                // A console's actions are a list for each node, and its device is just an id.
                guard table.hasSuffix("ByNodeId"), let parts = value as? [String: Any] else { continue }
                let keptParts = kept[table] as? [String: Any]
                for (id, part) in parts {
                    guard let rows = part as? [[String: Any]] else {
                        XCTAssertEqual(keptParts?[id] as? NSObject, part as? NSObject, table)
                        continue
                    }
                    let keptRows = keptParts?[id] as? [[String: Any]] ?? []
                    XCTAssertEqual(keptRows.count, rows.count, table)
                    for (row, same) in zip(rows, keptRows) {
                        for (key, setting) in row {
                            XCTAssertEqual(same[key] as? NSObject, setting as? NSObject, "\(table) \(key)")
                            checked += 1
                        }
                    }
                }
                continue
            }
            for (id, settings) in nodes {
                let same = (kept[table] as? [String: [String: Any]])?[id]
                for (key, setting) in settings {
                    XCTAssertEqual(same?[key] as? NSObject, setting as? NSObject, "\(table) \(key)")
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 80)
    }
}
