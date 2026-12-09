import XCTest
@testable import Relay

/// The rundown Leader column's display styles: name formatting and the saved settings.
@MainActor
final class PCOLeaderDisplayTests: XCTestCase {
    private typealias Formatter = PCOLeaderNameFormatter
    private typealias Leader = PCOItemLeaders.Leader

    // MARK: - Name parts

    func testTwoWordName() {
        XCTAssertEqual(Formatter.firstName("Jordan Lee"), "Jordan")
        XCTAssertEqual(Formatter.lastName("Jordan Lee"), "Lee")
        XCTAssertEqual(Formatter.initials("Jordan Lee"), "JL")
    }

    func testMiddleNameIsSkipped() {
        XCTAssertEqual(Formatter.firstName("Mary Ann Smith"), "Mary")
        XCTAssertEqual(Formatter.lastName("Mary Ann Smith"), "Smith")
        XCTAssertEqual(Formatter.initials("Mary Ann Smith"), "MS")
    }

    func testOneWordName() {
        XCTAssertEqual(Formatter.firstName("Cher"), "Cher")
        XCTAssertEqual(Formatter.lastName("Cher"), "Cher")
        XCTAssertEqual(Formatter.initials("Cher"), "C")
    }

    func testSuffixesAreNotTheLastName() {
        XCTAssertEqual(Formatter.lastName("John Smith Jr."), "Smith")
        XCTAssertEqual(Formatter.initials("John Smith Jr."), "JS")
        XCTAssertEqual(Formatter.lastName("Henry Ford III"), "Ford")
        XCTAssertEqual(Formatter.lastName("Ana Ruiz, PhD"), "Ruiz")
        // A suffix-like word on its own is still the name.
        XCTAssertEqual(Formatter.firstName("Jr"), "Jr")
    }

    func testLowercaseParticlesJoinTheSurname() {
        XCTAssertEqual(Formatter.lastName("Anna van der Berg"), "van der Berg")
        XCTAssertEqual(Formatter.initials("Anna van der Berg"), "AB")
        XCTAssertEqual(Formatter.lastName("Luis de la Cruz"), "de la Cruz")
        XCTAssertEqual(Formatter.initials("Luis de la Cruz"), "LC")
    }

    func testCapitalisedWordsAreNotParticles() {
        // "Le" is a surname, and capitalised "Van" here is a middle name.
        XCTAssertEqual(Formatter.lastName("Anh Le"), "Le")
        XCTAssertEqual(Formatter.lastName("Anh Le Nguyen"), "Nguyen")
        XCTAssertEqual(Formatter.lastName("Ludwig Van Beethoven"), "Beethoven")
    }

    func testNicknamesInParenthesesAreIgnored() {
        XCTAssertEqual(Formatter.firstName("Robert (Bob) Smith"), "Robert")
        XCTAssertEqual(Formatter.lastName("Robert (Bob) Smith"), "Smith")
        XCTAssertEqual(Formatter.initials("Robert (Bob) Smith"), "RS")
    }

    func testExtraSpacesAndLowercaseNames() {
        XCTAssertEqual(Formatter.firstName("  casey   ruiz "), "casey")
        XCTAssertEqual(Formatter.lastName("  casey   ruiz "), "ruiz")
        XCTAssertEqual(Formatter.initials("  casey   ruiz "), "CR")
    }

    func testHyphenatedSurnameStaysWhole() {
        XCTAssertEqual(Formatter.lastName("Sam Patel-Jones"), "Patel-Jones")
        XCTAssertEqual(Formatter.initials("Sam Patel-Jones"), "SP")
    }

    func testEmptyNameDoesNotCrash() {
        XCTAssertEqual(Formatter.firstName(""), "")
        XCTAssertEqual(Formatter.lastName("   "), "")
        XCTAssertEqual(Formatter.initials(""), "?")
    }

    // MARK: - Cell text per style

    func testTextForEachStyle() {
        let leaders = [Leader(name: "Jordan Lee"), Leader(name: "Casey Ruiz")]
        XCTAssertEqual(Formatter.text(for: leaders, style: .fullName), "Jordan Lee, Casey Ruiz")
        XCTAssertEqual(Formatter.text(for: leaders, style: .firstName), "Jordan, Casey")
        XCTAssertEqual(Formatter.text(for: leaders, style: .lastName), "Lee, Ruiz")
        XCTAssertEqual(Formatter.text(for: leaders, style: .initials), "JL, CR")
        XCTAssertEqual(Formatter.text(for: leaders, style: .photo), "JL, CR")
    }

    func testUnfilledPositionKeepsItsNameInNameStyles() {
        let position = Leader(name: "Worship Leader", isUnfilledPosition: true)
        XCTAssertEqual(Formatter.text(for: position, style: .fullName), "Worship Leader")
        XCTAssertEqual(Formatter.text(for: position, style: .firstName), "Worship Leader")
        XCTAssertEqual(Formatter.text(for: position, style: .lastName), "Worship Leader")
        XCTAssertEqual(Formatter.text(for: position, style: .initials), "?")
    }

    func testFullNameMatchesTheSharedLeaderText() {
        let leaders = [Leader(name: "Jordan Lee"), Leader(name: "Worship Leader", isUnfilledPosition: true)]
        XCTAssertEqual(Formatter.text(for: leaders, style: .fullName), Leader.text(for: leaders))
    }

    func testOnlyInitialsAndPhotoDrawBadges() {
        XCTAssertEqual(PCORundownLeaderStyle.allCases.filter(\.showsBadges), [.initials, .photo])
    }

    // MARK: - Saved settings

    private let leaderDisplayKeys = ["rundownLeaderStyle", "rundownLeaderShowsPhotoWithName", "rundownLeaderPhotoSource"]

    func testConfigSavedBeforeLeaderStylesKeepsTodaysLook() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownLeaderColumn = true
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in leaderDisplayKeys {
            XCTAssertNotNil(object.removeValue(forKey: key), key)
        }
        let legacy = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: legacy)

        // Full names with a Planning Center photo beside each, as the column drew in 2.2.2.
        XCTAssertEqual(decoded.rundownLeaderStyle, .fullName)
        XCTAssertTrue(decoded.rundownLeaderShowsPhotoWithName)
        XCTAssertEqual(decoded.rundownLeaderPhotoSource, .planningCenter)
        XCTAssertTrue(decoded.showRundownLeaderColumn)
        XCTAssertEqual(decoded, config)
    }

    func testNewModulesStartWithFullNames() {
        let config = PCOModuleConfig.rundownDefault()
        XCTAssertEqual(config.rundownLeaderStyle, .fullName)
        XCTAssertTrue(config.rundownLeaderShowsPhotoWithName)
        XCTAssertEqual(config.rundownLeaderPhotoSource, .planningCenter)
    }

    func testLeaderSettingsAreSavedAndLoaded() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.rundownLeaderStyle = .photo
        config.rundownLeaderShowsPhotoWithName = false
        config.rundownLeaderPhotoSource = .localThenPlanningCenter

        let data = try JSONEncoder().encode(config)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["rundownLeaderStyle"] as? String, "photo")
        XCTAssertEqual(object["rundownLeaderShowsPhotoWithName"] as? Bool, false)
        XCTAssertEqual(object["rundownLeaderPhotoSource"] as? String, "localThenPlanningCenter")

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: data)
        XCTAssertEqual(decoded, config)
    }

    func testUnknownLeaderValuesFallBackWithoutLosingTheModule() throws {
        var config = PCOModuleConfig.rundownDefault()
        config.showRundownLeaderColumn = true
        config.showRundownKeyColumn = false
        let data = try JSONEncoder().encode(config)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["rundownLeaderStyle"] = "nicknameFromANewerVersion"
        object["rundownLeaderPhotoSource"] = "somewhereNew"
        object["rundownLeaderShowsPhotoWithName"] = "not a bool"
        let future = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(PCOModuleConfig.self, from: future)

        XCTAssertEqual(decoded.rundownLeaderStyle, .fullName)
        XCTAssertEqual(decoded.rundownLeaderPhotoSource, .planningCenter)
        XCTAssertTrue(decoded.rundownLeaderShowsPhotoWithName)
        XCTAssertTrue(decoded.showRundownLeaderColumn)
        XCTAssertFalse(decoded.showRundownKeyColumn)
    }

    func testFootnoteMentionsPhotoSourceOnlyWhenPhotosShow() {
        var config = PCOModuleConfig.rundownDefault()
        config.rundownLeaderStyle = .initials
        XCTAssertFalse(PCOModuleSettingsInspector.leaderStyleFootnote(for: config).contains("Photo folder"))
        config.rundownLeaderStyle = .photo
        XCTAssertTrue(PCOModuleSettingsInspector.leaderStyleFootnote(for: config).contains("Photo folder"))
        config.rundownLeaderStyle = .firstName
        config.rundownLeaderShowsPhotoWithName = false
        XCTAssertFalse(PCOModuleSettingsInspector.leaderStyleFootnote(for: config).contains("Photo folder"))
    }
}
