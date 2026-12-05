import XCTest

final class TestDefaultsTests: XCTestCase {
    func testSuitesLiveInTheTemporaryFolderNotPreferences() {
        let name = TestDefaults.suiteName("TestDefaultsTests")
        let defaults = UserDefaults(suiteName: name)!
        defaults.set("value", forKey: "key")
        CFPreferencesAppSynchronize(name as CFString)

        XCTAssertTrue(name.hasPrefix(TestDefaults.folder.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: name + ".plist"))
        let preferences = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Preferences", isDirectory: true)
        let fileName = (name as NSString).lastPathComponent + ".plist"
        XCTAssertFalse(FileManager.default.fileExists(atPath: preferences.appendingPathComponent(fileName).path))

        TestDefaults.remove(name)

        XCTAssertFalse(FileManager.default.fileExists(atPath: name + ".plist"))
        XCTAssertNil(UserDefaults(suiteName: name)?.string(forKey: "key"))
    }
}
