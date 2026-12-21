//
//  OpenDocumentsEventTests.swift
//  RelayTests
//
//  Relay reads the "open documents" Apple event (a Finder double-click, `open file.relay`)
//  itself, because SwiftUI's own handling closed the main window when Home was up or when
//  the file started Relay.
//

#if os(macOS)
import AppKit
import XCTest
@testable import Relay

final class OpenDocumentsEventTests: XCTestCase {
    private func openEvent(directObject: NSAppleEventDescriptor?) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEOpenDocuments),
            targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let directObject { event.setParam(directObject, forKeyword: keyDirectObject) }
        return event
    }

    func testReadsEveryFileInTheList() {
        let a = URL(fileURLWithPath: "/tmp/A Show.relay")
        let b = URL(fileURLWithPath: "/tmp/B.relay")
        let list = NSAppleEventDescriptor.list()
        list.insert(NSAppleEventDescriptor(fileURL: a), at: 1)
        list.insert(NSAppleEventDescriptor(fileURL: b), at: 2)
        XCTAssertEqual(DashboardDocumentController.fileURLs(inOpenDocumentsEvent: openEvent(directObject: list)), [a, b])
    }

    func testReadsASingleFileNotInAList() {
        let a = URL(fileURLWithPath: "/tmp/A.relay")
        let event = openEvent(directObject: NSAppleEventDescriptor(fileURL: a))
        XCTAssertEqual(DashboardDocumentController.fileURLs(inOpenDocumentsEvent: event), [a])
    }

    func testNoFilesGivesNothing() {
        XCTAssertEqual(DashboardDocumentController.fileURLs(inOpenDocumentsEvent: openEvent(directObject: nil)), [])
        let text = NSAppleEventDescriptor(string: "not a file")
        XCTAssertEqual(DashboardDocumentController.fileURLs(inOpenDocumentsEvent: openEvent(directObject: text)), [])
    }
}
#endif
