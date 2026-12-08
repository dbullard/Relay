import XCTest
@testable import Relay

@MainActor
final class PersonPhotoSourceTests: XCTestCase {
    private let photo = "https://avatars.planningcenteronline.com/uploads/person/100-1700000000/avatar.2.jpg?g=224x224%23"
    private let initials = "https://avatars.planningcenteronline.com/uploads/initials/JH.png?g=224x224%23"

    func testAvatarLinkAsksForRequestedSize() throws {
        let url = try XCTUnwrap(PCOAvatarImageLoader.url(from: photo, pixelSize: 800))
        XCTAssertEqual(url.query, "g=800x800%23")
        XCTAssertEqual(url.path, "/uploads/person/100-1700000000/avatar.2.jpg")

        let clamped = try XCTUnwrap(PCOAvatarImageLoader.url(from: photo, pixelSize: 5000))
        XCTAssertEqual(clamped.query, "g=1024x1024%23")

        let other = "https://example.com/a.png?g=224x224%23"
        XCTAssertEqual(PCOAvatarImageLoader.url(from: other, pixelSize: 800)?.absoluteString, other)
        XCTAssertNil(PCOAvatarImageLoader.url(from: "http://avatars.planningcenteronline.com/x.png", pixelSize: 800))
    }

    func testInitialsImageIsNotTreatedAsAPhoto() {
        XCTAssertNotNil(PCOAvatarImageLoader.photoURL(from: photo, pixelSize: 300))
        XCTAssertNil(PCOAvatarImageLoader.photoURL(from: initials, pixelSize: 300))
        XCTAssertNil(PCOAvatarImageLoader.photoURL(from: nil, pixelSize: 300))
    }

    func testSourceFlags() {
        XCTAssertTrue(PersonPhotoSource.localFolder.usesLocalFolder)
        XCTAssertFalse(PersonPhotoSource.localFolder.usesPlanningCenter)
        XCTAssertFalse(PersonPhotoSource.planningCenter.usesLocalFolder)
        XCTAssertTrue(PersonPhotoSource.planningCenter.usesPlanningCenter)
        XCTAssertTrue(PersonPhotoSource.localThenPlanningCenter.usesLocalFolder)
        XCTAssertTrue(PersonPhotoSource.localThenPlanningCenter.usesPlanningCenter)
    }

    func testTeamAssignmentExtrasDefaultToPhotoFolder() throws {
        let old = try JSONDecoder().decode(PCOTeamAssignmentsExtras.self, from: Data(#"{"showPersonAvatars":true}"#.utf8))
        XCTAssertEqual(old.personPhotoSource, .localFolder)

        let unknown = try JSONDecoder().decode(PCOTeamAssignmentsExtras.self, from: Data(#"{"personPhotoSource":"somethingNew"}"#.utf8))
        XCTAssertEqual(unknown.personPhotoSource, .localFolder)

        var extras = PCOTeamAssignmentsExtras()
        extras.personPhotoSource = .localThenPlanningCenter
        let roundTripped = try JSONDecoder().decode(PCOTeamAssignmentsExtras.self, from: JSONEncoder().encode(extras))
        XCTAssertEqual(roundTripped.personPhotoSource, .localThenPlanningCenter)
        XCTAssertEqual(extras.normalizedForPersistence().personPhotoSource, .localThenPlanningCenter)
    }

    func testPersonTileKeepsSourceButNotThePhotoLink() throws {
        let old = try JSONDecoder().decode(
            PersonTileModel.self,
            from: Data(#"{"name":"Jordan Hale","role":"Vocals","initials":"JH"}"#.utf8)
        )
        XCTAssertEqual(old.photoSource, .localFolder)

        var model = PersonTileModel(name: "Jordan Hale", role: "Vocals", initials: "JH")
        model.photoSource = .planningCenter
        model.pcoPhotoURL = photo
        let roundTripped = try JSONDecoder().decode(PersonTileModel.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(roundTripped.photoSource, .planningCenter)
        XCTAssertNil(roundTripped.pcoPhotoURL)

        let defaultJSON = try XCTUnwrap(String(data: JSONEncoder().encode(PersonTileModel(name: "A", role: "", initials: "A")), encoding: .utf8))
        XCTAssertFalse(defaultJSON.contains("photoSource"))
    }

    func testAssignmentRowCarriesPhotoLink() throws {
        let row = PCOTeamAssignmentRow(
            positionName: "Vocals", personName: "Jordan Hale", teamName: "Band",
            status: .confirmed, photoURL: photo
        )
        let roundTripped = try JSONDecoder().decode(PCOTeamAssignmentRow.self, from: JSONEncoder().encode(row))
        XCTAssertEqual(roundTripped.photoURL, photo)

        let old = try JSONDecoder().decode(
            PCOTeamAssignmentRow.self,
            from: JSONEncoder().encode(PCOTeamAssignmentRow(positionName: "Host", personName: "Dana Reyes", teamName: nil, status: .pending))
        )
        XCTAssertNil(old.photoURL)
    }

    func testPhotoLookupPrefersMatchingPosition() {
        let rows = [
            PCOTeamAssignmentRow(positionName: "Vocals", personName: "Jordan Hale", teamName: "Band", status: .confirmed, photoURL: "https://example.com/vocals.png"),
            PCOTeamAssignmentRow(positionName: "Acoustic Guitar", personName: "Jordan Hale", teamName: "Band", status: .confirmed, photoURL: "https://example.com/guitar.png"),
            PCOTeamAssignmentRow(positionName: "Host", personName: "Dana Reyes", teamName: nil, status: .pending)
        ]
        XCTAssertEqual(PCOTeamAssignmentRow.photoURL(in: rows, forPersonNamed: "jordan hale", positionName: "Acoustic Guitar"), "https://example.com/guitar.png")
        XCTAssertEqual(PCOTeamAssignmentRow.photoURL(in: rows, forPersonNamed: "Jordan Hale", positionName: "Drums"), "https://example.com/vocals.png")
        XCTAssertNil(PCOTeamAssignmentRow.photoURL(in: rows, forPersonNamed: "Dana Reyes", positionName: "Host"))
        XCTAssertNil(PCOTeamAssignmentRow.photoURL(in: rows, forPersonNamed: "  ", positionName: nil))
    }
}
