import XCTest
import Security
@testable import Relay

/// Smart-light reliability: Hue bridge certificate trust, fake Hue bridge / Govee cloud replies through a
/// stub URLProtocol (no real lights are touched), coalescing, pacing, retry and log redaction.
@MainActor
final class SmartLightReliabilityTests: XCTestCase {
    override func setUp() {
        super.setUp()
        SmartLightStubProtocol.reset()
    }

    override func tearDown() {
        SmartLightStubProtocol.reset()
        super.tearDown()
    }

    // MARK: Hue certificate trust

    func testHueTrustAcceptsCertificateWhoseCommonNameIsTheSavedBridgeID() throws {
        let trust = try makeTrust(base64DER: Fixtures.bridgeCertificate)
        XCTAssertEqual(
            HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: "001788FFFE123456"),
            .trusted(bridgeID: "001788fffe123456")
        )
    }

    func testHueTrustRejectsADifferentBridgeAndNamesBoth() throws {
        let trust = try makeTrust(base64DER: Fixtures.bridgeCertificate)
        guard case .rejected(let reason) = HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: "001788fffe999999") else {
            return XCTFail("A certificate for another bridge must be rejected")
        }
        XCTAssertTrue(reason.contains("001788FFFE123456"), reason)
        XCTAssertTrue(reason.contains("001788FFFE999999"), reason)
    }

    func testHueTrustLearnsTheBridgeIDWhenNoneIsSaved() throws {
        let trust = try makeTrust(base64DER: Fixtures.bridgeCertificate)
        XCTAssertEqual(HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: nil), .trusted(bridgeID: "001788fffe123456"))
        // A bridge ID field holding something else (a name, an IP) counts as "not saved".
        XCTAssertEqual(HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: "Sanctuary bridge"), .trusted(bridgeID: "001788fffe123456"))
    }

    func testHueTrustRejectsADeviceThatIsNotAHueBridge() throws {
        let trust = try makeTrust(base64DER: Fixtures.otherCertificate)
        guard case .rejected = HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: nil) else {
            return XCTFail("A certificate without a bridge ID must be rejected")
        }
        guard case .rejected = HueBridgeTrust.evaluate(trust: trust, expectedBridgeID: "001788fffe123456") else {
            return XCTFail("A certificate without the saved bridge ID must be rejected")
        }
    }

    func testBridgeIDNormalization() {
        XCTAssertEqual(HueBridgeTrust.normalizedBridgeID(" ECB5FAFFFE0A1B2C "), "ecb5fafffe0a1b2c")
        XCTAssertNil(HueBridgeTrust.normalizedBridgeID("192.168.1.20"))
        XCTAssertNil(HueBridgeTrust.normalizedBridgeID("ecb5fafffe0a1b2"))
        XCTAssertNil(HueBridgeTrust.normalizedBridgeID(nil))
    }

    // MARK: Hue CLIP v2 against a fake bridge

    func testHueListsScenesThroughRoomsAndZones() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()

        let devices = try await provider.listDevices()

        XCTAssertEqual(devices.map(\.id), ["light-1"])
        let light = try XCTUnwrap(devices.first)
        XCTAssertEqual(light.name, "Stage Left")
        XCTAssertEqual(light.scenes.map(\.name), ["Announcements", "Worship"])
        XCTAssertTrue(light.capabilities.isSuperset(of: [.power, .brightness, .color, .colorTemperature, .scene]))
        XCTAssertEqual(light.currentState?.isOn, true)
        XCTAssertEqual(light.currentState?.brightnessPercent, 42)
    }

    func testHueStillListsLightsWhenRoomsCannotBeRead() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/room", status: 500, body: "{}")

        let devices = try await provider.listDevices()

        XCTAssertEqual(devices.map(\.id), ["light-1"])
        XCTAssertEqual(devices.first?.scenes.map(\.name), ["Announcements"])
    }

    func testHueSceneRecallSendsRecallToTheScene() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stub("PUT", "/clip/v2/resource/scene/scene-a", status: 200, body: #"{"data":[{"rid":"scene-a","rtype":"scene"}],"errors":[]}"#)
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/light/light-1", status: 200, body: Fixtures.hueLights)

        _ = try await provider.activateScene(deviceID: "light-1", sceneID: "scene-a")

        let put = try XCTUnwrap(SmartLightStubProtocol.requests.first { $0.method == "PUT" })
        XCTAssertEqual(put.path, "/clip/v2/resource/scene/scene-a")
        XCTAssertEqual(put.body, #"{"recall":{"action":"active"}}"#)
        XCTAssertEqual(put.headers["hue-application-key"], "test-app-key")
    }

    func testHueRejectedKeyAsksForPairingNotAGoveeKey() async throws {
        let provider = makeHueProvider()
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/light/light-1", status: 403, body: #"{"errors":[{"description":"unauthorized user"}]}"#)
        stubHueCatalog(except: ["/clip/v2/resource/light/light-1"])

        do {
            _ = try await provider.getDeviceState(deviceID: "light-1")
            XCTFail("Expected an error")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .bridgePairingRequired)
            XCTAssertFalse(error.errorDescription?.contains("Govee") ?? true)
        }
    }

    func testHueRetriesOnceWhenTheBridgeIsBusyThenSucceeds() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stubSequence("PUT", "/clip/v2/resource/light/light-1", responses: [
            .http(503, "{}"),
            .http(200, #"{"data":[],"errors":[]}"#)
        ])
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/light/light-1", status: 200, body: Fixtures.hueLights)

        let state = try await provider.setPower(deviceID: "light-1", isOn: true)

        XCTAssertEqual(state.isOn, true)
        XCTAssertEqual(SmartLightStubProtocol.requests.filter { $0.method == "PUT" }.count, 2)
    }

    func testHueReportsRateLimitAfterOneRetry() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stub("PUT", "/clip/v2/resource/light/light-1", status: 429, body: "{}")

        do {
            _ = try await provider.setBrightness(deviceID: "light-1", percent: 50)
            XCTFail("Expected rate limiting")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .rateLimited)
        }
        XCTAssertEqual(SmartLightStubProtocol.requests.filter { $0.method == "PUT" }.count, 2)
    }

    func testHueRetriesADroppedConnectionOnce() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stubSequence("PUT", "/clip/v2/resource/light/light-1", responses: [
            .failure(URLError(.networkConnectionLost)),
            .http(200, #"{"data":[],"errors":[]}"#)
        ])
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/light/light-1", status: 200, body: Fixtures.hueLights)

        _ = try await provider.setPower(deviceID: "light-1", isOn: true)

        XCTAssertEqual(SmartLightStubProtocol.requests.filter { $0.method == "PUT" }.count, 2)
    }

    func testHueDoesNotRetryATimeout() async throws {
        let provider = makeHueProvider()
        stubHueCatalog()
        SmartLightStubProtocol.stub("PUT", "/clip/v2/resource/light/light-1", error: URLError(.timedOut))

        do {
            _ = try await provider.setPower(deviceID: "light-1", isOn: false)
            XCTFail("Expected a timeout")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .requestTimedOut)
        }
        XCTAssertEqual(SmartLightStubProtocol.requests.filter { $0.method == "PUT" }.count, 1)
    }

    func testHueRefetchesTheCatalogWhenACachedLookupMisses() async throws {
        let provider = makeHueProvider()
        // First catalog has no lights; the light appears on the bridge afterwards.
        SmartLightStubProtocol.stubSequence("GET", "/clip/v2/resource/light", responses: [
            .http(200, #"{"data":[],"errors":[]}"#),
            .http(200, Fixtures.hueLights)
        ])
        stubHueCatalog(except: ["/clip/v2/resource/light"])
        SmartLightStubProtocol.stub("GET", "/clip/v2/resource/light/light-1", status: 200, body: Fixtures.hueLights)

        let initial = try await provider.listDevices()
        XCTAssertEqual(initial.count, 0)
        let state = try await provider.getDeviceState(deviceID: "light-1")

        XCTAssertEqual(state.isOn, true)
    }

    // MARK: Govee cloud against a fake server

    func testGoveeReadsStateFromThePayloadKey() async throws {
        let provider = makeGoveeProvider()
        SmartLightStubProtocol.stub("POST", "/router/api/v1/device/state", status: 200, body: Fixtures.goveeState)

        let state = try await provider.getDeviceState(deviceID: "AA:BB:CC|H6008")

        XCTAssertEqual(state.isOn, true)
        XCTAssertEqual(state.brightnessPercent, 64)
        XCTAssertEqual(state.isReachable, false)
        XCTAssertEqual(state.colorTemperatureKelvin, 4000)
        let request = try XCTUnwrap(SmartLightStubProtocol.requests.first)
        XCTAssertEqual(request.headers["Govee-API-Key"], "test-govee-key")
    }

    func testGoveeSoftErrorUsesTheMsgField() async throws {
        let provider = makeGoveeProvider()
        SmartLightStubProtocol.stub("POST", "/router/api/v1/device/control", status: 200, body: #"{"requestId":"1","msg":"device not exist","code":400}"#)

        do {
            _ = try await provider.setPower(deviceID: "AA:BB:CC|H6008", isOn: true)
            XCTFail("Expected an error")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .transportFailure("Govee error 400: device not exist"))
        }
    }

    func testGoveeRateLimitIsReportedWithoutRetrying() async throws {
        let provider = makeGoveeProvider()
        SmartLightStubProtocol.stub("POST", "/router/api/v1/device/control", status: 429, body: #"{"code":429,"msg":"Too many requests"}"#)

        do {
            _ = try await provider.setBrightness(deviceID: "AA:BB:CC|H6008", percent: 20)
            XCTFail("Expected rate limiting")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .rateLimited)
        }
        XCTAssertEqual(SmartLightStubProtocol.requests.count, 1)
    }

    func testGoveeRetriesADroppedConnectionOnce() async throws {
        let provider = makeGoveeProvider()
        SmartLightStubProtocol.stubSequence("POST", "/router/api/v1/device/control", responses: [
            .failure(URLError(.networkConnectionLost)),
            .http(200, #"{"requestId":"1","msg":"success","code":200}"#)
        ])

        let state = try await provider.setPower(deviceID: "AA:BB:CC|H6001", isOn: false)

        XCTAssertEqual(state.isOn, false)
        XCTAssertEqual(SmartLightStubProtocol.requests.count, 2)
    }

    // MARK: Coalescing, pacing, toggle, redaction

    func testCoalescerSendsOnlyTheLatestWaitingValue() async throws {
        let coalescer = SmartLightCommandCoalescer()
        let recorder = ExecutionRecorder()
        let key = "profile|light|level"

        func command(_ value: Double, delay: Duration) -> SmartLightCommandCoalescer.Operation {
            {
                await recorder.append(value)
                try await Task.sleep(for: delay)
                return SmartLightDeviceState(brightnessPercent: value)
            }
        }

        // Long enough that both later commands arrive while it runs, even on a busy Mac.
        async let first = coalescer.submit(key: key, operation: command(10, delay: .seconds(1)))
        try await Task.sleep(for: .milliseconds(50))
        async let second = coalescer.submit(key: key, operation: command(20, delay: .milliseconds(10)))
        try await Task.sleep(for: .milliseconds(20))
        async let third = coalescer.submit(key: key, operation: command(30, delay: .milliseconds(10)))

        let results = try await [first, second, third].map(\.brightnessPercent)

        XCTAssertEqual(results, [10, 30, 30])
        let executed = await recorder.values
        XCTAssertEqual(executed, [10, 30])
    }

    func testCoalescerKeepsDifferentLightsIndependent() async throws {
        let coalescer = SmartLightCommandCoalescer()
        async let a = coalescer.submit(key: "a") { SmartLightDeviceState(brightnessPercent: 1) }
        async let b = coalescer.submit(key: "b") { SmartLightDeviceState(brightnessPercent: 2) }
        let values = try await [a, b].map(\.brightnessPercent)
        XCTAssertEqual(values, [1, 2])
    }

    func testCoalescerPassesErrorsToEveryWaitingCaller() async throws {
        let coalescer = SmartLightCommandCoalescer()
        async let first: SmartLightDeviceState = coalescer.submit(key: "k") {
            try await Task.sleep(for: .milliseconds(100))
            return SmartLightDeviceState()
        }
        try await Task.sleep(for: .milliseconds(20))
        async let second: SmartLightDeviceState = coalescer.submit(key: "k") {
            throw SmartLightProviderError.rateLimited
        }
        _ = try await first
        do {
            _ = try await second
            XCTFail("Expected the waiting command's error")
        } catch let error as SmartLightProviderError {
            XCTAssertEqual(error, .rateLimited)
        }
    }

    func testRateGateSpacesRequestsForOneKey() async {
        let gate = SmartLightRateGate()
        let start = ContinuousClock.now
        for _ in 0..<4 {
            await gate.waitForSlot(key: "bridge", interval: .milliseconds(50))
        }
        XCTAssertGreaterThanOrEqual(ContinuousClock.now - start, .milliseconds(140))

        let otherStart = ContinuousClock.now
        await gate.waitForSlot(key: "other-bridge", interval: .milliseconds(50))
        XCTAssertLessThan(ContinuousClock.now - otherStart, .milliseconds(40))
    }

    func testToggleTurnsALightWithUnknownStateOn() async throws {
        let profileID = UUID()
        let provider = MockSmartLightProvider(
            providerType: .govee,
            profile: SmartLightProfile(id: profileID, providerType: .govee),
            devices: [SmartLightDevice(id: "group-1", providerType: .govee, name: "Group", isGroup: true)]
        )

        let first = try await SmartLightActionService.runAction(provider: provider, profileID: profileID, deviceID: "group-1", action: SmartLightAction(kind: .toggle))
        XCTAssertEqual(first.isOn, true, "With no state to read, Toggle must turn the light on")

        let second = try await SmartLightActionService.runAction(provider: provider, profileID: profileID, deviceID: "group-1", action: SmartLightAction(kind: .toggle))
        XCTAssertEqual(second.isOn, false, "Toggle should use the state Relay last set")
    }

    func testLogRedactionHidesHueAndGoveeKeys() {
        let pairing = #"[{"success":{"username":"83b7780291a6ceffbe0bd049104df","clientkey":"33DDAF80C"}}]"#
        let redacted = SmartLightLogRedaction.redact(pairing)
        XCTAssertFalse(redacted.contains("83b7780291a6ceffbe0bd049104df"))
        XCTAssertFalse(redacted.contains("33DDAF80C"))
        XCTAssertTrue(redacted.contains(#""username":"<redacted>""#))
        XCTAssertEqual(SmartLightLogRedaction.redact(#"{"on":{"on":true}}"#), #"{"on":{"on":true}}"#)
    }

    // MARK: Helpers

    private func makeTrust(base64DER: String) throws -> SecTrust {
        let data = try XCTUnwrap(Data(base64Encoded: base64DER))
        let certificate = try XCTUnwrap(SecCertificateCreateWithData(nil, data as CFData))
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(certificate, SecPolicyCreateBasicX509(), &trust), errSecSuccess)
        return try XCTUnwrap(trust)
    }

    private func makeSecrets(profileID: UUID) -> SmartLightKeychainStore {
        let store = SmartLightKeychainStore(backend: MemorySecretBackend())
        store.saveSecret("test-app-key", profileID: profileID, kind: .hueApplicationKey)
        store.saveSecret("test-govee-key", profileID: profileID, kind: .goveeAPIKey)
        return store
    }

    private func stubSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SmartLightStubProtocol.self]
        return URLSession(configuration: config)
    }

    /// A fresh profile per test, so the shared Hue catalog cache never carries over between tests.
    private func makeHueProvider() -> HueSmartLightProvider {
        let profile = SmartLightProfile(providerType: .philipsHue, host: "hue-bridge.test", bridgeIdentifier: "001788FFFE123456")
        return HueSmartLightProvider(profile: profile, session: stubSession(), secrets: makeSecrets(profileID: profile.id))
    }

    private func makeGoveeProvider() -> GoveeSmartLightProvider {
        let profile = SmartLightProfile(providerType: .govee)
        return GoveeSmartLightProvider(
            profile: profile,
            session: stubSession(),
            baseURL: URL(string: "https://govee.test")!,
            secrets: makeSecrets(profileID: profile.id)
        )
    }

    private func stubHueCatalog(except skipped: Set<String> = []) {
        let catalog: [(String, String)] = [
            ("/clip/v2/resource/device", Fixtures.hueDevices),
            ("/clip/v2/resource/light", Fixtures.hueLights),
            ("/clip/v2/resource/scene", Fixtures.hueScenes),
            ("/clip/v2/resource/room", Fixtures.hueRooms),
            ("/clip/v2/resource/zone", Fixtures.hueZones)
        ]
        for (path, body) in catalog where !skipped.contains(path) {
            SmartLightStubProtocol.stub("GET", path, status: 200, body: body, onlyIfUnset: true)
        }
    }
}

// MARK: - Fixtures

private enum Fixtures {
    /// Self-signed test certificate, CN=001788fffe123456 (the shape of a Hue bridge certificate).
    static let bridgeCertificate = "MIIBsjCCAVigAwIBAgIUcFUIo+n7/h/76RajZ0+mnV3zXYAwCgYIKoZIzj0EAwIwPjELMAkGA1UEBhMCTkwxFDASBgNVBAoMC1BoaWxpcHMgSHVlMRkwFwYDVQQDDBAwMDE3ODhmZmZlMTIzNDU2MCAXDTI2MTIxNDAyNTk1OVoYDzIxMjYxMTIwMDI1OTU5WjA+MQswCQYDVQQGEwJOTDEUMBIGA1UECgwLUGhpbGlwcyBIdWUxGTAXBgNVBAMMEDAwMTc4OGZmZmUxMjM0NTYwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAATlzsdOd3p5nTT9io61aga9tbXgn8PlLZ3O4weK+Qv/4hGmtsRsjK1Jz0j76ZN5qzVXNWdwByD5INLeNjcQiXTDozIwMDAdBgNVHQ4EFgQU1zsneMxjlL3vgnLXNtYH+kgBJvswDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNIADBFAiEApiB0yro5PIVS2mhPhTHmVkt43yLbXox6sgZkXVQGm08CIAoc9tPQ6Hc88iZ0Cmjsac3QbGfznVDo8jmJADSyGFKw"

    /// Self-signed test certificate, CN=my-router.local (not a Hue bridge).
    static let otherCertificate = "MIIBajCCARCgAwIBAgIUWT+CjDcBUZ8ki/N2gFPwD22SUAYwCgYIKoZIzj0EAwIwGjEYMBYGA1UEAwwPbXktcm91dGVyLmxvY2FsMCAXDTI2MTIxNDAyNTk1OVoYDzIxMjYxMTIwMDI1OTU5WjAaMRgwFgYDVQQDDA9teS1yb3V0ZXIubG9jYWwwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARoFYZTbm+wfYm38MOmyZBonVB78B9N9wyyEz/CGaFY9VZNda5ZoBdJ+89b4KOgCBuujPd76zqzUy9eekqEvEe3ozIwMDAdBgNVHQ4EFgQUcpn0X+6czckmKtiWKt9wED3WGUowDwYDVR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNIADBFAiEApyFhNrcJWLAck6mb2b4zGHw439ExPn0MZv0FhMWMdrUCID2b7i/mtybGJr/xaDtRWYm1bXcUDKFl01K/6i6e5mfJ"

    // CLIP v2 shapes (developers.meethue.com, Hue API v2): a device lists its services, a room lists
    // devices, a zone lists lights, a scene points at its room or zone.
    static let hueDevices = #"""
    {"errors":[],"data":[
      {"id":"dev-1","type":"device","metadata":{"name":"Stage Left","archetype":"sultan_bulb"},
       "product_data":{"model_id":"LCA001"},
       "services":[{"rid":"light-1","rtype":"light"},{"rid":"zb-1","rtype":"zigbee_connectivity"}]},
      {"id":"dev-bridge","type":"device","metadata":{"name":"Hue Bridge"},"product_data":{"model_id":"BSB002"},
       "services":[{"rid":"bridge-1","rtype":"bridge"}]}
    ]}
    """#

    static let hueLights = #"""
    {"errors":[],"data":[
      {"id":"light-1","type":"light","on":{"on":true},"dimming":{"brightness":42.0},
       "color_temperature":{"mirek":null,"mirek_valid":false},"color":{"xy":{"x":0.45,"y":0.41}}}
    ]}
    """#

    static let hueRooms = #"""
    {"errors":[],"data":[
      {"id":"room-1","type":"room","metadata":{"name":"Sanctuary"},
       "children":[{"rid":"dev-1","rtype":"device"}],"services":[{"rid":"gl-1","rtype":"grouped_light"}]}
    ]}
    """#

    static let hueZones = #"""
    {"errors":[],"data":[
      {"id":"zone-1","type":"zone","metadata":{"name":"Stage"},"children":[{"rid":"light-1","rtype":"light"}]}
    ]}
    """#

    static let hueScenes = #"""
    {"errors":[],"data":[
      {"id":"scene-a","type":"scene","metadata":{"name":"Worship"},"group":{"rid":"room-1","rtype":"room"}},
      {"id":"scene-b","type":"scene","metadata":{"name":"Announcements"},"group":{"rid":"zone-1","rtype":"zone"}},
      {"id":"scene-c","type":"scene","metadata":{"name":"Lobby"},"group":{"rid":"room-9","rtype":"room"}}
    ]}
    """#

    // Govee "Get Device State" success example shape (developer.govee.com/reference/get-devices-status).
    static let goveeState = #"""
    {"requestId":"uuid","msg":"success","code":200,"payload":{"sku":"H6008","device":"AA:BB:CC","capabilities":[
      {"type":"devices.capabilities.online","instance":"online","state":{"value":false}},
      {"type":"devices.capabilities.on_off","instance":"powerSwitch","state":{"value":1}},
      {"type":"devices.capabilities.range","instance":"brightness","state":{"value":64}},
      {"type":"devices.capabilities.color_setting","instance":"colorTemperatureK","state":{"value":4000}}
    ]}}
    """#
}

// MARK: - Test doubles

private actor ExecutionRecorder {
    private(set) var values: [Double] = []
    func append(_ value: Double) { values.append(value) }
}

private final class MemorySecretBackend: SmartLightSecretStoreBackend {
    private var storage: [String: Data] = [:]
    func load(service: String, account: String) -> Data? { storage["\(service)::\(account)"] }
    func save(service: String, account: String, data: Data) { storage["\(service)::\(account)"] = data }
    func clear(service: String, account: String) { storage.removeValue(forKey: "\(service)::\(account)") }
}

/// Answers requests from a table keyed by method + path, and records what was sent.
nonisolated final class SmartLightStubProtocol: URLProtocol, @unchecked Sendable {
    enum Response {
        case http(Int, String)
        case failure(URLError)
    }

    struct Recorded {
        var method: String
        var path: String
        var body: String?
        var headers: [String: String]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var table: [String: [Response]] = [:]
    nonisolated(unsafe) private static var recorded: [Recorded] = []

    static var requests: [Recorded] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        table = [:]
        recorded = []
    }

    static func stub(_ method: String, _ path: String, status: Int, body: String, onlyIfUnset: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        if onlyIfUnset, table["\(method) \(path)"] != nil { return }
        table["\(method) \(path)"] = [.http(status, body)]
    }

    static func stub(_ method: String, _ path: String, error: URLError) {
        lock.lock(); defer { lock.unlock() }
        table["\(method) \(path)"] = [.failure(error)]
    }

    /// Answers in order; the last response repeats.
    static func stubSequence(_ method: String, _ path: String, responses: [Response]) {
        lock.lock(); defer { lock.unlock() }
        table["\(method) \(path)"] = responses
    }

    private static func next(for request: URLRequest) -> Response {
        lock.lock(); defer { lock.unlock() }
        let method = request.httpMethod ?? "GET"
        let path = request.url?.path ?? ""
        var body: String?
        if let data = request.httpBody ?? request.httpBodyStream.map(readAll) {
            body = String(data: data, encoding: .utf8)
        }
        recorded.append(Recorded(method: method, path: path, body: body, headers: request.allHTTPHeaderFields ?? [:]))
        let key = "\(method) \(path)"
        guard var queue = table[key], let first = queue.first else {
            return .http(404, #"{"errors":[{"description":"not stubbed"}]}"#)
        }
        if queue.count > 1 {
            queue.removeFirst()
            table[key] = queue
        }
        return first
    }

    private static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        switch Self.next(for: request) {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .http(let status, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
