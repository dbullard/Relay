import XCTest
@testable import Relay

/// What Connection Health says about Companion and the devices it controls.
@MainActor
final class CompanionHealthTests: XCTestCase {
    private typealias Center = ConnectionHealthCenter
    private lazy var defaults = TestDefaults.make("CompanionHealth", in: self)
    private lazy var store = CompanionProfilesStore(defaults: defaults)
    private let t0 = Date(timeIntervalSince1970: 1_000_000)
    private let program = CompanionVariable.connection(label: "atem", name: "pgm1_input")
    private let booth = CompanionProfile(name: "Booth", endpoint: CompanionEndpoint(host: "192.0.2.10"))

    private nonisolated static let oneDevice = """
    [{"id":"a1","label":"atem","moduleId":"bmd-atem","enabled":true,"status":{"category":"good","level":"ok","message":null}}]
    """

    private func device(_ category: String?, _ level: String?, _ message: String? = nil, id: String = "a1", enabled: Bool = true) -> CompanionDevice {
        CompanionDevice(id: id, label: "atem", enabled: enabled, status: .init(category: category, level: level, message: message))
    }

    private func entries(_ devices: CompanionDevice...) -> [ConnectionHealthEntry] {
        Center.companionEntries(profile: booth, reading: CompanionReading(link: .connected, devices: devices))
    }

    private func monitor(_ stub: CompanionTestStub, _ profile: CompanionProfile) -> CompanionMonitor {
        store.profiles = [profile]
        return CompanionMonitor(store: store, client: stub.client)
    }

    private func wait(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    // MARK: What each status means

    func testHealthyCompanionAndDevice() {
        let found = entries(device("good", "ok"))
        XCTAssertEqual(found.map(\.id), ["companion.\(booth.id)", "companion.\(booth.id).a1"])
        XCTAssertEqual(found.map(\.name), ["Booth", "atem"])
        XCTAssertEqual(found.map(\.kind), ["Companion", "Companion device"])
        XCTAssertEqual(found.map(\.state), [.online, .online])
    }

    func testDeviceFaultShowsCompanionsMessage() {
        let refused = entries(device("error", "Connection Failure", "Connection refused"))[1]
        XCTAssertEqual(refused.state, .offline)
        XCTAssertEqual(refused.detail, "Connection refused")
        XCTAssertEqual(entries(device("error", "Disconnected"))[1].detail, "Disconnected")
        XCTAssertEqual(entries(device("error", "Disconnected", "  "))[1].detail, "Disconnected")
    }

    /// Companion files these under "warning", but the device doesn't work until someone fixes it.
    func testSetupFaultsAreFaults() {
        for level in ["Bad Configuration", "Authentication Failure", "Insufficient Permissions"] {
            XCTAssertEqual(entries(device("warning", level))[1].state, .offline, level)
        }
    }

    /// Companion files "Connecting" under "error", so a quick reconnect must not raise an alarm.
    func testConnectingBecomesOfflineAfterThirtySeconds() {
        for status in [device("error", "Connecting"), device("warning", "Initializing")] {
            let raw = entries(status)
            XCTAssertEqual(raw[1].state, .connecting)
            var list = Center.settle(raw, previous: [], now: t0)
            list = Center.settle(raw, previous: list, now: t0.addingTimeInterval(20))
            XCTAssertFalse(list.contains { $0.state.isProblem })
            list = Center.settle(raw, previous: list, now: t0.addingTimeInterval(31))
            XCTAssertEqual(list.first { $0.name == "atem" }?.state, .offline)
        }
    }

    /// Companion's Shure module reports "Disconnected" with this message while it first connects.
    func testAConnectingMessageIsNotAnOutageYet() {
        let shure = entries(device("error", "Disconnected", "Connecting"))[1]
        XCTAssertEqual(shure.state, .connecting)
        XCTAssertNil(shure.detail)
    }

    /// A plain warning comes from a device that is connected.
    func testAWarningIsNotOffline() {
        let warned = entries(device("warning", "Warning", "Low disk space"))[1]
        XCTAssertEqual(warned.state, .online)
        XCTAssertEqual(warned.detail, "Low disk space")
    }

    func testDevicesSwitchedOffInCompanionAreNotFaults() {
        let off = device("error", "Disconnected", enabled: false)
        let noStatus = CompanionDevice(id: "b", label: "b", enabled: true, status: nil)
        XCTAssertEqual(entries(off, noStatus, device(nil, nil, id: "c")).count, 1)
    }

    // MARK: What is listed

    func testCompanionOfflineIsOneProblemNotTwenty() {
        let known = (1...20).map { device("error", "Disconnected", id: "\($0)") }
        let found = Center.companionEntries(profile: booth, reading: CompanionReading(link: .failed(.noAnswer), devices: known))
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.state, .offline)
        XCTAssertEqual(found.first?.detail, "Companion didn't answer within 2 seconds.")
    }

    func testIgnoredDeviceIsLeftOut() {
        var quiet = booth
        quiet.ignoredDeviceIDs = ["a1"]
        let found = Center.companionEntries(profile: quiet, reading: CompanionReading(
            link: .connected, devices: [device("error", "Disconnected"), device("good", "ok", id: "a2")]))
        XCTAssertEqual(found.map(\.id), ["companion.\(booth.id)", "companion.\(booth.id).a2"])
    }

    func testAnUnusedProfileIsNotListed() {
        XCTAssertEqual(Center.companionEntries(profile: booth, reading: nil), [])
        var off = booth
        off.isEnabled = false
        XCTAssertEqual(Center.companionEntries(profile: off, reading: CompanionReading(link: .failed(.noAnswer))), [])
    }

    /// Its own `_connected` variable already says this, and only when the operator chose values.
    func testCompanionAddsNoOnlineVariables() {
        XCTAssertEqual(SharedValueCatalog.onlineObservations(entries(device("good", "ok"))), [])
    }

    // MARK: Reading them

    func testReadsDevices() async {
        let monitor = monitor(CompanionTestStub(status: 200, body: Self.oneDevice), booth)
        await monitor.readDevices(booth)
        XCTAssertEqual(monitor.readings[booth.id]?.link, .connected)
        XCTAssertEqual(monitor.readings[booth.id]?.devices?.map(\.label), ["atem"])
    }

    func testOlderCompanionIsStillHealthy() async {
        let monitor = monitor(CompanionTestStub(status: 404), booth)
        await monitor.readDevices(booth)
        let reading = monitor.readings[booth.id]
        XCTAssertEqual(reading?.link, .connected)
        XCTAssertNil(reading?.devices)
        XCTAssertEqual(reading?.listsDevices, false)
        XCTAssertEqual(Center.companionEntries(profile: booth, reading: reading).map(\.state), [.online])
    }

    func testWithoutChosenValuesDevicesDecideTheLink() async {
        let frozen = HealthFlag()
        let stub = CompanionTestStub { _ in
            if frozen.isOn { throw URLError(.timedOut) }
            return (200, Self.oneDevice)
        }
        let monitor = monitor(stub, booth)
        await monitor.readDevices(booth)
        frozen.isOn = true
        await monitor.readDevices(booth)
        XCTAssertEqual(monitor.readings[booth.id]?.link, .failed(.noAnswer))
        XCTAssertEqual(monitor.readings[booth.id]?.devices?.count, 1)
        frozen.isOn = false
        await monitor.readDevices(booth)
        XCTAssertEqual(monitor.readings[booth.id]?.link, .connected)
    }

    /// Otherwise the two would disagree, and the connection would flicker between passes.
    func testWithChosenValuesTheValuesDecideTheLink() async {
        var reading = booth
        reading.watchedValues = [program]
        let stub = CompanionTestStub { request in
            if request.url!.path == "/api/connections" { throw URLError(.timedOut) }
            return (200, "3")
        }
        let monitor = monitor(stub, reading)
        await monitor.readOnce(reading)
        await monitor.readDevices(reading)
        XCTAssertEqual(monitor.readings[booth.id]?.link, .connected)
    }

    func testTheLoopReadsDevicesWithAndWithoutValues() async {
        for values in [[], [program]] {
            var profile = CompanionProfile(name: "Booth", endpoint: booth.endpoint)
            profile.watchedValues = values
            let stub = CompanionTestStub { request in
                (200, request.url!.path == "/api/connections" ? Self.oneDevice : "3")
            }
            let monitor = monitor(stub, profile)
            monitor.start()
            await wait { monitor.readings[profile.id]?.devices != nil }
            XCTAssertEqual(monitor.readings[profile.id]?.devices?.count, 1)
            XCTAssertEqual(monitor.readings[profile.id]?.values.count, values.count)
            // Devices are asked for every 5 seconds, not with every pass over the values.
            try? await Task.sleep(for: .milliseconds(1300))
            XCTAssertEqual(stub.paths.filter { $0 == "/api/connections" }.count, 1)
            monitor.stop()
        }
    }

    // MARK: Saving

    func testIgnoredDevicesAreSavedAndOlderConnectionsStillLoad() throws {
        var quiet = booth
        quiet.ignoredDeviceIDs = ["a2", "a1"]
        store.profiles = [quiet]
        XCTAssertEqual(CompanionProfilesStore(defaults: defaults).profiles, [quiet])
        let older = #"{"id":"6C9844B6-17A3-439D-85CB-50DF471FED48","name":"","endpoint":{"host":"192.0.2.10","port":8000},"isEnabled":true,"watchedValues":[]}"#
        XCTAssertEqual(try JSONDecoder().decode(CompanionProfile.self, from: Data(older.utf8)).ignoredDeviceIDs, [])
    }
}

private final class HealthFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
