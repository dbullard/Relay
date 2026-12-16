import Network
import XCTest
@testable import Relay

/// When Shure and Sennheiser triggers fire, with made-up receivers and a made-up clock.
@MainActor
final class WirelessTriggerTests: XCTestCase {
    private typealias Config = DashboardGraph.WirelessTriggerConfig
    private let rack = UUID()
    private let node = UUID()
    private var evaluator = WirelessTriggerEvaluator()
    private var now = Date(timeIntervalSinceReferenceDate: 1_000_000)
    private var receiver: WirelessTriggerReceiver!

    override func setUp() {
        super.setUp()
        evaluator = WirelessTriggerEvaluator()
        receiver = WirelessTriggerReceiver(name: "Rack 1", isWanted: true, isConnected: true, channels: [
            channel(1, "Pastor mic"), channel(2, "Guest"), channel(3, "Spare", on: false)
        ])
    }

    private func channel(_ index: Int, _ name: String, battery: Double? = 90, rf: Double? = 5, on: Bool = true) -> WirelessTriggerReading {
        WirelessTriggerReading(channelIndex: index, name: name, batteryPercent: battery, rf: rf, isTransmitterOn: on)
    }

    private func watch(_ kind: Config.TriggerKind, channel: Int? = nil, any: Bool = false,
                       threshold: Double = 20, cooldown: Double = 60) -> WirelessTriggerWatch {
        WirelessTriggerWatch(nodeID: node, isShure: true, config: Config(
            deviceID: rack, channelIndex: channel, watchesAnyChannel: any,
            triggerKind: kind, threshold: threshold, cooldownSeconds: cooldown))
    }

    /// Runs the once-a-second check and returns the text of everything that fired.
    @discardableResult
    private func run(_ watch: WirelessTriggerWatch, seconds: Int = 1) -> [String] {
        var texts: [String] = []
        for _ in 0..<seconds {
            now += 1
            texts += evaluator.evaluate([watch], now: now) { _, _ in self.receiver }.map(\.text)
        }
        return texts
    }

    // MARK: Disconnected and Reconnected

    func testDisconnectedFiresOnceAfterARealDrop() {
        let drop = watch(.disconnected)
        XCTAssertEqual(run(drop, seconds: 10), [])
        receiver.isConnected = false
        XCTAssertEqual(run(drop, seconds: 4), [], "a blip isn't a drop")
        XCTAssertEqual(run(drop, seconds: 120), ["Rack 1 disconnected"])
    }

    func testAReceiverNeverReachedIsntDisconnected() {
        receiver.isConnected = false
        XCTAssertEqual(run(watch(.disconnected), seconds: 300), [])
    }

    func testLeavingLiveModeIsntADisconnect() {
        let drop = watch(.disconnected)
        run(drop, seconds: 5)
        receiver.isWanted = false
        receiver.isConnected = false
        XCTAssertEqual(run(drop, seconds: 60), [])
        receiver.isWanted = true
        XCTAssertEqual(run(drop, seconds: 60), [], "the next Live Mode starts fresh")
    }

    func testAMacWakingFromSleepGetsTimeToReconnect() {
        let drop = watch(.disconnected)
        run(drop, seconds: 5)
        receiver.isConnected = false
        run(drop)
        now += 3600
        XCTAssertEqual(run(drop, seconds: 2), [])
    }

    func testReconnectedFiresOnlyAfterADrop() {
        let back = watch(.reconnected)
        XCTAssertEqual(run(back, seconds: 10), [], "the first connection isn't a reconnection")
        receiver.isConnected = false
        XCTAssertEqual(run(back, seconds: 10), [])
        receiver.isConnected = true
        XCTAssertEqual(run(back, seconds: 120), ["Rack 1 reconnected"])
    }

    /// A drop inside the cooldown isn't forgotten: it fires when the cooldown ends if the
    /// receiver is still gone.
    func testADropDuringTheCooldownStillFires() {
        let drop = watch(.disconnected, cooldown: 60)
        run(drop)
        receiver.isConnected = false
        XCTAssertEqual(run(drop, seconds: 10).count, 1)
        receiver.isConnected = true
        run(drop, seconds: 5)
        receiver.isConnected = false
        XCTAssertEqual(run(drop, seconds: 20), [])
        XCTAssertEqual(run(drop, seconds: 120).count, 1)
    }

    // MARK: Any channel

    func testAnyChannelSaysWhichOneAndFiresOnce() {
        let low = watch(.batteryBelow, any: true)
        XCTAssertEqual(run(low, seconds: 5), [])
        receiver.channels[0].batteryPercent = 15
        XCTAssertEqual(run(low, seconds: 600), ["Pastor mic, 15%"])
        receiver.channels[1].batteryPercent = 12
        XCTAssertEqual(run(low, seconds: 600), ["Guest, 12%"])
    }

    func testChannelsThatGoBadTogetherFireOnce() {
        receiver.channels[0].batteryPercent = 15
        receiver.channels[1].batteryPercent = 12
        XCTAssertEqual(run(watch(.batteryBelow, any: true), seconds: 60), ["Pastor mic, 15%; Guest, 12%"])
    }

    func testAnyChannelIgnoresTransmittersThatAreOff() {
        receiver.channels[2].batteryPercent = 5
        receiver.channels[2].rf = 0
        XCTAssertEqual(run(watch(.batteryBelow, any: true), seconds: 60), [])
        XCTAssertEqual(run(watch(.rfBelow, any: true, threshold: 2), seconds: 60), [])
    }

    /// RF drops at once when a mic is switched off, seconds before the receiver says it's off.
    func testSwitchingAMicOffIsntLowRF() {
        let rf = watch(.rfBelow, any: true, threshold: 2)
        run(rf, seconds: 5)
        receiver.channels[0].rf = 0
        XCTAssertEqual(run(rf, seconds: 10), [])
        receiver.channels[0].isTransmitterOn = false
        XCTAssertEqual(run(rf, seconds: 60), [])
    }

    func testLowRFThatLastsFires() {
        let rf = watch(.rfBelow, any: true, threshold: 2)
        receiver.channels[0].rf = 1
        XCTAssertEqual(run(rf, seconds: 60), ["Pastor mic, RF 1 of 5"])
    }

    func testAFlickeringBatteryReadingFiresOnce() {
        let low = watch(.batteryBelow, any: true, cooldown: 0)
        var fired: [String] = []
        for second in 0..<120 {
            receiver.channels[0].batteryPercent = second.isMultiple(of: 2) ? 19 : 20
            fired += run(low)
        }
        XCTAssertEqual(fired, ["Pastor mic, 19%"])
    }

    func testADroppedReceiverDoesntRepeatItsChannelAlerts() {
        let low = watch(.batteryBelow, any: true, cooldown: 0)
        receiver.channels[0].batteryPercent = 15
        XCTAssertEqual(run(low, seconds: 5).count, 1)
        receiver.isConnected = false
        run(low, seconds: 90)
        receiver.isConnected = true
        XCTAssertEqual(run(low, seconds: 60), [])
    }

    // MARK: One channel

    /// Unchanged: one channel repeats after each cooldown while the problem lasts.
    func testOneChannelStillRepeatsAfterEachCooldown() {
        receiver.channels[0].batteryPercent = 15
        XCTAssertEqual(run(watch(.batteryBelow, channel: 1, cooldown: 60), seconds: 121).count, 3)
    }

    func testAnOldReadingFromADroppedReceiverDoesntFire() {
        receiver.channels[0].batteryPercent = 15
        receiver.isConnected = false
        XCTAssertEqual(run(watch(.batteryBelow, channel: 1), seconds: 120), [])
    }

    /// A Shure clip trigger has no level setting, and its saved 25 is above the meter's top.
    func testShureClipFollowsTheReceiversClipLight() {
        let clip = watch(.audioClip, channel: 1, threshold: 25)
        XCTAssertEqual(run(clip, seconds: 5), [])
        receiver.channels[0].isClipping = true
        XCTAssertEqual(run(clip), ["Pastor mic, clipping"])
    }

    /// 25 left over from a battery trigger is above the top of the RF scale, so RF always fired.
    func testAThresholdLeftOverFromBatteryDoesntMakeRFFireForever() {
        receiver.channels[0].rf = 5
        XCTAssertEqual(run(watch(.rfBelow, channel: 1, threshold: 25), seconds: 60), [])
        receiver.channels[0].rf = 1
        XCTAssertEqual(run(watch(.rfBelow, channel: 1, threshold: 25)), ["Pastor mic, RF 1 of 5"])
    }

    // MARK: Saving

    func testAnyChannelAndReconnectedRoundTripAndStayQuietInAnOlderRelay() throws {
        let any = Config(deviceID: rack, watchesAnyChannel: true, triggerKind: .batteryBelow, threshold: 20)
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(any)), any)
        let back = Config(deviceID: rack, channelIndex: 1, triggerKind: .reconnected, threshold: 0)
        let data = try JSONEncoder().encode(back)
        XCTAssertEqual(try JSONDecoder().decode(Config.self, from: data), back)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(json["triggerKind"] as? String, "batteryBelow")
        XCTAssertEqual(json["threshold"] as? Double, -1)
        XCTAssertNil(json["anyChannel"], "only written when it's on")
    }
}

/// Which receivers triggers keep connected, with a fake receiver on this Mac.
@MainActor
final class WirelessTriggerConnectionTests: XCTestCase {
    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !condition() {
            if Date() > deadline { return XCTFail("Timed out: \(what)") }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    private func fakeService(_ fake: FakeShureTCPDevice) -> ShureWirelessService {
        var config = ExternalDeviceConfig(name: "Test P10T", kind: .shureWireless, host: "127.0.0.1", port: fake.port.rawValue)
        config.shureModelIdentifier = "P10T"
        let service = ShureWirelessService(deviceID: nil)
        service.device = config
        return service
    }

    func testATriggerConnectsItsReceiverInLiveModeAndLetsGoAfter() async throws {
        let fake = FakeShureTCPDevice { _ in .streamReports }
        try fake.start()
        defer { fake.stop() }
        let service = fakeService(fake)
        let id = UUID()
        let connections = WirelessTriggerConnections(shureService: { $0 == id ? service : nil }, setSennheiserLive: { _ in })

        connections.reconcile(shure: [id], sennheiser: false, isLive: false)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(fake.acceptedCount, 0, "nothing connects outside Live Mode")

        connections.reconcile(shure: [id], sennheiser: false, isLive: true)
        try await waitUntil("connected") { service.isConnected }
        connections.reconcile(shure: [id], sennheiser: false, isLive: true)
        XCTAssertEqual(fake.acceptedCount, 1, "one connection, however often it's asked for")

        connections.reconcile(shure: [id], sennheiser: false, isLive: false)
        XCTAssertFalse(service.liveModeEnabled)
        try await waitUntil("closed") { fake.openCount == 0 }
    }

    func testLettingGoLeavesATilesConnectionOpen() async throws {
        let fake = FakeShureTCPDevice { _ in .streamReports }
        try fake.start()
        defer { fake.stop() }
        let service = fakeService(fake)
        let id = UUID(), tile = UUID()
        let connections = WirelessTriggerConnections(shureService: { _ in service }, setSennheiserLive: { _ in })
        connections.reconcile(shure: [id], sennheiser: false, isLive: true)
        service.setChannelConsumer(tile, channelIndex: 1)
        try await waitUntil("connected") { service.isConnected }

        connections.reconcile(shure: [], sennheiser: false, isLive: true)
        XCTAssertTrue(service.isConnected)
        service.removeConsumer(tile)
        service.setLiveModeEnabled(false)
        try await waitUntil("closed") { fake.openCount == 0 }
    }

    /// Switching to a tab with no Overview, or back to one, must not close a receiver
    /// something else uses.
    func testOverviewTilesComingAndGoingKeepAReceiverSomethingElseUses() async throws {
        let store = ExternalDevicesStore.shared
        let savedDevices = store.devices
        let fake = FakeShureTCPDevice { _ in .streamReports }
        try fake.start()
        defer { fake.stop(); store.devices = savedDevices }
        var config = ExternalDeviceConfig(name: "Test P10T", kind: .shureWireless, host: "127.0.0.1", port: fake.port.rawValue)
        config.shureModelIdentifier = "P10T"
        store.devices = [config]
        let service = ShureWirelessService.shared(for: config.id)
        let trigger = UUID(), tile = UUID()
        service.setLiveModeEnabled(true)
        service.setOverviewConsumerVisible(trigger, visible: true)
        try await waitUntil("connected") { service.isConnected }

        let hub = ShureOverviewHub.shared
        hub.registerInstance(tile, deviceScope: [config.id])
        XCTAssertTrue(service.isConnected, "an Overview appearing closed it")
        service.setLiveModeEnabled(true)
        hub.setInstanceLiveMode(tile, enabled: true)
        try await waitUntil("connected") { service.isConnected }
        hub.unregisterInstance(tile)
        XCTAssertTrue(service.isConnected, "an Overview leaving closed it")

        service.removeConsumer(trigger)
        service.setLiveModeEnabled(false)
    }

    /// Other tiles share the one Sennheiser switch, so it goes off when Live Mode ends, not before.
    func testSennheiserStaysOnUntilLiveModeEnds() {
        var sent: [Bool] = []
        let connections = WirelessTriggerConnections(shureService: { _ in nil }, setSennheiserLive: { sent.append($0) })
        connections.reconcile(shure: [], sennheiser: false, isLive: true)
        XCTAssertEqual(sent, [], "untouched when no trigger needs it")
        connections.reconcile(shure: [], sennheiser: true, isLive: true)
        connections.reconcile(shure: [], sennheiser: false, isLive: true)
        XCTAssertEqual(sent.last, true)
        connections.reconcile(shure: [], sennheiser: false, isLive: false)
        XCTAssertEqual(sent.last, false)
        let count = sent.count
        connections.reconcile(shure: [], sennheiser: false, isLive: false)
        XCTAssertEqual(sent.count, count)
    }

    /// With nothing at the other end the socket still says "connected", so triggers go by when
    /// the receiver was last heard. A socket that fails is replaced on the next poll.
    func testASennheiserReceiverIsHeardOnlyWhenItAnswersAndRecoversAfterAnError() async throws {
        let port = try FakeShureTCPDevice.freePort()
        let client = SennheiserEWDXClient(deviceID: UUID())
        client.updateEndpoint(host: "127.0.0.1", port: Int(port.rawValue), channelCount: 2, deviceName: "Test EW-DX")
        client.start()
        defer { client.stop() }
        try await waitUntil("the socket opens") { client.isConnected }
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNil(client.heard.date)

        client.closeAfterError(.posix(.ENETDOWN))
        XCTAssertFalse(client.isConnected)
        XCTAssertNotNil(client.lastError)

        let receiver = try NWListener(using: .udp, on: port)
        receiver.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.receiveMessage { _, _, _, _ in
                connection.send(content: Data(#"{"rx1":{"name":"Pastor"}}"#.utf8), completion: .idempotent)
            }
        }
        receiver.start(queue: .global())
        defer { receiver.cancel() }
        try await waitUntil("the receiver is ready") { receiver.state == .ready }
        client.start() // Relay's poll does this every couple of seconds.
        try await waitUntil("it answers") { client.heard.date != nil }
        XCTAssertEqual(client.currentSnapshots(deviceID: UUID(), deviceName: "Test").first?.channelName, "Pastor")
    }

    /// A UDP socket is "ready" with nothing at the other end: only an answer counts.
    func testASennheiserReceiverThatNeverAnswersIsntConnected() {
        let now = Date()
        XCTAssertFalse(WirelessTriggerReceiver.isAnswering(connected: true, lastHeardAt: nil, within: 30, now: now))
        XCTAssertFalse(WirelessTriggerReceiver.isAnswering(connected: true, lastHeardAt: now - 31, within: 30, now: now))
        XCTAssertTrue(WirelessTriggerReceiver.isAnswering(connected: true, lastHeardAt: now - 5, within: 30, now: now))
        XCTAssertFalse(WirelessTriggerReceiver.isAnswering(connected: false, lastHeardAt: now, within: 30, now: now))
    }
}

/// The whole path in the running automations, with a fake receiver on this Mac.
final class WirelessTriggerFlowTests: FlowTestCase {
    private var arguments: [String: Any] = [:]

    private func setLive(_ live: Bool) {
        UserDefaults.standard.setVolatileDomain(
            arguments.merging(["dashboard_live_mode_enabled": live]) { $1 }, forName: UserDefaults.argumentDomain)
    }

    override func setUp() {
        super.setUp()
        arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    }

    override func tearDown() {
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
        super.tearDown()
    }

    func testALinkedTriggerConnectsItsReceiverAndSaysWhenItDrops() async throws {
        let store = ExternalDevicesStore.shared
        let savedDevices = store.devices
        let fake = FakeShureTCPDevice { _ in .streamReports }
        try fake.start()
        defer { fake.stop(); store.devices = savedDevices }
        var config = ExternalDeviceConfig(name: "Rack 1", kind: .shureWireless, host: "127.0.0.1", port: fake.port.rawValue)
        config.shureModelIdentifier = "P10T"
        store.devices = [config]

        var graph = board([(first, "action.oscSend")], links: [link(trigger, to: first)])
        graph.shureTriggerConfigByNodeId[trigger.uuidString] = .init(deviceID: config.id, triggerKind: .disconnected, threshold: 0)
        let runtime = liveRuntime(graph)
        var fired: [String] = []
        let token = NotificationCenter.default.addObserver(forName: TriggerNodeNotifications.fired, object: nil, queue: nil) { note in
            guard note.userInfo?[TriggerNodeUserInfoKeys.triggerNodeId] as? UUID == self.trigger else { return }
            fired.append(note.userInfo?[TriggerNodeUserInfoKeys.payloadText] as? String ?? "")
        }
        defer { NotificationCenter.default.removeObserver(token) }

        var now = Date()
        func check(_ times: Int) async {
            for _ in 0..<times {
                now += 1
                runtime.handleTriggerPoll(now)
                await pause(30)
            }
        }
        setLive(false)
        await check(2)
        XCTAssertEqual(fake.acceptedCount, 0, "nothing connects outside Live Mode")

        setLive(true)
        await check(1)
        let service = ShureWirelessService.shared(for: config.id)
        for _ in 0..<60 where !(service.isConnected && service.lastHeardAt != nil) { await pause(50) }
        XCTAssertTrue(service.isConnected)
        await check(2)
        XCTAssertEqual(fired, [])

        fake.stop()
        for _ in 0..<60 where service.isConnected { await pause(50) }
        XCTAssertFalse(service.isConnected)
        await check(8)
        XCTAssertEqual(fired, ["Rack 1 disconnected"])

        setLive(false)
        await check(1)
        XCTAssertFalse(service.liveModeEnabled, "let go when Live Mode ends")
        XCTAssertFalse(service.hasConsumers)
    }
}
