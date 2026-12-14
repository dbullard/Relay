//
//  LANConcurrentPeerFetchTests.swift
//  RelayTests
//
//  Linked-computer poll passes ask every peer at once, so one slow or dead computer costs
//  its own timeout alongside the others instead of delaying everyone after it.
//

import XCTest
@testable import Relay

final class LANConcurrentPeerFetchTests: XCTestCase {
    private var session: URLSession!

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SlowPeerProtocol.self]
        session = URLSession(configuration: configuration)
    }

    func testSlowPeersAreAskedTogether() async {
        let requests: [(key: String, request: URLRequest)] = (1...4).map { index in
            (key: "peer\(index)", request: URLRequest(url: URL(string: "http://peer\(index).test/sharedTabs?delay=0.6")!))
        }

        let started = Date()
        let results = await LANSharedTabsService.fetchConcurrently(requests, session: session)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertEqual(Set(results.keys), ["peer1", "peer2", "peer3", "peer4"])
        // One after another would take 2.4 s.
        XCTAssertLessThan(elapsed, 1.8, "Peers should be asked at the same time")
        for (key, result) in results {
            let (data, response) = try! result.get()
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "peer\(key.dropFirst(4)).test")
        }
    }

    func testAFailingPeerDoesNotSpoilTheOthers() async {
        let requests: [(key: String, request: URLRequest)] = [
            (key: "up", request: URLRequest(url: URL(string: "http://up.test/peer/v1")!)),
            (key: "down", request: URLRequest(url: URL(string: "http://down.test/peer/v1?fail=1")!)),
        ]

        let results = await LANSharedTabsService.fetchConcurrently(requests, session: session)

        XCTAssertNoThrow(try results["up"]?.get())
        XCTAssertThrowsError(try results["down"]?.get())
    }

    func testNoRequestsReturnsNothing() async {
        let results = await LANSharedTabsService.fetchConcurrently([(key: String, request: URLRequest)](), session: session)
        XCTAssertTrue(results.isEmpty)
    }
}

/// Answers 200 with the host name, after `delay` seconds, or fails when `fail` is set.
private nonisolated final class SlowPeerProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let delay = Double(items.first { $0.name == "delay" }?.value ?? "0") ?? 0
        let fails = items.contains { $0.name == "fail" }
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            if fails {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
                return
            }
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data((url.host ?? "").utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}
