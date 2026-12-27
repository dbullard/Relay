//
//  PCOTokenRefreshTests.swift
//  RelayTests
//
//  Planning Center token refresh is shared by every client (one refresh for many 401s),
//  happens before the token expires, and plan items are paged past 100. No network: a stub
//  URLProtocol stands in for Planning Center and a stub refresher for its OAuth endpoint.
//

import XCTest
@testable import Relay

@MainActor
final class PCOTokenRefreshTests: XCTestCase {
    private var store: MemoryPCOTokenStore!
    private var refresher: CountingPCORefresher!
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        PCOStubProtocol.reset()
        store = MemoryPCOTokenStore()
        refresher = CountingPCORefresher()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PCOStubProtocol.self]
        session = URLSession(configuration: configuration)
    }

    override func tearDown() async throws {
        PCOStubProtocol.reset()
        try await super.tearDown()
    }

    private func makeClient() -> PCOClient {
        PCOClient(tokenRefresher: refresher, tokenStore: store, session: session)
    }

    /// Two clients (two tiles, say) meet a 401 at the same time: one refresh, both succeed.
    func testConcurrent401sShareOneRefresh() async throws {
        store.saveTokens(OAuthTokens(accessToken: "old", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        refresher.newTokens = OAuthTokens(accessToken: "new", refreshToken: "r2", expiresAt: Date().addingTimeInterval(7200))
        PCOStubProtocol.acceptedToken = "new"
        PCOStubProtocol.serviceTypes = #"{"data":[{"id":"1","type":"ServiceType","attributes":{"name":"Sunday"}}]}"#

        let first = makeClient()
        let second = makeClient()
        let taskA = Task { try await first.fetchServiceTypes() }
        let taskB = Task { try await second.fetchServiceTypes() }
        let resultA = try await taskA.value
        let resultB = try await taskB.value

        XCTAssertEqual(resultA.first?.attributes.name, "Sunday")
        XCTAssertEqual(resultB.first?.attributes.name, "Sunday")
        XCTAssertEqual(refresher.calls, ["r1"], "Both 401s should share one refresh")
        XCTAssertEqual(store.loadTokens()?.accessToken, "new")
    }

    /// A token about to expire is refreshed before the request, so no 401 is met.
    func testTokenNearExpiryIsRefreshedFirst() async throws {
        store.saveTokens(OAuthTokens(accessToken: "old", refreshToken: "r1", expiresAt: Date().addingTimeInterval(60)))
        refresher.newTokens = OAuthTokens(accessToken: "new", refreshToken: "r2", expiresAt: Date().addingTimeInterval(7200))
        PCOStubProtocol.acceptedToken = "new"
        PCOStubProtocol.serviceTypes = #"{"data":[]}"#

        _ = try await makeClient().fetchServiceTypes()

        XCTAssertEqual(refresher.calls, ["r1"])
        XCTAssertEqual(PCOStubProtocol.sentTokens, ["new"], "The only request should carry the refreshed token")
    }

    func testFreshTokenIsNotRefreshed() async throws {
        store.saveTokens(OAuthTokens(accessToken: "good", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        PCOStubProtocol.acceptedToken = "good"
        PCOStubProtocol.serviceTypes = #"{"data":[]}"#

        _ = try await makeClient().fetchServiceTypes()

        XCTAssertTrue(refresher.calls.isEmpty)
    }

    /// A caller whose 401 arrives after another caller already refreshed uses the new token.
    func testAlreadyReplacedTokenIsNotRefreshedAgain() async throws {
        store.saveTokens(OAuthTokens(accessToken: "new", refreshToken: "r2", expiresAt: Date().addingTimeInterval(3600)))
        let tokens = try await PCOTokenRefreshCoordinator.shared.refresh(
            staleAccessToken: "old", refresher: refresher, store: store
        )
        XCTAssertEqual(tokens.accessToken, "new")
        XCTAssertTrue(refresher.calls.isEmpty)
    }

    /// A failed refresh leaves the 401 as the error and doesn't loop.
    func testFailedRefreshSurfacesTheError() async {
        store.saveTokens(OAuthTokens(accessToken: "old", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        refresher.failure = NSError(domain: "OAuth", code: -3)
        PCOStubProtocol.acceptedToken = "never"

        do {
            _ = try await makeClient().fetchServiceTypes()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual((error as NSError).code, 401)
        }
        XCTAssertEqual(refresher.calls, ["r1"])
    }

    /// A plan with more than 100 items comes back whole, with included resources merged once.
    func testPlanItemsArePagedPast100() async throws {
        store.saveTokens(OAuthTokens(accessToken: "good", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        PCOStubProtocol.acceptedToken = "good"
        PCOStubProtocol.itemPages = [
            Self.itemsPage(ids: 1...100, songID: "s1"),
            Self.itemsPage(ids: 101...130, songID: "s1"),
        ]
        PCOStubProtocol.planTimes = #"{"data":[]}"#

        let result = try await makeClient().fetchItemsAndTimes(serviceTypeID: "7", planID: "9")

        XCTAssertEqual(result.items.data.count, 130)
        XCTAssertEqual(result.items.data.last?.id, "130")
        XCTAssertEqual(result.items.included?.count, 1, "The song included on both pages is kept once")
        XCTAssertEqual(PCOStubProtocol.itemOffsets, [nil, "100"])
    }

    // MARK: - LIVE actions

    /// A LIVE action is a POST to the documented path; a 401 (not run) is retried once.
    func testLiveActionPostsAndRetriesOnlyAfterA401() async throws {
        store.saveTokens(OAuthTokens(accessToken: "old", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        refresher.newTokens = OAuthTokens(accessToken: "new", refreshToken: "r2", expiresAt: Date().addingTimeInterval(7200))
        PCOStubProtocol.acceptedToken = "new"
        PCOStubProtocol.liveActionStatus = 200

        try await makeClient().sendLiveAction(.next, serviceTypeID: "7", planID: "9", liveID: "9", deadline: Date().addingTimeInterval(30))

        XCTAssertEqual(PCOStubProtocol.sentTokens, ["old", "new"])
        XCTAssertEqual(PCOStubProtocol.liveActions, ["POST /services/v2/service_types/7/plans/9/live/9/go_to_next_item"])
    }

    func testLiveActionIsSentOnceWhenRefusedOrUnclear() async throws {
        store.saveTokens(OAuthTokens(accessToken: "good", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        PCOStubProtocol.acceptedToken = "good"

        PCOStubProtocol.liveActionStatus = 403
        do {
            try await makeClient().sendLiveAction(.previous, serviceTypeID: "7", planID: "9", liveID: "9", deadline: Date().addingTimeInterval(30))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? PCOLiveCommandError, .refused(status: 403))
        }
        PCOStubProtocol.liveActionStatus = 502
        do {
            try await makeClient().sendLiveAction(.previous, serviceTypeID: "7", planID: "9", liveID: "9", deadline: Date().addingTimeInterval(30))
            XCTFail("Expected an error")
        } catch {
            XCTAssertNil(error as? PCOLiveCommandError, "a server error doesn't say the action was refused")
        }
        XCTAssertEqual(PCOStubProtocol.liveActions.count, 2)
    }

    func testLiveActionIsNotSentPastItsDeadline() async throws {
        store.saveTokens(OAuthTokens(accessToken: "good", refreshToken: "r1", expiresAt: Date().addingTimeInterval(3600)))
        PCOStubProtocol.acceptedToken = "good"
        do {
            try await makeClient().sendLiveAction(.next, serviceTypeID: "7", planID: "9", liveID: "9", deadline: Date().addingTimeInterval(-1))
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? PCOLiveCommandError, .tooLate)
        }
        XCTAssertEqual(PCOStubProtocol.sentTokens, [])
    }

    private static func itemsPage(ids: ClosedRange<Int>, songID: String) -> String {
        let items = ids.map { #"{"id":"\#($0)","type":"Item","attributes":{"title":"Item \#($0)","sequence":\#($0)}}"# }
        let song = #"{"id":"\#(songID)","type":"Song","attributes":{"title":"Song"}}"#
        return #"{"data":[\#(items.joined(separator: ","))],"included":[\#(song)]}"#
    }
}

// MARK: - Stubs

private final class MemoryPCOTokenStore: TokenStore {
    private let lock = NSLock()
    private var tokens: OAuthTokens?
    func loadTokens() -> OAuthTokens? { lock.lock(); defer { lock.unlock() }; return tokens }
    func saveTokens(_ tokens: OAuthTokens?) { lock.lock(); self.tokens = tokens; lock.unlock() }
    func clear() { saveTokens(nil) }
}

private final class CountingPCORefresher: PCOTokenRefreshing, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [String] = []
    var newTokens: OAuthTokens?
    var failure: Error?

    var calls: [String] { lock.lock(); defer { lock.unlock() }; return _calls }

    func refreshTokens(refreshToken: String) async throws -> OAuthTokens {
        lock.withLock { _calls.append(refreshToken) }
        // Slow enough that a second caller arrives while this one is in flight.
        try await Task.sleep(nanoseconds: 200_000_000)
        if let failure { throw failure }
        return newTokens!
    }
}

/// Planning Center stand-in: answers 401 unless the request carries `acceptedToken`.
nonisolated final class PCOStubProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var _acceptedToken = ""
    nonisolated(unsafe) private static var _serviceTypes = #"{"data":[]}"#
    nonisolated(unsafe) private static var _planTimes = #"{"data":[]}"#
    nonisolated(unsafe) private static var _itemPages: [String] = []
    nonisolated(unsafe) private static var _sentTokens: [String] = []
    nonisolated(unsafe) private static var _itemOffsets: [String?] = []

    nonisolated(unsafe) private static var _liveActionStatus = 200
    nonisolated(unsafe) private static var _liveActions: [String] = []

    private static func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    static var acceptedToken: String {
        get { locked { _acceptedToken } }
        set { locked { _acceptedToken = newValue } }
    }
    static var serviceTypes: String {
        get { locked { _serviceTypes } }
        set { locked { _serviceTypes = newValue } }
    }
    static var planTimes: String {
        get { locked { _planTimes } }
        set { locked { _planTimes = newValue } }
    }
    static var itemPages: [String] {
        get { locked { _itemPages } }
        set { locked { _itemPages = newValue } }
    }
    static var liveActionStatus: Int {
        get { locked { _liveActionStatus } }
        set { locked { _liveActionStatus = newValue } }
    }
    static var liveActions: [String] { locked { _liveActions } }
    static var sentTokens: [String] { locked { _sentTokens } }
    static var itemOffsets: [String?] { locked { _itemOffsets } }

    static func reset() {
        locked {
            _acceptedToken = ""
            _serviceTypes = #"{"data":[]}"#
            _planTimes = #"{"data":[]}"#
            _itemPages = []
            _sentTokens = []
            _itemOffsets = []
            _liveActionStatus = 200
            _liveActions = []
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let token = (request.value(forHTTPHeaderField: "Authorization") ?? "").replacingOccurrences(of: "Bearer ", with: "")
        let (status, body): (Int, String) = Self.locked {
            Self._sentTokens.append(token)
            guard token == Self._acceptedToken else {
                return (401, #"{"errors":[{"title":"Unauthorized"}]}"#)
            }
            if url.path.contains("/live/") {
                Self._liveActions.append("\(self.request.httpMethod ?? "?") \(url.path)")
                return (Self._liveActionStatus, "{}")
            }
            if url.path.hasSuffix("/items") {
                let offset = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "offset" }?.value
                Self._itemOffsets.append(offset)
                let index = (Int(offset ?? "0") ?? 0) / 100
                return (200, index < Self._itemPages.count ? Self._itemPages[index] : #"{"data":[]}"#)
            }
            if url.path.hasSuffix("/plan_times") { return (200, Self._planTimes) }
            if url.path.hasSuffix("/service_types") { return (200, Self._serviceTypes) }
            return (404, #"{"errors":[]}"#)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
