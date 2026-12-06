import XCTest
@testable import Relay

/// Module models with hand-written decoders: every field must survive a save, and missing
/// keys must fall back to defaults instead of failing the module.
@MainActor
final class TolerantModuleDecodingTests: XCTestCase {

    private func roundTrip<T: Codable & Equatable>(_ value: T, file: StaticString = #filePath, line: UInt = #line) throws {
        let decoded = try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
        XCTAssertEqual(decoded, value, "a field is missing from \(T.self)'s decoder", file: file, line: line)
    }

    private func decodeEmpty<T: Decodable>(_ type: T.Type) throws -> T {
        try JSONDecoder().decode(T.self, from: Data("{}".utf8))
    }

    func test_everyFieldSurvivesASave() throws {
        try roundTrip(ImageModuleModel(
            displayName: "Logo", cachedFilePath: "/tmp/a.png", relayFileHash: "abc",
            contentMode: .fill, backgroundColor: CodableColor(red: 0.2, green: 0.3, blue: 0.4, alpha: 1)
        ))
        try roundTrip(WebpageModuleModel(
            urlString: "example.org", refreshIntervalSeconds: 60, sessionMode: .privateSession,
            renderMode: .desktop, allowInteractionInLiveMode: true
        ))
        try roundTrip(YouTubeStreamMonitorModuleModel(
            selectedBroadcastID: "b1", selectedBroadcastTitle: "Sunday", selectedStreamID: "s1",
            pollIntervalSeconds: 30, showHealthDetails: false, allowInteractionInLiveMode: true
        ))
        try roundTrip(RosterPickerModuleModel(
            selectedRosterID: UUID(), header: nil, selectedColumnID: "c", selectedRowID: UUID(),
            showsHeaderBackground: false, showsColumnName: false, showsRowNumber: true
        ))
        try roundTrip(TimecodeModuleConfig(timecodeMIDISourceID: 12345, showHeader: false))
        try roundTrip(SeparatorModuleModel(thickness: 5, style: .dotted, color: CodableColor(red: 1, green: 0, blue: 0)))
        try roundTrip(RosterTeamAssignmentsConfig(
            selectedRosterID: UUID(), nameColumnID: UUID(), positionColumnID: UUID(),
            teamColumnID: UUID(), notesColumnID: UUID(), sortMode: .teamName,
            groupByTeam: true, showHeader: false,
            extras: RosterTeamAssignmentsExtras(byRowID: [:], showPersonAvatars: false)
        ))
        try roundTrip(LiveTranscriptionModuleModel(
            isEnabled: false, label: "Pastor", showsDiagnostics: false, sources: [],
            quality: .high, includeTimestampsInExport: false, includeSourceNamesInExport: false,
            usesRelativeTimestamps: true
        ))
        var document = DocumentModuleModel()
        document.displayName = "Run sheet"
        document.fileBookmarkData = Data([1, 2, 3])
        document.cachedFilePath = "/tmp/a.pdf"
        document.filePath = "/Users/x/a.pdf"
        document.snapshotImageData = Data([4, 5])
        document.snapshotPixelSize = 800
        document.snapshotUpdatedAt = Date(timeIntervalSinceReferenceDate: 1000)
        document.selectedPageIndex = 2
        document.pdfPageCount = 9
        try roundTrip(document)
    }

    func test_missingKeysTakeDefaults() throws {
        let webpage = try decodeEmpty(WebpageModuleModel.self)
        XCTAssertEqual(webpage.urlString, "")
        XCTAssertEqual(webpage.sessionMode, .rememberLogin)
        XCTAssertFalse(webpage.allowInteractionInLiveMode)

        let youtube = try decodeEmpty(YouTubeStreamMonitorModuleModel.self)
        XCTAssertEqual(youtube.pollIntervalSeconds, 15)
        XCTAssertTrue(youtube.showHealthDetails)

        let picker = try decodeEmpty(RosterPickerModuleModel.self)
        XCTAssertNil(picker.header, "an absent optional stays nil, as before")
        XCTAssertTrue(picker.showsHeaderBackground)

        XCTAssertEqual(try decodeEmpty(TimecodeModuleConfig.self).timecodeMIDISourceID, -1)
        XCTAssertEqual(try decodeEmpty(SeparatorModuleModel.self).thickness, 2)
        XCTAssertEqual(try decodeEmpty(RosterTeamAssignmentsConfig.self).sortMode, .rosterOrder)
        XCTAssertEqual(try decodeEmpty(LiveTranscriptionModuleModel.self).label, "Live Transcription")
        XCTAssertEqual(try decodeEmpty(ImageModuleModel.self).contentMode, .fit)
        XCTAssertEqual(try decodeEmpty(DocumentModuleModel.self).selectedPageIndex, 0)
    }

    func test_explicitNullOptionalStaysNil() throws {
        let picker = try JSONDecoder().decode(RosterPickerModuleModel.self, from: Data(#"{"header":null}"#.utf8))
        XCTAssertNil(picker.header)
    }
}
