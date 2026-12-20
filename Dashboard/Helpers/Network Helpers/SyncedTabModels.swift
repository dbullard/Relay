//
//  SyncedTabModels.swift
//  Relay
//
//  Manifest/snapshot types and LWW version comparator for Synced Tabs.
//  Additive: distinct from LANSharedTabManifest / LANSharedTabPayload, which remain unchanged.
//

import Foundation

/// Last-Writer-Wins version tuple for a synced tab.
/// Ordering: `revision` dominates; `editedAt` breaks revision ties; `editedByDeviceID`
/// breaks fully-simultaneous ties so ordering is total (never equal unless identical).
public struct SyncedTabVersion: Codable, Hashable, Comparable {
    public let revision: Int
    public let editedAt: TimeInterval
    public let editedByDeviceID: String

    public init(revision: Int, editedAt: TimeInterval, editedByDeviceID: String) {
        self.revision = revision
        self.editedAt = editedAt
        self.editedByDeviceID = editedByDeviceID
    }

    public static func < (lhs: SyncedTabVersion, rhs: SyncedTabVersion) -> Bool {
        if lhs.revision != rhs.revision {
            return lhs.revision < rhs.revision
        }
        if lhs.editedAt != rhs.editedAt {
            return lhs.editedAt < rhs.editedAt
        }
        return lhs.editedByDeviceID < rhs.editedByDeviceID
    }
}

/// Lightweight metadata for a synced tab, advertised via `GET /syncedTabs`.
/// Powers discovery (the ↻ pills in Plan 3) and the slow fallback poll.
public struct SyncedTabManifest: Codable, Identifiable, Hashable {
    public var id: String { groupID }

    public let groupID: String
    public let tabName: String
    public let deviceID: String
    public let deviceName: String
    public let version: SyncedTabVersion
    public let summary: Summary

    public struct Summary: Codable, Hashable {
        public let tileCount: Int
        public let moduleTypes: [String]

        public init(tileCount: Int, moduleTypes: [String]) {
            self.tileCount = tileCount
            self.moduleTypes = moduleTypes
        }
    }

    public init(
        groupID: String,
        tabName: String,
        deviceID: String,
        deviceName: String,
        version: SyncedTabVersion,
        summary: Summary
    ) {
        self.groupID = groupID
        self.tabName = tabName
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.version = version
        self.summary = summary
    }
}

/// Wrapper for `GET /syncedTabs` response that bundles manifests with the serving device's
/// current editing presence. Clients that poll an older server (which returns a bare array)
/// fall back to decoding `[SyncedTabManifest]` directly.
public struct SyncedTabsResponse: Codable {
    public let manifests: [SyncedTabManifest]
    public let localPresence: SyncedPresencePayload?
    /// groupID -> deviceIDs currently subscribed, as tracked by the serving device (meaningful
    /// only when the serving device is the host for that group). Optional so older peers that
    /// don't send this field still decode fine.
    public let liveSubscribersByGroupID: [String: Set<String>]?
    /// groupID → the Button tiles' buttons that start an automation on the serving device. Only
    /// for linked computers; nil from older Relays.
    public let automatedButtonIDsByGroupID: [String: Set<UUID>]?

    public init(
        manifests: [SyncedTabManifest], localPresence: SyncedPresencePayload?,
        liveSubscribersByGroupID: [String: Set<String>]? = nil, automatedButtonIDsByGroupID: [String: Set<UUID>]? = nil
    ) {
        self.automatedButtonIDsByGroupID = automatedButtonIDsByGroupID
        self.manifests = manifests
        self.localPresence = localPresence
        self.liveSubscribersByGroupID = liveSubscribersByGroupID
    }
}

/// Lightweight presence payload: which tiles the serving device is editing or has selected,
/// grouped by synced-tab group ID so the polling device can highlight matching tiles.
public struct SyncedPresencePayload: Codable, Equatable {
    public let deviceID: String
    public let deviceName: String
    /// groupID → [tileID strings] for tiles the device has open in its inspector.
    public let editingByGroup: [String: [String]]
    /// groupID → [tileID strings] for tiles the device has selected on the canvas (not editing).
    /// Optional so older builds that omit it still decode successfully.
    public let selectedByGroup: [String: [String]]?

    public init(deviceID: String, deviceName: String, editingByGroup: [String: [String]], selectedByGroup: [String: [String]]? = nil) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.editingByGroup = editingByGroup
        self.selectedByGroup = selectedByGroup
    }
}

/// Full snapshot of a synced tab. Used for `GET /syncedTab/<groupID>` (join + fallback resync)
/// and `POST /syncedTab/push` (debounced push-on-edit).
public struct SyncedTabSnapshot: Codable, Hashable {
    public var groupID: String
    public var tabName: String
    /// The encoded `DashboardTab`, including its synced fields.
    public var exportedTabJSON: Data
    public let schemaVersion: Int
    public let version: SyncedTabVersion
    public let lastEditedByDeviceName: String
    public let hash: String

    public init(
        groupID: String,
        tabName: String,
        exportedTabJSON: Data,
        schemaVersion: Int,
        version: SyncedTabVersion,
        lastEditedByDeviceName: String,
        hash: String
    ) {
        self.groupID = groupID
        self.tabName = tabName
        self.exportedTabJSON = exportedTabJSON
        self.schemaVersion = schemaVersion
        self.version = version
        self.lastEditedByDeviceName = lastEditedByDeviceName
        self.hash = hash
    }
}

/// Applies the stable, out-of-band sync identity and version to a decoded tab snapshot.
/// Older Relay versions may omit sync fields from `DashboardTab` JSON; the receiving tab's
/// group membership must survive those updates or the settings toggle appears to turn off.
enum SyncedTabSnapshotCompatibility {
    /// Whether `snapshot` is newer than `tab`. Every computer has to answer this the same way,
    /// ties included, or two edits made at once leave them showing different tabs.
    static func replaces(_ tab: DashboardTab, with snapshot: SyncedTabSnapshot) -> Bool {
        snapshot.version > SyncedTabVersion(
            revision: tab.syncRevision,
            editedAt: tab.syncLastEditedAt,
            editedByDeviceID: tab.syncLastEditedByDeviceID
        )
    }

    static func applying(_ snapshot: SyncedTabSnapshot, to incoming: DashboardTab, preserving current: DashboardTab) -> DashboardTab {
        var result = incoming
        result.id = current.id
        result.lanMirrorShareId = current.lanMirrorShareId
        result.syncGroupID = current.syncGroupID
        result.syncIsOwner = current.syncIsOwner
        result.syncOwnerDeviceID = current.syncOwnerDeviceID
        if !current.syncOwnerDeviceName.isEmpty {
            result.syncOwnerDeviceName = current.syncOwnerDeviceName
        }
        result.syncRevision = snapshot.version.revision
        result.syncLastEditedAt = snapshot.version.editedAt
        result.syncLastEditedByDeviceID = snapshot.version.editedByDeviceID
        result.syncLastEditedByDeviceName = snapshot.lastEditedByDeviceName
        return result
    }
}

/// Numbers and dates the edits made to synced tabs on this computer.
///
/// Undo puts back a whole tab with the revision and edit times it had then. Counting on from
/// those could give an edit a lower number than the other computers already hold, and they'd
/// send their copy back over it. So each edit counts on from the highest seen here.
struct SyncRevisionLedger {
    private var highest: [String: Int] = [:]
    private var stamps: [String: [String: Int]] = [:]

    mutating func note(_ revision: Int, for groupID: String) {
        highest[groupID] = max(revision, highest[groupID] ?? revision)
    }

    /// Call with every version of a tab this computer shows: a later edit replaces that work.
    mutating func hold(_ tab: DashboardTab) {
        guard let groupID = tab.syncGroupID else { return }
        note(tab.syncRevision, for: groupID)
        stamps[groupID, default: [:]].merge(tab.syncEditStamps, uniquingKeysWith: max)
    }

    mutating func forget(_ groupID: String) {
        highest[groupID] = nil
        stamps[groupID] = nil
    }

    /// The revision for an edit to a tab that carries `revision`.
    mutating func next(after revision: Int, for groupID: String) -> Int {
        note(revision, for: groupID)
        let next = (highest[groupID] ?? revision) + 1
        highest[groupID] = next
        return next
    }

    /// Marks `tab` as edited on this computer. With `countsAsEdit` false the change was
    /// automatic: it's sent like any other, but never stands in the way of someone's work.
    mutating func stampEdit(
        _ tab: inout DashboardTab, deviceID: String, deviceName: String, at now: Date, countsAsEdit: Bool = true
    ) {
        guard let groupID = tab.syncGroupID else { return }
        tab.syncRevision = next(after: tab.syncRevision, for: groupID)
        tab.syncLastEditedAt = now.timeIntervalSince1970
        tab.syncLastEditedByDeviceID = deviceID
        tab.syncLastEditedByDeviceName = deviceName
        if countsAsEdit {
            tab.syncEditStamps.merge(stamps[groupID] ?? [:], uniquingKeysWith: max)
            tab.syncEditStamps[deviceID] = max(
                Int(now.timeIntervalSince1970 * 1000), (tab.syncEditStamps[deviceID] ?? 0) + 1)
        }
        hold(tab)
    }
}

/// What to do when a joined computer finds the host of a synced tab again.
enum SyncReconnect {
    enum Outcome: Equatable {
        /// Nothing was changed here that the host doesn't have.
        case takeHost
        /// Nothing was changed on the host that this computer doesn't have.
        case keepLocal
        /// Both were changed. A person has to choose.
        case ask
    }

    /// `host` is the host's version as it would look here, with this computer's own gear choices.
    /// A computer that only views the tab takes the host's version, unless it still has work of
    /// its own from before that.
    static func outcome(
        local: DashboardTab, host: DashboardTab, thisDeviceID: String, hostDeviceID: String?, isViewOnly: Bool = false
    ) -> Outcome {
        if version(of: local) == version(of: host) || local.syncEditHash() == host.syncEditHash() { return .takeHost }
        if isViewOnly, !hasOwnEdit(local, missingFrom: host, thisDeviceID: thisDeviceID) { return .takeHost }
        guard !local.syncEditStamps.isEmpty, !host.syncEditStamps.isEmpty else {
            return outcomeByLastEditor(local: local, host: host, thisDeviceID: thisDeviceID, hostDeviceID: hostDeviceID)
        }
        if holds(host.syncEditStamps, allOf: local.syncEditStamps) { return .takeHost }
        if holds(local.syncEditStamps, allOf: host.syncEditStamps) { return .keepLocal }
        return .ask
    }

    private static func hasOwnEdit(_ local: DashboardTab, missingFrom host: DashboardTab, thisDeviceID: String) -> Bool {
        guard !local.syncEditStamps.isEmpty, !host.syncEditStamps.isEmpty else {
            return local.syncLastEditedByDeviceID == thisDeviceID
        }
        return local.syncEditStamps[thisDeviceID] ?? 0 > host.syncEditStamps[thisDeviceID] ?? 0
    }

    private static func version(of tab: DashboardTab) -> SyncedTabVersion {
        SyncedTabVersion(
            revision: tab.syncRevision, editedAt: tab.syncLastEditedAt, editedByDeviceID: tab.syncLastEditedByDeviceID)
    }

    private static func holds(_ stamps: [String: Int], allOf other: [String: Int]) -> Bool {
        other.allSatisfy { stamps[$0.key] ?? 0 >= $0.value }
    }

    /// Relay 2.4.0 and older keep no edit times, so only the last editor of each side is known.
    private static func outcomeByLastEditor(
        local: DashboardTab, host: DashboardTab, thisDeviceID: String, hostDeviceID: String?
    ) -> Outcome {
        if let hostDeviceID, local.syncLastEditedByDeviceID == hostDeviceID { return .takeHost }
        if host.syncLastEditedByDeviceID == thisDeviceID, local.syncRevision > host.syncRevision { return .keepLocal }
        return .ask
    }
}

/// Gives the pictures in a tab the ids other computers ask for them by.
enum SyncedPictureStamp {
    /// `id` gives the id for the file at a path, which carries the second argument now. Nil
    /// leaves the tab's own id alone.
    static func stamping(_ tab: DashboardTab, id: (_ path: String, _ current: String?) -> String?) -> DashboardTab {
        func stamp(_ path: String?, _ current: inout String?) {
            guard let path, !path.isEmpty, let id = id(path, current) else { return }
            current = id
        }
        var tab = tab
        for i in tab.tiles.indices {
            guard var modules = tab.tiles[i].modules else { continue }
            for j in modules.indices {
                switch modules[j].kind {
                case .image(var image):
                    stamp(image.cachedFilePath, &image.relayFileHash)
                    modules[j].kind = .image(image)
                case .person(var person):
                    stamp(person.backgroundImageName, &person.relayBackgroundImageHash)
                    modules[j].kind = .person(person)
                case .document(var document):
                    stamp(document.cachedFilePath ?? document.filePath, &document.relayFileHash)
                    modules[j].kind = .document(document)
                default:
                    continue
                }
            }
            tab.tiles[i].modules = modules
        }
        return tab
    }

    /// The ids of every photo and document on a tab.
    static func ids(in tab: DashboardTab) -> Set<String> {
        var ids: Set<String> = []
        for module in tab.tiles.flatMap({ $0.modules ?? [] }) {
            let id: String? = switch module.kind {
            case .image(let image): image.relayFileHash
            case .person(let person): person.relayBackgroundImageHash
            case .document(let document): document.relayFileHash
            default: nil
            }
            if let id, !id.isEmpty { ids.insert(id) }
        }
        return ids
    }
}

extension DashboardTab {
    /// This tab as an ordinary one, outside any sync group.
    func leavingSyncGroup() -> DashboardTab {
        var tab = self
        tab.syncGroupID = nil
        tab.syncIsOwner = false
        tab.syncOwnerDeviceID = nil
        tab.syncOwnerDeviceName = ""
        tab.syncRevision = 0
        tab.syncLastEditedAt = 0
        tab.syncLastEditedByDeviceID = ""
        tab.syncLastEditedByDeviceName = ""
        tab.syncEditStamps = [:]
        return tab
    }

    /// This tab as other computers can watch it with Mirror, or nil when it was joined from
    /// another computer, which offers it itself. Outside its sync group, because a watching
    /// computer can copy the tab, and the copy would claim to be the host.
    var mirrorOffer: DashboardTab? {
        syncGroupID == nil || syncIsOwner ? leavingSyncGroup() : nil
    }
}

/// Sent by the host via `POST /syncedTab/stop` to notify subscribers that a group is no longer syncing.
public struct SyncedTabStopPayload: Codable {
    public let groupID: String
    public let deviceID: String
    public let deviceName: String

    public init(groupID: String, deviceID: String, deviceName: String) {
        self.groupID = groupID
        self.deviceID = deviceID
        self.deviceName = deviceName
    }
}
