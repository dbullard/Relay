import XCTest
@testable import Relay

/// What the Resolume tile's All layers view says about each layer.
final class ResolumeLayerOverviewTests: XCTestCase {

    private func clip(_ id: Int, _ name: String, connected: String? = "Connected", mode: String = "Loop", position: Int = 0, length: Int? = 10_000, direction: String = ">") -> String {
        let state = connected.map { #","connected":{"value":"\#($0)"}"# } ?? ""
        let max = length.map { #","max":\#($0)"# } ?? ""
        return #"{"id":\#(id),"name":{"value":"\#(name)"}\#(state),"transport":{"position":{"id":\#(id + 1000),"value":\#(position),"min":0\#(max)},"controls":{"playmode":{"value":"\#(mode)"},"playdirection":{"value":"\#(direction)"}}}}"#
    }

    private func layer(_ id: Int, _ name: String, clips: [String] = [], extra: String = "") -> String {
        #"{"id":\#(id),"name":{"value":"\#(name)"},"clips":[\#(clips.joined(separator: ","))]\#(extra)}"#
    }

    private func composition(_ layers: [String], extra: String = "") -> ResolumeComposition {
        ResolumeComposition.parse(ResolumeCompositionParserTests.json(#"{"layers":[\#(layers.joined(separator: ","))]\#(extra)}"#))
    }

    private func rows(_ composition: ResolumeComposition, showsEmpty: Bool = true) -> [ResolumeLayerOverviewRow] {
        ResolumeLayerOverview.rows(for: composition, showsEmpty: showsEmpty)
    }

    private func status(_ clipJSON: String, position: Double? = nil, warning: Int = 30) -> ResolumeLayerStatus {
        let row = rows(composition([layer(1, "A", clips: [clipJSON])]))[0]
        return row.status(positionMs: position ?? row.clip?.positionMs, warningSeconds: warning)
    }

    // MARK: Rows

    func test_everyLayerIsListed_topFirst() {
        let c = composition([layer(1, "Background", clips: [clip(1, "Loop")]), layer(2, "Logo")])
        XCTAssertEqual(rows(c).map(\.layerName), ["Logo", "Background"])
        XCTAssertNil(rows(c)[0].clip)
        XCTAssertEqual(rows(c, showsEmpty: false).map(\.layerName), ["Background"])
    }

    func test_previewingClipIsNotPlaying() {
        XCTAssertNil(rows(composition([layer(1, "A", clips: [clip(1, "P", connected: "Previewing")])]))[0].clip)
    }

    /// A clip left running from another deck isn't in the layer's clips, only in `active_clip`.
    func test_clipFromAnotherDeck_isShown() {
        let c = composition([layer(1, "A", clips: [clip(1, "Other", connected: "Disconnected")], extra: #","active_clip":\#(clip(9, "Walk-in"))"#)])
        XCTAssertEqual(rows(c)[0].clipName, "Walk-in")
        XCTAssertNil(c.layers[0].playingClip, "Now playing still goes by the open deck's clips")
    }

    func test_activeClipThatIsNotConnected_isIgnored() {
        for state in ["Disconnected", "Empty", "Previewing"] {
            let c = composition([layer(1, "A", extra: #","active_clip":\#(clip(9, "X", connected: state))"#)])
            XCTAssertNil(rows(c)[0].clip, state)
        }
        XCTAssertNil(rows(composition([layer(1, "A", extra: #","active_clip":null"#)]))[0].clip)
    }

    func test_unnamedClips() {
        XCTAssertEqual(rows(composition([layer(1, "A", clips: [clip(1, "")])]))[0].clipName, "Clip 1")
        XCTAssertEqual(rows(composition([layer(1, "A", extra: #","active_clip":\#(clip(9, ""))"#)]))[0].clipName, "Unnamed clip")
    }

    // MARK: Opacity

    func test_missingFaders_countAsFull() {
        let row = rows(composition([layer(1, "A")]))[0]
        XCTAssertEqual(row.opacity, 1)
        XCTAssertNil(row.opacityText)
    }

    func test_opacity_combinesLayerMasterAndGroup() {
        let faders = #","master":{"value":0.5,"min":0,"max":1},"video":{"opacity":{"value":0.8,"min":0,"max":1}}"#
        XCTAssertEqual(rows(composition([layer(1, "A", extra: faders)]))[0].opacityText, "40% opacity")
        let group = #","layergroups":[{"id":50,"layers":[{"id":1}],"master":{"value":0.5,"min":0,"max":1}}]"#
        XCTAssertEqual(rows(composition([layer(1, "A", extra: faders)], extra: group))[0].opacityText, "20% opacity")
    }

    func test_opacityText_neverRoundsAVisibleLayerToZero() {
        func text(_ value: Double) -> String? {
            ResolumeLayerOverviewRow(layerIndex: 1, layerName: "A", clip: nil, opacity: value, offReason: nil).opacityText
        }
        XCTAssertEqual(text(0), "0% opacity")
        XCTAssertEqual(text(0.001), "1% opacity")
        XCTAssertNil(text(0.999))
    }

    // MARK: Off the output

    func test_bypass_winsOverTheClip() {
        let c = composition([layer(1, "A", clips: [clip(1, "X")], extra: #","bypassed":{"value":true}"#)])
        let row = rows(c)[0]
        XCTAssertEqual(row.status(positionMs: 0, warningSeconds: 30), .bypassed)
        XCTAssertEqual(row.clipName, "X")
    }

    func test_groupBypass() {
        let c = composition([layer(1, "A"), layer(2, "B")], extra: #","layergroups":[{"layers":[{"id":2}],"bypassed":{"value":true}}]"#)
        XCTAssertEqual(rows(c).map(\.offReason), [.groupBypassed, nil])
    }

    func test_solo_marksTheOthersOff() {
        let solo = #","solo":{"value":true}"#
        let c = composition([layer(1, "A"), layer(2, "B", extra: solo), layer(3, "C")])
        XCTAssertEqual(rows(c).map(\.offReason), [.notSoloed, nil, .notSoloed])
    }

    /// What Arena 7.29 put on its output for each combination: layers 1 and 2 in a group, layer 3 outside it.
    func test_solo_matchesArena() {
        let solo = #","solo":{"value":true}"#
        func shown(group: Bool, _ soloed: Set<Int>) -> [Int] {
            let layers = (1...3).map { layer($0, "L\($0)", extra: soloed.contains($0) ? solo : "") }
            let c = composition(layers, extra: #","layergroups":[{"layers":[{"id":1},{"id":2}]\#(group ? solo : "")}]"#)
            return rows(c).filter { $0.offReason == nil }.map(\.layerIndex).sorted()
        }
        XCTAssertEqual(shown(group: false, []), [1, 2, 3])
        XCTAssertEqual(shown(group: false, [1]), [1, 3], "soloing inside a group hides nothing outside it")
        XCTAssertEqual(shown(group: false, [2]), [2, 3])
        XCTAssertEqual(shown(group: false, [3]), [3])
        XCTAssertEqual(shown(group: false, [2, 3]), [3])
        XCTAssertEqual(shown(group: true, []), [1, 2])
        XCTAssertEqual(shown(group: true, [1]), [1])
        XCTAssertEqual(shown(group: true, [2]), [2])
    }

    func test_bypassingASoloedLayer_keepsTheOthersHidden() {
        let c = composition([layer(1, "A"), layer(2, "B", extra: #","solo":{"value":true},"bypassed":{"value":true}"#)])
        XCTAssertEqual(rows(c).map(\.offReason), [.bypassed, .notSoloed])
    }

    // MARK: Status

    func test_clipThatEnds_countsDownAndWarns() {
        let json = clip(1, "X", mode: "Play Once & Hold", length: 60_000)
        XCTAssertEqual(status(json, position: 15_000), .ending(timeLeft: "0:45", progress: 0.25, isSoon: false))
        XCTAssertEqual(status(json, position: 30_000), .ending(timeLeft: "0:30", progress: 0.5, isSoon: true))
        XCTAssertEqual(status(json, position: 30_000, warning: 0), .ending(timeLeft: "0:30", progress: 0.5, isSoon: false))
        XCTAssertEqual(status(json, position: 60_000), .ended)
    }

    func test_timeLeft_neverReadsZeroWhileRunning() {
        guard case .ending(let timeLeft, _, _) = status(clip(1, "X", mode: "Play Once & Clear"), position: 9_900) else {
            return XCTFail("still running")
        }
        XCTAssertEqual(timeLeft, "0:01")
    }

    func test_otherStates() {
        XCTAssertEqual(status(clip(1, "X", length: 240_000)), .looping(length: "4:00"))
        XCTAssertEqual(status(clip(1, "X", length: nil)), .on)
        XCTAssertEqual(status(clip(1, "X", direction: "||")), .paused)
        XCTAssertEqual(status(clip(1, "X", mode: "Play Once & Hold", direction: "||"), position: 5_000), .paused)
        XCTAssertEqual(rows(composition([layer(1, "A")]))[0].status(positionMs: nil, warningSeconds: 30), .empty)
    }

    func test_spokenDescription() {
        let row = rows(composition([layer(1, "Background", clips: [clip(1, "Blue", length: 240_000)], extra: #","master":{"value":0.6}"#)]))[0]
        XCTAssertEqual(row.spokenDescription(status: row.status(positionMs: 0, warningSeconds: 30)), "Background, Blue, Loop 4:00, 60% opacity")
        let empty = rows(composition([layer(1, "Logo")]))[0]
        XCTAssertEqual(empty.spokenDescription(status: .empty), "Logo, nothing playing")
    }

    // MARK: Header

    func test_openDeck() {
        let c = composition([], extra: #","decks":[{"name":{"value":"A"},"selected":{"value":false}},{"name":{"value":"Deck #"},"selected":{"value":true}}]"#)
        XCTAssertEqual(c.deckName, "Deck 2")
        XCTAssertNil(composition([]).deckName)
    }

    func test_outputWarning() {
        XCTAssertNil(ResolumeLayerOverview.outputWarning(for: composition([])))
        XCTAssertEqual(ResolumeLayerOverview.outputWarning(for: composition([], extra: #","bypassed":{"value":true}"#)), "Output is bypassed")
        XCTAssertEqual(ResolumeLayerOverview.outputWarning(for: composition([], extra: #","master":{"value":0}"#)), "Master is at 0%")
    }

    // MARK: Fitting

    func test_fit() {
        func fit(_ rows: Int, _ height: CGFloat) -> ResolumeLayerOverview.Fit {
            ResolumeLayerOverview.fit(rowCount: rows, height: height, fullRowHeight: 40, compactRowHeight: 20, fullSpacing: 10, compactSpacing: 5)
        }
        XCTAssertEqual(fit(3, 140), .full)
        XCTAssertEqual(fit(3, 139), .compact)
        XCTAssertEqual(fit(3, 70), .compact)
        XCTAssertEqual(fit(3, 69), .scrolling)
    }

    func test_rowsBelow() {
        func below(_ bottom: CGFloat) -> Int {
            ResolumeLayerOverview.rowsBelow(rowCount: 6, visibleBottom: bottom, rowHeight: 20, spacing: 4)
        }
        XCTAssertEqual(below(0), 6)
        XCTAssertEqual(below(68), 3)
        XCTAssertEqual(below(140), 0)
        XCTAssertEqual(below(900), 0)
    }
}
