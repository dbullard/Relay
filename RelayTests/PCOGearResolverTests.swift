//
//  PCOGearResolverTests.swift
//  RelayTests
//
//  The rules behind the PCO Team Assignments gear editor and tile: a
//  person's own choice wins over their position default, a turned-off
//  type hides the default, and two people sharing a service time on one
//  channel are a clash.
//

import XCTest
@testable import Relay

final class PCOGearResolverTests: XCTestCase {
    private let receiver = UUID()

    private func mic(_ channel: Int) -> PCOEquipmentItemRef {
        .wireless(PCOAssignmentWirelessRef(vendor: .shure, deviceID: receiver, channelIndex: channel, deviceName: "ULXD4Q", channelName: "HH \(channel)"))
    }

    private func row(_ name: String, _ position: String, id: String, times: [String] = []) -> PCOTeamAssignmentRow {
        PCOTeamAssignmentRow(positionName: position, personName: name, teamName: "Vocals", status: .confirmed, serviceTimeLabels: times, personID: id)
    }

    private func key(_ row: PCOTeamAssignmentRow) -> String { PCOAssignmentMatchKey.key(for: row) }

    // MARK: Precedence

    func testOwnChoiceWinsOverPositionDefault() {
        let rule = PCORoleWirelessRule(assignments: [PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(1))])
        let own = PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(4))
        let metadata = PCOAssignmentMetadata(assignments: [own])

        let resolved = PCOGearResolver.resolve(roleRule: rule, metadata: metadata, positionName: "Vocals")

        XCTAssertEqual(resolved.count, 1)
        XCTAssertEqual(resolved[0].assignment.itemRef, mic(4))
        XCTAssertEqual(resolved[0].source, .person)
        XCTAssertEqual(resolved[0].replacedDefault?.itemRef, mic(1))
    }

    func testPositionDefaultFillsTypesThePersonHasNotSet() {
        let rule = PCORoleWirelessRule(assignments: [
            PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(1)),
            PCOEquipmentAssignment(assignmentTypeID: "iem", itemRef: mic(9))
        ])
        let metadata = PCOAssignmentMetadata(assignments: [PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(4))])

        let resolved = PCOGearResolver.resolve(roleRule: rule, metadata: metadata, positionName: "Vocals")

        XCTAssertEqual(Set(resolved.map(\.assignment.assignmentTypeID)), ["mic", "iem"])
        XCTAssertEqual(resolved.first { $0.assignment.assignmentTypeID == "iem" }?.source, .position("Vocals"))
    }

    func testTurnedOffTypeHidesPositionDefault() {
        let rule = PCORoleWirelessRule(assignments: [PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(2))])
        let metadata = PCOAssignmentMetadata(suppressedTypeIDs: ["mic"])

        XCTAssertTrue(PCOGearResolver.resolve(roleRule: rule, metadata: metadata).isEmpty)
    }

    func testEmptyOwnAssignmentDoesNotHideDefault() {
        let rule = PCORoleWirelessRule(assignments: [PCOEquipmentAssignment(assignmentTypeID: "notes", itemRef: .text("Spare batteries"))])
        let metadata = PCOAssignmentMetadata(assignments: [PCOEquipmentAssignment(assignmentTypeID: "notes", itemRef: nil)])

        let resolved = PCOGearResolver.resolve(roleRule: rule, metadata: metadata)

        XCTAssertEqual(resolved.map(\.assignment.itemRef), [.text("Spare batteries")])
    }

    // MARK: Clashes

    func testSameChannelAtSameServiceIsAClash() {
        let jordan = row("Jordan M.", "Vocals", id: "1", times: ["9:00"])
        let sam = row("Sam L.", "Vocals", id: "2", times: ["9:00", "11:00"])
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: key(jordan), typeID: "mic", replacing: nil, itemRef: mic(3))
        extras.setPersonItem(personKey: key(sam), typeID: "mic", replacing: nil, itemRef: mic(3))

        let clashes = PCOGearResolver.clashes(rows: [jordan, sam], extras: extras)

        XCTAssertEqual(clashes.count, 1)
        XCTAssertTrue(clashes.isClash(itemKey: PCOGearResolver.itemKey(for: mic(3)), personKey: key(jordan)))
        XCTAssertEqual(clashes.otherNames(itemKey: PCOGearResolver.itemKey(for: mic(3)), excluding: key(jordan)), ["Sam L."])
    }

    func testSameChannelAtDifferentServicesIsNotAClash() {
        let jordan = row("Jordan M.", "Vocals", id: "1", times: ["9:00"])
        let sam = row("Sam L.", "Vocals", id: "2", times: ["11:00"])
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: key(jordan), typeID: "mic", replacing: nil, itemRef: mic(3))
        extras.setPersonItem(personKey: key(sam), typeID: "mic", replacing: nil, itemRef: mic(3))

        XCTAssertEqual(PCOGearResolver.clashes(rows: [jordan, sam], extras: extras).count, 0)
        XCTAssertEqual(PCOGearResolver.holders(rows: [jordan, sam], extras: extras)[PCOGearResolver.itemKey(for: mic(3))!]?.count, 2)
    }

    func testSharedPositionDefaultClashesForEveryoneInThatPosition() {
        let jordan = row("Jordan M.", "Vocals", id: "1")
        let sam = row("Sam L.", "Vocals", id: "2")
        var extras = PCOTeamAssignmentsExtras()
        extras.setPositionItem(positionName: "Vocals", typeID: "mic", replacing: nil, itemRef: mic(3))

        XCTAssertEqual(PCOGearResolver.clashes(rows: [jordan, sam], extras: extras).involvedPeople, [key(jordan), key(sam)])
    }

    func testSharedInEarMixIsNotAClash() {
        let jordan = row("Jordan M.", "Vocals", id: "1", times: ["9:00"])
        let sam = row("Sam L.", "Vocals", id: "2", times: ["9:00"])
        var extras = PCOTeamAssignmentsExtras()
        extras.setPositionItem(positionName: "Vocals", typeID: "iem", replacing: nil, itemRef: mic(8))

        XCTAssertEqual(PCOGearResolver.clashes(rows: [jordan, sam], extras: extras).count, 0)
        XCTAssertEqual(PCOGearResolver.holders(rows: [jordan, sam], extras: extras)[PCOGearResolver.itemKey(for: mic(8))!]?.map(\.personName), ["Jordan M.", "Sam L."], "The menu still lists everyone on the mix")
    }

    func testOnePersonInTwoPositionsIsNotAClashWithThemselves() {
        let first = row("Alex R.", "Worship Leader", id: "7", times: ["9:00"])
        let second = row("Alex R.", "Acoustic Guitar", id: "7", times: ["9:00"])
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: key(first), typeID: "mic", replacing: nil, itemRef: mic(1))

        XCTAssertEqual(PCOGearResolver.clashes(rows: [first, second], extras: extras).count, 0)
    }

    func testRosterValuesClashCaseInsensitively() {
        let column = UUID()
        XCTAssertEqual(
            PCOGearResolver.itemKey(for: .rosterColumn(columnID: column, columnTitle: "Pack", rowID: nil, value: "Pack 12")),
            PCOGearResolver.itemKey(for: .rosterColumn(columnID: column, columnTitle: "Pack", rowID: UUID(), value: " pack 12 "))
        )
        XCTAssertNil(PCOGearResolver.itemKey(for: .text("Pack 12")))
    }

    // MARK: Coverage

    func testCoverageCountsPeopleWithGearButNotNotes() {
        let alex = row("Alex R.", "Worship Leader", id: "1")
        let casey = row("Casey B.", "Drums", id: "2")
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: key(alex), typeID: "mic", replacing: nil, itemRef: mic(1))
        extras.setPersonItem(personKey: key(casey), typeID: "notes", replacing: nil, itemRef: .text("Uses wired click"))

        let coverage = PCOGearResolver.coverage(rows: [alex, casey], extras: extras)

        XCTAssertEqual(coverage.people, 2)
        XCTAssertEqual(coverage.peopleWithGear, 1)
        XCTAssertEqual(coverage.count(for: "mic"), 1)
        XCTAssertEqual(coverage.clashCount, 0)
    }

    // MARK: Draft edits

    func testUsePositionDefaultRemovesOwnChoiceAndTurnOff() {
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: "pid:1", typeID: "mic", replacing: nil, itemRef: mic(4))
        extras.turnOffGear(personKey: "pid:1", typeID: "iem")

        extras.usePositionDefault(personKey: "pid:1", typeID: "mic")
        extras.usePositionDefault(personKey: "pid:1", typeID: "iem")

        XCTAssertNil(extras.byKey["pid:1"], "An empty person entry is dropped")
    }

    func testChoosingGearTurnsATurnedOffTypeBackOn() {
        var extras = PCOTeamAssignmentsExtras()
        extras.turnOffGear(personKey: "pid:1", typeID: "mic")
        extras.setPersonItem(personKey: "pid:1", typeID: "mic", replacing: nil, itemRef: mic(2))

        XCTAssertEqual(extras.byKey["pid:1"]?.suppressedTypeIDs, [])
        XCTAssertEqual(extras.byKey["pid:1"]?.assignments.map(\.itemRef), [mic(2)])
    }

    func testReplacingKeepsTheAssignmentID() {
        var extras = PCOTeamAssignmentsExtras()
        extras.setPositionItem(positionName: "Vocals", typeID: "mic", replacing: nil, itemRef: mic(1))
        let id = extras.roleRulesByPosition["vocals"]!.assignments[0].id

        extras.setPositionItem(positionName: "Vocals", typeID: "mic", replacing: id, itemRef: mic(2))

        XCTAssertEqual(extras.roleRulesByPosition["vocals"]?.assignments.map(\.id), [id])
        XCTAssertEqual(extras.roleRulesByPosition["vocals"]?.assignments.map(\.itemRef), [mic(2)])

        extras.removePositionAssignment(positionName: "Vocals", assignmentID: id)
        XCTAssertNil(extras.roleRulesByPosition["vocals"])
    }

    func testClearAllGearKeepsAvatarPlacement() {
        var extras = PCOTeamAssignmentsExtras()
        extras.byKey["pid:1"] = PCOAssignmentMetadata(imagePlacement: PersonImagePlacement(scale: 1.4), assignments: [PCOEquipmentAssignment(assignmentTypeID: "mic", itemRef: mic(1))], suppressedTypeIDs: ["iem"])
        extras.setPersonItem(personKey: "pid:2", typeID: "mic", replacing: nil, itemRef: mic(2))
        extras.setPositionItem(positionName: "Vocals", typeID: "mic", replacing: nil, itemRef: mic(3))

        extras.clearAllGear()

        XCTAssertTrue(extras.roleRulesByPosition.isEmpty)
        XCTAssertEqual(Array(extras.byKey.keys), ["pid:1"])
        XCTAssertEqual(extras.byKey["pid:1"]?.assignments, [])
        XCTAssertEqual(extras.byKey["pid:1"]?.suppressedTypeIDs, [])
    }

    // MARK: Saving

    func testTurnedOffTypesRoundTripAndOldFilesStillDecode() throws {
        let metadata = PCOAssignmentMetadata(suppressedTypeIDs: ["mic"])
        let decoded = try JSONDecoder().decode(PCOAssignmentMetadata.self, from: JSONEncoder().encode(metadata))
        XCTAssertEqual(decoded.suppressedTypeIDs, ["mic"])

        let legacy = Data(#"{"imagePlacement":{"scale":1,"offsetX":0,"offsetY":0},"assignments":[]}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(PCOAssignmentMetadata.self, from: legacy).suppressedTypeIDs, [])

        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(PCOAssignmentMetadata())) as? [String: Any]
        XCTAssertNil(plain?["suppressedTypeIDs"], "Nothing extra is written when no type is turned off")
    }

    func testSavingDropsEmptyDraftEntriesButKeepsTurnOffs() {
        var extras = PCOTeamAssignmentsExtras()
        extras.setPersonItem(personKey: "pid:1", typeID: "notes", replacing: nil, itemRef: nil)
        extras.turnOffGear(personKey: "pid:2", typeID: "mic")

        let saved = extras.normalizedForPersistence()

        XCTAssertNil(saved.byKey["pid:1"])
        XCTAssertEqual(saved.byKey["pid:2"]?.suppressedTypeIDs, ["mic"])
    }
}
