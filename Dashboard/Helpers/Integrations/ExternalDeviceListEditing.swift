import Foundation
import SwiftUI

/// What in the open dashboard refers to an external device by its ID: tiles, automation
/// nodes, and other devices (a console's battery-name links point at Shure receivers).
///
/// Deleting a device leaves these references in place: they show the device as missing,
/// and undoing the delete (which restores the same ID) reconnects them. The settings page
/// uses this to warn before and after a delete.
struct ExternalDeviceUsage: Equatable {
    var tileCount: Int = 0
    var automationNodeCount: Int = 0
    /// Names of other devices whose settings point at this one.
    var otherDeviceNames: [String] = []

    var isEmpty: Bool { tileCount == 0 && automationNodeCount == 0 && otherDeviceNames.isEmpty }

    /// "2 tiles, 3 automation nodes and Main Console's battery names", or nil when unused.
    var summary: String? {
        var parts: [String] = []
        if tileCount > 0 { parts.append(tileCount == 1 ? "1 tile" : "\(tileCount) tiles") }
        if automationNodeCount > 0 {
            parts.append(automationNodeCount == 1 ? "1 automation node" : "\(automationNodeCount) automation nodes")
        }
        for name in otherDeviceNames { parts.append("\u{201C}\(name)\u{201D}") }
        guard !parts.isEmpty else { return nil }
        if parts.count == 1 { return parts[0] }
        return parts.dropLast().joined(separator: ", ") + " and " + parts[parts.count - 1]
    }

    /// Adds another device's usage (for deleting several at once). Other-device names are
    /// kept once each.
    mutating func merge(_ other: ExternalDeviceUsage) {
        tileCount += other.tileCount
        automationNodeCount += other.automationNodeCount
        for name in other.otherDeviceNames where !otherDeviceNames.contains(name) {
            otherDeviceNames.append(name)
        }
    }

    /// Finds references by looking for the device's ID in each tile's, each automation
    /// node's and each other device's saved form. This catches every field that stores the
    /// ID (as a UUID or a string, in any letter case) without listing them one by one, so a
    /// new module or node type that stores a device ID is counted too.
    static func compute(
        deviceIDs: Set<UUID>,
        tabs: [DashboardTab],
        universalGraph: DashboardGraph?,
        devices: [ExternalDeviceConfig]
    ) -> ExternalDeviceUsage {
        guard !deviceIDs.isEmpty else { return ExternalDeviceUsage() }
        let needles = deviceIDs.map { $0.uuidString.lowercased() }
        func mentions(_ text: String) -> Bool {
            let lowered = text.lowercased()
            return needles.contains { lowered.contains($0) }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        func text<T: Encodable>(_ value: T) -> String? {
            guard let data = try? encoder.encode(value) else { return nil }
            return String(data: data, encoding: .utf8)
        }

        var usage = ExternalDeviceUsage()
        for tab in tabs {
            for tile in tab.tiles where text(tile).map(mentions) == true {
                usage.tileCount += 1
            }
            if let graph = tab.graph {
                usage.automationNodeCount += automationNodeCount(in: graph, encoder: encoder, mentions: mentions)
            }
        }
        if let universalGraph {
            usage.automationNodeCount += automationNodeCount(in: universalGraph, encoder: encoder, mentions: mentions)
        }
        for device in devices where !deviceIDs.contains(device.id) {
            guard text(device).map(mentions) == true else { continue }
            let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            usage.otherDeviceNames.append(name.isEmpty ? device.kind.displayName : name)
        }
        return usage
    }

    /// Nodes whose configuration mentions the device. A graph keeps each node type's
    /// settings in a dictionary keyed by node ID ("…ByNodeId"), so the count is the number
    /// of distinct node IDs whose entry mentions it. A mention elsewhere in the graph (not
    /// tied to a node) counts as one.
    private static func automationNodeCount(
        in graph: DashboardGraph,
        encoder: JSONEncoder,
        mentions: (String) -> Bool
    ) -> Int {
        guard let data = try? encoder.encode(graph),
              let whole = String(data: data, encoding: .utf8),
              mentions(whole) else { return 0 }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return 1 }
        var nodeIDs: Set<String> = []
        for (key, value) in object where key.hasSuffix("ByNodeId") {
            guard let byNode = value as? [String: Any] else { continue }
            for (nodeID, config) in byNode {
                guard JSONSerialization.isValidJSONObject([config]),
                      let configData = try? JSONSerialization.data(withJSONObject: [config]),
                      let configText = String(data: configData, encoding: .utf8),
                      mentions(configText) else { continue }
                nodeIDs.insert(nodeID.lowercased())
            }
        }
        return max(nodeIDs.count, 1)
    }
}

extension SharedValueSourceCoordinator {
    /// Usage of these devices in the open dashboard (its tabs and universal automations).
    func externalDeviceUsage(deviceIDs: Set<UUID>, devices: [ExternalDeviceConfig]) -> ExternalDeviceUsage {
        ExternalDeviceUsage.compute(
            deviceIDs: deviceIDs,
            tabs: openTabs,
            universalGraph: openUniversalGraph,
            devices: devices
        )
    }
}

/// Reordering and deleting in the External Devices list, kept apart from the view so the
/// rules can be tested.
///
/// The list groups devices by type and shows each group in the saved order. That order is
/// also the order of the Wireless Overview tile and of device pickers, so it's what the
/// user rearranges.
enum ExternalDeviceListEditing {
    /// Moves rows within one type's group. `offsets` and `destination` index into that
    /// group (as `List.onMove` gives them). Devices of other types keep their slots: the
    /// group's devices are put back into the same positions in the new order.
    static func move(
        _ devices: [ExternalDeviceConfig],
        kind: ExternalDeviceKind,
        fromOffsets offsets: IndexSet,
        toOffset destination: Int
    ) -> [ExternalDeviceConfig] {
        let slots = devices.indices.filter { devices[$0].kind == kind }
        var group = slots.map { devices[$0] }
        guard offsets.allSatisfy({ group.indices.contains($0) }) else { return devices }
        group.move(fromOffsets: offsets, toOffset: min(max(destination, 0), group.count))
        var result = devices
        for (slot, device) in zip(slots, group) {
            result[slot] = device
        }
        return result
    }

    /// Moves one device a step up (-1) or down (+1) within its type's group.
    static func step(_ devices: [ExternalDeviceConfig], id: UUID, by delta: Int) -> [ExternalDeviceConfig] {
        guard let device = devices.first(where: { $0.id == id }) else { return devices }
        let group = devices.filter { $0.kind == device.kind }
        guard let index = group.firstIndex(where: { $0.id == id }) else { return devices }
        let target = index + delta
        guard group.indices.contains(target) else { return devices }
        // onMove's destination is "insert before", so moving down lands one further on.
        return move(devices, kind: device.kind, fromOffsets: [index], toOffset: delta > 0 ? target + 1 : target)
    }

    /// Where a row dragged to `pointerY` lands, as an "insert before" offset within its
    /// group: the number of rows whose centre is above the pointer. Rows with no known
    /// centre (scrolled out of view) count as above if they come before every known row.
    static func dropDestination(pointerY: CGFloat, rowMidYs: [CGFloat?]) -> Int {
        guard let firstKnown = rowMidYs.firstIndex(where: { $0 != nil }) else { return 0 }
        var destination = firstKnown
        for index in firstKnown..<rowMidYs.count {
            guard let midY = rowMidYs[index] else { break }
            if pointerY > midY { destination = index + 1 } else { break }
        }
        return destination
    }

    static func canStep(_ devices: [ExternalDeviceConfig], id: UUID, by delta: Int) -> Bool {
        guard let device = devices.first(where: { $0.id == id }) else { return false }
        let group = devices.filter { $0.kind == device.kind }
        guard let index = group.firstIndex(where: { $0.id == id }) else { return false }
        return group.indices.contains(index + delta)
    }

    /// A removed device and where it was, so Undo can put it back in place.
    struct Removed: Equatable {
        var index: Int
        var device: ExternalDeviceConfig
    }

    /// Removes the devices with these IDs. Returns what's left and what was removed, in
    /// their original order.
    static func remove(
        _ ids: Set<UUID>,
        from devices: [ExternalDeviceConfig]
    ) -> (remaining: [ExternalDeviceConfig], removed: [Removed]) {
        var remaining: [ExternalDeviceConfig] = []
        var removed: [Removed] = []
        for (index, device) in devices.enumerated() {
            if ids.contains(device.id) {
                removed.append(Removed(index: index, device: device))
            } else {
                remaining.append(device)
            }
        }
        return (remaining, removed)
    }

    /// Puts removed devices back at their old positions (same IDs, so tiles, automations and
    /// battery-name links that point at them reconnect). A device that's back already (added
    /// again some other way) is skipped.
    static func restore(_ removed: [Removed], into devices: [ExternalDeviceConfig]) -> [ExternalDeviceConfig] {
        var result = devices
        let existing = Set(devices.map(\.id))
        for item in removed.sorted(by: { $0.index < $1.index }) where !existing.contains(item.device.id) {
            result.insert(item.device, at: min(item.index, result.count))
        }
        return result
    }
}

/// The last delete in the External Devices settings, kept so it can be undone.
struct RecentExternalDeviceDeletion: Equatable {
    var removed: [ExternalDeviceListEditing.Removed]
    var usage: ExternalDeviceUsage

    /// "Deleted “Main Console”." or "Deleted 3 devices."
    var title: String {
        if removed.count == 1, let device = removed.first?.device {
            let name = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Deleted \u{201C}\(name.isEmpty ? "Unnamed Device" : name)\u{201D}."
        }
        return "Deleted \(removed.count) devices."
    }

    /// The in-use warning, or nil when nothing used the deleted devices.
    var usageWarning: String? {
        guard let summary = usage.summary else { return nil }
        let verb = (usage.tileCount + usage.automationNodeCount + usage.otherDeviceNames.count) == 1 ? "uses" : "use"
        let object = removed.count == 1 ? "it" : "them"
        return "\(summary) \(verb) \(object) and show\(verb == "uses" ? "s" : "") \(object) as missing until you undo."
    }
}
