import XCTest
@testable import Relay

/// Item leaders ("Song leader" in Planning Center) decoded from an items response
/// that includes `item_assignments`, and resolved to names for the rundown.
@MainActor
final class PCOItemLeadersTests: XCTestCase {
    /// Shaped like `GET .../plans/{id}/items?include=item_times,song,arrangement,item_notes,item_assignments`.
    /// Item 1 has a person leader, item 2 a position that is filled, item 3 a position
    /// nobody is scheduled for, item 4 no leader, item 5 a person and a position, and
    /// item 6 lists no relationship (its assignment only points back with `item`).
    private let itemsJSON = """
    {
      "data": [
        {
          "type": "Item", "id": "1",
          "attributes": { "title": "Angels (Glory To God)", "item_type": "song", "length": 300, "key_name": "G", "sequence": 1 },
          "relationships": {
            "item_assignments": { "data": [ { "type": "ItemAssignment", "id": "a1" } ] }
          }
        },
        {
          "type": "Item", "id": "2",
          "attributes": { "title": "Build My Life", "item_type": "song", "length": 280, "sequence": 2 },
          "relationships": {
            "item_assignments": { "data": [ { "type": "ItemAssignment", "id": "a2" } ] }
          }
        },
        {
          "type": "Item", "id": "3",
          "attributes": { "title": "Offering", "item_type": "item", "length": 180, "sequence": 3 },
          "relationships": {
            "item_assignments": { "data": [ { "type": "ItemAssignment", "id": "a3" } ] }
          }
        },
        {
          "type": "Item", "id": "4",
          "attributes": { "title": "Welcome", "item_type": "item", "length": 120, "sequence": 4 },
          "relationships": {
            "item_assignments": { "data": [] }
          }
        },
        {
          "type": "Item", "id": "5",
          "attributes": { "title": "Goodness of God", "item_type": "song", "length": 320, "sequence": 5 },
          "relationships": {
            "item_assignments": { "data": [
              { "type": "ItemAssignment", "id": "a5" },
              { "type": "ItemAssignment", "id": "a6" }
            ] }
          }
        },
        {
          "type": "Item", "id": "6",
          "attributes": { "title": "Benediction", "item_type": "item", "length": 60, "sequence": 6 },
          "relationships": {}
        }
      ],
      "included": [
        {
          "type": "ItemAssignment", "id": "a1",
          "attributes": { "assignable_type": "Person" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "1" } },
            "assignable": { "data": { "type": "Person", "id": "p-jordan" } }
          }
        },
        {
          "type": "ItemAssignment", "id": "a2",
          "attributes": { "assignable_type": "TeamPosition" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "2" } },
            "assignable": { "data": { "type": "TeamPosition", "id": "tp-lead" } }
          }
        },
        {
          "type": "ItemAssignment", "id": "a3",
          "attributes": { "assignable_type": "TeamPosition" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "3" } },
            "assignable": { "data": { "type": "TeamPosition", "id": "tp-host" } }
          }
        },
        {
          "type": "ItemAssignment", "id": "a5",
          "attributes": { "assignable_type": "Person" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "5" } },
            "assignable": { "data": { "type": "Person", "id": "p-guest" } }
          }
        },
        {
          "type": "ItemAssignment", "id": "a6",
          "attributes": { "assignable_type": "TeamPosition" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "5" } },
            "assignable": { "data": { "type": "TeamPosition", "id": "tp-lead" } }
          }
        },
        {
          "type": "ItemAssignment", "id": "a7",
          "attributes": { "assignable_type": "Person" },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "6" } },
            "assignable": { "data": { "type": "Person", "id": "p-jordan" } }
          }
        },
        {
          "type": "ItemTime", "id": "t1",
          "attributes": { "starts_at": "2026-12-13T15:00:00Z", "exclude": false },
          "relationships": {
            "item": { "data": { "type": "Item", "id": "1" } },
            "plan_time": { "data": { "type": "PlanTime", "id": "pt-9" } }
          }
        }
      ]
    }
    """

    private let members: [PCOClient.TeamMemberSummary] = [
        .init(id: "tm1", status: "confirmed", positionName: "Acoustic Guitar", personName: "Jordan Hale",
              teamName: "Band", planTimeID: "pt-9", planTimeIDs: ["pt-9"], personID: "p-jordan",
              photoThumbnailURL: "https://avatars.planningcenteronline.com/uploads/person/1/avatar.png"),
        .init(id: "tm2", status: "confirmed", positionName: "Worship Leader", personName: "Dana Reyes",
              teamName: "Band", planTimeID: "pt-9", planTimeIDs: ["pt-9"], personID: "p-dana",
              photoThumbnailURL: "https://avatars.planningcenteronline.com/uploads/initials/DR.png"),
        .init(id: "tm3", status: "declined", positionName: "Worship Leader", personName: "Sam Ortiz",
              teamName: "Band", planTimeID: "pt-9", planTimeIDs: ["pt-9"], personID: "p-sam"),
        .init(id: "tm4", status: "confirmed", positionName: "Worship Leader", personName: "Lee Park",
              teamName: "Band", planTimeID: "pt-11", planTimeIDs: ["pt-11"], personID: "p-lee")
    ]

    private let positions: [String: PCOItemLeaders.Position] = [
        "tp-lead": .init(name: "Worship Leader", teamName: "Band"),
        "tp-host": .init(name: "Host", teamName: "Production")
    ]

    private func decodeItems() throws -> PCOCollection<ItemAttr> {
        try JSONDecoder().decode(PCOCollection<ItemAttr>.self, from: Data(itemsJSON.utf8))
    }

    func testAssignmentsDecodeInOrderPerItem() throws {
        let assignments = PCOItemLeaders.assignmentsByItemID(from: try decodeItems())

        XCTAssertEqual(assignments["1"], [.init(kind: .person, id: "p-jordan")])
        XCTAssertEqual(assignments["2"], [.init(kind: .teamPosition, id: "tp-lead")])
        XCTAssertEqual(assignments["3"], [.init(kind: .teamPosition, id: "tp-host")])
        XCTAssertNil(assignments["4"])
        XCTAssertEqual(assignments["5"], [.init(kind: .person, id: "p-guest"), .init(kind: .teamPosition, id: "tp-lead")])
        XCTAssertEqual(assignments["6"], [.init(kind: .person, id: "p-jordan")], "Falls back to the assignment's item relationship")
    }

    func testLeaderTextsResolvePeopleFilledAndUnfilledPositions() throws {
        let assignments = PCOItemLeaders.assignmentsByItemID(from: try decodeItems())
        let texts = PCOItemLeaders.leaderTextsByItemID(
            assignmentsByItemID: assignments,
            members: members,
            selectedPlanTimeIDs: ["pt-9"],
            positionsByID: positions,
            peopleByID: ["p-guest": .init(name: "Guest Speaker")]
        )

        XCTAssertEqual(texts["1"], "Jordan Hale", "Person leader resolves through the plan's team members")
        XCTAssertEqual(texts["2"], "Dana Reyes", "Filled position shows who is scheduled, skipping declined and other times")
        XCTAssertEqual(texts["3"], "Host", "Unfilled position shows the position name")
        XCTAssertNil(texts["4"])
        XCTAssertEqual(texts["5"], "Guest Speaker, Dana Reyes")
        XCTAssertEqual(texts["6"], "Jordan Hale")
    }

    func testFilledPositionListsEveryoneWhenAllTimesShown() throws {
        let assignments = PCOItemLeaders.assignmentsByItemID(from: try decodeItems())
        let texts = PCOItemLeaders.leaderTextsByItemID(
            assignmentsByItemID: assignments,
            members: members,
            positionsByID: positions
        )
        XCTAssertEqual(texts["2"], "Dana Reyes, Lee Park")
        XCTAssertEqual(texts["5"], "Dana Reyes, Lee Park", "A person with no known name is left out")
    }

    func testLeaderBecomesSharedValue() {
        var tab = DashboardTab(name: "Weekend", tiles: [])
        tab.serviceTypeID = "service-1"
        tab.planID = "plan-2"
        tab.pcoSnapshotKey = PCOTileView.makeTabSnapshotKey(serviceTypeID: tab.serviceTypeID, planID: tab.planID, serviceTimeName: nil)
        tab.pcoCachedRundownRows = [PCORundownRow(
            id: "item-1", order: 1, title: "Angels (Glory To God)", keyText: "G", type: "song",
            lengthText: "", arrangementText: "", bpmText: "", ccliText: "", sequenceText: "", notesText: "",
            noteTextsByCategory: [:], timeTextsByLabel: [:], isHeader: false, leaderText: "Jordan Hale"
        )]
        let values = SharedValueCatalog.observations(now: Date(), tabs: [tab])
        XCTAssertEqual(
            values.first { $0.key == "planningcenter:\(tab.id):rundown:item-1:leader" }?.payload,
            .text("Jordan Hale")
        )
    }

    /// Shaped like the live Services response (checked 2026-12-08): the item lists its
    /// assignments, and each included assignment carries only `assignable`, no `item` link.
    func testLiveShapedResponseResolvesThroughTeamMembers() throws {
        let json = """
        {
          "data": [
            { "type": "Item", "id": "10", "attributes": { "title": "Angels (Glory To God)", "item_type": "song" },
              "relationships": { "song": { "data": { "type": "Song", "id": "s1" } }, "item_assignments": { "data": [ { "type": "ItemAssignment", "id": "900" } ] } } },
            { "type": "Item", "id": "11", "attributes": { "title": "Away In A Manger", "item_type": "song" },
              "relationships": { "item_assignments": { "data": [ { "type": "ItemAssignment", "id": "901" }, { "type": "ItemAssignment", "id": "902" } ] } } },
            { "type": "Item", "id": "12", "attributes": { "title": "Message", "item_type": "item" },
              "relationships": { "item_assignments": { "data": [] } } }
          ],
          "included": [
            { "type": "ItemAssignment", "id": "900", "attributes": { "assignable_type": "Person" },
              "relationships": { "assignable": { "data": { "type": "Person", "id": "p-jordan" } } } },
            { "type": "ItemAssignment", "id": "901", "attributes": { "assignable_type": "Person" },
              "relationships": { "assignable": { "data": { "type": "Person", "id": "p-dana" } } } },
            { "type": "ItemAssignment", "id": "902", "attributes": { "assignable_type": "Person" },
              "relationships": { "assignable": { "data": { "type": "Person", "id": "p-jordan" } } } }
          ]
        }
        """
        let items = try JSONDecoder().decode(PCOCollection<ItemAttr>.self, from: Data(json.utf8))
        let assignments = PCOItemLeaders.assignmentsByItemID(from: items)
        XCTAssertTrue(PCOItemLeaders.unknownPersonIDs(in: assignments, members: members).isEmpty)

        let texts = PCOItemLeaders.leaderTextsByItemID(assignmentsByItemID: assignments, members: members)
        XCTAssertEqual(texts["10"], "Jordan Hale")
        XCTAssertEqual(texts["11"], "Dana Reyes, Jordan Hale")
        XCTAssertNil(texts["12"])
    }

    func testLeadersCarryPhotosAndMarkUnfilledPositions() throws {
        let assignments = PCOItemLeaders.assignmentsByItemID(from: try decodeItems())
        let leaders = PCOItemLeaders.leadersByItemID(
            assignmentsByItemID: assignments,
            members: members,
            selectedPlanTimeIDs: ["pt-9"],
            positionsByID: positions,
            peopleByID: ["p-guest": .init(name: "Guest Speaker", photoURL: "https://avatars.planningcenteronline.com/uploads/person/9/avatar.png")]
        )

        XCTAssertEqual(leaders["1"], [.init(name: "Jordan Hale", photoURL: "https://avatars.planningcenteronline.com/uploads/person/1/avatar.png", role: "Acoustic Guitar")])
        XCTAssertEqual(leaders["2"], [.init(name: "Dana Reyes", photoURL: "https://avatars.planningcenteronline.com/uploads/initials/DR.png", role: "Worship Leader")])
        XCTAssertEqual(leaders["3"], [.init(name: "Host", isUnfilledPosition: true)])
        XCTAssertEqual(leaders["5"]?.map(\.photoURL), [
            "https://avatars.planningcenteronline.com/uploads/person/9/avatar.png",
            "https://avatars.planningcenteronline.com/uploads/initials/DR.png"
        ])
    }

    func testAvatarLoaderAcceptsOnlyHTTPSLinks() {
        XCTAssertNotNil(PCOAvatarImageLoader.url(from: "https://avatars.planningcenteronline.com/uploads/initials/LA.png?g=224x224%23"))
        XCTAssertNil(PCOAvatarImageLoader.url(from: "http://avatars.planningcenteronline.com/a.png"))
        XCTAssertNil(PCOAvatarImageLoader.url(from: "file:///etc/hosts"))
        XCTAssertNil(PCOAvatarImageLoader.url(from: "  "))
        XCTAssertNil(PCOAvatarImageLoader.url(from: nil))
    }

    func testUnknownPersonIDsSkipTeamMembers() throws {
        let assignments = PCOItemLeaders.assignmentsByItemID(from: try decodeItems())
        XCTAssertEqual(PCOItemLeaders.unknownPersonIDs(in: assignments, members: members), ["p-guest"])
        XCTAssertEqual(PCOItemLeaders.distinctIDs(of: .teamPosition, in: assignments), ["tp-lead", "tp-host"])
    }

    func testSnapshotRowsCarryLeaderText() throws {
        let items = try decodeItems()
        let planTimes = try JSONDecoder().decode(
            PCOCollection<PlanTimeAttr>.self,
            from: Data(#"{"data":[]}"#.utf8)
        )
        let rows = PCOTileView.makeTabSnapshotRundownRows(
            itemsAndTimes: PCOClient.ItemsAndTimes(items: items, planTimes: planTimes),
            rawSelectedLabels: nil,
            leadersByItemID: ["1": [.init(name: "Jordan Hale", photoURL: "https://example.com/a.png")]]
        )
        XCTAssertEqual(rows.first { $0.id == "1" }?.leaderText, "Jordan Hale")
        XCTAssertEqual(rows.first { $0.id == "1" }?.leaders.first?.photoURL, "https://example.com/a.png")
        XCTAssertEqual(rows.first { $0.id == "4" }?.leaderText, "")
    }

    func testRundownRowDecodesWithoutLeaderText() throws {
        let json = #"{"id":"i1","title":"Song","isHeader":false}"#
        let row = try JSONDecoder().decode(PCORundownRow.self, from: Data(json.utf8))
        XCTAssertEqual(row.leaderText, "")

        let withLeader = PCORundownRow(
            id: "i2", order: 1, title: "Song", keyText: "", type: "song", lengthText: "",
            arrangementText: "", bpmText: "", ccliText: "", sequenceText: "", notesText: "",
            noteTextsByCategory: [:], timeTextsByLabel: [:], isHeader: false,
            leaders: [.init(name: "Jordan Hale", photoURL: "https://example.com/j.png"), .init(name: "Host", isUnfilledPosition: true)]
        )
        let roundTripped = try JSONDecoder().decode(PCORundownRow.self, from: JSONEncoder().encode(withLeader))
        XCTAssertEqual(roundTripped.leaderText, "Jordan Hale, Host")
        XCTAssertEqual(roundTripped.leaders, withLeader.leaders)
    }
}
