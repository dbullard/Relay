import Foundation
import CryptoKit

/// Answers "is this trigger wired straight to a console node?" for `TriggerGraphNodeView`.
///
/// It reads `DashboardGraph` directly. An earlier version walked the graph with `Mirror`,
/// once per trigger node per render, and on big boards that reflection walk took about
/// 5% of main-thread time. The typed reads below look at the same fields the reflection
/// walk found (`links`, `moduleGroupNodeInstances`, `consoleDeviceIdByNodeId`) and give the
/// same answers.
enum TriggerGraphLinkInspector {
    static func isDirectlyLinkedToConsoleNode(graph: DashboardGraph?, nodeId: UUID) -> Bool {
        isDirectlyLinkedToConsoleNode(graph: graph, nodeId: nodeId, devices: ExternalDevicesStore.shared.devices)
    }

    static func isDirectlyLinkedToConsoleNode(graph: DashboardGraph?, nodeId: UUID, devices: [ExternalDeviceConfig]) -> Bool {
        guard let graph else { return false }
        let neighborIds = enabledNeighborIds(of: nodeId, in: graph)
        guard !neighborIds.isEmpty else { return false }

        let consoleDeviceIds = consoleDeviceIds(in: devices)
        if !consoleDeviceIds.isEmpty,
           !neighborIds.isDisjoint(with: consoleDeviceIds.map { derivedGraphNodeId(forExternalDeviceId: $0) }) {
            return true
        }

        let groupKeyByNeighborId = groupKeysByNodeId(in: graph, limitedTo: neighborIds)
        for neighborId in neighborIds {
            if let deviceId = graph.consoleDeviceIdByNodeId[neighborId.uuidString],
               consoleDeviceIds.contains(deviceId) {
                return true
            }
            if let key = groupKeyByNeighborId[neighborId], !key.isEmpty, looksLikeConsoleNodeKey(key) {
                return true
            }
        }
        return false
    }

    static func directLinkedConsoleExternalDeviceIds(graph: DashboardGraph?, nodeId: UUID) -> [UUID] {
        guard let graph else { return [] }
        let neighborIds = enabledNeighborIds(of: nodeId, in: graph)
        guard !neighborIds.isEmpty else { return [] }

        let devices = ExternalDevicesStore.shared.devices
        let consoleDeviceIds = consoleDeviceIds(in: devices)
        var out: [UUID] = []
        var seen = Set<UUID>()

        for device in devices where isConsole(device) {
            if neighborIds.contains(derivedGraphNodeId(forExternalDeviceId: device.id)),
               seen.insert(device.id).inserted {
                out.append(device.id)
            }
        }
        for neighborId in neighborIds {
            if let deviceId = graph.consoleDeviceIdByNodeId[neighborId.uuidString],
               consoleDeviceIds.contains(deviceId),
               seen.insert(deviceId).inserted {
                out.append(deviceId)
            }
        }
        return out
    }

    /// The node at the other end of every enabled link that touches `nodeId`.
    static func enabledNeighborIds(of nodeId: UUID, in graph: DashboardGraph) -> Set<UUID> {
        var neighborIds = Set<UUID>()
        for link in graph.links where link.isEnabled {
            if link.fromTileId == nodeId { neighborIds.insert(link.toTileId) }
            if link.toTileId == nodeId { neighborIds.insert(link.fromTileId) }
        }
        return neighborIds
    }

    private static func groupKeysByNodeId(in graph: DashboardGraph, limitedTo ids: Set<UUID>) -> [UUID: String] {
        var keys: [UUID: String] = [:]
        for instance in graph.moduleGroupNodeInstances where ids.contains(instance.id) {
            keys[instance.id] = instance.groupKey
        }
        return keys
    }

    private static func isConsole(_ device: ExternalDeviceConfig) -> Bool {
        String(describing: device.kind).lowercased().contains("console")
    }

    private static func consoleDeviceIds(in devices: [ExternalDeviceConfig]) -> Set<UUID> {
        Set(devices.filter { isConsole($0) }.map(\.id))
    }

    private static func derivedGraphNodeId(forExternalDeviceId id: UUID) -> UUID {
        let digest = SHA256.hash(data: Data(id.uuidString.utf8))
        let byteArray = Array(digest.prefix(16))
        var uuidBytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
        withUnsafeMutableBytes(of: &uuidBytes) { buf in
            buf.copyBytes(from: byteArray)
        }
        return UUID(uuid: uuidBytes)
    }

    static func looksLikeConsoleNodeKey(_ keyStr: String) -> Bool {
        let k = keyStr.lowercased()
        if k.contains("send") || k.contains("action") || k.contains("trigger") { return false }
        if k == "console" { return true }
        if k.contains("audioconsole") { return true }
        if k.contains("digico") { return true }
        if k.contains("x32") || k.contains("m32") { return true }
        if k.contains("ah") || k.contains("allen") { return true }
        return k.contains("console")
    }
}
