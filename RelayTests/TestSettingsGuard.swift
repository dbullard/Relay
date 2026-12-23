import Foundation
import XCTest
@testable import Relay

/// Loaded as the test bundle's principal class (`NSPrincipalClass` in the RelayTests
/// build settings), before any test runs.
///
/// Unit tests run inside a copy of Relay that shares the real app's `UserDefaults`
/// domain (`app.relay.Relay`). Several tests remove or overwrite keys there (LAN paired
/// devices and pairing code, transcription inputs, SPL logging), which used to wipe the
/// developer's real settings whenever the suite ran. This snapshots the whole domain
/// before the first test changes it and puts it back when the run finishes, so nothing a
/// test writes survives the run.
///
/// Tests run in parallel, in several copies of Relay at once, all sharing the domain. So
/// the copies keep one ledger on disk (`TestSettingsLedger`): the first copy to start
/// saves the snapshot, and the last to finish restores it. Each copy taking and restoring
/// its own snapshot let one that started after another had written test data restore
/// that data at the end.
///
/// The values file is kept apart differently: in a test run `FileSharedValueStorage` uses
/// a temporary file per process (`testRunFolder`), which this removes at the end.
/// Tests' own throwaway settings suites (`TestDefaults`) live in a temporary folder that
/// this also removes at the end.
///
/// Limits: a real copy of Relay running at the same time can see the temporary values
/// while tests run. A run that crashes leaves the ledger behind; the next run restores
/// its snapshot before starting.
final class TestSettingsGuard: NSObject, XCTestObservation {
    private let domainName: String
    private let ledgerURL: URL
    private let lockURL: URL
    /// Held for the whole run when Relay isn't the host. macOS lets timers in a plain command-line
    /// tool run late, which a foreground app doesn't see, and tests that time short waits then fail.
    private let onTimeActivity: NSObjectProtocol?

    override init() {
        let appBundle = Bundle(for: AIAccessController.self)
        onTimeActivity = Bundle.main.bundleURL == appBundle.bundleURL ? nil : ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Tests that time short waits")
        domainName = Bundle.main.bundleIdentifier ?? "app.relay.Relay"
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("RelayTestSettingsGuard", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ledgerURL = folder.appendingPathComponent("\(domainName).ledger.plist")
        lockURL = folder.appendingPathComponent("\(domainName).lock")
        super.init()

        withLock {
            let joined = TestSettingsLedger.joining(
                readLedger(), processID: getpid(), isAlive: Self.isAlive, currentDomain: currentDomain)
            if let leftOver = joined.restoreFirst { restore(leftOver) }
            writeLedger(joined.ledger)
        }
        XCTestObservationCenter.shared.addTestObserver(self)
    }

    func testBundleDidFinish(_ testBundle: Bundle) {
        withLock {
            guard let ledger = readLedger() else { return }
            let left = TestSettingsLedger.leaving(ledger, processID: getpid(), isAlive: Self.isAlive)
            if let snapshot = left.restore {
                restore(snapshot)
                // Last one out: the test processes' private values files go too.
                try? FileManager.default.removeItem(at: FileSharedValueStorage.testRunFolder)
                try? FileManager.default.removeItem(at: TestDefaults.folder)
            }
            writeLedger(left.ledger)
        }
    }

    // MARK: - Domain

    private func currentDomain() -> TestSettingsLedger.Snapshot {
        let domain = UserDefaults.standard.persistentDomain(forName: domainName)
        let data = domain.flatMap { try? PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
        return TestSettingsLedger.Snapshot(domain: data)
    }

    private func restore(_ snapshot: TestSettingsLedger.Snapshot) {
        let defaults = UserDefaults.standard
        if let data = snapshot.domain,
           let domain = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            defaults.setPersistentDomain(domain, forName: domainName)
        } else {
            defaults.removePersistentDomain(forName: domainName)
        }
        defaults.synchronize()
    }

    // MARK: - Ledger file

    private func readLedger() -> TestSettingsLedger? {
        guard let data = try? Data(contentsOf: ledgerURL) else { return nil }
        return try? PropertyListDecoder().decode(TestSettingsLedger.self, from: data)
    }

    private func writeLedger(_ ledger: TestSettingsLedger?) {
        guard let ledger else {
            try? FileManager.default.removeItem(at: ledgerURL)
            return
        }
        if let data = try? PropertyListEncoder().encode(ledger) {
            try? data.write(to: ledgerURL, options: .atomic)
        }
    }

    /// Runs `body` while holding an exclusive lock shared by every copy of Relay running tests.
    private func withLock(_ body: () -> Void) {
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard descriptor >= 0 else { body(); return }
        defer { close(descriptor) }
        flock(descriptor, LOCK_EX)
        defer { flock(descriptor, LOCK_UN) }
        body()
    }

    private static func isAlive(_ processID: Int32) -> Bool {
        kill(processID, 0) == 0 || errno == EPERM
    }
}

/// Which test processes are running, and the settings as they were before the first of
/// them started. Kept on disk by `TestSettingsGuard`; pure so it can be tested.
struct TestSettingsLedger: Codable, Equatable {
    struct Snapshot: Codable, Equatable {
        /// The domain as a property list, or nil when it didn't exist.
        var domain: Data?
    }

    var processIDs: [Int32]
    var snapshot: Snapshot

    /// A test process starting. With no ledger, or one whose processes have all gone (a
    /// run that crashed before restoring), it takes the snapshot; in the second case it
    /// first restores the snapshot the crashed run left.
    static func joining(
        _ ledger: TestSettingsLedger?,
        processID: Int32,
        isAlive: (Int32) -> Bool,
        currentDomain: () -> Snapshot
    ) -> (ledger: TestSettingsLedger, restoreFirst: Snapshot?) {
        let running = ledger?.processIDs.filter { $0 != processID && isAlive($0) } ?? []
        if let ledger, !running.isEmpty {
            return (TestSettingsLedger(processIDs: running + [processID], snapshot: ledger.snapshot), nil)
        }
        if let ledger {
            return (TestSettingsLedger(processIDs: [processID], snapshot: ledger.snapshot), ledger.snapshot)
        }
        return (TestSettingsLedger(processIDs: [processID], snapshot: currentDomain()), nil)
    }

    /// A test process finishing. The last one out restores the snapshot and removes the ledger.
    static func leaving(
        _ ledger: TestSettingsLedger,
        processID: Int32,
        isAlive: (Int32) -> Bool
    ) -> (ledger: TestSettingsLedger?, restore: Snapshot?) {
        let running = ledger.processIDs.filter { $0 != processID && isAlive($0) }
        if running.isEmpty { return (nil, ledger.snapshot) }
        return (TestSettingsLedger(processIDs: running, snapshot: ledger.snapshot), nil)
    }
}
