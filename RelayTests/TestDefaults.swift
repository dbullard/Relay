import Foundation
import XCTest

/// Throwaway `UserDefaults` suites for tests, kept out of ~/Library/Preferences.
///
/// A suite named `Foo` lives in ~/Library/Preferences/Foo.plist, and macOS keeps that file
/// even after `removePersistentDomain(forName:)` empties it; deleting the file doesn't help
/// either, because the preferences service writes it back afterwards. So every test run
/// used to leave one empty plist per test there, thousands over time. A suite named with an
/// absolute path is stored at that path instead, so these suites live in a temporary folder
/// that `TestSettingsGuard` deletes when the run ends.
enum TestDefaults {
    static let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent("RelayTestDefaults", isDirectory: true)

    /// A new, unused suite name: `<temporary folder>/<prefix>.<UUID>`.
    static func suiteName(_ prefix: String) -> String {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(prefix).\(UUID().uuidString)").path
    }

    /// A new, empty suite, removed when the test ends.
    static func make(_ prefix: String, in testCase: XCTestCase) -> UserDefaults {
        let name = suiteName(prefix)
        testCase.addTeardownBlock { remove(name) }
        return UserDefaults(suiteName: name)!
    }

    /// Empties the suite and deletes its file.
    static func remove(_ name: String) {
        UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        CFPreferencesAppSynchronize(name as CFString)
        try? FileManager.default.removeItem(atPath: name + ".plist")
    }
}
