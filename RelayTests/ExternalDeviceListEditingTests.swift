//
//  ExternalDeviceListEditingTests.swift
//  RelayTests
//
//  Managing devices in Settings > Devices (ExternalDeviceListEditing.swift): reordering
//  within a type keeps other types in their slots, delete + Undo restores the same devices
//  in place (same IDs, so references reconnect), and the in-use check finds tiles,
//  automation nodes and other devices that point at a device. Nothing here touches the
//  app's device store.
//

import XCTest
@testable import Relay

@MainActor
final class ExternalDeviceListEditingTests: XCTestCase {

    private func console(_ name: String) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: .audioConsole, host: "192.0.2.10", port: 10023)
    }

    private func shure(_ name: String) -> ExternalDeviceConfig {
        ExternalDeviceConfig(name: name, kind: .shureWireless, host: "192.0.2.20", port: 2202)
    }

    // MARK: Reordering

    func testMoveWithinTypeKeepsOtherTypesInTheirSlots() {
        let a = console("A"), s1 = shure("S1"), b = console("B"), s2 = shure("S2"), c = console("C")
        let devices = [a, s1, b, s2, c]
        // Drag C (group index 2) to the top of the consoles.
        let moved = ExternalDeviceListEditing.move(devices, kind: .audioConsole, fromOffsets: [2], toOffset: 0)
        XCTAssertEqual(moved.map(\.name), ["C", "S1", "A", "S2", "B"])
    }

    func testMoveIgnoresOffsetsOutsideTheGroup() {
        let devices = [console("A"), shure("S1")]
        let moved = ExternalDeviceListEditing.move(devices, kind: .audioConsole, fromOffsets: [3], toOffset: 0)
        XCTAssertEqual(moved, devices)
    }

    func testDropDestinationCountsRowsAboveThePointer() {
        let mids: [CGFloat?] = [100, 150, 200]
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 50, rowMidYs: mids), 0)
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 120, rowMidYs: mids), 1)
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 260, rowMidYs: mids), 3)
        // Rows scrolled out above keep their place; ones below stop the count.
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 50, rowMidYs: [nil, 100, 150]), 1)
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 500, rowMidYs: [100, 150, nil]), 2)
        XCTAssertEqual(ExternalDeviceListEditing.dropDestination(pointerY: 10, rowMidYs: [nil, nil]), 0)
    }

    func testStepMovesOneWithinTypeAndStopsAtTheEnds() {
        let a = console("A"), s1 = shure("S1"), b = console("B")
        let devices = [a, s1, b]
        XCTAssertEqual(ExternalDeviceListEditing.step(devices, id: a.id, by: 1).map(\.name), ["B", "S1", "A"])
        XCTAssertEqual(ExternalDeviceListEditing.step(devices, id: b.id, by: -1).map(\.name), ["B", "S1", "A"])
        XCTAssertFalse(ExternalDeviceListEditing.canStep(devices, id: a.id, by: -1))
        XCTAssertFalse(ExternalDeviceListEditing.canStep(devices, id: s1.id, by: 1), "the only Shure can't move")
        XCTAssertTrue(ExternalDeviceListEditing.canStep(devices, id: a.id, by: 1))
        XCTAssertEqual(ExternalDeviceListEditing.step(devices, id: a.id, by: -1), devices)
    }

    // MARK: Delete and Undo

    func testRemoveThenRestorePutsDevicesBackInPlaceWithTheSameIDs() {
        let devices = [console("A"), shure("S1"), console("B"), shure("S2")]
        let ids: Set<UUID> = [devices[1].id, devices[2].id]
        let result = ExternalDeviceListEditing.remove(ids, from: devices)
        XCTAssertEqual(result.remaining.map(\.name), ["A", "S2"])
        XCTAssertEqual(result.removed.map(\.index), [1, 2])

        let restored = ExternalDeviceListEditing.restore(result.removed, into: result.remaining)
        XCTAssertEqual(restored, devices)
    }

    func testRestoreSkipsADeviceThatIsAlreadyBack() {
        let devices = [console("A"), console("B")]
        let result = ExternalDeviceListEditing.remove([devices[0].id], from: devices)
        let readded = [devices[0]] + result.remaining
        XCTAssertEqual(ExternalDeviceListEditing.restore(result.removed, into: readded).count, 2)
    }

    func testRestoreAfterOtherDeletesClampsToTheEnd() {
        let devices = [console("A"), console("B"), console("C")]
        let result = ExternalDeviceListEditing.remove([devices[2].id], from: devices)
        // Something else removed A and B meanwhile.
        let restored = ExternalDeviceListEditing.restore(result.removed, into: [])
        XCTAssertEqual(restored.map(\.name), ["C"])
    }

    func testDeletionMessages() {
        let a = console("Main Console")
        var deletion = RecentExternalDeviceDeletion(
            removed: [.init(index: 0, device: a)],
            usage: ExternalDeviceUsage()
        )
        XCTAssertEqual(deletion.title, "Deleted \u{201C}Main Console\u{201D}.")
        XCTAssertNil(deletion.usageWarning)

        deletion.usage = ExternalDeviceUsage(tileCount: 2, automationNodeCount: 3)
        XCTAssertEqual(deletion.usageWarning, "2 tiles and 3 automation nodes use it and show it as missing until you undo.")

        deletion.usage = ExternalDeviceUsage(tileCount: 1)
        XCTAssertEqual(deletion.usageWarning, "1 tile uses it and shows it as missing until you undo.")

        deletion.removed.append(.init(index: 1, device: console("B")))
        XCTAssertEqual(deletion.title, "Deleted 2 devices.")
    }

    // MARK: In-use check

    func testUsageCountsTilesNodesAndOtherDevices() {
        let receiver = shure("Vocal Rack")
        let other = shure("Band Rack")

        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.shureChannelSelection = .init(deviceID: receiver.id, channelIndex: 1)
        let unrelatedTile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)

        var graph = DashboardGraph()
        graph.consoleDeviceIdByNodeId["node-1"] = receiver.id
        graph.consoleDeviceIdByNodeId["node-2"] = other.id
        var tab = DashboardTab(name: "Main", tiles: [tile, unrelatedTile])
        tab.graph = graph

        var universal = DashboardGraph()
        universal.consoleDeviceIdByNodeId["node-3"] = receiver.id

        var desk = console("Main Console")
        var battery = ConsoleBatteryNameSettings()
        battery.mappings = [ConsoleBatteryNameMapping(consoleChannel: 1, shureDeviceID: receiver.id, shureChannel: 1, baseName: "Wes")]
        desk.batteryNames = battery

        let usage = ExternalDeviceUsage.compute(
            deviceIDs: [receiver.id],
            tabs: [tab],
            universalGraph: universal,
            devices: [receiver, other, desk]
        )
        XCTAssertEqual(usage.tileCount, 1)
        XCTAssertEqual(usage.automationNodeCount, 2)
        XCTAssertEqual(usage.otherDeviceNames, ["Main Console"])
        XCTAssertEqual(usage.summary, "1 tile, 2 automation nodes and \u{201C}Main Console\u{201D}")
    }

    func testUsageOfAnUnusedDeviceIsEmpty() {
        let receiver = shure("Vocal Rack")
        let tab = DashboardTab(name: "Main", tiles: [DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)])
        let usage = ExternalDeviceUsage.compute(deviceIDs: [receiver.id], tabs: [tab], universalGraph: nil, devices: [receiver])
        XCTAssertTrue(usage.isEmpty)
        XCTAssertNil(usage.summary)
    }

    func testUsageMatchesIDsStoredAsLowercaseStrings() {
        let receiver = shure("Vocal Rack")
        var tile = DashboardTileModel(id: UUID(), kind: .empty, offset: .zero)
        tile.name = "uses \(receiver.id.uuidString.lowercased())"
        let tab = DashboardTab(name: "Main", tiles: [tile])
        let usage = ExternalDeviceUsage.compute(deviceIDs: [receiver.id], tabs: [tab], universalGraph: nil, devices: [receiver])
        XCTAssertEqual(usage.tileCount, 1)
    }
}
