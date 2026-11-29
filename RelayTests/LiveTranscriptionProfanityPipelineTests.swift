import SwiftUI
import XCTest
@testable import Relay

/// Drives recognizer results through the Live Transcription controller's real path and checks
/// that the profanity filter reaches the transcript, including for sources that were never
/// linked to a transcription input (dashboards saved before inputs existed, or opened on a
/// computer that had already run the one-time link migration).
@MainActor
final class LiveTranscriptionProfanityPipelineTests: XCTestCase {
    private var savedInputs: [TranscriptionInputConfig] = []
    private let danteUID = "AUDINATE-DVS-UID"

    override func setUp() {
        super.setUp()
        savedInputs = TranscriptionInputsConfigStore.shared.inputs
    }

    override func tearDown() {
        TranscriptionInputsConfigStore.shared.inputs = savedInputs
        super.tearDown()
    }

    private func source(linkedTo input: TranscriptionInputConfig?, channelIndex: Int = 0) -> LiveTranscriptionSourceConfig {
        LiveTranscriptionSourceConfig(
            kind: .microphone,
            displayName: "Dante Virtual Soundcard",
            channelName: "MD",
            deviceUID: danteUID,
            channelIndex: channelIndex,
            color: CodableColor(.white),
            transInputID: input?.id
        )
    }

    private func transcript(
        for source: LiveTranscriptionSourceConfig,
        tileProfanity: LiveTranscriptionProfanitySettings = LiveTranscriptionProfanitySettings(),
        _ steps: [LiveTranscriptionController.ReplayStep]
    ) -> String {
        let controller = LiveTranscriptionController(
            tabId: UUID(),
            tileId: UUID(),
            settings: LiveTranscriptionModuleModel(sources: [source], profanity: tileProfanity),
            tabSnapshot: DashboardTab(name: "Test", tiles: []),
            transcriptionLocaleIdentifier: nil
        )
        let channel = TranscriptChannel(
            id: source.id,
            displayName: source.transcriptDisplayName,
            color: source.color,
            deviceUID: source.deviceUID,
            channelIndex: source.channelIndex
        )
        return controller.replayForTesting(steps, channel: channel).map(\.displayText).joined(separator: " | ")
    }

    private let kickYourAss: [LiveTranscriptionController.ReplayStep] = [
        .result("kick", at: 0),
        .result("kick your", at: 0.3),
        .result("kick your ass", at: 0.6),
        .silence(at: 2),
    ]

    private func maskingInput(channelIndex: Int = 0) -> TranscriptionInputConfig {
        TranscriptionInputConfig(
            name: "MD",
            deviceUID: danteUID,
            channelIndex: channelIndex,
            profanitySettings: LiveTranscriptionProfanitySettings(mode: .mask)
        )
    }

    func testLinkedSourceIsMasked() {
        let input = maskingInput()
        TranscriptionInputsConfigStore.shared.inputs = [input]
        XCTAssertEqual(transcript(for: source(linkedTo: input), kickYourAss), "kick your •••")
    }

    func testLinkedSourceInProgressLineIsMasked() {
        let input = maskingInput()
        TranscriptionInputsConfigStore.shared.inputs = [input]
        XCTAssertEqual(
            transcript(for: source(linkedTo: input), [.result("that was a pain in the ass", at: 0)]),
            "that was a pain in the •••"
        )
    }

    /// The FOH dashboard: Dante sources with no transInputID, and an input set up for the same
    /// device and channel with the filter on.
    func testUnlinkedSourceUsesInputForSameDeviceAndChannel() {
        TranscriptionInputsConfigStore.shared.inputs = [maskingInput()]
        XCTAssertEqual(transcript(for: source(linkedTo: nil), kickYourAss), "kick your •••")
    }

    func testUnlinkedSourceIgnoresInputOnAnotherChannel() {
        TranscriptionInputsConfigStore.shared.inputs = [maskingInput(channelIndex: 1)]
        XCTAssertEqual(transcript(for: source(linkedTo: nil), kickYourAss), "kick your ass")
    }

    /// With no input to go by, the tile's own profanity setting (from before per-input
    /// settings) still applies instead of silently passing everything through.
    func testUnlinkedSourceWithNoInputUsesTileProfanitySetting() {
        TranscriptionInputsConfigStore.shared.inputs = []
        XCTAssertEqual(
            transcript(for: source(linkedTo: nil), tileProfanity: LiveTranscriptionProfanitySettings(mode: .mask), kickYourAss),
            "kick your •••"
        )
    }

    func testLinkedInputWithFilterOffIsNotOverriddenByTileSetting() {
        var input = maskingInput()
        input.profanitySettings.mode = .off
        TranscriptionInputsConfigStore.shared.inputs = [input]
        XCTAssertEqual(
            transcript(for: source(linkedTo: input), tileProfanity: LiveTranscriptionProfanitySettings(mode: .mask), kickYourAss),
            "kick your ass"
        )
    }
}
