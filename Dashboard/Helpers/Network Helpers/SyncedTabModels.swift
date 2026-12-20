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

    public init(manifests: [SyncedTabManifest], localPresence: SyncedPresencePayload?, liveSubscribersByGroupID: [String: Set<String>]? = nil) {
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

/// Numbers the edits made to synced tabs on this computer.
///
/// Undo puts back a whole tab with the revision it had then. Counting on from that number could
/// give an edit a lower one than the other computers already hold, and they'd send their copy
/// back over it. So each edit counts on from the highest revision seen here.
struct SyncRevisionLedger {
    private var highest: [String: Int] = [:]

    mutating func note(_ revision: Int, for groupID: String) {
        highest[groupID] = max(revision, highest[groupID] ?? revision)
    }

    /// The revision for an edit to a tab that carries `revision`.
    mutating func next(after revision: Int, for groupID: String) -> Int {
        note(revision, for: groupID)
        let next = (highest[groupID] ?? revision) + 1
        highest[groupID] = next
        return next
    }
}

/// Gives the pictures in a tab the ids other computers ask for them by.
enum SyncedPictureStamp {
    /// `register` returns the id of the file at a path, or nil when it isn't on this computer.
    /// Then the picture came from another computer, and keeps the id that computer gave it.
    static func stamping(_ tab: DashboardTab, register: (String) -> String?) -> DashboardTab {
        var tab = tab
        for i in tab.tiles.indices {
            guard var modules = tab.tiles[i].modules else { continue }
            for j in modules.indices {
                switch modules[j].kind {
                case .image(var image):
                    guard let path = image.cachedFilePath, !path.isEmpty, let hash = register(path) else { continue }
                    image.relayFileHash = hash
                    modules[j].kind = .image(image)
                case .person(var person):
                    guard let path = person.backgroundImageName, !path.isEmpty, let hash = register(path) else { continue }
                    person.relayBackgroundImageHash = hash
                    modules[j].kind = .person(person)
                default:
                    continue
                }
            }
            tab.tiles[i].modules = modules
        }
        return tab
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
