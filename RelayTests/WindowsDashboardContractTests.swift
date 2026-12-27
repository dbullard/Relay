import AppKit
import SwiftUI
import XCTest
@testable import Relay

/// Relay for Windows (`windows/`) writes the same `.relay` files. Its tests keep
/// `made-on-windows.relay` equal to what it writes; these check that the Mac app reads it.
@MainActor
final class WindowsDashboardContractTests: XCTestCase {
    func testOpensADashboardMadeOnWindows() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "made-on-windows", withExtension: "relay"))
        let payload = try JSONDecoder().decode(DashboardDocument.Payload.self, from: Data(contentsOf: url))

        XCTAssertEqual(payload.tabs.map(\.name), ["Service", "Tab 2"])
        XCTAssertEqual(payload.canvasGuides.map(\.orientation), [.vertical, .horizontal])
        XCTAssertNotNil(payload.defaultTileStyle)
        XCTAssertEqual(payload.tabs[1].canvasSize, CGSize(width: 1280, height: 720))

        let tiles = payload.tabs[0].tiles
        XCTAssertEqual(tiles.map(\.name), [
            "Clock", "Notes", "Host", "Service", "Screens", "Online", "Timecode", "Audio", "Wireless", "People", "Pages"
        ])

        let group = try XCTUnwrap(payload.tabs[0].tileGroups.first)
        XCTAssertEqual(group.name, "Front")
        XCTAssertEqual(group.tileIds, [tiles[0].id, tiles[1].id])

        // A tile drops a look it can't read instead of failing, so check that each one arrived.
        let clock = tiles[0]
        XCTAssertEqual(clock.titleStyle?.style, .bar)
        XCTAssertEqual(clock.backgroundGradient?.direction, .downRight)
        XCTAssertEqual(clock.border?.width, 2)
        XCTAssertEqual(clock.glow?.strength, .medium)
        XCTAssertEqual(clock.collapse, .down)
        XCTAssertEqual(clock.modules?.first?.timeConfig?.clockFillsTile, true)

        let notes = tiles[1]
        XCTAssertEqual(notes.moduleLayout, .horizontal)
        XCTAssertEqual(notes.textFontWeight, .bold)
        XCTAssertEqual(notes.textVerticalAlignment, .bottom)
        let kinds = try XCTUnwrap(notes.modules).map(\.kind)
        guard kinds.count == 3, case .text(let text) = kinds[0], case .separator = kinds[1], case .image = kinds[2] else {
            return XCTFail("unexpected modules: \(kinds)")
        }
        XCTAssertEqual(String(text.content.characters), "Doors at 9:00")
        // Fonts, colors and paragraph styles are archived by hand on Windows, so check that macOS opens them.
        XCTAssertEqual(text.alignment, .center)
        XCTAssertEqual(text.lineSpacing, 6.5)
        let words = TextModuleDisplayText.attributedString(for: text.content)
        let first = words.attributes(at: 0, effectiveRange: nil)
        let font = try XCTUnwrap(first[.font] as? NSFont)
        XCTAssertEqual(font.pointSize, 28)
        XCTAssertEqual(font.familyName, NSFont.systemFont(ofSize: 28).familyName)
        XCTAssertEqual(NSFontManager.shared.traits(of: font).intersection([.boldFontMask, .italicFontMask]), [.boldFontMask, .italicFontMask])
        let color = try XCTUnwrap((first[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB))
        XCTAssertEqual(color.redComponent, 1, accuracy: 0.03)
        XCTAssertEqual(color.greenComponent, 0.5, accuracy: 0.03)
        XCTAssertEqual(color.blueComponent, 0.25, accuracy: 0.03)
        let paragraph = try XCTUnwrap(first[.paragraphStyle] as? NSParagraphStyle)
        XCTAssertEqual(paragraph.alignment, .center)
        XCTAssertEqual(paragraph.lineSpacing, 6.5)
        XCTAssertEqual(first[.kern] as? Double, 2)
        XCTAssertEqual(first[.underlineStyle] as? Int, 1)
        XCTAssertEqual((words.attribute(.font, at: 10, effectiveRange: nil) as? NSFont)?.fontName, "Arial-BoldMT")

        let host = try XCTUnwrap(tiles[2].modules)
        XCTAssertEqual(host.count, 4)
        guard case .person(let person) = host[0].kind else { return XCTFail("expected a person") }
        XCTAssertEqual(person.name, "Sam Lee")
        XCTAssertEqual(person.pcoPersonID, "77")
        guard case .person(let scheduled) = host[3].kind else { return XCTFail("expected a person") }
        XCTAssertEqual(scheduled.source, .pcoTeam)
        XCTAssertEqual(scheduled.pcoPositionName, "Vocals")
        XCTAssertEqual(scheduled.pcoAssignmentSlot, 1)
        XCTAssertEqual(host[1].timeConfig?.modeRaw, "countdown")
        XCTAssertEqual(host[1].timeConfig?.countdownSeconds, 600)
        XCTAssertEqual(host[2].timeConfig?.timerElapsedAlertThresholdSeconds, 300)
    }

    /// A module drops a setting it can't read instead of failing, so this saves the dashboard again
    /// and checks that every module and every setting the Windows app wrote is still there.
    func testKeepsEveryModuleSettingMadeOnWindows() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "made-on-windows", withExtension: "relay"))
        let data = try Data(contentsOf: url)
        let tiles = try JSONDecoder().decode(DashboardDocument.Payload.self, from: data).tabs[0].tiles
        for module in tiles.flatMap({ $0.modules ?? [] }) {
            if case .unsupported(let payload) = module.kind { XCTFail("can't read \(payload)") }
        }

        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let written = try XCTUnwrap((root["tabs"] as? [[String: Any]])?.first?["tiles"] as? [[String: Any]])
        let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(tiles)) as? [[String: Any]])
        XCTAssertEqual(kept.count, written.count)
        var lost: [String] = []
        for (before, after) in zip(written, kept) {
            let name = before["name"] as? String ?? ""
            compare(before["modules"] as Any, after["modules"], at: name, into: &lost)
        }
        XCTAssertEqual(lost, [], "\n" + lost.joined(separator: "\n"))
    }

    private func compare(_ written: Any, _ kept: Any?, at path: String, into lost: inout [String]) {
        switch (written, kept) {
        case (let a as [String: Any], let b as [String: Any]):
            for key in a.keys.sorted() {
                // macOS archives these again in bytes of its own. What they say is checked above.
                if ["NSFont", "NSColor", "NSParagraphStyle"].contains(key), b[key] is String { continue }
                compare(a[key]!, b[key], at: "\(path).\(key)", into: &lost)
            }
        case (let a as [Any], let b as [Any]) where a.count == b.count:
            for (index, value) in a.enumerated() { compare(value, b[index], at: "\(path)[\(index)]", into: &lost) }
        case (let a as [Any], nil) where a.isEmpty: break
        case (let a as [String: Any], nil) where a.isEmpty: break
        case (let a as String, nil) where a.isEmpty: break
        case (let a as NSNumber, let b as NSNumber) where abs(a.doubleValue - b.doubleValue) < 0.0001: break
        case (let a as String, let b as String) where a == b: break
        default: lost.append("\(path): \(written) became \(kept.map { "\($0)" } ?? "nothing")")
        }
    }

    func testReadsAPlanLoadedOnWindows() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "made-on-windows", withExtension: "relay"))
        let tab = try JSONDecoder().decode(DashboardDocument.Payload.self, from: Data(contentsOf: url)).tabs[0]

        XCTAssertEqual(tab.serviceTypeID, "10")
        XCTAssertEqual(tab.planID, "100")
        let nine = "9:00\u{202F}AM"
        XCTAssertEqual(tab.serviceTimeName, "\(nine)||10:30\u{202F}AM")
        XCTAssertEqual(tab.pcoTeamPositionsByTeamName?["Band"], ["Vocals", "Drums"])
        XCTAssertEqual(tab.pcoServiceWindows.map(\.id), ["t1", "t2"])
        XCTAssertEqual(tab.pcoCachedTeamAssignments.first?.status, .confirmed)

        XCTAssertEqual(tab.pcoCachedRundownRows.count, 10)
        XCTAssertTrue(tab.pcoCachedRundownRows[0].isHeader)
        let song = try XCTUnwrap(tab.pcoCachedRundownRows.first { $0.id == "i1" })
        XCTAssertEqual(song.title, "Opening Song")
        XCTAssertEqual(song.timeTextsByLabel[nine], nine)
        XCTAssertEqual(song.startDatesByLabel[nine], ISO8601DateFormatter().date(from: "2026-12-06T15:00:00Z"))
        XCTAssertEqual(song.leaders.map(\.name), ["Robin Cruz", "Jo Park"])
        XCTAssertEqual(song.meterText, "4/4")
        XCTAssertEqual(tab.pcoItemNotes.note(planID: "100", itemID: "i1"), "Cue the choir")

        let modules = try XCTUnwrap(tab.tiles[3].modules)
        guard modules.count == 2, case .pcoRundown = modules[0].kind, case .pcoLive(let live) = modules[1].kind else {
            return XCTFail("unexpected modules: \(modules.map(\.kind))")
        }
        XCTAssertEqual(live.countdownMode, .endServiceOnTime)
        let config = try XCTUnwrap(modules[0].pcoConfig)
        XCTAssertEqual(config.rundownNowMarkerSource, .pcoLive)
        XCTAssertEqual(config.rundownNowMarkerTimecodeMode, .fromServiceStart)
        XCTAssertEqual(config.rundownNowMarkerTimecodeOffsetSeconds, 3600)
        XCTAssertEqual(config.rundownNowMarkerTimecode.linkSourceDeviceID, "MAC-1")
        XCTAssertEqual(config.rundownOverflowBehavior, .startAtCurrent)
        XCTAssertEqual(config.rundownRowDensity, .compact)
        XCTAssertEqual(config.rundownServiceTimeCellStyle, .dots)
        XCTAssertEqual(config.rundownLeaderStyle, .initials)
        XCTAssertEqual(config.rundownLeaderPhotoSource, .localThenPlanningCenter)
        XCTAssertEqual(config.rundownColumnOrderKeys.first, .item)
        XCTAssertEqual(config.rundownColumnWidthMode(.item), .fill)
        XCTAssertTrue(config.rundownColumnWraps(.item))
        XCTAssertTrue(config.isRundownColumnShown(.author))
        XCTAssertEqual(config.rundownColumnWidth(.author), 160)
        XCTAssertEqual(config.rundownVisibleNoteCategories, "Audio")
    }
}
