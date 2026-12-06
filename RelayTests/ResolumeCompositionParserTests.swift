import XCTest
@testable import Relay

/// Resolume's `GET /api/v1/composition`, parsed into layers, clips and columns.
/// The fixture follows Resolume's REST docs; field shapes, units (milliseconds), play-mode and
/// connected names were checked against Arena 7.29 on 2026-12-05.
final class ResolumeCompositionParserTests: XCTestCase {

    static let fixtureText = """
    {"name":{"value":"Sunday"},"tempocontroller":{"tempo":{"value":120}},
     "columns":[{"id":11,"name":{"value":"Walk-in"}},{"id":12,"name":{"value":"Service"}}],
     "layers":[
      {"id":1,"name":{"value":"Background"},"clips":[
        {"id":101,"name":{"value":"Walk-in Loop"},"connected":{"value":"Connected"},
         "transport":{"position":{"id":9001,"value":79000,"min":0,"max":240000},
                      "controls":{"playmode":{"value":"Loop"},"playdirection":{"value":">"},"speed":{"value":1}}},
         "thumbnail":{"size":20480,"last_update":"1733400000000","is_default":false}},
        {"id":102,"name":{"value":""},"connected":{"value":"Empty"}}]},
      {"id":2,"name":{"value":"Countdown"},"clips":[
        {"id":201,"name":{"value":"Countdown 5"},"connected":{"value":"Previewing"},
         "transport":{"position":{"id":9002,"value":0,"min":0,"max":300000},
                      "controls":{"playmode":{"value":"Play Once & Hold"},"playdirection":{"value":">"},"speed":{"value":1}}}}]}]}
    """

    static func json(_ text: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    static var fixture: [String: Any] { json(fixtureText) }
    private var fixture: [String: Any] { Self.fixture }

    /// A one-layer composition with the given clips (JSON objects).
    private func layer(clips: [String]) -> [String: Any] {
        Self.json(#"{"layers":[{"id":1,"name":{"value":"L"},"clips":["# + clips.joined(separator: ",") + "]}]}")
    }

    private func clip(id: Int, connected: String, playmode: String? = "Loop", direction: String = ">") -> String {
        let mode = playmode.map { #","playmode":{"value":"\#($0)"}"# } ?? ""
        return #"{"id":\#(id),"name":{"value":"C\#(id)"},"connected":{"value":"\#(connected)"},"transport":{"position":{"id":\#(id + 1000),"value":0,"min":0,"max":1000},"controls":{"playdirection":{"value":"\#(direction)"}\#(mode)}}}"#
    }

    func test_parsesNameBpmLayersAndColumns() {
        let c = ResolumeComposition.parse(fixture)
        XCTAssertEqual(c.name, "Sunday")
        XCTAssertEqual(c.bpm, 120)
        XCTAssertEqual(c.layers.map(\.index), [1, 2])
        XCTAssertEqual(c.layers.map(\.name), ["Background", "Countdown"])
        XCTAssertEqual(c.columns, [ResolumeColumn(index: 1, name: "Walk-in"), ResolumeColumn(index: 2, name: "Service")])
    }

    func test_playingClipReadsTransport() {
        let clip = ResolumeComposition.parse(fixture).layers[0].playingClip
        XCTAssertEqual(clip?.name, "Walk-in Loop")
        XCTAssertEqual(clip?.id, 101)
        XCTAssertEqual(clip?.layerIndex, 1)
        XCTAssertEqual(clip?.clipIndex, 1)
        XCTAssertEqual(clip?.positionParamID, 9001)
        XCTAssertEqual(clip?.positionMs, 79000)
        XCTAssertEqual(clip?.durationMs, 240000)
        XCTAssertEqual(clip?.speed, 1)
        XCTAssertEqual(clip?.playsOnce, false)
        XCTAssertEqual(clip?.isPaused, false)
        XCTAssertEqual(clip?.thumbnailLastUpdate, "1733400000000")
        XCTAssertEqual(clip?.thumbnailIsDefault, false)
    }

    func test_previewingOnlyIsNotPlaying() {
        let layer = ResolumeComposition.parse(fixture).layers[1]
        XCTAssertNil(layer.playingClip)
        XCTAssertEqual(layer.clips.first?.isPlaying, false)
    }

    func test_emptySlotIsMarkedEmpty() {
        let slot = ResolumeComposition.parse(fixture).layers[0].clips[1]
        XCTAssertTrue(slot.isEmpty)
        XCTAssertEqual(slot.clipIndex, 2)
    }

    func test_playModes() {
        func playsOnce(_ mode: String?) -> Bool? {
            ResolumeComposition.parse(layer(clips: [clip(id: 1, connected: "Connected", playmode: mode)])).layers[0].playingClip?.playsOnce
        }
        XCTAssertEqual(playsOnce("Play Once & Clear"), true)
        XCTAssertEqual(playsOnce("Play Once & Hold"), true)
        XCTAssertEqual(playsOnce("Loop"), false)
        XCTAssertEqual(playsOnce("Bounce"), false)
        XCTAssertEqual(playsOnce("Random"), false)
        XCTAssertEqual(playsOnce(nil), false)
    }

    func test_pausedWhenDirectionIsPause() {
        let c = ResolumeComposition.parse(layer(clips: [clip(id: 1, connected: "Connected", direction: "||")]))
        XCTAssertEqual(c.layers[0].playingClip?.isPaused, true)
    }

    func test_connectedAndPreviewingCountsAsPlaying() {
        let c = ResolumeComposition.parse(layer(clips: [clip(id: 1, connected: "Connected & previewing")]))
        XCTAssertEqual(c.layers[0].playingClip?.id, 1)
    }

    func test_twoConnectedClipsOnOneLayer_picksLastConnected() {
        let c = ResolumeComposition.parse(layer(clips: [
            clip(id: 1, connected: "Connected"),
            clip(id: 2, connected: "Disconnected"),
            clip(id: 3, connected: "Connected")
        ]))
        XCTAssertEqual(c.layers[0].playingClip?.id, 3)
    }

    func test_defaultThumbnailIsMarked() {
        let c = ResolumeComposition.parse(Self.json(
            #"{"layers":[{"clips":[{"id":5,"connected":{"value":"Connected"},"thumbnail":{"size":10,"last_update":"0","is_default":true}}]}]}"#
        ))
        XCTAssertEqual(c.layers[0].playingClip?.thumbnailIsDefault, true)
    }

    func test_hashInDefaultNamesIsTheNumber() {
        // Arena 7.29 sends unnamed layers and columns as "Layer #" / "Column #".
        let c = ResolumeComposition.parse(Self.json("""
        {"columns":[{"name":{"value":"Column #"}},{"name":{"value":"Column #"}}],
         "layers":[{"name":{"value":"Layer #"}},{"name":{"value":"Countdown"}},{"name":{"value":"Layer #"}}]}
        """))
        XCTAssertEqual(c.layers.map(\.name), ["Layer 1", "Countdown", "Layer 3"])
        XCTAssertEqual(c.columns.map(\.name), ["Column 1", "Column 2"])
    }

    func test_missingFieldsDoNotCrash() {
        let empty = ResolumeComposition.parse([:])
        XCTAssertNil(empty.name)
        XCTAssertTrue(empty.layers.isEmpty)
        let bare = ResolumeComposition.parse(Self.json(#"{"layers":[{}]}"#))
        XCTAssertEqual(bare.layers.count, 1)
        XCTAssertEqual(bare.layers[0].index, 1)
        XCTAssertNil(bare.layers[0].playingClip)
    }
}
