import XCTest
@testable import Relay

final class SharedValueStoreTests: XCTestCase {
    func testGeneratedNameAndTokenAreStable() {
        let value = SharedValue(
            name: "ULXD Rack 1 CH 2 Battery",
            binding: .shure(deviceID: UUID(), channel: 2, field: .batteryPercent)
        )

        XCTAssertEqual(value.name, "ulxd_rack_1_ch_2_battery")
        XCTAssertEqual(value.token, "#{ulxd_rack_1_ch_2_battery}")
    }

    func testLargeNumberDisplayDoesNotOverflowIntegerConversion() {
        let payload = SharedValuePayload.number(1e30)
        XCTAssertFalse(payload.displayValue.isEmpty)
    }

    func testDisconnectedValueRetainsLastKnownDisplayValue() {
        var value = SharedValue(name: "pastor_battery", binding: .manual)
        value.apply(payload: .number(64), at: Date(timeIntervalSince1970: 1))
        value.markDisconnected()

        XCTAssertEqual(value.payload, .number(64))
        XCTAssertEqual(value.displayValue, "64")
        XCTAssertEqual(value.status, .disconnected)
    }

    func testEquivalentNumberUpdateDoesNotChangeValue() {
        var value = SharedValue(name: "pastor_battery", binding: .manual)
        XCTAssertTrue(value.apply(payload: .number(64), at: Date(timeIntervalSince1970: 1)))
        XCTAssertTrue(value.apply(payload: .number(64.0), at: Date(timeIntervalSince1970: 2)))
        XCTAssertEqual(value.lastUpdatedAt, Date(timeIntervalSince1970: 2))
        XCTAssertEqual(value.payload, .number(64))
    }

    func testSameValueRestoresLiveStatusAfterDisconnect() {
        var value = SharedValue(name: "pastor_battery", binding: .manual)
        value.apply(payload: .number(64), at: Date(timeIntervalSince1970: 1))
        value.markDisconnected()
        XCTAssertTrue(value.apply(payload: .number(64), at: Date(timeIntervalSince1970: 2)))
        XCTAssertEqual(value.status, .live)
    }

    func testManualValueCanBeSetButSourceBoundValueCannot() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let manual = try await registry.create(name: "event_name", binding: .manual)
        let wireless = try await registry.create(name: "battery", binding: .shure(deviceID: UUID(), channel: 1, field: .batteryPercent))

        let manualChanged = await registry.setManualValue(id: manual.id, payload: .text("Sunday Service"))
        let updatedManual = await registry.value(id: manual.id)
        let wirelessChanged = await registry.setManualValue(id: wireless.id, payload: .text("wrong"))
        XCTAssertTrue(manualChanged)
        XCTAssertEqual(updatedManual?.payload, .text("Sunday Service"))
        XCTAssertFalse(wirelessChanged)
    }

    func testNewValueIsNeverReceived() {
        let value = SharedValue(name: "new_battery", binding: .manual)

        XCTAssertNil(value.payload)
        XCTAssertEqual(value.status, .neverReceived)
    }

    func testRegistryRejectsDuplicateNormalizedName() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        _ = try await registry.create(name: "Pastor Battery", binding: .manual)

        do {
            _ = try await registry.create(name: "pastor_battery", binding: .manual)
            XCTFail("Expected duplicate name validation to fail")
        } catch let error as SharedValueValidationError {
            XCTAssertEqual(error, .duplicateName("pastor_battery"))
        }
    }

    func testRegistryPersistsLastKnownDisconnectedValue() async throws {
        let storage = InMemorySharedValueStorage()
        let registry = SharedValueRegistry(storage: storage)
        let value = try await registry.create(name: "pastor_battery", binding: .manual)
        _ = await registry.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 1))
        await registry.markDisconnected(binding: .manual)
        await registry.persistNow()

        let restored = SharedValueRegistry(storage: storage)
        await restored.load()
        let loaded = await restored.value(named: "pastor_battery")
        XCTAssertEqual(loaded?.payload, .number(64))
        XCTAssertEqual(loaded?.status, .disconnected)
    }

    func testRegistrySnapshotExposesExplicitBindingsOnly() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        _ = try await registry.create(name: "pastor_battery", binding: .shure(deviceID: UUID(), channel: 2, field: .batteryPercent))

        let snapshot = await registry.snapshot()
        let bindings = await registry.bindings()
        XCTAssertEqual(snapshot.values.count, 1)
        XCTAssertEqual(bindings.count, 1)
    }

    func testOSCValueBecomesStaleAfterNoPackets() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let value = try await registry.create(name: "cue", binding: .osc(address: "/cue", payloadType: .text))
        _ = await registry.update(id: value.id, payload: .text("Opening"), at: Date(timeIntervalSince1970: 1))
        let changed = await registry.markStaleOSCValues(now: Date(timeIntervalSince1970: 32), timeout: 30)
        let stale = await registry.value(id: value.id)
        XCTAssertTrue(changed)
        XCTAssertEqual(stale?.status, .stale)
        XCTAssertEqual(stale?.payload, .text("Opening"))
    }

    func testSnapshotStaysNameSortedAcrossAddsAndDeletes() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let charlie = try await registry.create(name: "charlie", binding: .manual)
        _ = try await registry.create(name: "alpha", binding: .manual)
        var names = await registry.snapshot().values.map(\.name)
        XCTAssertEqual(names, ["alpha", "charlie"])

        _ = try await registry.create(name: "bravo", binding: .manual)
        names = await registry.snapshot().values.map(\.name)
        XCTAssertEqual(names, ["alpha", "bravo", "charlie"])

        // Same count after a delete and an add: the cached order must still be rebuilt.
        _ = await registry.delete(id: charlie.id)
        _ = try await registry.create(name: "aardvark", binding: .manual)
        names = await registry.snapshot().values.map(\.name)
        XCTAssertEqual(names, ["aardvark", "alpha", "bravo"])
    }

    func testIndexesFollowValuesAddedAfterTheFirstRefresh() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        // Build the OSC and system-key indexes while they're empty.
        _ = await registry.markStaleOSCValues(now: Date(timeIntervalSince1970: 0), timeout: 30)
        _ = await registry.syncCatalog([], at: Date(timeIntervalSince1970: 0))

        let cue = try await registry.create(name: "cue", binding: .osc(address: "/cue", payloadType: .text))
        _ = await registry.update(id: cue.id, payload: .text("Opening"), at: Date(timeIntervalSince1970: 1))
        let oscChanged = await registry.markStaleOSCValues(now: Date(timeIntervalSince1970: 32), timeout: 30)
        let staleCue = await registry.value(id: cue.id)
        XCTAssertTrue(oscChanged)
        XCTAssertEqual(staleCue?.status, .stale)

        let observation = SharedValueCatalogObservation(key: "clock:time", name: "clock_time", payload: .text("10:00"))
        _ = await registry.syncCatalog([observation], at: Date(timeIntervalSince1970: 2))
        _ = await registry.syncCatalog([observation], at: Date(timeIntervalSince1970: 3))
        let clocks = await registry.snapshot().values.filter { $0.binding == .system(key: "clock:time") }
        XCTAssertEqual(clocks.count, 1, "a second pass must find the value the first pass created")

        let goneChanged = await registry.syncCatalog([], at: Date(timeIntervalSince1970: 4))
        let clock = await registry.value(id: clocks[0].id)
        XCTAssertTrue(goneChanged)
        XCTAssertEqual(clock?.status, .stale)
    }

    func testUnchangedStableCatalogIsNotReappliedEachPass() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let roster = SharedValueCatalogObservation(key: "roster:a", name: "roster_a", payload: .text("Sam"))
        let clock1 = SharedValueCatalogObservation(key: "clock:time", name: "clock_time", payload: .text("10:00:01"))
        let clock2 = SharedValueCatalogObservation(key: "clock:time", name: "clock_time", payload: .text("10:00:05"))

        _ = await registry.syncCatalog([clock1], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 1))
        // Same generation, stable list left out entirely: the roster value must neither be
        // re-applied (its timestamp stays) nor go stale for lack of an observation.
        _ = await registry.syncCatalog([clock2], stable: [], stableGeneration: 1, at: Date(timeIntervalSince1970: 5))
        let values = await registry.snapshot().values
        let rosterValue = values.first { $0.binding == .system(key: "roster:a") }
        let clockValue = values.first { $0.binding == .system(key: "clock:time") }
        XCTAssertEqual(rosterValue?.status, .live)
        XCTAssertEqual(rosterValue?.lastUpdatedAt, Date(timeIntervalSince1970: 1))
        XCTAssertEqual(clockValue?.payload, .text("10:00:05"))

        // A new generation is applied: a changed roster cell shows up, a removed one goes stale.
        let renamed = SharedValueCatalogObservation(key: "roster:b", name: "roster_b", payload: .text("Alex"))
        _ = await registry.syncCatalog([clock2], stable: [renamed], stableGeneration: 2, at: Date(timeIntervalSince1970: 6))
        let after = await registry.snapshot().values
        XCTAssertEqual(after.first { $0.binding == .system(key: "roster:a") }?.status, .stale)
        XCTAssertEqual(after.first { $0.binding == .system(key: "roster:b") }?.payload, .text("Alex"))
    }

    func testStableCatalogValueRemovedElsewhereComesBack() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let roster = SharedValueCatalogObservation(key: "roster:a", name: "roster_a", payload: .text("Sam"))
        _ = await registry.syncCatalog([], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 1))
        let id = await registry.snapshot().values.first { $0.binding == .system(key: "roster:a") }?.id
        _ = await registry.delete(id: try XCTUnwrap(id))

        // Same generation, but the values changed underneath: the stable list is applied again.
        _ = await registry.syncCatalog([], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 2))
        let restored = await registry.snapshot().values.first { $0.binding == .system(key: "roster:a") }
        XCTAssertEqual(restored?.payload, .text("Sam"))
    }

    func testValuesCreatedByLiveObservationsDontForceStableReapply() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let roster = SharedValueCatalogObservation(key: "roster:a", name: "roster_a", payload: .text("Sam"))
        _ = await registry.syncCatalog([], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 1))
        let transcript = SharedValueCatalogObservation(key: "transcription:x:text", name: "transcription_text", payload: .text("Hi"))
        _ = await registry.syncCatalog([transcript], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 5))
        _ = await registry.syncCatalog([transcript], stable: [roster], stableGeneration: 1, at: Date(timeIntervalSince1970: 9))
        let rosterValue = await registry.snapshot().values.first { $0.binding == .system(key: "roster:a") }
        XCTAssertEqual(rosterValue?.lastUpdatedAt, Date(timeIntervalSince1970: 1))
    }

    func testRestoredSourceValueStartsStaleUntilNewReceipt() async throws {
        let storage = InMemorySharedValueStorage()
        let original = SharedValueRegistry(storage: storage)
        let value = try await original.create(name: "cue", binding: .osc(address: "/cue", payloadType: .text))
        _ = await original.update(id: value.id, payload: .text("Opening"))
        await original.persistNow()

        let restored = SharedValueRegistry(storage: storage)
        await restored.load()
        let loaded = await restored.value(id: value.id)
        XCTAssertEqual(loaded?.status, .stale)
    }

    func testPinningSameSourceTwiceDoesNotCreateDuplicateVariables() async {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let binding = SharedValueBinding.osc(address: "/mic/battery", payloadType: .number)
        let first = await registry.createSuggested(baseName: "mic_battery", binding: binding)
        let second = await registry.createSuggested(baseName: "mic_battery", binding: binding)
        let snapshot = await registry.snapshot()
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(snapshot.values.count, 1)
    }

    @MainActor
    func testReopeningVariablesDoesNotReplaceNewerInMemoryValue() async throws {
        let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
        await store.load()
        let value = try await store.create(name: "cue", binding: .osc(address: "/cue", payloadType: .text))
        _ = await store.update(id: value.id, payload: .text("Opening"))

        await store.load()

        XCTAssertEqual(store.snapshot.values.first?.payload, .text("Opening"))
    }
}

final class FileSharedValueStorageTests: XCTestCase {
    private var directory: URL!
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FileSharedValueStorageTests-\(UUID().uuidString)", isDirectory: true)
        suiteName = "FileSharedValueStorageTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private var fileURL: URL { directory.appendingPathComponent("SharedValues.json") }

    func testThisTestRunDoesNotUseTheRealValuesFile() throws {
        // Runs in the copy of Relay hosting these tests: the shared store's default file.
        let url = try XCTUnwrap(FileSharedValueStorage.defaultFileURL())
        XCTAssertTrue(url.path.hasPrefix(FileSharedValueStorage.testRunFolder.path), url.path)
        XCTAssertFalse(url.path.contains("Application Support"), url.path)
    }

    func testOutsideATestRunTheValuesFileIsInApplicationSupport() throws {
        let url = try XCTUnwrap(FileSharedValueStorage.defaultFileURL(environment: [:]))
        XCTAssertTrue(url.path.hasSuffix("Application Support/Relay/SharedValues.json"), url.path)
    }

    func testTestHostIsRecognizedFromXcodesEnvironment() {
        XCTAssertFalse(FileSharedValueStorage.isTestHost(environment: ["HOME": "/Users/someone"]))
        XCTAssertTrue(FileSharedValueStorage.isTestHost(environment: ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]))
    }

    func testSaveThenLoadRoundTrips() async {
        let storage = FileSharedValueStorage(fileURL: fileURL, defaults: defaults)
        await storage.save(Data("one".utf8))
        let reloaded = FileSharedValueStorage(fileURL: fileURL, defaults: defaults)
        let loaded = await reloaded.load()
        XCTAssertEqual(loaded, Data("one".utf8))
    }

    func testLegacyDefaultsValueIsMovedIntoTheFile() async {
        defaults.set(Data("legacy".utf8), forKey: FileSharedValueStorage.legacyDefaultsKey)
        let storage = FileSharedValueStorage(fileURL: fileURL, defaults: defaults)

        let loaded = await storage.load()

        XCTAssertEqual(loaded, Data("legacy".utf8))
        XCTAssertNil(defaults.data(forKey: FileSharedValueStorage.legacyDefaultsKey))
        XCTAssertEqual(try? Data(contentsOf: fileURL), Data("legacy".utf8))
    }

    func testLegacyDefaultsValueWinsOverAnExistingFile() async {
        // An import from the previous Relay writes the legacy key even after the file exists.
        let storage = FileSharedValueStorage(fileURL: fileURL, defaults: defaults)
        await storage.save(Data("file".utf8))
        defaults.set(Data("imported".utf8), forKey: FileSharedValueStorage.legacyDefaultsKey)

        let loaded = await FileSharedValueStorage(fileURL: fileURL, defaults: defaults).load()

        XCTAssertEqual(loaded, Data("imported".utf8))
        XCTAssertEqual(try? Data(contentsOf: fileURL), Data("imported".utf8))
    }

    func testSavingDoesNotWriteUserDefaults() async {
        let storage = FileSharedValueStorage(fileURL: fileURL, defaults: defaults)
        await storage.save(Data("value".utf8))
        XCTAssertNil(defaults.data(forKey: FileSharedValueStorage.legacyDefaultsKey))
    }
}

@MainActor
final class SharedValueSnapshotPublishTests: XCTestCase {
    func testRegistryReportsNothingWhenNothingChanged() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let value = try await registry.create(name: "battery", binding: .manual)
        _ = await registry.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 100))
        let first = await registry.takeChange(includingTimestampOnly: false)
        XCTAssertEqual(first?.contentChanged, true)
        let again = await registry.takeChange(includingTimestampOnly: true)
        XCTAssertNil(again, "nothing changed since the last change was taken")
    }

    func testTimestampOnlyChangeWaitsUntilAskedFor() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let value = try await registry.create(name: "battery", binding: .manual)
        _ = await registry.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 100))
        _ = await registry.takeChange(includingTimestampOnly: false)

        // Same payload a few seconds later: only `lastUpdatedAt` moves.
        _ = await registry.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 103))
        let withheld = await registry.takeChange(includingTimestampOnly: false)
        XCTAssertNil(withheld)
        let timestamps = await registry.takeChange(includingTimestampOnly: true)
        XCTAssertEqual(timestamps?.contentChanged, false)
        XCTAssertEqual(timestamps?.snapshot.values.first?.lastUpdatedAt, Date(timeIntervalSince1970: 103))

        _ = await registry.update(id: value.id, payload: .number(65), at: Date(timeIntervalSince1970: 104))
        let content = await registry.takeChange(includingTimestampOnly: false)
        XCTAssertEqual(content?.contentChanged, true)
        XCTAssertGreaterThan(content?.sequence ?? 0, timestamps?.sequence ?? 0)
    }

    func testStatusChangeCountsAsContent() async throws {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let value = try await registry.create(name: "cue", binding: .osc(address: "/cue", payloadType: .text))
        _ = await registry.update(id: value.id, payload: .text("Opening"), at: Date(timeIntervalSince1970: 1))
        _ = await registry.takeChange(includingTimestampOnly: true)
        _ = await registry.markStaleOSCValues(now: Date(timeIntervalSince1970: 32), timeout: 30)
        let change = await registry.takeChange(includingTimestampOnly: false)
        XCTAssertEqual(change?.contentChanged, true)
        XCTAssertEqual(change?.snapshot.values.first?.status, .stale)
    }

    func testMembershipGenerationMovesOnlyWhenValuesAreAddedOrRemoved() async throws {
        let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
        let start = store.membershipGeneration
        let value = try await store.create(name: "battery", binding: .manual)
        let afterCreate = store.membershipGeneration
        XCTAssertNotEqual(afterCreate, start)

        _ = await store.setManualValue(id: value.id, payload: .number(5))
        XCTAssertEqual(store.membershipGeneration, afterCreate, "a new payload isn't a membership change")

        await store.delete(id: value.id)
        XCTAssertNotEqual(store.membershipGeneration, afterCreate)
    }

    func testRepeatedUnchangedValueIsNotRepublishedButNewValueIs() async throws {
        let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
        let value = try await store.create(name: "battery", binding: .manual)
        _ = await store.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 100))
        // First timestamp-only refresh may publish; the next one within the interval must not.
        _ = await store.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 102))
        let afterFirstRefresh = store.snapshot.values.first?.lastUpdatedAt
        _ = await store.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 104))
        XCTAssertEqual(store.snapshot.values.first?.lastUpdatedAt, afterFirstRefresh)

        _ = await store.update(id: value.id, payload: .number(65), at: Date(timeIntervalSince1970: 105))
        XCTAssertEqual(store.snapshot.values.first?.payload, .number(65))
        XCTAssertEqual(store.snapshot.values.first?.lastUpdatedAt, Date(timeIntervalSince1970: 105))
    }
}

@MainActor
final class SharedValueCellTests: XCTestCase {
    func testValueNamedFollowsPayloadChangesAndAppearsWhenCreated() async throws {
        let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
        XCTAssertNil(store.value(named: "battery"))

        let value = try await store.create(name: "battery", binding: .manual)
        XCTAssertEqual(store.value(named: "battery")?.id, value.id)

        _ = await store.update(id: value.id, payload: .number(64), at: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(store.value(named: "battery")?.payload, .number(64))

        await store.delete(id: value.id)
        XCTAssertNil(store.value(named: "battery"))
    }
}

@MainActor
final class SharedValueObservationScopeTests: XCTestCase {
    private func makeStore() async throws -> (SharedValueStore, SharedValue, SharedValue) {
        let store = SharedValueStore(registry: SharedValueRegistry(storage: InMemorySharedValueStorage()))
        let clock = try await store.create(name: "clock_local_time", binding: .manual)
        let weekday = try await store.create(name: "clock_weekday", binding: .manual)
        _ = await store.update(id: clock.id, payload: .text("10:00:00"), at: Date(timeIntervalSince1970: 1))
        _ = await store.update(id: weekday.id, payload: .text("Monday"), at: Date(timeIntervalSince1970: 1))
        return (store, clock, weekday)
    }

    func testReadingOneTokenIsNotNotifiedByOtherValueChanges() async throws {
        let (store, clock, weekday) = try await makeStore()
        let resolver = SharedValueResolver(store: store)

        var notified = false
        withObservationTracking {
            _ = resolver.resolveText(token: "#clock_weekday")
        } onChange: {
            notified = true
        }

        _ = await store.update(id: clock.id, payload: .text("10:00:01"), at: Date(timeIntervalSince1970: 2))
        XCTAssertFalse(notified, "a weekday reader must not re-render when the clock ticks")

        _ = await store.update(id: weekday.id, payload: .text("Tuesday"), at: Date(timeIntervalSince1970: 3))
        XCTAssertTrue(notified, "a weekday reader must update when the weekday changes")
    }
}
