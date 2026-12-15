import Foundation
import XCTest
@testable import Relay

/// Stands in for Companion in tests: records every request and answers from `reply`, so no
/// test opens a connection.
final class CompanionTestStub: @unchecked Sendable {
    typealias Reply = @Sendable (URLRequest) async throws -> (status: Int, body: String)

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let reply: Reply

    init(_ reply: @escaping Reply) { self.reply = reply }

    convenience init(status: Int, body: String = "") {
        self.init { _ in (status, body) }
    }

    convenience init(throwing code: URLError.Code) {
        self.init { _ in throw URLError(code) }
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var paths: [String] { requests.map { $0.url?.path ?? "" } }

    var client: CompanionClient {
        CompanionClient(transport: { [self] request in
            lock.withLock { recorded.append(request) }
            let answer = try await reply(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: nil)!
            return (Data(answer.body.utf8), response)
        })
    }
}

extension Result where Failure == CompanionError {
    var companionError: CompanionError? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
