import XCTest
@testable import Relay

/// Duplicating a module (on its own, or with its tile or tab) must carry every setting.
/// Tile duplicate used to drop the DAW transport and roster team settings.
@MainActor
final class ModuleDuplicateTests: XCTestCase {

    /// A module with every optional setting filled in.
    private func fullySetModule() -> DashboardModuleModel {
        var daw = DAWTransportModuleConfiguration()
        daw.connectionName = "Pro Tools"
        daw.showTimer = false
        return DashboardModuleModel(
            kind: .time,
            order: 3,
            pcoConfig: .default(),
            shureConfig: ShureModuleConfig(),
            shureOverviewConfig: ShureOverviewModuleConfig(),
            sennheiserConfig: SennheiserWirelessModuleConfig(),
            proPresenterConfig: ProPresenterModuleConfig(),
            resolumeConfig: ResolumeModuleConfig(),
            timeConfig: TimeModuleConfig(),
            timecodeConfig: TimecodeModuleConfig(timecodeMIDISourceID: 12345, showHeader: false),
            dawTransportConfig: daw,
            rosterTeamAssignmentsConfig: RosterTeamAssignmentsConfig(
                selectedRosterID: UUID(), nameColumnID: UUID(), positionColumnID: UUID(),
                teamColumnID: UUID(), notesColumnID: UUID(), sortMode: .teamName,
                groupByTeam: true, showHeader: false,
                extras: RosterTeamAssignmentsExtras(byRowID: [:], showPersonAvatars: false)
            ),
            paddingTop: 6,
            paddingBottom: 4,
            moduleScale: 0.8,
            moduleHeightPoints: 120
        )
    }

    private func encodedWithoutID(_ module: DashboardModuleModel) throws -> NSDictionary {
        let data = try JSONEncoder().encode(module)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "id")
        return object as NSDictionary
    }

    func test_fixtureSetsEverySetting() {
        // If this fails, a module setting was added: set it in `fullySetModule` and make
        // sure `DashboardModuleModel.duplicated()` copies it.
        let unset = Mirror(reflecting: fullySetModule()).children.compactMap { child -> String? in
            let value = Mirror(reflecting: child.value)
            return value.displayStyle == .optional && value.children.isEmpty ? child.label : nil
        }
        XCTAssertEqual(unset, [])
    }

    func test_duplicateCopiesEverySettingWithANewID() throws {
        let original = fullySetModule()
        let copy = original.duplicated()
        XCTAssertNotEqual(copy.id, original.id)
        XCTAssertEqual(try encodedWithoutID(copy), try encodedWithoutID(original))
        XCTAssertEqual(copy.dawTransportConfig, original.dawTransportConfig)
        XCTAssertEqual(copy.rosterTeamAssignmentsConfig, original.rosterTeamAssignmentsConfig)
    }

    func test_duplicateGivesButtonsNewIDs() {
        let original = DashboardModuleModel(kind: .button(ButtonModuleModel()), order: 0)
        guard case .button(let source) = original.kind,
              case .button(let copied) = original.duplicated().kind else {
            return XCTFail("expected button modules")
        }
        XCTAssertNotEqual(copied.id, source.id)
    }
}
