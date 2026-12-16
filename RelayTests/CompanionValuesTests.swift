import Combine
import XCTest
@testable import Relay

@MainActor
final class CompanionValuesTests: XCTestCase {
    private lazy var defaults = TestDefaults.make("CompanionValues", in: self)
    private lazy var store = CompanionProfilesStore(defaults: defaults)
    private let program = CompanionVariable.connection(label: "atem", name: "pgm1_input")
    private let message = CompanionVariable.custom(name: "stage_msg")

    private func profile(_ name: String = "Booth", reading values: [CompanionVariable]) -> CompanionProfile {
        CompanionProfile(name: name, endpoint: CompanionEndpoint(host: "192.0.2.10"), watchedValues: values)
    }

    private func monitor(_ stub: CompanionTestStub, _ profile: CompanionProfile) -> CompanionMonitor {
        store.profiles = [profile]
        return CompanionMonitor(store: store, client: stub.client)
    }

    /// Waits for the monitor's own loop, which runs as a separate task.
    private func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: Naming a value

    func testAcceptsAVariableAsCompanionShowsIt() {
        XCTAssertEqual(CompanionVariable(userInput: " $(atem:pgm1_input) "), program)
        XCTAssertEqual(CompanionVariable(userInput: "atem:pgm1_input"), program)
        XCTAssertEqual(CompanionVariable(userInput: "$(custom:stage_msg)"), message)
        XCTAssertEqual(CompanionVariable(userInput: "$(atem:a:b)"), .connection(label: "atem", name: "a:b"))
        for text in ["", "pgm1_input", "$(atem:)", "$(:pgm1_input)", "$()", "$(atem:x) $(atem:y)"] {
            XCTAssertNil(CompanionVariable(userInput: text), text)
        }
        for variable in [program, message] { XCTAssertEqual(CompanionVariable(userInput: variable.token), variable) }
    }

    func testAddingAValue() {
        var booth = profile(reading: [])
        XCTAssertNil(booth.addWatchedValue("$(atem:pgm1_input)"))
        XCTAssertEqual(booth.watchedValues, [program])
        XCTAssertEqual(booth.addWatchedValue("atem:pgm1_input"), "Relay already reads $(atem:pgm1_input).")
        XCTAssertEqual(booth.addWatchedValue("pgm1_input"),
                       "Enter the variable as Companion shows it, for example $(atem:pgm1_input).")
        XCTAssertEqual(booth.watchedValues, [program])
    }

    func testStopsAtFortyValues() {
        var booth = profile(reading: (1...39).map { .custom(name: "v\($0)") })
        XCTAssertNil(booth.addWatchedValue("$(custom:v40)"))
        XCTAssertEqual(booth.addWatchedValue("$(custom:v41)"), "Relay reads up to 40 values from each Companion.")
        XCTAssertEqual(booth.watchedValues.count, 40)
    }

    func testAReadingThatTimesOutDoesNotMentionAPress() {
        XCTAssertEqual(CompanionError.noAnswer.readingDescription, "Companion didn't answer within 2 seconds.")
        XCTAssertEqual(CompanionError.remoteControlOff.readingDescription, CompanionError.remoteControlOff.localizedDescription)
    }

    // MARK: Parsing

    func testParsing() {
        XCTAssertEqual(CompanionValueParser.payload(from: "12"), .number(12))
        XCTAssertEqual(CompanionValueParser.payload(from: "-3.5"), .number(-3.5))
        XCTAssertEqual(CompanionValueParser.payload(from: "true"), .boolean(true))
        XCTAssertEqual(CompanionValueParser.payload(from: "false"), .boolean(false))
        for text in ["007", "00:10", "1e5", "", "Cam 1", "{\"a\":1}", "1.50", "-0", "+5", " 5", "nan", "True", "12345678901234567890"] {
            XCTAssertEqual(CompanionValueParser.payload(from: text), .text(text))
        }
    }

    // MARK: Reading

    func testReadsDeviceAndCustomVariables() async {
        let stub = CompanionTestStub { request in (200, request.url!.path.contains("custom-variable") ? "Welcome" : "3") }
        let booth = profile(reading: [program, message])
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id], CompanionReading(
            link: .connected, values: [program: .number(3), message: .text("Welcome")], missing: []))
        XCTAssertEqual(Set(stub.paths), ["/api/variable/atem/pgm1_input/value", "/api/custom-variable/stage_msg/value"])
        XCTAssertTrue(stub.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testOneMissingVariableDoesNotStopTheOthers() async {
        let stub = CompanionTestStub { request in request.url!.path.contains("atem") ? (404, "Not found") : (200, "Welcome") }
        let booth = profile(reading: [program, message])
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id], CompanionReading(
            link: .connected, values: [message: .text("Welcome")], missing: [program]))
    }

    func testAVariableRemovedInCompanionLosesItsOldValue() async {
        let gone = Flag()
        let stub = CompanionTestStub { _ in gone.isOn ? (404, "Not found") : (200, "3") }
        let booth = profile(reading: [program])
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        gone.isOn = true
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id], CompanionReading(link: .connected, values: [:], missing: [program]))
        gone.isOn = false
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id], CompanionReading(link: .connected, values: [program: .number(3)], missing: []))
    }

    func testLastValueIsKeptWhenCompanionStopsAnswering() async {
        let frozen = Flag()
        let stub = CompanionTestStub { _ in
            if frozen.isOn { throw URLError(.timedOut) }
            return (200, "3")
        }
        let booth = profile(reading: [program])
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        frozen.isOn = true
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id], CompanionReading(
            link: .failed(.noAnswer), values: [program: .number(3)], missing: []))
    }

    func testAFailedPassStopsAfterTheFirstTimeout() async {
        let stub = CompanionTestStub(throwing: .timedOut)
        let booth = profile(reading: (1...40).map { .custom(name: "v\($0)") })
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id]?.link, .failed(.noAnswer))
        XCTAssertLessThanOrEqual(stub.requests.count, 4)
    }

    func testReadsAllFortyValues() async {
        let stub = CompanionTestStub { request in (200, request.url!.pathComponents[3]) }
        let booth = profile(reading: (1...40).map { .custom(name: "v\($0)") })
        let monitor = monitor(stub, booth)
        await monitor.readOnce(booth)
        XCTAssertEqual(monitor.readings[booth.id]?.values.count, 40)
        XCTAssertEqual(monitor.readings[booth.id]?.values[.custom(name: "v37")], .text("v37"))
    }

    func testUnchangedReadingIsNotPublishedAgain() async {
        let booth = profile(reading: [program])
        let monitor = monitor(CompanionTestStub(status: 200, body: "3"), booth)
        var published = 0
        let watching = monitor.$readings.dropFirst().sink { _ in published += 1 }
        await monitor.readOnce(booth)
        await monitor.readOnce(booth)
        XCTAssertEqual(published, 1)
        watching.cancel()
    }

    // MARK: The loop

    func testReadsOnItsOwnAndStopsWhenTurnedOff() async {
        let stub = CompanionTestStub(status: 200, body: "3")
        let booth = profile(reading: [program])
        let monitor = monitor(stub, booth)
        monitor.start()
        await wait { monitor.readings[booth.id]?.link == .connected }
        XCTAssertEqual(monitor.readings[booth.id]?.values, [program: .number(3)])

        store.profiles[0].isEnabled = false
        XCTAssertNil(monitor.readings[booth.id])
        let asked = stub.requests.count
        try? await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(stub.requests.count, asked)
    }

    func testWithoutChosenValuesOnlyTheDevicesAreAskedFor() async {
        let stub = CompanionTestStub(status: 200, body: "[]")
        let monitor = monitor(stub, profile(reading: []))
        monitor.start()
        await wait { !monitor.readings.isEmpty }
        XCTAssertEqual(stub.paths, ["/api/connections"])
        monitor.stop()
    }

    func testANewAddressDropsTheOldReading() async {
        let stub = CompanionTestStub { request in
            if request.url!.host == "192.0.2.11" { throw URLError(.cannotConnectToHost) }
            return (200, "3")
        }
        let booth = profile(reading: [program])
        let monitor = monitor(stub, booth)
        monitor.start()
        await wait { monitor.readings[booth.id]?.link == .connected }
        store.profiles[0].endpoint.host = "192.0.2.11"
        XCTAssertNil(monitor.readings[booth.id])
        await wait { monitor.readings[booth.id] != nil }
        XCTAssertEqual(monitor.readings[booth.id]?.values, [:])
        monitor.stop()
    }

    func testRemovingOneValueKeepsTheOthers() async {
        let booth = profile(reading: [program, message])
        let monitor = monitor(CompanionTestStub(status: 200, body: "3"), booth)
        monitor.start()
        await wait { monitor.readings[booth.id]?.values.count == 2 }
        store.profiles[0].watchedValues = [message]
        XCTAssertEqual(monitor.readings[booth.id]?.link, .connected)
        XCTAssertEqual(monitor.readings[booth.id]?.values, [message: .number(3)])
        monitor.stop()
    }

    /// An answer that arrives after the connection changed belongs to the old one.
    func testALateAnswerFromTheOldAddressIsIgnored() async {
        let gate = Flag()
        let stub = CompanionTestStub { request in
            if request.url!.host == "192.0.2.11" { throw URLError(.cannotConnectToHost) }
            while !gate.isOn { await Task.yield() }
            return (200, "3")
        }
        let booth = profile(reading: [program])
        let monitor = monitor(stub, booth)
        monitor.start()
        await wait { !stub.requests.isEmpty }
        store.profiles[0].endpoint.host = "192.0.2.11"
        gate.isOn = true
        await wait { monitor.readings[booth.id] != nil }
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(monitor.readings[booth.id]?.values, [:])
        monitor.stop()
    }

    // MARK: Relay variables

    func testNamesAndKeys() {
        let booth = profile(reading: [program, message])
        let found = SharedValueCatalog.companionObservations(profile: booth, reading: CompanionReading(
            link: .connected, values: [program: .number(3), message: .text("Welcome")]))
        XCTAssertEqual(found, [
            .init(key: "companion:\(booth.id):connected", name: "companion_Booth_connected", payload: .boolean(true)),
            .init(key: "companion:\(booth.id):variable:atem:pgm1_input", name: "companion_atem_pgm1_input", payload: .number(3)),
            .init(key: "companion:\(booth.id):custom:stage_msg", name: "companion_stage_msg", payload: .text("Welcome"))
        ])
    }

    func testAConnectionWithoutANameIsNotCalledCompanionTwice() {
        let found = SharedValueCatalog.companionObservations(
            profile: profile("", reading: [program]), reading: CompanionReading(link: .connected))
        XCTAssertEqual(found.map(\.name), ["companion_connected"])
    }

    /// Relay reads every connection's devices, but one used only for pressing buttons adds no variables.
    func testAConnectionWithoutChosenValuesAddsNoVariables() {
        XCTAssertEqual(SharedValueCatalog.companionObservations(
            profile: profile(reading: []), reading: CompanionReading(link: .connected, devices: [])), [])
    }

    func testDisconnectedValuesKeepTheirLastValue() {
        let booth = profile(reading: [program])
        let found = SharedValueCatalog.companionObservations(profile: booth, reading: CompanionReading(
            link: .failed(.noAnswer), values: [program: .number(3)]))
        XCTAssertEqual(found[0].payload, .boolean(false))
        XCTAssertEqual(found[0].status, .live)
        XCTAssertEqual(found[1].payload, .number(3))
        XCTAssertEqual(found[1].status, .disconnected)
    }

    func testOnlyReceivedValuesBecomeVariables() {
        let found = SharedValueCatalog.companionObservations(profile: profile(reading: [program, message]), reading: CompanionReading(
            link: .connected, values: [message: .text("Hi")], missing: [program]))
        XCTAssertEqual(found.map(\.name), ["companion_Booth_connected", "companion_stage_msg"])
    }

    func testCompanionIsPartOfTheLiveCatalog() {
        let booth = profile(reading: [program])
        let reading = CompanionReading(link: .connected, values: [program: .number(3)])
        let names = SharedValueCatalog.liveObservations(now: Date(), companion: [(booth, reading)]).map(\.name)
        XCTAssertTrue(names.contains("companion_atem_pgm1_input"))
    }

    /// Names are fixed when a variable is first made, so taking a value away and choosing it
    /// again has to find the same variable, or tiles would keep showing the old one.
    func testChoosingAValueAgainBringsBackTheSameVariable() async {
        let registry = SharedValueRegistry(storage: InMemorySharedValueStorage())
        let booth = profile(reading: [program])
        func pass(_ observations: [SharedValueCatalogObservation]) async { _ = await registry.syncCatalog(observations) }
        func observed(_ number: Double) -> [SharedValueCatalogObservation] {
            SharedValueCatalog.companionObservations(
                profile: booth, reading: CompanionReading(link: .connected, values: [program: .number(number)]))
        }
        await pass(observed(3))
        await pass([])
        await pass(observed(5))
        let values = await registry.snapshot().values.filter { $0.name.hasPrefix("companion_atem") }
        XCTAssertEqual(values.map(\.name), ["companion_atem_pgm1_input"])
        XCTAssertEqual(values.first?.payload, .number(5))
        XCTAssertEqual(values.first?.status, .live)
    }

    func testSearchingCompanionFindsThem() {
        XCTAssertTrue(SharedValueSearchTerms.matches(
            "bitfocus", keywords: SharedValueSearchTerms.keywords(for: .system(key: "companion:x:connected"))))
    }

    // MARK: Saving

    func testChosenValuesAreSaved() {
        store.profiles = [profile(reading: [program, message])]
        XCTAssertEqual(CompanionProfilesStore(defaults: defaults).profiles.first?.watchedValues, [program, message])
    }

    func testConnectionsSavedBeforeValuesStillLoad() throws {
        let id = UUID()
        let old = #"{"profiles":[{"id":"\#(id)","name":"Booth","endpoint":{"host":"192.0.2.10","port":8000},"isEnabled":true}]}"#
        defaults.set(Data(old.utf8), forKey: CompanionProfilesStore.storageKey)
        let loaded = try XCTUnwrap(CompanionProfilesStore(defaults: defaults).profiles.first)
        XCTAssertEqual(loaded.id, id)
        XCTAssertEqual(loaded.watchedValues, [])
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
