import XCTest
@testable import Relay

/// Model logic for modules that only had culling and retired-node coverage: Webpage URL and
/// refresh handling, the YouTube poll clamp, Roster Picker roster resolution, and the old
/// Time-module "timecode" mode moving to the Timecode module.
@MainActor
final class ModuleModelLogicTests: XCTestCase {

    // MARK: - Webpage

    func test_webpageURL_addsHTTPSWhenNoSchemeIsTyped() {
        var model = WebpageModuleModel()
        model.urlString = "  relay.example.org/status  "
        XCTAssertEqual(model.normalizedURL?.absoluteString, "https://relay.example.org/status")
    }

    func test_webpageURL_keepsHTTPAndHTTPS() {
        var model = WebpageModuleModel()
        model.urlString = "http://10.0.0.5:8080/page"
        XCTAssertEqual(model.normalizedURL?.absoluteString, "http://10.0.0.5:8080/page")
        model.urlString = "HTTPS://example.com"
        XCTAssertEqual(model.normalizedURL?.absoluteString, "HTTPS://example.com")
    }

    func test_webpageURL_rejectsOtherSchemesAndBlank() {
        var model = WebpageModuleModel()
        model.urlString = "file:///etc/hosts"
        XCTAssertNil(model.normalizedURL)
        model.urlString = "ftp://example.com"
        XCTAssertNil(model.normalizedURL)
        model.urlString = "   "
        XCTAssertNil(model.normalizedURL)
    }

    func test_webpageRefresh_offBelow15SecondsAndClampedTo15To3600() {
        var model = WebpageModuleModel()
        model.refreshIntervalSeconds = 0
        XCTAssertNil(model.effectiveRefreshIntervalSeconds, "0 means refresh is off")
        model.refreshIntervalSeconds = 14
        XCTAssertNil(model.effectiveRefreshIntervalSeconds)
        model.refreshIntervalSeconds = 15
        XCTAssertEqual(model.effectiveRefreshIntervalSeconds, 15)
        model.refreshIntervalSeconds = 99_999
        XCTAssertEqual(model.effectiveRefreshIntervalSeconds, 3600)
        model.refreshIntervalSeconds = .infinity
        XCTAssertNil(model.effectiveRefreshIntervalSeconds)
        XCTAssertEqual(model.clampedRefreshIntervalSeconds, 15, "a non-finite value shows as the minimum")
    }

    // MARK: - YouTube Stream Monitor

    func test_youtubePollInterval_clampedTo10To60() {
        var model = YouTubeStreamMonitorModuleModel()
        model.pollIntervalSeconds = 1
        XCTAssertEqual(model.clampedPollIntervalSeconds, 10)
        model.pollIntervalSeconds = 600
        XCTAssertEqual(model.clampedPollIntervalSeconds, 60)
        model.pollIntervalSeconds = .nan
        XCTAssertEqual(model.clampedPollIntervalSeconds, 15)
    }

    func test_youtubeOldSavedField_isIgnoredOnLoad() throws {
        // allowInteractionInLiveMode was never used and has been removed; old files still load.
        let json = #"{"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","pollIntervalSeconds":30,"allowInteractionInLiveMode":true}"#
        let model = try JSONDecoder().decode(YouTubeStreamMonitorModuleModel.self, from: Data(json.utf8))
        XCTAssertEqual(model.pollIntervalSeconds, 30)
    }

    // MARK: - Roster Picker

    func test_rosterPicker_prefersLiveSharedRoster() {
        let column = DashboardRosterColumn(title: "Role")
        let live = DashboardRoster(name: "Band", columns: [column], rows: [DashboardRosterRow(values: [column.id.uuidString: "Keys"])])
        let model = RosterPickerModuleModel(
            selectedRosterID: live.id,
            cachedRosterColumns: [DashboardRosterColumn(title: "Stale")],
            cachedRosterRows: []
        )
        let resolved = RosterPickerModuleView.resolveRoster(model: model, tab: DashboardTab(name: "T", tiles: []), sharedRosters: [live])
        XCTAssertEqual(resolved.columns, [column])
        XCTAssertEqual(resolved.rows.count, 1)
    }

    func test_rosterPicker_fallsBackToCachedCopyWhenRosterIsNotShared() {
        let cachedColumn = DashboardRosterColumn(title: "Cached")
        let model = RosterPickerModuleModel(
            selectedRosterID: UUID(),
            cachedRosterColumns: [cachedColumn],
            cachedRosterRows: [DashboardRosterRow()]
        )
        let resolved = RosterPickerModuleView.resolveRoster(model: model, tab: DashboardTab(name: "T", tiles: []), sharedRosters: [])
        XCTAssertEqual(resolved.columns, [cachedColumn])
        XCTAssertEqual(resolved.rows.count, 1)
    }

    func test_rosterPicker_usesTabRosterWhenNoneIsSelected() {
        var tab = DashboardTab(name: "T", tiles: [])
        let tabColumn = DashboardRosterColumn(title: "Tab")
        tab.rosterColumns = [tabColumn]
        tab.rosterRows = [DashboardRosterRow(), DashboardRosterRow()]
        let resolved = RosterPickerModuleView.resolveRoster(model: RosterPickerModuleModel(), tab: tab, sharedRosters: [])
        XCTAssertEqual(resolved.columns, [tabColumn])
        XCTAssertEqual(resolved.rows.count, 2)
    }

    // MARK: - Time → Timecode migration

    private func decodeModule(_ json: String) throws -> DashboardModuleModel {
        try JSONDecoder().decode(DashboardModuleModel.self, from: Data(json.utf8))
    }

    func test_timeModuleInTimecodeMode_becomesATimecodeModule() throws {
        let json = """
        {"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","order":3,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"time"},"timeConfig":{"modeRaw":"timecode","showHeader":false}}
        """
        let module = try decodeModule(json)
        guard case .timecode = module.kind else {
            return XCTFail("expected .timecode, got \(module.kind)")
        }
        XCTAssertNil(module.timeConfig)
        XCTAssertEqual(module.timecodeConfig?.showHeader, false, "the title setting carries over")
        XCTAssertEqual(module.order, 3)
    }

    func test_timeModuleInClockMode_staysATimeModule() throws {
        let json = """
        {"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","order":0,"paddingTop":0,"paddingBottom":0,
         "kind":{"type":"time"},"timeConfig":{"modeRaw":"countdown","countdownSeconds":90}}
        """
        let module = try decodeModule(json)
        guard case .time = module.kind else {
            return XCTFail("expected .time, got \(module.kind)")
        }
        XCTAssertEqual(module.timeConfig?.modeRaw, "countdown")
        XCTAssertEqual(module.timeConfig?.countdownSeconds, 90)
        XCTAssertNil(module.timecodeConfig)
    }

    func test_moduleWithNoKind_isStillATimeModule() throws {
        let module = try decodeModule(#"{"id":"6A0E3C55-2F5B-4C51-9C8A-6E2E1D7B9F10","order":0}"#)
        guard case .time = module.kind else {
            return XCTFail("expected .time, got \(module.kind)")
        }
    }

    // MARK: - Removed fields

    func test_rtaAndSpectrogramOldArmedField_isIgnoredOnLoad() throws {
        let rta = try JSONDecoder().decode(RTAModuleModel.self, from: Data(#"{"isArmedByUser":true,"opacity":0.5}"#.utf8))
        XCTAssertEqual(rta.opacity, 0.5)
        let spectrogram = try JSONDecoder().decode(
            SpectrogramModuleModel.self,
            from: Data(#"{"isArmedByUser":true,"showTimeAxis":true,"scrollRate":30}"#.utf8)
        )
        XCTAssertEqual(spectrogram.scrollRate, 30)
    }
}
