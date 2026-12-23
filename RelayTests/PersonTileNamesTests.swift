import XCTest
@testable import Relay

final class PersonTileNamesTests: XCTestCase {

    // MARK: - Splitting and name styles

    func testOldFullNamesSplitOnTheLastSpace() {
        XCTAssertEqual(PersonNameParts.splittingOnLastSpace("Mary Ann Smith"), PersonNameParts(first: "Mary Ann", last: "Smith"))
        XCTAssertEqual(PersonNameParts.splittingOnLastSpace("  Jordan   Lee "), PersonNameParts(first: "Jordan", last: "Lee"))
        XCTAssertEqual(PersonNameParts.splittingOnLastSpace("Cher"), PersonNameParts(first: "Cher", last: ""))
        XCTAssertEqual(PersonNameParts.splittingOnLastSpace(""), PersonNameParts(first: "", last: ""))
    }

    func testPlanningCenterNamesKeepSurnameParticlesTogether() {
        XCTAssertEqual(PersonNameParts.fromPlanningCenterName("Anna van der Berg"), PersonNameParts(first: "Anna", last: "van der Berg"))
        XCTAssertEqual(PersonNameParts.fromPlanningCenterName("Sam Patel Jr."), PersonNameParts(first: "Sam", last: "Patel"))
        XCTAssertEqual(PersonNameParts.fromPlanningCenterName("Jordan Lee"), PersonNameParts(first: "Jordan", last: "Lee"))
    }

    func testStyleTextAndInitials() {
        let name = PersonNameParts(first: "Mary Ann", last: "Smith")
        XCTAssertEqual(name.text(for: .fullName), "Mary Ann Smith")
        XCTAssertEqual(name.text(for: .firstName), "Mary Ann")
        XCTAssertEqual(name.text(for: .lastName), "Smith")
        XCTAssertEqual(name.text(for: .initials), "MS")
        XCTAssertEqual(name.text(for: .initials, initialsOverride: " MAS "), "MAS")

        let oneWord = PersonNameParts(first: "Cher", last: "")
        XCTAssertEqual(oneWord.text(for: .lastName), "Cher")
        XCTAssertEqual(oneWord.initials, "C")
        XCTAssertEqual(PersonNameParts(first: "", last: "").initials, "")
    }

    // MARK: - Model migration and saving

    func testTilesSavedBeforeTheFieldsReadTheSplitName() throws {
        let json = #"{"name":"Mary Ann Smith","role":"Vocals","initials":"MS"}"#
        let model = try JSONDecoder().decode(PersonTileModel.self, from: Data(json.utf8))
        XCTAssertNil(model.firstName)
        XCTAssertEqual(model.customNameParts, PersonNameParts(first: "Mary Ann", last: "Smith"))
        XCTAssertEqual(model.nameStyle, .fullName)
        XCTAssertFalse(model.isLinkedToPCOPerson)
    }

    func testSettingTheNameKeepsTheFullNameInStep() throws {
        var model = PersonTileModel(name: "Old Name", role: "", initials: "")
        model.setCustomName(first: " Mary  Ann ", last: "Smith")
        XCTAssertEqual(model.name, "Mary Ann Smith")
        XCTAssertEqual(model.firstName, "Mary Ann")

        let decoded = try JSONDecoder().decode(PersonTileModel.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(decoded.customNameParts, PersonNameParts(first: "Mary Ann", last: "Smith"))
        XCTAssertEqual(decoded.name, "Mary Ann Smith")
    }

    // MARK: - New tiles

    func testANewPersonTileSavesNoMadeUpText() throws {
        let items = DashboardModuleCatalog.all(initialPerson: nil, tileID: UUID())
        guard case .person(let model)? = items.first(where: { $0.id == "person" })?.kind else {
            return XCTFail("No Person module in the catalog")
        }
        XCTAssertEqual([model.name, model.role, model.initials], ["", "", ""])
        XCTAssertTrue(model.isShowingPlaceholders)

        let decoded = try JSONDecoder().decode(PersonTileModel.self, from: JSONEncoder().encode(model))
        XCTAssertTrue(decoded.isShowingPlaceholders)
    }

    func testPlaceholdersGoOnceANewTileHasSomethingOfItsOwn() {
        let new = PersonTileModel.newTile()

        var named = new
        named.setCustomName(first: "Jordan", last: "")
        XCTAssertFalse(named.isShowingPlaceholders)
        named.setCustomName(first: "", last: "")
        XCTAssertTrue(named.isShowingPlaceholders)

        var withRole = new
        withRole.role = "Vocals"
        XCTAssertFalse(withRole.isShowingPlaceholders)

        var withPhoto = new
        withPhoto.setPhoto(path: "/tmp/photo.jpg")
        XCTAssertFalse(withPhoto.isShowingPlaceholders)

        var fromPlanningCenter = new
        fromPlanningCenter.source = .pcoTeam
        XCTAssertFalse(fromPlanningCenter.isShowingPlaceholders)
    }

    func testTilesSavedBeforePlaceholdersStayAsTheyWere() throws {
        let filled = try JSONDecoder().decode(PersonTileModel.self, from: Data(#"{"name":"Person","role":"Role","initials":"P"}"#.utf8))
        XCTAssertEqual([filled.name, filled.role, filled.initials], ["Person", "Role", "P"])
        XCTAssertFalse(filled.isShowingPlaceholders)

        let blank = try JSONDecoder().decode(PersonTileModel.self, from: Data(#"{"name":"","role":"","initials":""}"#.utf8))
        XCTAssertFalse(blank.isShowingPlaceholders)
        let saved = try XCTUnwrap(String(data: JSONEncoder().encode(blank), encoding: .utf8))
        XCTAssertFalse(saved.contains("showsPlaceholders"))
    }

    func testDefaultsAreNotWrittenAndLinkRoundTrips() throws {
        let plain = try XCTUnwrap(String(data: JSONEncoder().encode(PersonTileModel(name: "A B", role: "", initials: "")), encoding: .utf8))
        XCTAssertFalse(plain.contains("nameStyle"))
        XCTAssertFalse(plain.contains("pcoPerson"))
        XCTAssertFalse(plain.contains("firstName"))

        var model = PersonTileModel(name: "Jordan Lee", role: "", initials: "")
        model.nameStyle = .lastName
        model.linkPCOPerson(PersonPCOSearchResult(id: "42", name: "Jordan Lee", firstName: "Jordan", lastName: "Lee", photoURL: "https://example.com/p.jpg"))
        let decoded = try JSONDecoder().decode(PersonTileModel.self, from: JSONEncoder().encode(model))
        XCTAssertEqual(decoded.nameStyle, .lastName)
        XCTAssertEqual(decoded.pcoPersonID, "42")
        XCTAssertEqual(decoded.pcoPersonName, "Jordan Lee")
        XCTAssertEqual(decoded.pcoPersonPhotoURL, "https://example.com/p.jpg")

        var unlinked = decoded
        unlinked.unlinkPCOPerson()
        XCTAssertFalse(unlinked.isLinkedToPCOPerson)
        XCTAssertNil(unlinked.pcoPersonPhotoURL)
    }

    // MARK: - Photo choice

    func testLinkedPhotoWinsThenScheduledMatch() {
        XCTAssertEqual(PersonTileModel.planningCenterPhotoURL(linkedPhotoURL: "linked", scheduledPhotoURL: { "scheduled" }), "linked")
        XCTAssertEqual(PersonTileModel.planningCenterPhotoURL(linkedPhotoURL: " ", scheduledPhotoURL: { "scheduled" }), "scheduled")
        XCTAssertNil(PersonTileModel.planningCenterPhotoURL(linkedPhotoURL: nil, scheduledPhotoURL: { nil }))
    }

    func testPlaceholderAvatarsAreNotPhotos() {
        XCTAssertNil(PersonPCOSearchResult.photo(fromAvatar: "https://people.planningcenteronline.com/static/no_photo_thumbnail_gray.png"))
        XCTAssertNil(PersonPCOSearchResult.photo(fromAvatar: "https://avatars.planningcenteronline.com/uploads/initials/JL.png"))
        XCTAssertNil(PersonPCOSearchResult.photo(fromAvatar: "  "))
        XCTAssertEqual(PersonPCOSearchResult.photo(fromAvatar: "https://avatars.planningcenteronline.com/uploads/person/123/photo.jpg"),
                       "https://avatars.planningcenteronline.com/uploads/person/123/photo.jpg")
    }

    // MARK: - Matching

    private func person(_ id: String, _ first: String, _ last: String, name: String? = nil) -> PersonPCOSearchResult {
        PersonPCOSearchResult(id: id, name: name ?? "\(first) \(last)", firstName: first, lastName: last, photoURL: nil)
    }

    func testOneExactMatchIsSuggestedNotLinked() {
        let typed = PersonNameParts(first: "jordan", last: "LEE")
        let results = [person("1", "Jordan", "Lee"), person("2", "Jordana", "Leeds")]
        XCTAssertEqual(PersonPCOLinkMatcher.outcome(for: typed, results: results), .suggest(results[0]))
    }

    func testSeveralExactMatchesAskTheOwnerToPick() {
        let typed = PersonNameParts(first: "John", last: "Smith")
        let results = [person("1", "Johnny", "Smithers"), person("2", "John", "Smith"), person("3", "John", "Smith")]
        guard case .choose(let people) = PersonPCOLinkMatcher.outcome(for: typed, results: results) else {
            return XCTFail("expected a choice")
        }
        XCTAssertEqual(people.map(\.id), ["2", "3", "1"])
    }

    func testOnlyNearMatchesAreOfferedAsAChoice() {
        let typed = PersonNameParts(first: "Jon", last: "Smith")
        let results = [person("1", "Jonathan", "Smith")]
        XCTAssertEqual(PersonPCOLinkMatcher.outcome(for: typed, results: results), .choose(results))
        XCTAssertEqual(PersonPCOLinkMatcher.outcome(for: typed, results: []), .noMatch)
    }

    func testExactMatchIgnoresAccentsAndUsesDisplayName() {
        let typed = PersonNameParts(first: "Jose", last: "Garcia")
        XCTAssertTrue(PersonPCOLinkMatcher.isExactMatch(person("1", "José", "García"), for: typed))
        XCTAssertTrue(PersonPCOLinkMatcher.isExactMatch(person("2", "", "", name: "Jose Garcia"), for: typed))
        XCTAssertFalse(PersonPCOLinkMatcher.isExactMatch(person("3", "Jose", "Garcias"), for: typed))
    }

    func testLinkFitsShortenedFirstNamesButNotSomeoneElse() {
        XCTAssertTrue(PersonPCOLinkMatcher.linkStillFits(linkedName: "Jordan Lee", name: PersonNameParts(first: "jordan", last: "lee")))
        XCTAssertTrue(PersonPCOLinkMatcher.linkStillFits(linkedName: "Jonathan Smith", name: PersonNameParts(first: "Jon", last: "Smith")))
        XCTAssertFalse(PersonPCOLinkMatcher.linkStillFits(linkedName: "Jonathan Smith", name: PersonNameParts(first: "Jon", last: "Smyth")))
        XCTAssertFalse(PersonPCOLinkMatcher.linkStillFits(linkedName: "Jordan Lee", name: PersonNameParts(first: "Sam", last: "Patel")))
        XCTAssertFalse(PersonPCOLinkMatcher.linkStillFits(linkedName: "Jordan Lee", name: PersonNameParts(first: "", last: "")))
    }
}
