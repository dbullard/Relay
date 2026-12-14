//
//  ProPresenterLineReplyReaderTests.swift
//  RelayTests
//
//  The ProPresenter TCP fallback reads a reply over as many reads as it takes, instead of
//  taking the first 64 KB as the whole reply.
//

import XCTest
@testable import Relay

final class ProPresenterLineReplyReaderTests: XCTestCase {
    func testReplySplitAcrossReadsIsJoined() throws {
        let reader = ProPresenterLineReplyReader()
        let big = #"{"items":[\#(Array(repeating: #""slide""#, count: 20_000).joined(separator: ","))]}"#
        let bytes = Data((big + "\r\n").utf8)
        let chunks = stride(from: 0, to: bytes.count, by: 64_000).map { bytes[$0..<min($0 + 64_000, bytes.count)] }
        XCTAssertGreaterThan(chunks.count, 1, "The reply should need more than one read")

        var result: Result<Data, Error>?
        for chunk in chunks {
            result = reader.append(Data(chunk), isComplete: false)
            if result != nil { break }
        }
        XCTAssertEqual(String(decoding: try XCTUnwrap(result).get(), as: UTF8.self), big)
    }

    func testAPartialJSONReplyWaitsForMore() {
        let reader = ProPresenterLineReplyReader()
        XCTAssertNil(reader.append(Data(#"{"a":[1,2"#.utf8), isComplete: false))
        let result = reader.append(Data(#",3]}"#.utf8), isComplete: false)
        XCTAssertEqual(try result?.get(), Data(#"{"a":[1,2,3]}"#.utf8))
    }

    func testOnlyTheFirstLineIsTheReply() {
        let reader = ProPresenterLineReplyReader()
        let result = reader.append(Data("{\"a\":1}\r\n{\"b\":2}\r\n".utf8), isComplete: false)
        XCTAssertEqual(try result?.get(), Data(#"{"a":1}"#.utf8))
    }

    func testClosedStreamReturnsWhatCame() {
        let reader = ProPresenterLineReplyReader()
        XCTAssertNil(reader.append(Data("not json yet".utf8), isComplete: false))
        XCTAssertEqual(try reader.append(nil, isComplete: true)?.get(), Data("not json yet".utf8))
    }

    func testClosedEmptyStreamIsAnError() {
        let reader = ProPresenterLineReplyReader()
        XCTAssertThrowsError(try reader.append(nil, isComplete: true)?.get())
    }
}
