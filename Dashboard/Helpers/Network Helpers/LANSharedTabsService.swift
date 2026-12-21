//
//  LANSharedTabsService.swift
//  Relay
//
//  Created by David Bullard on 12/22/25.
//


import Foundation
import Network
import Combine

#if canImport(Darwin)
import Darwin
#endif

// Uses ExternalDevicesStore snapshot for Import Bundle


#if os(iOS)
import UIKit
#endif

#if os(macOS)
import AppKit
#endif

#if canImport(CryptoKit)
import CryptoKit
#endif


// MARK: - Public Models

/// Granular device kind for UI (iPhone, iPad, MacBook, Mac, Windows PC).
public enum LANDeviceKind: String, Codable, Hashable {
    case iphone
    case ipad
    case macbook
    case mac
    case windowsPC
    case unknown

    public static func iconName(for kind: LANDeviceKind?, fallbackDeviceName: String) -> String {
        if let kind {
            switch kind {
            case .iphone: return "iphone"
            case .ipad: return "ipad"
            case .macbook: return "laptopcomputer"
            case .mac: return "desktopcomputer"
            case .windowsPC: return "pc"
            case .unknown: break
            }
        }
        let lower = fallbackDeviceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.contains("ipad") { return "ipad" }
        if lower.contains("iphone") { return "iphone" }
        if lower.contains("macbook") { return "laptopcomputer" }
        if lower.contains("imac") || lower.contains("mac") { return "desktopcomputer" }
        if lower.contains("windows") || lower.contains("pc") { return "pc" }
        return "questionmark.circle"
    }
}

/// Body of `POST /pair/unlink`: the name of the computer that unlinked.
struct PairingUnlinkPayload: Codable, Equatable {
    var deviceName: String
}

public struct PairingRequestPayload: Codable, Equatable {
    public let requestId: String
    public let deviceId: String
    public let deviceName: String
    public let deviceKind: LANDeviceKind?
    public let reason: String
    public var publicKey: String? = nil
}

public enum PairingOutcome: String, Codable {
    case pending
    case approved
    case denied
}

/// What a Relay computer says about itself, and about the computer asking (`GET /peer/v1`).
/// Added in the Linked Computers release; older Relays answer 404.
public struct PeerHealthReport: Codable, Equatable {
    /// The app version, e.g. "2.3.0".
    public var version: String
    /// What it can share (`LANSharedTabsService.peerFeatures`).
    public var features: [String]
    /// Whether it trusts the computer that asked (paired, and the request was signed if a key exists).
    public var trustsYou: Bool
    /// Whether it shares its variables with the computer that asked.
    public var sharesVariablesWithYou: Bool
}

/// How a linked computer is doing, as one status line in Settings → Linked Computers.
public enum PeerHealth: Equatable {
    /// Linked and answering; the report says what it shares.
    case connected(PeerHealthReport)
    /// It answers but no longer trusts this computer (unlinked or blocked there, or its list was reset).
    case doesNotTrustThisComputer
    /// It runs a Relay from before the health check: tabs work, newer sharing may not.
    case olderRelay
    /// No answer.
    case unreachable

    /// Reads a `GET /peer/v1` answer. Pure, so it can be tested without a network.
    static func from(statusCode: Int?, body: Data?) -> PeerHealth {
        switch statusCode {
        case 200:
            guard let body, body.count <= 64_000,
                  let report = try? JSONDecoder().decode(PeerHealthReport.self, from: body) else {
                return .unreachable
            }
            return report.trustsYou ? .connected(report) : .doesNotTrustThisComputer
        case 404:
            return .olderRelay
        case 401, 403:
            return .doesNotTrustThisComputer
        default:
            return .unreachable
        }
    }
}

public struct PendingPairingRequest: Identifiable, Equatable {
    public var id: String { payload.requestId }
    public let payload: PairingRequestPayload
    public let receivedAt: Date
}

/// Lightweight metadata shown as an ephemeral "network tab".
public struct LANSharedTabManifest: Codable, Identifiable, Hashable {
public var id: String { shareId }

    /// A short, stable identifier for the source device (derived from deviceId).
    /// Useful for a small badge next to the device name in the UI.
    public var deviceShortID: String {
        let cleaned = deviceId.replacingOccurrences(of: "-", with: "")
        let suffixCount = min(4, cleaned.count)
        return String(cleaned.suffix(suffixCount)).uppercased()
    }

    /// Recommended UI label, e.g. "Booth iPad • 7C3A".
    public var deviceDisplayLabel: String {
        let name = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = name.isEmpty ? "Device" : name
        return "\(resolvedName) • \(deviceShortID)"
    }
public let shareId: String
public let deviceId: String
public let deviceName: String
/// Granular device type for UI (iPhone, iPad, MacBook, Mac, Windows PC).
public let deviceKind: LANDeviceKind?

    /// Reference canvas size of the source device when the tab was exported.
    /// Optional for backward compatibility with older peers.
    public let referenceCanvasWidth: Double?
    public let referenceCanvasHeight: Double?

    /// Convenience computed size (nil if not present).
    public var referenceCanvasSize: CGSize? {
        guard let w = referenceCanvasWidth, let h = referenceCanvasHeight else { return nil }
        return CGSize(width: w, height: h)
    }

public let updatedAt: TimeInterval
public var tabName: String
public let summary: Summary
public let hash: String

public struct Summary: Codable, Hashable {
    public let tileCount: Int
    public let moduleTypes: [String]
}

    public init(
        shareId: String,
        deviceId: String,
        deviceName: String,
        deviceKind: LANDeviceKind?,
        referenceCanvasWidth: Double?,
        referenceCanvasHeight: Double?,
        updatedAt: TimeInterval,
        tabName: String,
        summary: Summary,
        hash: String
    ) {
        self.shareId = shareId
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.deviceKind = deviceKind
        self.referenceCanvasWidth = referenceCanvasWidth
        self.referenceCanvasHeight = referenceCanvasHeight
        self.updatedAt = updatedAt
        self.tabName = tabName
        self.summary = summary
        self.hash = hash
    }

    enum CodingKeys: String, CodingKey {
        case shareId
        case deviceId
        case deviceName
        case deviceKind
        case referenceCanvasWidth
        case referenceCanvasHeight
        case updatedAt
        case tabName
        // Back-compat alternate names used by older peers
        case name
        case title
        case summary
        case hash
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        self.shareId = try c.decode(String.self, forKey: .shareId)
        self.deviceId = try c.decode(String.self, forKey: .deviceId)
        self.deviceName = try c.decode(String.self, forKey: .deviceName)
        self.deviceKind = try c.decodeIfPresent(LANDeviceKind.self, forKey: .deviceKind)

        self.referenceCanvasWidth = try c.decodeIfPresent(Double.self, forKey: .referenceCanvasWidth)
        self.referenceCanvasHeight = try c.decodeIfPresent(Double.self, forKey: .referenceCanvasHeight)

        self.updatedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .updatedAt) ?? 0

        // Back-compat: some peers publish the tab label under `name` or `title` instead of `tabName`.
        let t1 = try c.decodeIfPresent(String.self, forKey: .tabName)
        let t2 = try c.decodeIfPresent(String.self, forKey: .name)
        let t3 = try c.decodeIfPresent(String.self, forKey: .title)
        self.tabName = (t1 ?? t2 ?? t3 ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        self.summary = try c.decode(Summary.self, forKey: .summary)
        self.hash = try c.decode(String.self, forKey: .hash)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shareId, forKey: .shareId)
        try c.encode(deviceId, forKey: .deviceId)
        try c.encode(deviceName, forKey: .deviceName)
        try c.encode(deviceKind, forKey: .deviceKind)
        try c.encode(referenceCanvasWidth, forKey: .referenceCanvasWidth)
        try c.encode(referenceCanvasHeight, forKey: .referenceCanvasHeight)
        try c.encode(updatedAt, forKey: .updatedAt)
        try c.encode(tabName, forKey: .tabName)
        try c.encode(summary, forKey: .summary)
        try c.encode(hash, forKey: .hash)
    }
}

/// Payload returned by the peer for import.
/// Keep this as raw Data for now so DashboardRootView can decode into its real types later.
public struct LANSharedTabPayload: Codable, Hashable {
    public var shareId: String
    public var tabName: String
    public var exportedTabJSON: Data // your exported DashboardTab data
    public let schemaVersion: Int
    public let hash: String

    enum CodingKeys: String, CodingKey {
        case shareId
        case tabName
        case exportedTabJSON
        // Back-compat alternate names used by older peers
        case tabJSON
        case exportedTabData
        case tabData
        case schemaVersion
        case hash
    }

    public init(shareId: String, tabName: String, exportedTabJSON: Data, schemaVersion: Int, hash: String) {
        self.shareId = shareId
        self.tabName = tabName
        self.exportedTabJSON = exportedTabJSON
        self.schemaVersion = schemaVersion
        self.hash = hash
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)

        // Back-compat: some peers/versions may omit shareId in the payload response.
        // The caller already knows the shareId from the request path.
        self.shareId = try c.decodeIfPresent(String.self, forKey: .shareId) ?? ""

        // Back-compat: some peers may omit tabName; caller can fall back to manifest.tabName.
        self.tabName = try c.decodeIfPresent(String.self, forKey: .tabName) ?? ""

        // Back-compat: exported tab may be encoded as base64 Data OR as a raw JSON String.
        func decodeTabData(for key: CodingKeys) throws -> Data? {
            if let d = try c.decodeIfPresent(Data.self, forKey: key) {
                return d
            }
            if let s = try c.decodeIfPresent(String.self, forKey: key) {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                return trimmed.data(using: .utf8)
            }
            return nil
        }

        let d1 = try decodeTabData(for: .exportedTabJSON)
        let d2 = try decodeTabData(for: .tabJSON)
        let d3 = try decodeTabData(for: .exportedTabData)
        let d4 = try decodeTabData(for: .tabData)
        self.exportedTabJSON = d1 ?? d2 ?? d3 ?? d4 ?? Data()
        self.schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        self.hash = try c.decodeIfPresent(String.self, forKey: .hash) ?? ""
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(shareId, forKey: .shareId)
        try c.encode(tabName, forKey: .tabName)
        try c.encode(exportedTabJSON, forKey: .exportedTabJSON)
        try c.encode(schemaVersion, forKey: .schemaVersion)
        try c.encode(hash, forKey: .hash)
    }
}

/// Bundle used for "Import Tab". Includes the tab payload plus host external-device configuration and other settings.
public struct LANSharedTabImportBundle: Codable, Hashable {
public let payload: LANSharedTabPayload

/// JSON-encoded snapshot returned by `ExternalDevicesStore.shared.currentSnapshot()`.
public let externalDevicesJSON: Data?

/// JSON blob containing ProPresenter profiles + active selection + global keys.
public let proPresenterSettingsJSON: Data?

/// JSON blob containing Resolume profiles store persisted data.
public let resolumeSettingsJSON: Data?

/// JSON blob containing the Companion connections. Nil from a Relay without any.
public let companionSettingsJSON: Data?

/// Optional: Planning Center service/cache snapshot for quicker first render.
/// (No auth tokens; the importing device must login to PCO.)
public let planningCenterServiceJSON: Data?

enum CodingKeys: String, CodingKey {
    case payload
    case externalDevicesJSON
    case proPresenterSettingsJSON
    case resolumeSettingsJSON
    case companionSettingsJSON
    case planningCenterServiceJSON
}

public init(
    payload: LANSharedTabPayload,
    externalDevicesJSON: Data?,
    proPresenterSettingsJSON: Data?,
    resolumeSettingsJSON: Data?,
    companionSettingsJSON: Data? = nil,
    planningCenterServiceJSON: Data?
) {
    self.payload = payload
    self.externalDevicesJSON = externalDevicesJSON
    self.proPresenterSettingsJSON = proPresenterSettingsJSON
    self.resolumeSettingsJSON = resolumeSettingsJSON
    self.companionSettingsJSON = companionSettingsJSON
    self.planningCenterServiceJSON = planningCenterServiceJSON
}

public init(from decoder: Decoder) throws {
    if let c = try? decoder.container(keyedBy: CodingKeys.self), c.contains(.payload) {
        self.payload = try c.decode(LANSharedTabPayload.self, forKey: .payload)
        self.externalDevicesJSON = try c.decodeIfPresent(Data.self, forKey: .externalDevicesJSON)
        self.proPresenterSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .proPresenterSettingsJSON)
        self.resolumeSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .resolumeSettingsJSON)
        self.companionSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .companionSettingsJSON)
        self.planningCenterServiceJSON = try c.decodeIfPresent(Data.self, forKey: .planningCenterServiceJSON)
        return
    }

    // Back-compat: some peers return just the payload instead of a bundle wrapper.
    self.payload = try LANSharedTabPayload(from: decoder)

    if let c = try? decoder.container(keyedBy: CodingKeys.self) {
        self.externalDevicesJSON = try c.decodeIfPresent(Data.self, forKey: .externalDevicesJSON)
        self.proPresenterSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .proPresenterSettingsJSON)
        self.resolumeSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .resolumeSettingsJSON)
        self.companionSettingsJSON = try c.decodeIfPresent(Data.self, forKey: .companionSettingsJSON)
        self.planningCenterServiceJSON = try c.decodeIfPresent(Data.self, forKey: .planningCenterServiceJSON)
    } else {
        self.externalDevicesJSON = nil
        self.proPresenterSettingsJSON = nil
        self.resolumeSettingsJSON = nil
        self.companionSettingsJSON = nil
        self.planningCenterServiceJSON = nil
    }
}

public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(payload, forKey: .payload)
    try c.encodeIfPresent(externalDevicesJSON, forKey: .externalDevicesJSON)
    try c.encodeIfPresent(proPresenterSettingsJSON, forKey: .proPresenterSettingsJSON)
    try c.encodeIfPresent(resolumeSettingsJSON, forKey: .resolumeSettingsJSON)
    try c.encodeIfPresent(companionSettingsJSON, forKey: .companionSettingsJSON)
    try c.encodeIfPresent(planningCenterServiceJSON, forKey: .planningCenterServiceJSON)
}
}

public struct LANPeerNotificationRequest: Codable, Hashable {
    public let title: String
    public let message: String
    public let durationSeconds: Double
    public let sourceDeviceId: String
    public let sourceDeviceName: String
}

public struct BrowserViewerNotificationState: Codable, Hashable {
    public let id: String
    public let title: String
    public let message: String
    public let durationSeconds: Double
}

/// Settings snapshot shared with paired devices. Credentials are never included.
private struct ProPresenterLANSettingsSnapshot: Codable, Hashable {
var globalHost: String
var globalPort: Int
var globalPassword: String
var pollInterval: Double

var profilesJSON: Data?
var activeProfileID: String?

static func loadFromUserDefaults(_ defaults: UserDefaults = .standard) -> ProPresenterLANSettingsSnapshot {
    let globalHost = defaults.string(forKey: "propresenter_host") ?? ""
    let globalPort = defaults.object(forKey: "propresenter_port") as? Int ?? 1025
    let globalPassword = ProPresenterPasswordPolicy.exportedPassword(ProPresenterKeychainStore.shared.password)
    let pollInterval = defaults.object(forKey: "propresenter_pollInterval") as? Double ?? 0.5

    let profilesJSON = defaults.data(forKey: "propresenter_profiles")
    let activeProfileID = defaults.string(forKey: "propresenter_activeProfileID")

    return .init(
        globalHost: globalHost,
        globalPort: globalPort,
        globalPassword: globalPassword,
        pollInterval: pollInterval,
        profilesJSON: profilesJSON,
        activeProfileID: activeProfileID
    )
}
}

// MARK: - Bonjour TXT Keys

private enum LANKeys {
static let deviceId = "deviceId"
static let deviceName = "deviceName"
static let deviceKind = "deviceKind"
static let proto = "proto"
static let pairing = "pairing"
static let enabled = "enabled"
/// "1" while this device shares timecode over the Relay link.
static let timecode = "tc"
}

// MARK: - Service

/// Bonjour + minimal HTTP server for sharing tabs on LAN.
///
/// MVP: Poll peers every few seconds for their `sharedTabs` manifests.
/// Later: upgrade to WebSocket push without changing consumer API.
@MainActor
public final class LANSharedTabsService: ObservableObject {

// Published list of all remote shared tabs discovered on LAN (minus dismissed).
@Published public private(set) var remoteTabs: [LANSharedTabManifest] = []
@Published public private(set) var localTabs: [LANSharedTabManifest] = []
@Published public private(set) var activeListenPort: UInt16? = nil
private var activeBrowserViewShareId: String? = nil
private var browserViewerNotification: ActiveBrowserViewerNotification? = nil

// Optional: show discovered devices for diagnostics
@Published public private(set) var peers: [Peer] = [] {
    didSet { if peers != oldValue { publishTimecodeSources() } }
}
@Published public private(set) var disabledPeerEndpointKeys: Set<String> = []
@Published public private(set) var authFailedPeerEndpointKeys: Set<String> = []
@Published public private(set) var pendingPairingRequests: [PendingPairingRequest] = []
@Published public private(set) var pairedDevices: [String: PairedDevice] = [:] {
    didSet { if pairedDevices != oldValue { publishTimecodeSources() } }
}
/// Status of each linked computer that's on the network, by device ID (`GET /peer/v1`).
@Published public private(set) var peerHealth: [String: PeerHealth] = [:]
/// Computers that unlinked this one, by device ID → their name, so Settings can say who did it.
/// Cleared when the two link again. Kept in memory only.
@Published public private(set) var unlinkedByPeer: [String: String] = [:]

/// What this Relay can share, reported by `GET /peer/v1`.
nonisolated static let peerFeatures = ["syncedTabs", "mirror", "variables", "batteryNames", "timecode", "unlink", "wordTriggerHandoff", "triggerFireHandoff", "buttonPress"]

/// This app's version, reported by `GET /peer/v1`.
nonisolated static var appVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
}

private var linkedVariableLocalTabIDs: Set<UUID> = []
private var linkedVariableLocalPeople: [LinkedDeviceVariable] = []

func setLinkedVariableSourceTabs(_ tabs: [DashboardTab]) {
    linkedVariableLocalTabIDs = Set(tabs.filter { $0.syncGroupID == nil || $0.syncIsOwner }.map(\.id))
    linkedVariableLocalPeople = LinkedDeviceVariableSnapshot.localPeople(in: tabs)
}

public func setVariableSharing(_ enabled: Bool, for peer: Peer) {
    setVariableSharing(enabled, deviceId: peer.deviceId)
}

/// Also works for a linked computer that isn't on the network now.
public func setVariableSharing(_ enabled: Bool, deviceId: String) {
    pairedDevices = DevicePairingStore.setSharesVariables(enabled, deviceId: deviceId, in: pairedDevices)
    DevicePairingStore.save(pairedDevices, to: defaults)
    if !enabled { LinkedDeviceVariableStore.shared.clear(deviceID: deviceId) }
}

public struct OutgoingPairingRequest: Equatable {
    public let peerDeviceName: String
    public let reason: String
    public let shortAuthString: String?
}

@Published public private(set) var activePairingRequest: OutgoingPairingRequest? = nil

    /// Set when a pairing attempt fails because the peer 404s on /pair/request — i.e. it's
    /// running a build from before this pairing handshake existed. Surfaced as a root-level
    /// alert since the joiner-side waiting overlay simply disappears on any failure otherwise.
    @Published public private(set) var lastPairingFailureMessage: String? = nil

    public func clearPairingFailure() {
        lastPairingFailureMessage = nil
    }

    /// Clears any discovered peers/tabs immediately (used when LAN sharing is turned off).
    public func clearDiscoveredState() {
        remoteTabs.removeAll()
        peers.removeAll()
        peerManifests.removeAll()
        shareIdOwnerEndpointKey = [:]
        renderRequestLastSeenByShareId.removeAll()
        authFailedPeerEndpointKeys.removeAll()
        for entry in LinkedDeviceVariableStore.shared.entries { LinkedDeviceVariableStore.shared.disconnected(deviceID: entry.deviceID) }
    }

    public func isPeerEnabled(_ peer: Peer) -> Bool {
        !disabledPeerEndpointKeys.contains(peer.endpointKey)
    }

    /// True when the peer hosting `groupID` is currently failing auth (e.g. this device's
    /// trust was revoked). Used so "Joined" tabs in Settings don't imply a healthy connection
    /// when every request to the host is actually being rejected with 401.
    public func isSyncGroupAuthFailed(_ groupID: String) -> Bool {
        guard let ownerKey = syncedGroupOwnerEndpointKey[groupID] else { return false }
        return authFailedPeerEndpointKeys.contains(ownerKey)
    }

    /// True when this device trusts `peer` but `peer` is rejecting our requests (401/403 on the
    /// presence poll). Typical cause: an older Relay build started pairing and saved this device
    /// under its name instead of its deviceId. Reconnect sends a fresh request that the peer
    /// prompts for and then trusts correctly — no update needed on the other computer.
    public func peerNeedsReconnect(_ peer: Peer) -> Bool {
        DevicePairingStore.isAuthorized(deviceId: peer.deviceId, in: pairedDevices)
            && authFailedPeerEndpointKeys.contains(peer.endpointKey)
    }

    #if DEBUG
    /// Test-only hook: simulates recording an auth failure the way the /syncedPresence poll
    /// would, without needing a real peer or network round-trip.
    func recordAuthFailureForTesting(endpointKey: String) {
        authFailedPeerEndpointKeys.insert(endpointKey)
    }

    /// Test-only hook: reads current auth-failure state for a given endpoint key.
    func isAuthFailedForTesting(endpointKey: String) -> Bool {
        authFailedPeerEndpointKeys.contains(endpointKey)
    }
    #endif

    /// Returns shareIds that have requested a render recently (acts as a proxy for active viewers).
    public func activeRenderShareIds(within seconds: TimeInterval = 6.0) -> Set<String> {
        let cutoff = Date().addingTimeInterval(-seconds)
        return Set(renderRequestLastSeenByShareId.compactMap { key, value in
            value >= cutoff ? key : nil
        })
    }

    public func setPeerEnabled(_ enabled: Bool, for peer: Peer) {
        var updated = disabledPeerEndpointKeys
        if enabled {
            updated.remove(peer.endpointKey)
        } else {
            updated.insert(peer.endpointKey)
        }
        disabledPeerEndpointKeys = updated

        if !enabled {
            peerManifests.removeValue(forKey: peer.endpointKey)
        }
        authFailedPeerEndpointKeys.remove(peer.endpointKey)
        rebuildRemoteTabs()
    }

    public func hasPairingSecret(for deviceId: String) -> Bool { pairingSecretStore.secret(for: deviceId) != nil }

    private func consumeNonce(_ key: String) -> Bool {
        let now = Date()
        if seenNonces.count > 2048 { seenNonces = seenNonces.filter { now.timeIntervalSince($0.value) < 120 } }
        if let seen = seenNonces[key], now.timeIntervalSince(seen) < 120 { return false }
        seenNonces[key] = now
        return true
    }

    private func recordPairingOutcome(_ outcome: PairingOutcome, for requestId: String) {
        let now = Date()
        pairingOutcomesByRequestId[requestId] = (outcome, now)
        // Prune entries older than 60s so this dictionary doesn't grow unbounded.
        pairingOutcomesByRequestId = pairingOutcomesByRequestId.filter { now.timeIntervalSince($0.value.recordedAt) < 60 }
        pairingHostKeysByRequestId = pairingHostKeysByRequestId.filter { now.timeIntervalSince($0.value.createdAt) < 60 }
    }

    /// The 8-digit code the host user compares with the joiner's screen before approving.
    public func shortAuthString(for request: PendingPairingRequest) -> String? {
        guard let joinerKey = request.payload.publicKey,
              let host = pairingHostKeysByRequestId[request.payload.requestId],
              let secret = try? LANPairingKeyAgreement.deriveSecret(
                  privateKey: host.key.privateKey, peerPublicBase64: joinerKey, requestId: request.payload.requestId)
        else { return nil }
        return LANPairingKeyAgreement.shortAuthString(
            joinerPublicBase64: joinerKey, hostPublicBase64: host.key.publicBase64, secret: secret)
    }

    /// Drops any pending request that's been sitting unresolved for over 60s — a device
    /// that never got approved/denied (e.g. host app was closed) shouldn't linger forever.
    /// A per-device dedup already prevents unbounded growth from retries by one device;
    /// this bounds growth from distinct (including spoofed) deviceIds that are never resolved.
    private func pruneStalePendingPairingRequests() {
        let now = Date()
        pendingPairingRequests.removeAll { now.timeIntervalSince($0.receivedAt) >= 60 }
    }

    /// Approves a pending pairing request: persists trust for the requesting device,
    /// records the outcome so the joiner's GET /pair/status poll picks it up, and
    /// removes the request from the pending list.
    public func approvePairingRequest(_ request: PendingPairingRequest) {
        pairedDevices = DevicePairingStore.setEnabled(
            true,
            deviceId: request.payload.deviceId,
            deviceName: request.payload.deviceName,
            deviceKind: request.payload.deviceKind,
            in: pairedDevices
        )
        DevicePairingStore.save(pairedDevices, to: defaults)
        if let joinerKey = request.payload.publicKey,
           let host = pairingHostKeysByRequestId[request.payload.requestId],
           let secret = try? LANPairingKeyAgreement.deriveSecret(
               privateKey: host.key.privateKey, peerPublicBase64: joinerKey, requestId: request.payload.requestId) {
            pairingSecretStore.setSecret(secret, for: request.payload.deviceId)
        }
        recordPairingOutcome(.approved, for: request.payload.requestId)
        pendingPairingRequests.removeAll { $0.id == request.id }
        unlinkedByPeer.removeValue(forKey: request.payload.deviceId)
    }

    /// Denies a pending pairing request and starts a short cooldown so the same
    /// device can't immediately re-trigger another approval prompt.
    public func denyPairingRequest(_ request: PendingPairingRequest) {
        recordPairingOutcome(.denied, for: request.payload.requestId)
        pairingCooldownByDeviceId[request.payload.deviceId] = Date().addingTimeInterval(10)
        // A manual Connect is an explicit request to establish trust from scratch.
        // If the host retained an older trust entry, denying this request must revoke it
        // so the requester does not appear connected on the next attempt.
        if request.payload.reason == "connect" {
            pairedDevices = DevicePairingStore.setEnabled(
                false,
                deviceId: request.payload.deviceId,
                deviceName: request.payload.deviceName,
                deviceKind: request.payload.deviceKind,
                in: pairedDevices
            )
            DevicePairingStore.save(pairedDevices, to: defaults)
        }
        pendingPairingRequests.removeAll { $0.id == request.id }
    }

    /// Manually sets a device's trust from Settings — flipping the switch on is
    /// itself a valid approval (the host owner acting locally), equivalent to
    /// tapping Approve on the live prompt; flipping it off blocks/revokes.
    /// Unblocks a computer by forgetting it: it can ask to link again, and needs approval.
    public func unblockDevice(deviceId: String) {
        guard DevicePairingStore.status(for: deviceId, in: pairedDevices) == .blocked else { return }
        forgetDevice(deviceId: deviceId)
    }

    public func setDeviceEnabled(_ enabled: Bool, for peer: Peer) {
        pairedDevices = DevicePairingStore.setEnabled(
            enabled,
            deviceId: peer.deviceId,
            deviceName: peer.deviceName ?? "Device",
            deviceKind: peer.deviceKind,
            in: pairedDevices
        )
        DevicePairingStore.save(pairedDevices, to: defaults)
        if !enabled { LinkedDeviceVariableStore.shared.clear(deviceID: peer.deviceId) }

        // Resolve any live handshake this device has in flight so the two grant paths
        // (Settings toggle vs. the approval sheet) stay consistent — approving/blocking
        // here shouldn't leave a stale prompt hanging in pendingPairingRequests, and the
        // joiner's own GET /pair/status poll should reflect this decision immediately
        // rather than timing out despite already being trusted.
        for request in pendingPairingRequests where request.payload.deviceId == peer.deviceId {
            recordPairingOutcome(enabled ? .approved : .denied, for: request.payload.requestId)
        }
        pendingPairingRequests.removeAll { $0.payload.deviceId == peer.deviceId }
    }

    /// Fully forgets a device — distinct from setDeviceEnabled(false, ...), which keeps a
    /// blocked record so trust can be restored later without re-pairing. This deletes the
    /// trust entry outright; reconnecting afterward requires a brand new handshake, same as
    /// a device that's never been paired.
    public func forgetDevice(_ peer: Peer) {
        authFailedPeerEndpointKeys.remove(peer.endpointKey)
        forgetDevice(deviceId: peer.deviceId)
    }

    /// Forgets a device by ID; also works for a linked computer that isn't on the network now.
    public func forgetDevice(deviceId: String) {
        pairedDevices = DevicePairingStore.remove(deviceId: deviceId, in: pairedDevices)
        DevicePairingStore.save(pairedDevices, to: defaults)
        pairingSecretStore.setSecret(nil, for: deviceId)
        LinkedDeviceVariableStore.shared.clear(deviceID: deviceId)
        for peer in peers where peer.deviceId == deviceId {
            authFailedPeerEndpointKeys.remove(peer.endpointKey)
        }
        peerHealth.removeValue(forKey: deviceId)

        for request in pendingPairingRequests where request.payload.deviceId == deviceId {
            recordPairingOutcome(.denied, for: request.payload.requestId)
        }
        pendingPairingRequests.removeAll { $0.payload.deviceId == deviceId }
    }

    /// Unlinks a computer: tells it first (`POST /pair/unlink`, signed while the key still
    /// exists), so it drops this computer too and can say who unlinked it, then forgets it here.
    /// An older Relay answers 404 and keeps its side, as before; an offline one is just forgotten.
    /// Forgets the computer here straight away, then tells it in the background (if it's on the
    /// network) so it drops this computer too. The message is signed before the key is removed;
    /// a computer that is asleep or gone can't hold up the row disappearing.
    public func unlinkDevice(deviceId: String) {
        var notice: URLRequest?
        if let peer = peers.first(where: { $0.deviceId == deviceId }),
           let url = makePeerURL(host: peer.host, port: peer.port, path: "/pair/unlink") {
            let body = (try? JSONEncoder().encode(PairingUnlinkPayload(deviceName: deviceName))) ?? Data()
            notice = makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")
        }
        forgetDevice(deviceId: deviceId)
        if let notice {
            Task.detached { _ = try? await URLSession.shared.data(for: notice) }
        }
    }

    /// Manually initiates a pairing request to `peer` from Settings — lets a user connect
    /// proactively instead of only being able to start pairing by tapping Join/Import on a
    /// tab they've already discovered from that device. Reuses the exact same handshake,
    /// joiner-side waiting overlay, and host-side approval sheet as that tab-triggered flow;
    /// returns true if the peer approved, false if denied/timed out.
    @discardableResult
    public func connectToDevice(_ peer: Peer) async -> Bool {
        await ensurePaired(with: peer, reason: "connect")
    }

    /// Forces a fresh pairing handshake even if local state already shows this peer as
    /// paired -- used to recover from a host-side trust revocation the local device
    /// isn't aware of (see hasAuthFailedSyncedTab in DashboardLANSettingsView.swift).
    /// Unlike connectToDevice, this always calls requestPairing and never short-circuits
    /// on DevicePairingStore.isAuthorized, since that would just return true without
    /// ever contacting the host.
    public func reconnectDevice(_ peer: Peer) async -> Bool {
        await requestPairing(with: peer, reason: "reconnect")
    }

// MARK: - Synced Tabs (published state)

// Manifests discovered from peers for synced tabs this device has NOT joined (discovery pills).
@Published public private(set) var syncedRemoteManifests: [SyncedTabManifest] = []

/// Groups this device **joined** from a remote host (not locally created via makeSyncedTab).
/// Used to distinguish orphan-eligible tabs from host-owned tabs.
@Published public private(set) var joinedSyncGroupIDs: Set<String> = []

/// Groups previously joined that the host has explicitly stopped syncing (or gone offline long enough).
@Published public private(set) var orphanedSyncGroupIDs: Set<String> = []

/// Uncompared groups whose host is on the network. DashboardRootView observes this to fetch the
/// host's version and compare it with the one here.
@Published public private(set) var reconnectedSyncGroupIDs: Set<String> = []

/// Joined groups whose host was lost, or not seen yet since the tab was opened, and whose two
/// versions haven't been compared since. Until `finishReconnecting`, neither side's version may
/// replace the other's, so nothing passes between this computer and that host.
@Published public private(set) var uncomparedSyncGroupIDs: Set<String> = []

/// Groups where the host explicitly sent a stop signal (vs. just going offline).
/// DashboardRootView shows a "host stopped syncing" warning instead of a generic orphan banner.
@Published public private(set) var hostStoppedGroupIDs: Set<String> = []

// groupIDs this device currently holds a local copy of.
@Published public private(set) var localSyncedGroupIDs: Set<String> = []

/// The version the host peer is currently advertising for each joined group.
/// DashboardRootView compares this against the local tab revision; if local is newer
/// (push failed due to a network blip), it re-schedules the push automatically.
@Published public private(set) var peerVersionsForJoinedGroups: [String: SyncedTabVersion] = [:]

// Snapshots received via push or poll fallback that DashboardRootView has not yet applied.
@Published public private(set) var pendingSyncedSnapshots: [SyncedTabSnapshot] = []

// Diagnostics (helps confirm the service is actively running)
@Published public private(set) var lastBrowseUpdateAt: Date? = nil
// Not @Published: they change every poll, and this service is observed by the dashboard root.
public private(set) var lastPollAt: Date? = nil
public private(set) var pollCount: Int = 0

// When false, the service will keep browsing/advertising, but will not poll peers.
@Published public private(set) var pollingEnabled: Bool = true
@Published public private(set) var pollingOverrideDisabled: Bool = false

// Browse state diagnostics (helps on iOS when Local Network / Bonjour perms block discovery)
@Published public private(set) var browseStateText: String = ""
@Published public private(set) var lastBrowseErrorText: String = ""
public var debugLoggingEnabled: Bool = false
private var lastPollLogAtByKey: [String: Date] = [:]
/// Battery-name setups are pulled from paired computers at most this often.
private var lastBatteryNamesPollAt: Date?
private let pollLogIntervalSeconds: TimeInterval = 20

private var refreshTask: Task<Void, Never>?
private var isStarted: Bool = false
private var defaultsObserver: AnyCancellable?
private var settingsObserverTask: Task<Void, Never>?
private var hostingAllowedByEntitlement: Bool = true
private var discoveryAllowedByEntitlement: Bool = true
private func startPollingTasks() {
    // Avoid duplicate tasks
    pollTask?.cancel()
    pollTask = nil

    refreshTask?.cancel()
    refreshTask = nil

    healthTask?.cancel()
    healthTask = nil

    automationLivenessTask?.cancel()
    automationLivenessTask = nil

    // Periodic refresh: re-browse every ~10s in case the network stack misses updates.
    refreshTask = Task { [weak self] in
        guard let self else { return }
        while !Task.isCancelled {
            if !self.pollingEnabled { break }
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            if !self.pollingEnabled { break }
            await MainActor.run {
                self.browser?.cancel()
                self.browser = nil
                self.startBrowse()
            }
        }
    }

    // Poll peers periodically. Mirror lists and synced-tab snapshots redraw tabs, so they pause
    // while this computer is editing (`tabPollingActive`). Variables, battery names and peer
    // health don't touch tab lists and keep running, so a computer left in Graph view or with
    // the inspector open still receives them.
    pollTask = Task { [weak self] in
        guard let self else { return }
        while !Task.isCancelled {
            guard self.backgroundPollingAllowed else { break }
            if self.tabPollingActive {
                await self.pollPeersOnce()
                await self.pollSyncedPeersOnce()
            }
            await self.pollLinkedVariablesOnce()
            await self.pollSyncedVariablesOnce()
            await self.pollBatteryNamesOnce()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    // Peer health runs on its own, every 5 s, checking all linked computers at once: a computer
    // that's on the network but not answering takes the full request timeout, and that wait
    // mustn't hold up variables or battery names from the others.
    healthTask = Task { [weak self] in
        while !Task.isCancelled {
            guard let self, self.backgroundPollingAllowed else { break }
            await self.pollPeerHealthOnce()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }

    // Its own loop, so a slow health check doesn't stretch the time a gone computer holds this one.
    automationLivenessTask = Task { [weak self] in
        while !Task.isCancelled {
            guard let self, self.backgroundPollingAllowed else { break }
            await self.checkAutomationPeersOnce()
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }
}

/// Mirror and synced-tab polling: paused while this computer is editing.
private var tabPollingActive: Bool { pollingEnabled && !pollingOverrideDisabled }

/// Polling that keeps running while editing (variables, battery names, peer health).
private var backgroundPollingAllowed: Bool { isStarted && discoveryAllowedByEntitlement }

private func stopPollingTasks() {
    pollTask?.cancel()
    pollTask = nil

    healthTask?.cancel()
    healthTask = nil

    automationLivenessTask?.cancel()
    automationLivenessTask = nil

    refreshTask?.cancel()
    refreshTask = nil
}
/// Enable or disable LAN polling without tearing down browsing/advertising.
/// Useful for pausing background churn while in Graph view.
    public func setPollingOverrideDisabled(_ disabled: Bool) {
        if pollingOverrideDisabled == disabled { return }
        pollingOverrideDisabled = disabled
        // Only tab polling pauses (see `tabPollingActive`); the poll loop keeps running.
        if !disabled, pollingEnabled, backgroundPollingAllowed {
            if pollTask == nil { startPollingTasks() }
            kickTabCatchUpPoll()
        }
    }

    public func setPollingEnabled(_ enabled: Bool) {
        if pollingEnabled == enabled { return }
        pollingEnabled = enabled

        if enabled {
            guard !pollingOverrideDisabled else { return }
            // Resume polling only if the service is already started.
            guard isStarted else { return }
            guard discoveryAllowedByEntitlement else {
                stopPollingTasks()
                return
            }

            // Ensure we are browsing AND that the current browse results get processed immediately.
            // If a browser already exists (from when polling was paused), restart it to re-emit results.
            if browser == nil {
                startBrowse()
            } else {
                browser?.cancel()
                browser = nil
                startBrowse()
            }

            // Start periodic polling tasks.
            startPollingTasks()

            kickTabCatchUpPoll()
        } else {
            // Only tab polling pauses; the re-browse loop stops itself (see startPollingTasks)
            // and the poll loop keeps running variables, battery names and peer health.
        }
    }

    /// A fast "catch-up" tab poll, now and again shortly after, so mirror and synced tabs
    /// recover quickly after a pause.
    private func kickTabCatchUpPoll() {
        Task { [weak self] in
            guard let self else { return }
            guard self.tabPollingActive else { return }
            await self.pollPeersOnce()
            await self.pollSyncedPeersOnce()
            try? await Task.sleep(nanoseconds: 600_000_000) // 0.6s
            guard self.tabPollingActive else { return }
            await self.pollPeersOnce()
            await self.pollSyncedPeersOnce()
        }
    }
    /// Guess a default reference canvas size if none is provided.
    private static var defaultReferenceCanvasSizeGuess: CGSize? {
        #if os(iOS)
        // `UIScreen.main` is deprecated (iOS 16+); resolve the screen through the
        // active window scene instead. This service has no SwiftUI container of its
        // own to measure (it's a plain network service, not a view), so a physical
        // screen size remains the best available guess when the caller didn't
        // supply an actual canvas size.
        if let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene {
            return scene.screen.bounds.size
        }
        if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene {
            return scene.screen.bounds.size
        }
        return nil
        #elseif os(macOS)
        // Best-effort: main screen pixel-space size. (Not perfect, but better than nil.)
        return NSScreen.main?.frame.size
        #else
        return nil
        #endif
    }

    /// `current` with the connections a linked computer sent along with a tab. It sends
    /// ProPresenter, Resolume and Companion (never OAuth tokens), so the rest stays as it is.
    static func importedSettings(
        from bundle: LANSharedTabImportBundle, over current: DashboardSettingsSnapshot
    ) -> DashboardSettingsSnapshot {
        var settings = current
        settings.proPresenterPassword = ""
        if let data = bundle.proPresenterSettingsJSON,
           let snap = try? JSONDecoder().decode(ProPresenterLANSettingsSnapshot.self, from: data) {
            settings.proPresenterHost = snap.globalHost
            settings.proPresenterPort = snap.globalPort
            settings.proPresenterPassword = snap.globalPassword
            settings.proPresenterPollInterval = snap.pollInterval
            settings.proPresenterProfilesData = snap.profilesJSON
            settings.proPresenterActiveProfileID = snap.activeProfileID
        }
        if let data = bundle.resolumeSettingsJSON { settings.resolumeProfilesData = data }
        if let data = bundle.companionSettingsJSON { settings.companionProfilesData = data }
        return settings
    }

    // MARK: - Settings (UserDefaults)

    private enum SettingsKeys {
        nonisolated static let sharingEnabled = "lan_sharing_enabled"
        nonisolated static let browserViewOnlyEnabled = "lan_browser_view_only_enabled"
        nonisolated static let browserListenPort = "lan_browser_listen_port"
    }
    private struct LANSettingsSnapshot: Equatable {
        let sharingEnabled: Bool
        let browserViewOnlyEnabled: Bool
        let browserListenPort: UInt16
    }

    /// Marks the one-time Linked Computers settings migration as done.
    nonisolated static let settingsMigrationKey = "lan_settings_v2_migrated"

    /// One-time settings migration for the Linked Computers page. Keeps every key name.
    /// - "View-only without pairing" (`lan_allow_unpaired_read`) is folded into the web browser
    ///   link: on → web link on, since both expose the same tab pictures to the network.
    /// - The disabled-peers list (`lan.disabledPeers`) had no UI and is dropped.
    /// - Fresh installs no longer accept unsigned requests from computers without a pairing key
    ///   (`lan_allow_legacy_unsigned` off). Existing installs keep their value.
    nonisolated static func migrateLANSettingsIfNeeded(_ defaults: UserDefaults) {
        guard !defaults.bool(forKey: settingsMigrationKey) else { return }
        let isFreshInstall = defaults.object(forKey: "prodlink.deviceId") == nil
            && defaults.object(forKey: "lan_paired_devices") == nil
        if defaults.bool(forKey: "lan_allow_unpaired_read") {
            defaults.set(true, forKey: SettingsKeys.browserViewOnlyEnabled)
        }
        defaults.removeObject(forKey: "lan_allow_unpaired_read")
        defaults.removeObject(forKey: "lan.disabledPeers")
        if isFreshInstall, defaults.object(forKey: "lan_allow_legacy_unsigned") == nil {
            defaults.set(false, forKey: "lan_allow_legacy_unsigned")
        }
        defaults.set(true, forKey: settingsMigrationKey)
    }

    private nonisolated static let defaultBrowserListenPort: UInt16 = 38475

    private nonisolated static func normalizedBrowserListenPort(from defaults: UserDefaults) -> UInt16 {
        let rawValue = defaults.object(forKey: SettingsKeys.browserListenPort) as? Int ?? Int(defaultBrowserListenPort)
        let clampedValue = min(max(rawValue, 1024), 65_535)
        return UInt16(clampedValue)
    }

    private nonisolated static func readLANSettings(from defaults: UserDefaults) -> LANSettingsSnapshot {
        let sharing = defaults.object(forKey: SettingsKeys.sharingEnabled) as? Bool ?? true
        let browserOnly = defaults.object(forKey: SettingsKeys.browserViewOnlyEnabled) as? Bool ?? false
        let browserListenPort = normalizedBrowserListenPort(from: defaults)

        return .init(
            sharingEnabled: sharing,
            browserViewOnlyEnabled: browserOnly,
            browserListenPort: browserListenPort
        )
    }

    // Cache UserDefaults-backed settings to avoid reading CFPreferences in hot paths.
    private var cachedSharingEnabled: Bool = true
    private var cachedBrowserViewOnlyEnabled: Bool = false
    private var cachedBrowserListenPort: UInt16 = 38475
    private var didLoadSettingsCache: Bool = false
    private var lastSettingsReadTime: TimeInterval = 0
    private let minSettingsReadInterval: TimeInterval = 1.0

    private func refreshSettingsCache(force: Bool = false) {
        applySettings(Self.readLANSettings(from: defaults))
    }

    /// Takes in the Linked Computers settings, whichever path read them. Sharing tabs, pushes
    /// and requests all read them on the way, so the settings watcher often found nothing new
    /// by the time it ran: turning "Work with other Relay computers" off and back on then left
    /// this computer not listening (and gone from the network) until Relay was relaunched,
    /// while Settings still said "Connected". So whoever sees a change first acts on it.
    private func applySettings(_ snap: LANSettingsSnapshot) {
        let old = LANSettingsSnapshot(
            sharingEnabled: cachedSharingEnabled,
            browserViewOnlyEnabled: cachedBrowserViewOnlyEnabled,
            browserListenPort: cachedBrowserListenPort
        )
        let hadSettings = didLoadSettingsCache
        if hadSettings, old.sharingEnabled, !snap.sharingEnabled { tellOthersSharingStopped() }
        cachedSharingEnabled = snap.sharingEnabled
        cachedBrowserViewOnlyEnabled = snap.browserViewOnlyEnabled
        cachedBrowserListenPort = snap.browserListenPort
        config.listenPort = snap.browserListenPort
        didLoadSettingsCache = true
        guard hadSettings, isStarted, snap != old else { return }
        if snap.browserListenPort != old.browserListenPort {
            restartServer()
        } else {
            updateServerState()
        }
        updateDiscoveryState()
    }

    private func ensureSettingsCacheLoaded() {
        if !didLoadSettingsCache {
            refreshSettingsCache(force: true)
        }
    }

    private var sharingEnabled: Bool {
        ensureSettingsCacheLoaded()
        return cachedSharingEnabled
    }

    private var fullRelaySharingEnabled: Bool {
        sharingEnabled && hostingAllowedByEntitlement
    }

    private var browserViewOnlyEnabled: Bool {
        ensureSettingsCacheLoaded()
        return cachedBrowserViewOnlyEnabled
    }

    private var browserViewerHostingEnabled: Bool {
        browserViewOnlyEnabled || fullRelaySharingEnabled
    }

    private var configuredListenPort: UInt16 {
        ensureSettingsCacheLoaded()
        return cachedBrowserListenPort
    }


    public func setHostingAllowed(_ allowed: Bool) {
        if hostingAllowedByEntitlement == allowed { return }
        hostingAllowedByEntitlement = allowed
        guard isStarted else { return }
        updateServerState()
    }

    public func setDiscoveryAllowed(_ allowed: Bool) {
        if discoveryAllowedByEntitlement == allowed { return }
        discoveryAllowedByEntitlement = allowed
        guard isStarted else { return }
        updateDiscoveryState()
    }

    public func browserBaseURL() -> URL? {
        refreshSettingsCache(force: true)
        guard browserViewOnlyEnabled, let port = activeListenPort, let host = currentBrowserHost() else { return nil }

        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = "/"
        return components.url
    }

    public func browserViewerURL(for shareId: String) -> URL? {
        guard let base = browserBaseURL() else { return nil }
        return base.appending(path: "view").appending(path: shareId)
    }

    public func setBrowserViewShareId(_ shareId: String?) {
        activeBrowserViewShareId = shareId
    }

    private func currentIPv4(preferWiFi: Bool = true) -> String? {
        #if canImport(Darwin)
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else { return nil }
        defer { freeifaddrs(ifaddrPtr) }

        var wifiCandidate: String?
        var firstPrivate: String?
        var firstUsable: String?

        var pointer = first
        while true {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else {
                if let next = interface.ifa_next {
                    pointer = next
                } else {
                    break
                }
                continue
            }

            guard let interfaceName = interface.ifa_name else {
                if let next = interface.ifa_next {
                    pointer = next
                } else {
                    break
                }
                continue
            }

            let name = String(cString: interfaceName)
            let flags = Int32(interface.ifa_flags)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            let isRunning = (flags & IFF_UP) != 0

            guard isRunning, !isLoopback else {
                if let next = interface.ifa_next {
                    pointer = next
                } else {
                    break
                }
                continue
            }

            var addressIn = unsafeBitCast(address.pointee, to: sockaddr_in.self)
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            let addressPointer = withUnsafePointer(to: &addressIn.sin_addr) {
                $0.withMemoryRebound(to: in_addr.self, capacity: 1) { $0 }
            }
            inet_ntop(AF_INET, addressPointer, &buffer, socklen_t(INET_ADDRSTRLEN))
            let ip = String(cString: buffer)

            if firstUsable == nil {
                firstUsable = ip
            }

            if isPrivateIPv4(ip) {
                if preferWiFi, (name == "en0" || name == "en1") {
                    wifiCandidate = ip
                }
                if firstPrivate == nil {
                    firstPrivate = ip
                }
            }

            if let next = interface.ifa_next {
                pointer = next
            } else {
                break
            }
        }

        return wifiCandidate ?? firstPrivate ?? firstUsable
        #else
        return nil
        #endif
    }

    private func currentBrowserHost() -> String? {
        currentIPv4()
    }

    private func isPrivateIPv4(_ ip: String) -> Bool {
        if ip.hasPrefix("10.") { return true }
        if ip.hasPrefix("172.") {
            let components = ip.split(separator: ".")
            if components.count >= 2, let second = Int(components[1]), (16...31).contains(second) {
                return true
            }
        }
        if ip.hasPrefix("192.168.") { return true }
        return false
    }

public struct Peer: Identifiable, Hashable {
    public var id: String { endpointKey }
    public let endpointKey: String
    public let deviceId: String
    public let deviceName: String?
    public let deviceKind: LANDeviceKind?
    public let requiresPairing: Bool
    public let host: NWEndpoint.Host
    public let port: NWEndpoint.Port
    public let lastSeen: Date
    /// Advertises timecode sharing (TXT `tc=1`).
    public var sharesTimecode: Bool = false
    /// The dashboard it has open, when that dashboard has automations (`AutomationRunnerTXT`).
    public var automationDashboardID: String? = nil
    /// Its claim to run that dashboard's automations; nil while it holds its sends.
    var automationClaim: AutomationRunnerClaim? = nil
    /// The shape of that dashboard's automations there (`AutomationDashboardIdentity.fingerprint`).
    var automationFingerprint: String? = nil
    /// Hold Automations is on there.
    var automationsHeld: Bool = false
    /// Its Bonjour service name, so it's forgotten when Bonjour says the service left.
    public var serviceName: String? = nil

    /// True when a persisted peer reference (e.g. a Notify node's target) points at this peer.
    /// Accepts the display name too: builds that browsed without TXT records stored the
    /// computer's name as its deviceId, and those saved targets must keep resolving.
    public func matchesSavedTarget(_ savedID: String) -> Bool {
        guard !savedID.isEmpty else { return false }
        return deviceId == savedID || endpointKey == savedID || deviceName == savedID
    }
}

// MARK: Config

public struct Config {
    public var serviceType: String = "_relay._tcp"
    public var serviceDomain: String = "local."
    public var protocolVersion: String = "1"
    public var pollInterval: TimeInterval = 1.0
    public var peerStaleSeconds: TimeInterval = 20.0
    public var listenPort: UInt16 = 0 // 0 = choose automatically
    public var maxPeers: Int = 32
    public init() {}
}

private var config: Config

// MARK: Identity

private let deviceId: String
private let deviceName: String

// MARK: Server

private var listener: NWListener?
private var listenPort: NWEndpoint.Port?
private var listenerConsecutiveFailures = 0
private var listenerRestartTask: Task<Void, Never>?

// Tabs this device is sharing (manifests + payload).
// DashboardRootView (or model) calls setSharedTabs(...) to update these.
private var localManifests: [LANSharedTabManifest] = []
private var localPayloadsByShareId: [String: LANSharedTabPayload] = [:]
private var localRenderImagesByShareId: [String: Data] = [:]

// Synced Tabs: manifests + snapshots this device is sharing (via setSyncedTabs).
// Published so the LAN settings UI can show which tabs this device is hosting.
@Published public private(set) var hostedSyncedManifests: [SyncedTabManifest] = []
private var localSyncedManifests: [SyncedTabManifest] = [] {
    didSet { hostedSyncedManifests = localSyncedManifests.filter { $0.deviceID == deviceId } }
}
private var localSyncedSnapshotsByGroupID: [String: SyncedTabSnapshot] = [:]

// Synced Tabs: tabs this device has joined as a subscriber (via setJoinedSyncedTabs).
// Published so the LAN settings UI can show which tabs this device is currently subscribed to —
// distinct from hostedSyncedManifests (tabs this device owns) and syncedRemoteManifests
// (tabs advertised by peers that are available to join but not yet joined).
@Published public private(set) var joinedSyncedManifests: [SyncedTabManifest] = []

public func setJoinedSyncedTabs(_ manifests: [SyncedTabManifest]) {
    joinedSyncedManifests = manifests
}

// Synced Tabs: cache of last-polled manifests per peer, for discovery.
private var peerSyncedManifests: [String: [SyncedTabManifest]] = [:]

private var consecutiveGroupMisses: [String: Int] = [:]

// Groups resumed from an autosaved document at launch, not yet confirmed live by a poll.
// See markGroupAsRestoredJoined — these use a much shorter orphan-detection miss threshold.
// Published so the tab pill can show a "stale, reconnecting" indicator until cleared.
@Published public private(set) var unverifiedSyncGroupIDs: Set<String> = []

// Synced Tabs: per-peer presence (endpointKey → payload). Updated on every poll cycle.
@Published public private(set) var peerPresence: [String: SyncedPresencePayload] = [:]

// Synced Tabs: push-based presence from joiner devices (deviceID → payload, expires after TTL).
@Published public private(set) var pushedPresence: [String: SyncedPresencePayload] = [:]
private var pushedPresenceExpiryTasks: [String: Task<Void, Never>] = [:]

/// groupID -> deviceIDs currently polling this host with that group in their `joined` list on
/// GET /syncedTabs — i.e. genuine live subscribers, not just paired devices. Populated by
/// route()'s /syncedTabs handler; entries expire automatically via liveSubscriberExpiryTasks if
/// a peer stops polling (goes offline, disables the peer, etc.).
@Published public private(set) var liveSubscribersByGroupID: [String: Set<String>] = [:]
private var liveSubscriberExpiryTasks: [String: Task<Void, Never>] = [:]

/// How long a live subscriber stays listed after its last poll. Peers poll more often than
/// this; tests shorten or lengthen it so they don't race the real 4 s.
var liveSubscriberLifetime: Duration = .seconds(4)

public func liveSubscriberDeviceIDs(for groupID: String) -> Set<String> {
    liveSubscribersByGroupID[groupID] ?? []
}

/// The names of the computers that have `groupID`, hosted here, open now.
func computersWithTabOpen(_ groupID: String) -> [String] {
    liveSubscriberDeviceIDs(for: groupID)
        .map { SharedTabWording.computer(pairedDevices[$0]?.deviceName ?? "") }
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
}

/// Records that `deviceId` is currently subscribed to `groupID`, refreshing its expiry timer.
/// Only called for callers that already passed isAuthorized() — see route()'s /syncedTabs
/// handler — so an unpaired device can't claim subscriber status just by including a `joined`
/// query param.
private func recordLiveSubscriber(deviceId: String, groupID: String) {
    let key = "\(groupID)|\(deviceId)"
    liveSubscriberExpiryTasks[key]?.cancel()
    liveSubscribersByGroupID[groupID, default: []].insert(deviceId)
    let lifetime = liveSubscriberLifetime
    liveSubscriberExpiryTasks[key] = Task { @MainActor [weak self] in
        try? await Task.sleep(for: lifetime)
        guard !Task.isCancelled else { return }
        guard let self else { return }
        self.liveSubscribersByGroupID[groupID]?.remove(deviceId)
        if self.liveSubscribersByGroupID[groupID]?.isEmpty == true {
            self.liveSubscribersByGroupID.removeValue(forKey: groupID)
        }
        self.liveSubscriberExpiryTasks.removeValue(forKey: key)
    }
}

// What tile this device is currently editing and which tiles are selected (set via setLocalPresence).
private var automationDashboardID: String? = nil
private var automationClaim: AutomationRunnerClaim? = nil
private var automationFingerprint: String? = nil
private var automationsHeld = false
/// What this computer says on the network about the dashboard it runs (`setAutomationAnnouncement`).
var advertisedAutomationDashboardID: String? { automationDashboardID }
var advertisedAutomationClaim: AutomationRunnerClaim? { automationClaim }
var advertisedAutomationFingerprint: String? { automationFingerprint }
var advertisedAutomationsHeld: Bool { automationsHeld }
private var localPresenceTileID: String? = nil
private var localPresenceGroupID: String? = nil
private var localPresenceSelectedTileIDs: [String] = []

// Synced Tabs: which peer endpoint currently "owns" a given groupID (fetch routing for join).
private var syncedGroupOwnerEndpointKey: [String: String] = [:]
/// The host of each joined group, so only that computer can say the group has ended. Missing
/// for tabs joined with a Relay that didn't record it.
private var hostDeviceIDByJoinedGroupID: [String: String] = [:]

/// The photos and documents of synced tabs.
let files: SyncedFileCache
private var localPersonImageFolderPath: String = ""

// MARK: Discovery

private var browser: NWBrowser?
private var pollTask: Task<Void, Never>?
private var healthTask: Task<Void, Never>?

// Dismissed remote shareId -> hash (so it reappears if updated)
private var dismissed: [String: String] = [:]

// Cache of last manifests per peer to reduce churn
private var peerManifests: [String: [LANSharedTabManifest]] = [:]

// requestId -> outcome, for GET /pair/status to answer against. Entries older than
// 60s are pruned opportunistically on each write (see recordPairingOutcome).
private var pairingOutcomesByRequestId: [String: (outcome: PairingOutcome, recordedAt: Date)] = [:]

// requestId -> denial/timeout cooldown expiry, keyed by deviceId, so a denied device
// can't immediately re-trigger the host's approval sheet.
private var pairingCooldownByDeviceId: [String: Date] = [:]

let pairingSecretStore: PairingSecretStoring
/// Settings store for pairing trust and LAN settings (`.standard` in the app).
private let defaults: UserDefaults
private var seenNonces: [String: Date] = [:]
private var pairingHostKeysByRequestId: [String: (key: LANPairingKeyAgreement.KeyPair, createdAt: Date)] = [:]

// Track which peer currently "owns" a shareId (used for import routing)
private var shareIdOwnerEndpointKey: [String: String] = [:]

// Track which shareIds are actively being requested for renders.
private var renderRequestLastSeenByShareId: [String: Date] = [:]

private struct ActiveBrowserViewerNotification {
    let id: String
    let title: String
    let message: String
    let durationSeconds: Double
    let expiresAt: Date
}

// MARK: - Synced Tabs (identity accessors)

/// This device's stable per-install identifier (matches `SyncedTabVersion.editedByDeviceID`
/// when this device makes a local edit).
public var localDeviceID: String { deviceId }

/// This device's display name (matches `SyncedTabManifest.deviceName`).
public var localDeviceName: String { deviceName }

/// - Parameter defaults: where pairing trust and LAN settings are read and written. The app
///   uses `.standard`; tests pass their own suite so they never touch the real settings.
init(
    config: Config? = nil,
    pairingSecretStore: PairingSecretStoring = KeychainPairingSecretStore(),
    defaults: UserDefaults = .standard,
    files: SyncedFileCache? = nil
) {
    self.files = files ?? .shared
    self.pairingSecretStore = pairingSecretStore
    self.defaults = defaults
    self.config = config ?? Config()
    // The copy of Relay that hosts unit tests runs on the real settings; migrating them there
    // would change them ahead of the release (TestSettingsGuard snapshots after launch).
    if !(defaults === UserDefaults.standard && FileSharedValueStorage.isTestHost()) {
        Self.migrateLANSettingsIfNeeded(defaults)
    }
    _pairedDevices = Published(initialValue: DevicePairingStore.load(from: defaults))

    // Stable per-install id (store in UserDefaults; you can swap to Keychain later)
    if let existing = defaults.string(forKey: "prodlink.deviceId") {
        deviceId = existing
    } else {
        let new = UUID().uuidString
        defaults.set(new, forKey: "prodlink.deviceId")
        deviceId = new
    }

    #if os(macOS)
    deviceName = Host.current().localizedName ?? "Mac"
    #else
    deviceName = UIDevice.current.name
    #endif

    // Watch for Settings changes so toggling LAN sharing takes effect immediately.
    defaultsObserver = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
        .debounce(for: .milliseconds(750), scheduler: RunLoop.main)
        .sink { [weak self] _ in
            guard let self else { return }

            // Coalesce bursts of defaults writes (window state, etc.)
            self.settingsObserverTask?.cancel()
            self.settingsObserverTask = Task { [weak self] in
                guard let self else { return }

                let now = CFAbsoluteTimeGetCurrent()
                let elapsed = now - self.lastSettingsReadTime
                if elapsed < self.minSettingsReadInterval {
                    let delay = self.minSettingsReadInterval - elapsed
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                }

                // Read UserDefaults off-main to avoid CFPreferences work on UI thread
                let store = self.defaults
                let newSnap = await Task.detached(priority: .utility) {
                    Self.readLANSettings(from: store)
                }.value

                await MainActor.run {
                    let oldSnap = LANSettingsSnapshot(
                        sharingEnabled: self.cachedSharingEnabled,
                        browserViewOnlyEnabled: self.cachedBrowserViewOnlyEnabled,
                        browserListenPort: self.cachedBrowserListenPort
                    )

                    guard newSnap != oldSnap else { return }

                    let wasStarted = self.isStarted
                    self.applySettings(newSnap)
                    self.lastSettingsReadTime = CFAbsoluteTimeGetCurrent()
                    if !wasStarted { self.start() }
                }
            }
        }
}

// MARK: Public lifecycle

public func start() {
    // Idempotent start: don't tear down and clear peers/tabs every time.
    if isStarted { return }
    isStarted = true
    LinkTimecodeHub.shared.link = self
    publishTimecodeSources()
    // A saved MTC out setting starts sending once the link can reach its source.
    _ = MTCOutputService.shared
    // Load cached settings once at startup (prevents CFPreferences churn).
    refreshSettingsCache(force: true)

    print("🟦 LAN start (pairing=on polling=\(pollingEnabled ? "on" : "off") relay=\(fullRelaySharingEnabled ? "on" : "off") browser=\(browserViewerHostingEnabled ? "on" : "off"))")
    updateServerState()
    updateDiscoveryState()
}

public func stop() {
    settingsObserverTask?.cancel()
    settingsObserverTask = nil
    isStarted = false
    stopPollingTasks()

    browser?.cancel()
    browser = nil

    listenerRestartTask?.cancel()
    listenerRestartTask = nil
    listener?.cancel()
    listener = nil
    listenPort = nil
    activeListenPort = nil

    clearDiscoveredState()
    peerManifests = [:]
    shareIdOwnerEndpointKey = [:]
    print("🟦 LAN stopped")
}

// MARK: Sharing API (called by your dashboard model)

/// Provide the tabs you want to share from THIS device.
/// - Important: `exportedTabJSON` should be your encoded DashboardTab.
public func setSharedTabs(
    _ tabs: [(shareId: String, tabName: String, exportedTabJSON: Data, tileCount: Int, moduleTypes: [String], schemaVersion: Int)],
    canvasSize: CGSize? = nil,
    referenceCanvasSizes: [String: CGSize]? = nil
) {
    refreshSettingsCache(force: true)
    guard browserViewerHostingEnabled else {
        localManifests = []
        localPayloadsByShareId = [:]
        localTabs = []
#if DEBUG
        print("🟦 LAN share skipped (browser hosting disabled)")
#endif
        return
    }

    let now = Date().timeIntervalSince1970

    let effectiveCanvasSize = canvasSize ?? Self.defaultReferenceCanvasSizeGuess

#if DEBUG
    if let canvasSize {
        print("🟦 LAN share: source canvasSize=\(canvasSize.width)x\(canvasSize.height)")
    } else if let effectiveCanvasSize {
        print("🟦 LAN share: source canvasSize=nil; using fallback=\(effectiveCanvasSize.width)x\(effectiveCanvasSize.height)")
    } else {
        print("🟦 LAN share: source canvasSize=nil; no fallback available")
    }
#endif

    var manifests: [LANSharedTabManifest] = []
    var payloads: [String: LANSharedTabPayload] = [:]

    for t in tabs {
        let hash = Self.sha256Hex(t.exportedTabJSON)

        // Prefer the tab’s stored reference canvas size (prevents clipping on mirrors).
        // Priority: explicit per-tab map override -> extracted from exported JSON -> canvasSize -> fallback guess.
        let extractedRefSize = Self.extractReferenceCanvasSize(from: t.exportedTabJSON)
        let tabCanvasSize = referenceCanvasSizes?[t.shareId] ?? extractedRefSize ?? effectiveCanvasSize
        let refW = tabCanvasSize.map { Double($0.width) }
        let refH = tabCanvasSize.map { Double($0.height) }

        let manifest = LANSharedTabManifest(
            shareId: t.shareId,
            deviceId: deviceId,
            deviceName: deviceName,
            deviceKind: Self.currentDeviceKind,
            referenceCanvasWidth: refW,
            referenceCanvasHeight: refH,
            updatedAt: now,
            tabName: t.tabName,
            summary: LANSharedTabManifest.Summary(tileCount: t.tileCount, moduleTypes: t.moduleTypes),
            hash: hash
        )

#if DEBUG
        let src: String
        if referenceCanvasSizes?[t.shareId] != nil {
            src = "tabRef"
        } else if extractedRefSize != nil {
            src = "jsonRef"
        } else if canvasSize != nil {
            src = "canvasSize"
        } else {
            src = "fallback"
        }
        print("🟦 LAN manifest built: device=\(deviceName) tab=\(t.tabName) shareId=\(t.shareId) ref=\(manifest.referenceCanvasWidth ?? -1)x\(manifest.referenceCanvasHeight ?? -1) src=\(src)")
#endif

        let payload = LANSharedTabPayload(
            shareId: t.shareId,
            tabName: t.tabName,
            exportedTabJSON: t.exportedTabJSON,
            schemaVersion: t.schemaVersion,
            hash: hash
        )

        manifests.append(manifest)
        payloads[t.shareId] = payload
    }

    localManifests = manifests
    localPayloadsByShareId = payloads
    localTabs = manifests
    // No need to push; peers poll us. (Later: broadcast “changed” via WS)
}

/// Provide the synced tabs this device currently holds local copies of.
/// Called by DashboardRootView whenever `tabs` changes, debounced.
public func setSyncedTabs(
    _ tabs: [(groupID: String, tabName: String, exportedTabJSON: Data, version: SyncedTabVersion, lastEditedByDeviceName: String, tileCount: Int, moduleTypes: [String], schemaVersion: Int)]
) {
    refreshSettingsCache(force: true)
    guard fullRelaySharingEnabled else {
        localSyncedManifests = []
        localSyncedSnapshotsByGroupID = [:]
        localSyncedGroupIDs = []
        return
    }

    var manifests: [SyncedTabManifest] = []
    var snapshots: [String: SyncedTabSnapshot] = [:]
    var groupIDs: Set<String> = []

    for t in tabs {
        let hash = Self.sha256Hex(t.exportedTabJSON)
        manifests.append(SyncedTabManifest(
            groupID: t.groupID,
            tabName: t.tabName,
            deviceID: deviceId,
            deviceName: deviceName,
            version: t.version,
            summary: SyncedTabManifest.Summary(tileCount: t.tileCount, moduleTypes: t.moduleTypes)
        ))
        snapshots[t.groupID] = SyncedTabSnapshot(
            groupID: t.groupID,
            tabName: t.tabName,
            exportedTabJSON: t.exportedTabJSON,
            schemaVersion: t.schemaVersion,
            version: t.version,
            lastEditedByDeviceName: t.lastEditedByDeviceName,
            hash: hash
        )
        groupIDs.insert(t.groupID)
    }

    localSyncedManifests = manifests
    localSyncedSnapshotsByGroupID = snapshots
    localSyncedGroupIDs = groupIDs
    rebuildSyncedRemoteManifests()
}

/// Updates which tile this device is editing and which tiles are currently selected.
/// Call whenever editingTileID, selectedTileIDs, or the active tab changes.
/// Pass `nil`/empty when inspector closes or tab switches.

// MARK: Who runs a dashboard's automations

/// A computer claiming a dashboard's automations that hasn't answered for this long no longer
/// holds this one. Bonjour can keep listing a computer long after it quit, crashed or slept,
/// and the stale-peer prune pauses while editing, so the list alone can't be trusted.
nonisolated static let automationPeerSilenceSeconds: TimeInterval = 15

/// Computers whose claim is ignored because they stopped answering, by device ID.
@Published private(set) var silentAutomationPeerIDs: Set<String> = []
/// When each claiming computer first missed an answer, by device ID; cleared when it answers.
private var automationPeerUnansweredSince: [String: Date] = [:]
private var automationLivenessTask: Task<Void, Never>?
/// What each computer claiming a dashboard last said about itself (`GET /peer/v1`), by device
/// ID: whether it trusts this one, and whether it can take the triggers heard here.
@Published private(set) var automationPeerHealth: [String: PeerHealth] = [:]
/// Replaces the network check, so tests decide what a computer answers.
var automationPeerAnswersOverride: ((Peer) async -> PeerHealth)?

/// What a computer that runs the automations needs to take triggers heard on one that holds.
nonisolated static let triggerHandOffFeatures = ["wordTriggerHandoff", "triggerFireHandoff"]

/// What the other Relays say about the dashboards they run, for `AutomationRunnerCoordinator`.
/// None while sharing is off: this computer then runs its own automations, even though it keeps
/// browsing. Only linked computers count, both ways: one this computer doesn't trust, or that
/// says it doesn't trust this one, couldn't take the triggers heard here, so it doesn't hold
/// this one. Computers that stopped answering are left out.
func automationAnnouncements(from peers: [Peer]? = nil) -> [AutomationPeerAnnouncement] {
    let sharing = defaults.object(forKey: SettingsKeys.sharingEnabled) as? Bool ?? true
    guard sharing, hostingAllowedByEntitlement else { return [] }
    return (peers ?? self.peers).compactMap { peer in
        guard let id = peer.automationDashboardID, !silentAutomationPeerIDs.contains(peer.deviceId),
              DevicePairingStore.isAuthorized(deviceId: peer.deviceId, in: pairedDevices) else { return nil }
        let health = automationPeerHealth[peer.deviceId]
        if health == .doesNotTrustThisComputer { return nil }
        var takesHandOffs: Bool?
        if case .connected(let report)? = health {
            takesHandOffs = Set(Self.triggerHandOffFeatures).isSubset(of: report.features)
        }
        return AutomationPeerAnnouncement(
            deviceID: peer.deviceId,
            deviceName: peer.deviceName ?? peer.deviceId,
            dashboardID: id,
            claim: peer.automationClaim,
            takesHandOffs: takesHandOffs,
            fingerprint: peer.automationFingerprint,
            isHeld: peer.automationsHeld
        )
    }
}

/// Asks each computer that claims a dashboard whether it's still there. Runs in every view
/// (unlike the stale-peer prune), so a computer left alone stops holding.
func checkAutomationPeersOnce(at now: Date? = nil) async {
    var claimants: [String: Peer] = [:]
    for peer in peers where peer.automationDashboardID != nil && peer.automationClaim != nil {
        if let known = claimants[peer.deviceId], known.lastSeen >= peer.lastSeen { continue }
        claimants[peer.deviceId] = peer
    }
    let askedAt = now ?? Date()
    let answers = await withTaskGroup(of: (String, PeerHealth).self) { group in
        for (id, peer) in claimants {
            group.addTask { @MainActor [weak self] in
                (id, await self?.automationPeerAnswers(peer) ?? .unreachable)
            }
        }
        var collected: [(String, PeerHealth)] = []
        for await answer in group { collected.append(answer) }
        return collected
    }
    let checkedAt = now ?? Date()
    // Computers no longer claiming start afresh if they claim again.
    automationPeerUnansweredSince = automationPeerUnansweredSince.filter { claimants[$0.key] != nil }
    var health = automationPeerHealth.filter { claimants[$0.key] != nil }
    for (id, answer) in answers {
        switch answer {
        case .connected, .doesNotTrustThisComputer:
            automationPeerUnansweredSince[id] = nil
            health[id] = answer
        case .olderRelay, .unreachable:
            // Linked Computers off there (404) or no answer: it stops holding after the timeout.
            // What it last said about itself stays until it answers again.
            if automationPeerUnansweredSince[id] == nil {
                automationPeerUnansweredSince[id] = askedAt
            }
        }
    }
    setIfChanged(\.automationPeerHealth, health)
    let silent = Set(automationPeerUnansweredSince.filter {
        checkedAt.timeIntervalSince($0.value) >= Self.automationPeerSilenceSeconds
    }.keys)
    setIfChanged(\.silentAutomationPeerIDs, silent)
}

/// Its Relay's health report (`GET /peer/v1`, signed, so it says whether it trusts this one).
private func automationPeerAnswers(_ peer: Peer) async -> PeerHealth {
    if let automationPeerAnswersOverride { return await automationPeerAnswersOverride(peer) }
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/peer/v1") else { return .unreachable }
    let response = try? await URLSession.shared.data(for: makePeerRequest(url: url))
    return PeerHealth.from(statusCode: (response?.1 as? HTTPURLResponse)?.statusCode, body: response?.0)
}

#if DEBUG
func addPeerForTesting(_ peer: Peer) {
    peers.removeAll { $0.endpointKey == peer.endpointKey }
    peers.append(peer)
}

func receiveSyncedManifestsForTesting(_ manifests: [SyncedTabManifest], from endpointKey: String) {
    peerSyncedManifests[endpointKey] = manifests
    rebuildSyncedRemoteManifests()
}
#endif

// MARK: Trigger words passed between computers

/// Takes a trigger word a linked computer heard while this one runs the automations; returns
/// false when this computer doesn't run them (`AutomationRunnerCoordinator.receiveForwarded`).
var onForwardedWordTrigger: ((ForwardedWordTrigger) -> Bool)?

/// Takes a trigger only a linked computer received (OSC, MIDI, a dB level, a keystroke) while
/// this one runs the automations; returns false when this computer doesn't run them
/// (`AutomationRunnerCoordinator.receiveForwardedFire`).
var onForwardedTriggerFire: ((ForwardedTriggerFire) -> Bool)?

/// Runs what a Button tile on a tab shared from here starts, for a linked computer that has the
/// tab open (`GraphAutomationRuntime.receiveForwardedButtonPress`).
var onForwardedButtonPress: ((ForwardedButtonPress) -> ButtonPressAnswer)?

/// The buttons on a shared tab, by group ID, that start an automation here.
var automatedButtonIDs: ((String) -> Set<UUID>)?

/// What the host of each joined tab last said about that, so a press that can't reach it is only
/// called a problem when something didn't run.
private(set) var automatedButtonIDsByJoinedGroupID: [String: Set<UUID>] = [:]

/// Holds or resumes the automations for a linked computer; returns false when this computer
/// doesn't run them (`AutomationRunnerCoordinator.receiveHold`).
var onAutomationHoldRequest: ((AutomationHoldRequest) -> Bool)?

/// Asks the linked computer that runs the automations to hold or resume them.
func sendAutomationHold(_ request: AutomationHoldRequest, toDeviceID runnerID: String,
                        finished: (@MainActor (String?) -> Void)? = nil) {
    sendToAutomationRunner(request, path: "/automation/hold/v1", toDeviceID: runnerID,
                           label: request.isHeld ? "Hold Automations" : "Resume automations", finished: finished)
}

/// Passes a trigger word heard here to the linked computer that runs the automations.
/// `finished` gets nil once it took it, or what went wrong.
func sendForwardedWordTrigger(_ trigger: ForwardedWordTrigger, toDeviceID runnerID: String,
                              finished: (@MainActor (String?) -> Void)? = nil) {
    sendToAutomationRunner(trigger, path: "/automation/wordTrigger/v1", toDeviceID: runnerID,
                           label: "Word trigger \"\(trigger.phrase)\"", finished: finished)
}

/// Passes a trigger only this computer received to the linked computer that runs the automations.
func sendForwardedTriggerFire(_ fire: ForwardedTriggerFire, toDeviceID runnerID: String,
                              finished: (@MainActor (String?) -> Void)? = nil) {
    sendToAutomationRunner(fire, path: "/automation/triggerFire/v1", toDeviceID: runnerID,
                           label: "\(fire.kind) trigger", finished: finished)
}

/// Passes a press on a joined tab to the computer that shares it.
func sendButtonPress(_ press: ForwardedButtonPress, toDeviceID hostID: String, hostName: String) async -> SharedTabButtonPress.Result {
    guard let peer = peers.filter({ $0.deviceId == hostID }).max(by: { $0.lastSeen < $1.lastSeen }),
          let url = makePeerURL(host: peer.host, port: peer.port, path: "/automation/buttonPress/v1"),
          let body = try? JSONEncoder().encode(press) else {
        return SharedTabButtonPress.result(status: nil, hostName: hostName, onNetwork: false)
    }
    var request = makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")
    // Someone is looking at the button, so say soon when it didn't work.
    request.timeoutInterval = 5
    let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
    return SharedTabButtonPress.result(status: status, hostName: hostName)
}

/// What `deviceID` says about the buttons on its shared tabs, kept for the tabs joined from it.
private func noteAutomatedButtons(_ buttons: [String: Set<UUID>], from deviceID: String) {
    for (groupID, ids) in buttons where joinedSyncGroupIDs.contains(groupID) {
        if let hostID = hostDeviceIDByJoinedGroupID[groupID], hostID != deviceID { continue }
        automatedButtonIDsByJoinedGroupID[groupID] = ids
    }
}

private func sendToAutomationRunner<T: Encodable>(_ payload: T, path: String, toDeviceID runnerID: String, label: String,
                                                  finished: (@MainActor (String?) -> Void)?) {
    guard let peer = peers.filter({ $0.deviceId == runnerID }).max(by: { $0.lastSeen < $1.lastSeen }),
          let url = makePeerURL(host: peer.host, port: peer.port, path: path),
          let body = try? JSONEncoder().encode(payload) else {
        print("🟠 \(label) not passed on: \(runnerID) isn't on the network")
        finished?(Self.handOffProblem(status: nil, runnerName: pairedDevices[runnerID]?.deviceName ?? runnerID, onNetwork: false))
        return
    }
    let request = makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")
    let runnerName = peer.deviceName ?? runnerID
    Task.detached {
        let status = ((try? await URLSession.shared.data(for: request))?.1 as? HTTPURLResponse)?.statusCode
        if status != 202 {
            print("🟠 \(label) passed to \(runnerName): status \(status.map(String.init) ?? "no answer")")
        }
        await MainActor.run { finished?(Self.handOffProblem(status: status, runnerName: runnerName)) }
    }
}

/// What went wrong passing a trigger to the computer that runs the automations, for the Held
/// badge; nil when it took it (202).
nonisolated static func handOffProblem(status: Int?, runnerName: String, onNetwork: Bool = true) -> String? {
    guard onNetwork else { return "\(runnerName) isn\u{2019}t on the network." }
    switch status {
    case 202:
        return nil
    case 401, 403:
        return "\(runnerName) doesn\u{2019}t trust this computer. Link them again in Settings › Linked Computers."
    case 404:
        return "\(runnerName) has Linked Computers turned off, or runs an older Relay."
    case 409:
        return "\(runnerName) doesn\u{2019}t run this dashboard\u{2019}s automations right now."
    case nil:
        return "\(runnerName) didn\u{2019}t answer."
    case let code?:
        return "\(runnerName) answered with an error (\(code))."
    }
}

/// The dashboard open here and this computer's claim to run its automations, advertised so
/// another Relay with the same dashboard open can hold its sends (`AutomationRunnerCoordinator`).
func setAutomationAnnouncement(dashboardID: String?, claim: AutomationRunnerClaim?, fingerprint: String? = nil,
                               isHeld: Bool = false) {
    guard dashboardID != automationDashboardID || claim != automationClaim
        || fingerprint != automationFingerprint || isHeld != automationsHeld else { return }
    automationDashboardID = dashboardID
    automationClaim = claim
    automationFingerprint = fingerprint
    automationsHeld = isHeld
    // Before `start()` there is nothing to update: starting advertises the current values.
    guard isStarted else { return }
    updateServerState()
}

public func setLocalPresence(tileID: UUID?, groupID: String?, selectedTileIDs: [UUID] = []) {
    localPresenceTileID = tileID?.uuidString
    localPresenceGroupID = groupID
    localPresenceSelectedTileIDs = selectedTileIDs.map { $0.uuidString }
}

/// Records that this device joined a tab from a remote host.
/// Call this from joinSyncedTab (not from makeSyncedTab).
public func markGroupAsJoined(_ groupID: String, hostDeviceID: String? = nil) {
    hostDeviceIDByJoinedGroupID[groupID] = hostDeviceID
    joinedSyncGroupIDs.insert(groupID)
    orphanedSyncGroupIDs.remove(groupID)
    consecutiveGroupMisses[groupID] = 0
    unverifiedSyncGroupIDs.remove(groupID)
    uncomparedSyncGroupIDs.remove(groupID)
}

/// Records that this device is resuming a previously-joined group after an app restart, whose
/// last-known content was loaded from an autosaved document rather than a live fetch. Until the
/// next poll confirms the host is still advertising this group, it's treated as "unverified" and
/// orphaned much faster than a normal live connection — so a host that's genuinely gone (app was
/// closed, quit, or crashed while this device was linked) doesn't leave stale content displayed
/// under a "still synced" icon for a full ~8s miss window before the user finds out.
public func markGroupAsRestoredJoined(_ groupID: String, hostDeviceID: String? = nil) {
    hostDeviceIDByJoinedGroupID[groupID] = hostDeviceID
    joinedSyncGroupIDs.insert(groupID)
    orphanedSyncGroupIDs.remove(groupID)
    consecutiveGroupMisses[groupID] = 0
    unverifiedSyncGroupIDs.insert(groupID)
    uncomparedSyncGroupIDs.insert(groupID)
}

/// Clears orphan + join state for a group (call when the tab is removed or stops syncing locally).
public func clearGroupJoinState(_ groupID: String) {
    SyncedTabVariableStore.shared.clear(groupID: groupID)
    joinedSyncGroupIDs.remove(groupID)
    hostDeviceIDByJoinedGroupID.removeValue(forKey: groupID)
    automatedButtonIDsByJoinedGroupID.removeValue(forKey: groupID)
    orphanedSyncGroupIDs.remove(groupID)
    reconnectedSyncGroupIDs.remove(groupID)
    hostStoppedGroupIDs.remove(groupID)
    consecutiveGroupMisses.removeValue(forKey: groupID)
    unverifiedSyncGroupIDs.remove(groupID)
    uncomparedSyncGroupIDs.remove(groupID)
    // Remove stale manifest entries so the group doesn't re-appear in discovery
    // until the host genuinely re-advertises it on the next poll.
    for key in peerSyncedManifests.keys {
        peerSyncedManifests[key]?.removeAll { $0.groupID == groupID }
    }
    rebuildSyncedRemoteManifests()
}

/// The two versions of `groupID` were compared and one was chosen: syncing carries on.
/// `adopted` is the host's version when it was taken, nil when this computer's was kept.
func finishReconnecting(_ groupID: String, adopted: SyncedTabSnapshot?) {
    uncomparedSyncGroupIDs.remove(groupID)
    reconnectedSyncGroupIDs.remove(groupID)
    removeIfPresent(\.orphanedSyncGroupIDs, groupID)
    removeIfPresent(\.hostStoppedGroupIDs, groupID)
    consecutiveGroupMisses[groupID] = 0
    // The version it replaces can have a higher number. Left here, that one would turn away the
    // host's next edits.
    if let adopted { localSyncedSnapshotsByGroupID[groupID] = adopted }
}

/// The host of `groupID` said it stopped sharing.
func noteHostStopped(_ groupID: String) {
    orphanedSyncGroupIDs.insert(groupID)
    uncomparedSyncGroupIDs.insert(groupID)
    hostStoppedGroupIDs.insert(groupID)
}

private func isHost(_ deviceID: String?, of groupID: String) -> Bool {
    // Tabs joined with an old Relay may not say who the host is. Then it could be anyone.
    guard let hostID = hostDeviceIDByJoinedGroupID[groupID] else { return true }
    return deviceID == hostID
}

/// Whether this computer is linked with the host of `groupID`, so asking it for the tab won't
/// start a link request there.
func isLinkedWithHost(of groupID: String) -> Bool {
    linkedPeers.contains { $0.endpointKey == syncedGroupOwnerEndpointKey[groupID] }
}

/// Lets go of a reconnect that didn't work. The next poll that sees the host signals it again.
public func clearReconnectSignal(for groupID: String) {
    reconnectedSyncGroupIDs.remove(groupID)
}

/// Removes and returns all pending incoming synced-tab snapshots for the consumer to apply.
public func consumePendingSyncedSnapshots() -> [SyncedTabSnapshot] {
    let pending = pendingSyncedSnapshots
    pendingSyncedSnapshots = []
    return pending
}

/// Computes the content hash, builds a `SyncedTabSnapshot`, stores it locally (so this
/// device serves it via `GET /syncedTab/<groupID>`), and pushes it to every linked computer.
/// Called debounced (~600ms after the last local edit) by DashboardRootView.
public func pushSyncedSnapshot(
    groupID: String,
    tabName: String,
    exportedTabJSON: Data,
    version: SyncedTabVersion,
    lastEditedByDeviceName: String,
    schemaVersion: Int = 1,
    presenceTileID: String? = nil,
    presenceGroupID: String? = nil
) async {
    refreshSettingsCache(force: true)
    // Joined (subscriber) groups can push edits back to the host even when local sharing is
    // disabled — pushing is an outgoing HTTP call, not a hosting operation.
    let isJoined = joinedSyncGroupIDs.contains(groupID)
    guard fullRelaySharingEnabled || isJoined else {
        print("🟢 pushSyncedSnapshot(\(groupID)): SKIPPED — sharing disabled and not a joined group")
        return
    }
    print("🟢 pushSyncedSnapshot(\(groupID)): attempting push to \(linkedPeers.count) peer(s), rev\(version.revision)")

    let hash = Self.sha256Hex(exportedTabJSON)
    let snapshot = SyncedTabSnapshot(
        groupID: groupID,
        tabName: tabName,
        exportedTabJSON: exportedTabJSON,
        schemaVersion: schemaVersion,
        version: version,
        lastEditedByDeviceName: lastEditedByDeviceName,
        hash: hash
    )

    localSyncedSnapshotsByGroupID[groupID] = snapshot
    if let idx = localSyncedManifests.firstIndex(where: { $0.groupID == groupID }) {
        localSyncedManifests[idx] = SyncedTabManifest(
            groupID: groupID,
            tabName: tabName,
            deviceID: deviceId,
            deviceName: deviceName,
            version: version,
            summary: localSyncedManifests[idx].summary
        )
    }

    guard let body = try? JSONEncoder().encode(snapshot) else { return }

    var pushPath = "/syncedTab/push"
    if let tid = presenceTileID, let gid = presenceGroupID {
        pushPath += "?presenceTileID=\(tid)&presenceGroupID=\(gid)"
    }
    let waitsForHost = uncomparedSyncGroupIDs.contains(groupID)
    let peersSnapshot = linkedPeers.filter { !waitsForHost || !isHost($0.deviceId, of: groupID) }
    var requests: [(key: String, request: URLRequest)] = []
    for p in peersSnapshot {
        if disabledPeerEndpointKeys.contains(p.endpointKey) {
            print("🟢 pushSyncedSnapshot(\(groupID)): SKIPPED peer \(p.endpointKey) — disabled")
            continue
        }
        guard let url = makePeerURL(host: p.host, port: p.port, path: pushPath) else { continue }
        requests.append((p.endpointKey, makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")))
    }
    // To every peer at once, so one that's asleep doesn't delay the edit reaching the rest.
    let fetched = await Self.fetchConcurrently(requests)
    for p in peersSnapshot {
        guard let result = fetched[p.endpointKey] else { continue }
        do {
            let (data, resp) = try result.get()
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let bodyText = String(decoding: data, as: UTF8.self)
            print("🟢 pushSyncedSnapshot(\(groupID)) → \(p.endpointKey): status=\(status) body=\(bodyText)")
        } catch {
            print("🟢 pushSyncedSnapshot(\(groupID)) → \(p.endpointKey): ERROR \(error)")
        }
    }
}

/// The computers linked with this one that are on the network now. Synced tabs, who is editing
/// them and the stop message go to these and no others: a computer that isn't linked would
/// refuse them, but only after they had crossed the network to it.
var linkedPeers: [Peer] {
    peers.filter { DevicePairingStore.isAuthorized(deviceId: $0.deviceId, in: pairedDevices) }
}

/// Pushes a lightweight presence payload to linked computers via `POST /syncedPresence`.
/// Used by joiner devices (no Bonjour server) to advertise their selection/editing state.
public func pushPresence(_ payload: SyncedPresencePayload) async {
    refreshSettingsCache(force: true)
    let hasJoinedGroups = !joinedSyncGroupIDs.isEmpty
    guard fullRelaySharingEnabled || hasJoinedGroups else { return }
    guard let body = try? JSONEncoder().encode(payload) else { return }
    var requests: [(key: String, request: URLRequest)] = []
    for p in linkedPeers {
        if disabledPeerEndpointKeys.contains(p.endpointKey) { continue }
        guard let url = makePeerURL(host: p.host, port: p.port, path: "/syncedPresence") else { continue }
        requests.append((p.endpointKey, makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")))
    }
    _ = await Self.fetchConcurrently(requests)
}

public func setPersonImageFolderPath(_ path: String) {
    localPersonImageFolderPath = path
}

/// Collects the photos and documents on synced tabs that aren't on this computer yet.
func collectFiles(of tabs: [DashboardTab]) {
    let ids = tabs.filter { $0.syncGroupID != nil }.reduce(into: Set<String>()) { $0.formUnion(SyncedPictureStamp.ids(in: $1)) }
    files.want(ids) { [weak self] in self?.syncedFileRequests(id: $0) ?? [] }
}

/// Signed requests for the file `id`, one for each linked computer: any of them can have it.
func syncedFileRequests(id: String) -> [URLRequest] {
    linkedPeers.compactMap { peer in
        guard !disabledPeerEndpointKeys.contains(peer.endpointKey),
              let url = makePeerURL(host: peer.host, port: peer.port, path: "/localFile/\(id)") else { return nil }
        return makeFileRequest(url: url)
    }
}

/// A signed request for a file only the synced tab's host has, such as `localPersonPhoto/<name>`.
/// Nil while that computer isn't on the network.
func syncedFileRequest(groupID: String, path: String) -> URLRequest? {
    guard let url = peerBaseURL(for: groupID)?.appendingPathComponent(path) else { return nil }
    return makeFileRequest(url: url)
}

private func makeFileRequest(url: URL) -> URLRequest {
    var request = makePeerRequest(url: url)
    request.timeoutInterval = 20 // a large document takes the other computer a moment
    request.cachePolicy = .reloadIgnoringLocalCacheData
    return request
}

public func peerBaseURL(for groupID: String) -> URL? {
    guard let endpointKey = syncedGroupOwnerEndpointKey[groupID],
          let peer = peers.first(where: { $0.endpointKey == endpointKey })
    else { return nil }
    return makePeerURL(host: peer.host, port: peer.port, path: "")
}

/// Pushes a stop signal from the host to linked computers, notifying them that `groupID` is no longer syncing.
/// Call this before removing the tab locally in stopSyncingTab.
public func pushSyncStop(groupID: String) async {
    refreshSettingsCache(force: true)
    guard fullRelaySharingEnabled else { return }
    _ = await Self.fetchConcurrently(stopRequests(for: groupID))
}

/// Sharing was switched off here: the computers with a tab of this one open are told, so it
/// doesn't just stand still there.
private func tellOthersSharingStopped() {
    // Built now: the other computers are forgotten once sharing is off.
    let requests = localSyncedGroupIDs.sorted().flatMap(stopRequests)
    guard !requests.isEmpty else { return }
    Task { _ = await Self.fetchConcurrently(requests) }
}

private func stopRequests(for groupID: String) -> [(key: String, request: URLRequest)] {
    let payload = SyncedTabStopPayload(groupID: groupID, deviceID: deviceId, deviceName: deviceName)
    guard let body = try? JSONEncoder().encode(payload) else { return [] }
    var requests: [(key: String, request: URLRequest)] = []
    for p in linkedPeers {
        if disabledPeerEndpointKeys.contains(p.endpointKey) { continue }
        guard let url = makePeerURL(host: p.host, port: p.port, path: "/syncedTab/stop") else { continue }
        let request = makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")
        requests.append(("\(p.endpointKey) \(groupID)", request))
    }
    return requests
}

// Serializes concurrent pairing handshakes. activePairingRequest is a single-slot
// published property (by design — the joiner-side UI shows one waiting overlay at
// a time), so two requestPairing calls running concurrently (e.g. two orphaned
// synced tabs reconnecting to two different untrusted peers around the same time)
// would otherwise overwrite each other's published state and silently drop one
// caller's activePairingRequest to nil while the other is still in flight. This
// queue makes concurrent callers wait their turn instead of racing.
private var isPairingHandshakeInFlight = false
private var pairingHandshakeWaiters: [CheckedContinuation<Void, Never>] = []

private func acquirePairingHandshakeSlot() async {
    if !isPairingHandshakeInFlight {
        isPairingHandshakeInFlight = true
        return
    }
    await withCheckedContinuation { continuation in
        pairingHandshakeWaiters.append(continuation)
    }
}

private func releasePairingHandshakeSlot() {
    if pairingHandshakeWaiters.isEmpty {
        isPairingHandshakeInFlight = false
    } else {
        pairingHandshakeWaiters.removeFirst().resume()
    }
}

/// Sends a pairing request to `peer` and polls for the outcome (approved/denied),
/// up to a 30s timeout. Publishes `activePairingRequest` for the duration so the
/// joiner-side waiting UI can observe it. Persists trust locally on approval —
/// pairing is symmetric: both sides record trust for each other's deviceId.
///
/// Key agreement: the joiner sends an ephemeral X25519 `publicKey`; the host replies with its
/// own `hostPublicKey`. Both derive the same 32-byte secret (HKDF, salted with the requestId)
/// and the same 8-digit confirmation code, which both people compare before the host taps
/// Approve. The host stores the secret on approve; the joiner stores it when polling returns
/// `approved`. Hosts without `hostPublicKey` are legacy: no secret is stored.
///
/// Only one handshake runs at a time (see acquirePairingHandshakeSlot) — this
/// class is @MainActor-isolated throughout, so the slot bookkeeping itself needs
/// no additional locking.
private func requestPairing(with peer: Peer, reason: String) async -> Bool {
    // Unsigned/ad-hoc test builds use an in-memory keychain, so they have none of the real
    // app's pairing secrets and can't keep a new one past quitting. Without this, opening a
    // dashboard with synced tabs in a test build sent pairing requests to the user's other
    // Relay computers (the automatic resync path calls this), popping approval prompts there.
    guard Keychain.usesSystemKeychain else {
        // Only explain it for an explicit Connect/Reconnect in Settings; background resyncs
        // fail quietly instead of raising an alert every poll.
        if reason == "connect" || reason == "reconnect" {
            lastPairingFailureMessage = "This test build of Relay can't pair with other computers. Use a signed build to connect to \(peer.deviceName ?? "the other computer")."
        }
        return false
    }
    await acquirePairingHandshakeSlot()
    defer { releasePairingHandshakeSlot() }
    lastPairingFailureMessage = nil

    guard let requestURL = makePeerURL(host: peer.host, port: peer.port, path: "/pair/request") else {
        lastPairingFailureMessage = "Could not build a connection to \(peer.deviceName ?? "the other computer"). Try rediscovering it on the same network."
        return false
    }
    let requestId = UUID().uuidString
    let keyPair = LANPairingKeyAgreement.makeKeyPair()
    let payload = PairingRequestPayload(
        requestId: requestId,
        deviceId: deviceId,
        deviceName: deviceName,
        deviceKind: Self.currentDeviceKind,
        reason: reason,
        publicKey: keyPair.publicBase64
    )
    guard let body = try? JSONEncoder().encode(payload) else { return false }

    activePairingRequest = OutgoingPairingRequest(peerDeviceName: peer.deviceName ?? "device", reason: reason, shortAuthString: nil)
    defer { activePairingRequest = nil }

    let req = makePeerRequest(url: requestURL, method: "POST", body: body, contentType: "application/json")
    let response: URLResponse
    let requestData: Data
    do {
        let (data, receivedResponse) = try await URLSession.shared.data(for: req)
        response = receivedResponse
        requestData = data
    } catch {
        guard !Task.isCancelled else { return false }
        lastPairingFailureMessage = "Could not reach \(peer.deviceName ?? "the other computer"). Check that Relay is open and both computers are on the same network."
        return false
    }
    let statusCode = (response as? HTTPURLResponse)?.statusCode
    if statusCode == 404,
       let legacyCode = defaults.string(forKey: "lan_pairing_code"),
       !legacyCode.isEmpty,
       let legacyProbeURL = makePeerURL(host: peer.host, port: peer.port, path: "/syncedTabs") {
        // Older releases predate /pair/request and authorize /syncedTabs with the shared
        // pairing code. A successful authenticated manifest read is the compatibility
        // handshake; newer servers still require modern per-device trust for gated routes.
        let probe = makePeerRequest(url: legacyProbeURL)
        if let (_, probeResponse) = try? await URLSession.shared.data(for: probe),
           (probeResponse as? HTTPURLResponse)?.statusCode == 200 {
            pairedDevices = DevicePairingStore.setEnabled(
                true,
                deviceId: peer.deviceId,
                deviceName: peer.deviceName ?? "Device",
                deviceKind: peer.deviceKind,
                in: pairedDevices
            )
            DevicePairingStore.save(pairedDevices, to: defaults)
            return true
        }
    }
    guard statusCode == 202 else {
        let name = peer.deviceName ?? "The other computer"
        if statusCode == 404 {
            lastPairingFailureMessage = "\(name) is not accepting Relay connections. Make sure Work with other Relay computers is on in its Linked Computers settings and Relay is up to date."
        } else {
            lastPairingFailureMessage = "Could not connect to \(name) (response \(statusCode.map(String.init) ?? "unknown")). Check its Linked Computers settings and try again."
        }
        return false
    }

    guard let statusURL = makePeerURL(host: peer.host, port: peer.port, path: "/pair/status?requestId=\(requestId)") else {
        lastPairingFailureMessage = "The connection to \(peer.deviceName ?? "the other computer") could not be checked. Try again."
        return false
    }

    // Host's ephemeral key (absent from older hosts): derive the shared secret and show the
    // confirmation code so both people can verify they are talking to each other.
    var pairingSecret: Data? = nil
    let hostPublicKey = (try? JSONSerialization.jsonObject(with: requestData) as? [String: Any])?["hostPublicKey"] as? String
    if let hostPublicKey,
       let secret = try? LANPairingKeyAgreement.deriveSecret(privateKey: keyPair.privateKey, peerPublicBase64: hostPublicKey, requestId: requestId) {
        pairingSecret = secret
        activePairingRequest = OutgoingPairingRequest(
            peerDeviceName: peer.deviceName ?? "device",
            reason: reason,
            shortAuthString: LANPairingKeyAgreement.shortAuthString(
                joinerPublicBase64: keyPair.publicBase64, hostPublicBase64: hostPublicKey, secret: secret))
    }

    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline {
        if Task.isCancelled { return false }

        if let (data, resp) = try? await URLSession.shared.data(for: URLRequest(url: statusURL)),
           (resp as? HTTPURLResponse)?.statusCode == 200,
           let decoded = try? JSONDecoder().decode([String: String].self, from: data),
           let status = decoded["status"] {
            if status == "approved" {
                pairedDevices = DevicePairingStore.setEnabled(
                    true,
                    deviceId: peer.deviceId,
                    deviceName: peer.deviceName ?? "Device",
                    deviceKind: peer.deviceKind,
                    in: pairedDevices
                )
                DevicePairingStore.save(pairedDevices, to: defaults)
                if let pairingSecret { pairingSecretStore.setSecret(pairingSecret, for: peer.deviceId) }
                unlinkedByPeer.removeValue(forKey: peer.deviceId)
                peerHealth.removeValue(forKey: peer.deviceId)
                return true
            }
            if status == "denied" {
                lastPairingFailureMessage = "The connection request was declined or blocked on \(peer.deviceName ?? "the other computer")."
                return false
            }
        }

        if Task.isCancelled { return false }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
    }
    guard !Task.isCancelled else { return false }
    lastPairingFailureMessage = "No approval response came back from \(peer.deviceName ?? "the other computer"). Keep Relay open there and try again."
    return false
}

/// Returns true if `peer` is already trusted, or becomes trusted after a live
/// pairing request. Call before any gated request to a peer.
private func ensurePaired(with peer: Peer, reason: String) async -> Bool {
    if DevicePairingStore.isAuthorized(deviceId: peer.deviceId, in: pairedDevices) {
        return true
    }
    return await requestPairing(with: peer, reason: reason)
}

/// The computers to ask for a synced tab: its host, then the other linked ones. A computer that
/// isn't linked is asked only if it's the host, since asking starts a link request there.
func snapshotSources(for groupID: String) -> [Peer] {
    let ownerKey = syncedGroupOwnerEndpointKey[groupID]
    return peers.filter { $0.endpointKey == ownerKey } + linkedPeers.filter { $0.endpointKey != ownerKey }
}

/// Fetches the full snapshot for `groupID` from a peer — used for "Join" and for fallback
/// resync when polling discovers a newer manifest for a group we already hold.
/// With `fromHostOnly`, another joined computer's copy won't do. When nobody has it, the answer
/// says what's wrong with the host.
func fetchSyncedTab(groupID: String, fromHostOnly: Bool = false) async -> Result<SyncedTabSnapshot, SyncedTabFetchProblem> {
    let tabName = syncedRemoteManifests.first(where: { $0.groupID == groupID })?.tabName
        ?? hostedSyncedManifests.first(where: { $0.groupID == groupID })?.tabName
    let reason = tabName.map { "join \"\($0)\"" } ?? "open a shared tab"

    var hostProblem = SyncedTabFetchProblem.notOnNetwork
    let hostKey = syncedGroupOwnerEndpointKey[groupID]
    for p in snapshotSources(for: groupID) where !fromHostOnly || p.endpointKey == hostKey {
        switch await fetchSyncedTab(groupID: groupID, from: p, reason: reason) {
        case .success(let snapshot): return .success(snapshot)
        case .failure(let problem): if p.endpointKey == hostKey { hostProblem = problem }
        }
    }
    return .failure(hostProblem)
}

private func fetchSyncedTab(
    groupID: String, from peer: Peer, reason: String
) async -> Result<SyncedTabSnapshot, SyncedTabFetchProblem> {
    if disabledPeerEndpointKeys.contains(peer.endpointKey) { return .failure(.turnedOffHere) }
    guard await ensurePaired(with: peer, reason: reason) else { return .failure(.notLinked) }
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/syncedTab/\(groupID)"),
          let (data, response) = try? await URLSession.shared.data(for: makePeerRequest(url: url)),
          let status = (response as? HTTPURLResponse)?.statusCode else { return .failure(.noAnswer) }
    guard status == 200 else { return .failure(.from(status: status)) }
    guard let snapshot = try? JSONDecoder().decode(SyncedTabSnapshot.self, from: data) else { return .failure(.unreadable) }
    return .success(snapshot)
}

/// Provide rendered snapshot images for shared tabs (JPEG/PNG bytes).
public func setSharedTabRenders(_ renders: [String: Data]) {
    refreshSettingsCache(force: true)
    localRenderImagesByShareId = browserViewerHostingEnabled ? renders : [:]
}

/// Update a single shared tab render without rebuilding the whole dictionary.
public func setSharedTabRender(shareId: String, data: Data?) {
    refreshSettingsCache(force: true)
    guard browserViewerHostingEnabled else {
        localRenderImagesByShareId.removeAll()
        return
    }
    if let data {
        localRenderImagesByShareId[shareId] = data
    } else {
        localRenderImagesByShareId.removeValue(forKey: shareId)
    }
}

// MARK: Dismiss / Undismiss

public func dismissRemoteTab(shareId: String, hash: String) {
    dismissed[shareId] = hash
    rebuildRemoteTabs()
}

public func clearDismissed() {
    dismissed.removeAll()
    rebuildRemoteTabs()
}
// MARK: Fetch payload for import

/// Resolve which discovered peer most recently advertised the given shareId.
/// DashboardRootView can use this to import a remote tab without knowing peer topology.
@MainActor
public func peerForShareId(_ shareId: String) -> Peer? {
    if let ownerKey = shareIdOwnerEndpointKey[shareId] {
        if disabledPeerEndpointKeys.contains(ownerKey) {
            return nil
        }
        return peers.first(where: { $0.endpointKey == ownerKey })
    }
    return nil
}
// MARK: Fetch payload for import

public func fetchSharedTabPayload(shareId: String, from peer: Peer) async throws -> LANSharedTabPayload {
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/sharedTab/\(shareId)") else {
        throw NSError(domain: "Relay.LAN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid peer URL for \(peer.host):\(peer.port)"])
    }
    let req = makePeerRequest(url: url)
    let (data, resp) = try await URLSession.shared.data(for: req)

    let statusCode: Int = (resp as? HTTPURLResponse)?.statusCode ?? -1

    #if DEBUG
    if let s = String(data: data, encoding: .utf8) {
        let preview = String(s.prefix(220)).replacingOccurrences(of: "\n", with: " ")
        print("🟦 LAN /sharedTab status=\(statusCode) preview (shareId=\(shareId)): \(preview)")
    } else {
        print("🟦 LAN /sharedTab status=\(statusCode) received \(data.count) bytes (non-utf8) shareId=\(shareId)")
    }
    #endif

    if statusCode == 401 {
        throw NSError(
            domain: "Relay.LAN",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: SyncedTabFetchProblem.notLinked.message(hostName: peer.deviceName ?? "")]
        )
    }

    // Primary: wrapper payload
    var payload: LANSharedTabPayload
    if let decoded = try? JSONDecoder().decode(LANSharedTabPayload.self, from: data) {
        payload = decoded
    } else {
        // Back-compat: some peers may return the DashboardTab JSON directly.
        payload = LANSharedTabPayload(shareId: shareId, tabName: "", exportedTabJSON: data, schemaVersion: 1, hash: "")
    }

    if payload.shareId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        payload.shareId = shareId
    }

    // If wrapper decoded but didn't include the tab blob, treat entire response as the tab JSON if it looks like JSON.
    if payload.exportedTabJSON.isEmpty {
        let prefix = String(data: data.prefix(64), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if prefix.hasPrefix("{") || prefix.hasPrefix("[") {
            payload.exportedTabJSON = data
        }
    }

    if payload.tabName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        // Back-compat: older peers may omit tabName in payload; caller can override with manifest.tabName.
        payload.tabName = ""
    }

    #if DEBUG
    if payload.exportedTabJSON.isEmpty {
        print("❌ LAN payload missing exported tab data: shareId=\(shareId)")
    }
    #endif

    return payload
}

public func fetchSharedTabImportBundle(shareId: String, from peer: Peer) async throws -> LANSharedTabImportBundle {
    let tabName = remoteTabs.first(where: { $0.shareId == shareId })?.tabName
    let reason = tabName.map { "import \"\($0)\"" } ?? "import a shared tab"
    guard await ensurePaired(with: peer, reason: reason) else {
        throw NSError(
            domain: "Relay.LAN",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: "\(peer.deviceName ?? "The other computer") didn\u{2019}t approve the link. Try again, and choose Approve there."]
        )
    }
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/sharedTabBundle/\(shareId)") else {
        throw NSError(domain: "Relay.LAN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid peer URL for \(peer.host):\(peer.port)"])
    }
    let req = makePeerRequest(url: url)
    let (data, resp) = try await URLSession.shared.data(for: req)

    let statusCode: Int = (resp as? HTTPURLResponse)?.statusCode ?? -1

    #if DEBUG
    if let s = String(data: data, encoding: .utf8) {
        let preview = String(s.prefix(220)).replacingOccurrences(of: "\n", with: " ")
        print("🟦 LAN /sharedTabBundle status=\(statusCode) preview (shareId=\(shareId)): \(preview)")
    } else {
        print("🟦 LAN /sharedTabBundle status=\(statusCode) received \(data.count) bytes (non-utf8) shareId=\(shareId)")
    }
    #endif

    if statusCode == 401 {
        throw NSError(
            domain: "Relay.LAN",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: SyncedTabFetchProblem.notLinked.message(hostName: peer.deviceName ?? "")]
        )
    }

    if let bundle = try? JSONDecoder().decode(LANSharedTabImportBundle.self, from: data) {
        return bundle
    }

    if let payload = try? JSONDecoder().decode(LANSharedTabPayload.self, from: data) {
        return LANSharedTabImportBundle(
            payload: payload,
            externalDevicesJSON: nil,
            proPresenterSettingsJSON: nil,
            resolumeSettingsJSON: nil,
            planningCenterServiceJSON: nil
        )
    }

    let prefix = String(data: data.prefix(64), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if prefix.hasPrefix("{") || prefix.hasPrefix("[") {
        let payload = LANSharedTabPayload(
            shareId: shareId,
            tabName: "",
            exportedTabJSON: data,
            schemaVersion: 1,
            hash: ""
        )
        return LANSharedTabImportBundle(
            payload: payload,
            externalDevicesJSON: nil,
            proPresenterSettingsJSON: nil,
            resolumeSettingsJSON: nil,
            planningCenterServiceJSON: nil
        )
    }

    throw NSError(
        domain: "Relay.LAN",
        code: statusCode,
        userInfo: [NSLocalizedDescriptionKey: "Failed to decode LAN tab bundle (status \(statusCode)). The response was empty or not valid JSON."]
    )
}

public func fetchSharedTabRender(shareId: String, from peer: Peer, attemptPairingIfNeeded: Bool = false) async throws -> Data {
    // Viewing a Mirror tab is gated the same way as importing one — without this,
    // selecting a tab from an unpaired device just 401s silently (the server has no
    // "allow unpaired view" carve-out active by default) and nothing ever prompts the
    // host for approval, since only fetchSharedTabImportBundle used to call ensurePaired.
    //
    // attemptPairingIfNeeded defaults to false because this function is also called on a
    // ~1s poll loop (refreshLANRenderOnce) to keep the live image updating for an already
    // -selected tab. If that loop also attempted pairing on every tick, a denied/timed-out
    // device would trigger a brand new 30s handshake roughly every 30 seconds forever,
    // repeatedly popping the waiting overlay. Only the one-time "user selected this tab"
    // call site (openLANMirror) opts in; if that attempt fails, it clears the selection,
    // which stops the poll loop from running at all (its guard requires a selection).
    if attemptPairingIfNeeded {
        let tabName = remoteTabs.first(where: { $0.shareId == shareId })?.tabName
        let reason = tabName.map { "view \"\($0)\"" } ?? "view a shared tab"
        guard await ensurePaired(with: peer, reason: reason) else {
            throw NSError(
                domain: "Relay.LAN",
                code: 401,
                userInfo: [NSLocalizedDescriptionKey: "\(peer.deviceName ?? "The other computer") didn\u{2019}t approve the link. Try again, and choose Approve there."]
            )
        }
    }
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/sharedTabRender/\(shareId)") else {
        throw NSError(domain: "Relay.LAN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid peer URL for \(peer.host):\(peer.port)"])
    }
    let req = makePeerRequest(url: url)
    let (data, resp) = try await URLSession.shared.data(for: req)
    let statusCode: Int = (resp as? HTTPURLResponse)?.statusCode ?? -1

    if statusCode == 401 {
        throw NSError(
            domain: "Relay.LAN",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: SyncedTabFetchProblem.notLinked.message(hostName: peer.deviceName ?? "")]
        )
    }

    guard statusCode == 200, !data.isEmpty else {
        throw NSError(domain: "Relay.LAN", code: statusCode, userInfo: [NSLocalizedDescriptionKey: "Failed to fetch LAN render (status \(statusCode))."])
    }

    return data
}

public func sendPeerNotification(_ notification: LANPeerNotificationRequest, to peer: Peer) async throws {
    guard let url = makePeerURL(host: peer.host, port: peer.port, path: "/notify") else {
        throw NSError(domain: "Relay.LAN", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid peer URL for \(peer.host):\(peer.port)"])
    }

    let body = try JSONEncoder().encode(notification)
    let req = makePeerRequest(url: url, method: "POST", body: body, contentType: "application/json")
    let (data, resp) = try await URLSession.shared.data(for: req)
    let statusCode: Int = (resp as? HTTPURLResponse)?.statusCode ?? -1

    if statusCode == 401 {
        throw NSError(
            domain: "Relay.LAN",
            code: 401,
            userInfo: [NSLocalizedDescriptionKey: SyncedTabFetchProblem.notLinked.message(hostName: peer.deviceName ?? "")]
        )
    }

    guard (200...299).contains(statusCode) else {
        let responseText = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let description = responseText?.isEmpty == false
            ? "Failed to send LAN notification (status \(statusCode)): \(responseText!)"
            : "Failed to send LAN notification (status \(statusCode))."
        throw NSError(domain: "Relay.LAN", code: statusCode, userInfo: [NSLocalizedDescriptionKey: description])
    }
}

public func postBrowserViewerNotification(
    title: String,
    message: String,
    durationSeconds: Double
) {
    let safeDuration = max(0.5, min(30, durationSeconds))
    browserViewerNotification = ActiveBrowserViewerNotification(
        id: UUID().uuidString,
        title: title,
        message: message,
        durationSeconds: safeDuration,
        expiresAt: Date().addingTimeInterval(safeDuration)
    )
}

// MARK: - Server
private func updateServerState() {
    if browserViewerHostingEnabled {
        if listener == nil {
            startServer()
        } else if activeListenPort != configuredListenPort {
            restartServer()
        } else {
            listener?.service = fullRelaySharingEnabled
                ? NWListener.Service(
                    name: deviceName,
                    type: config.serviceType,
                    domain: config.serviceDomain,
                    txtRecord: makeTXTRecord()
                )
                : nil
        }
    } else {
        listener?.cancel()
        listener = nil
        listenPort = nil
        activeListenPort = nil
    }
}

private func restartServer() {
    listener?.cancel()
    listener = nil
    listenPort = nil
    activeListenPort = nil
    guard browserViewerHostingEnabled else { return }
    startServer()
}

private func updateDiscoveryState() {
    guard discoveryAllowedByEntitlement else {
        stopPollingTasks()
        browser?.cancel()
        browser = nil
        clearDiscoveredState()
        return
    }
    if browser == nil {
        startBrowse()
    }
    startPollingTasks()
}

private func startServer() {
    guard browserViewerHostingEnabled else { return }
    do {
        let port: NWEndpoint.Port = (config.listenPort == 0) ? .any : NWEndpoint.Port(rawValue: config.listenPort)!
        listener = try NWListener(using: .tcp, on: port)

        listener?.service = fullRelaySharingEnabled
            ? NWListener.Service(
                name: deviceName,
                type: config.serviceType,
                domain: config.serviceDomain,
                txtRecord: makeTXTRecord()
            )
            : nil

        listener?.newConnectionHandler = { [weak self] connection in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleIncoming(connection)
            }
        }

        let startedListener = listener
        listener?.stateUpdateHandler = { [weak self, weak startedListener] state in
            guard let self else { return }
            switch state {
            case .ready:
                Task { @MainActor in
                    self.listenPort = self.listener?.port
                    self.activeListenPort = self.listener?.port?.rawValue
                    self.listenerConsecutiveFailures = 0
                }
            case .failed(let error):
                Task { @MainActor in
                    // Ignore failures from a listener that has already been replaced.
                    guard let startedListener, self.listener === startedListener else { return }
                    self.handleListenerFailure(error)
                }
            default:
                break
            }
        }

        listener?.start(queue: .global(qos: .userInitiated))
    } catch {
        print("❌ LANSharedTabsService server failed: \(error)")
    }
}

/// A failed listener never recovers on its own — after sleep/wake, a network change, or the
/// port being taken, this device silently stopped advertising and serving until the app was
/// relaunched. Tear it down and start a fresh one after a backoff delay.
private func handleListenerFailure(_ error: NWError) {
    listenerConsecutiveFailures += 1
    let delay = Self.listenerRestartDelay(afterConsecutiveFailures: listenerConsecutiveFailures)
    print("❌ LAN listener failed: \(error) — restarting in \(Int(delay))s")

    listener?.cancel()
    listener = nil
    listenPort = nil
    activeListenPort = nil

    listenerRestartTask?.cancel()
    listenerRestartTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        guard !Task.isCancelled, let self, self.isStarted, self.listener == nil else { return }
        self.updateServerState()
    }
}

/// Capped exponential backoff (2s, 4s, 8s … 30s) so a persistent failure can't spin.
nonisolated static func listenerRestartDelay(afterConsecutiveFailures failures: Int) -> TimeInterval {
    let exponent = min(max(failures, 1), 5)
    return min(pow(2, Double(exponent)), 30)
}

private func makeTXTRecord() -> NWTXTRecord {
    var record = NWTXTRecord()

    // NWTXTRecord expects String values; this is advertised over Bonjour.
    record[LANKeys.deviceId] = deviceId
    record[LANKeys.deviceName] = deviceName
    record[LANKeys.deviceKind] = Self.currentDeviceKind.rawValue
    record[LANKeys.proto] = config.protocolVersion
    record[LANKeys.pairing] = "1"
    record[LANKeys.enabled] = fullRelaySharingEnabled ? "1" : "0"
    record[LANKeys.timecode] = (fullRelaySharingEnabled && LinkTimecodeHub.shared.isSharing) ? "1" : "0"
    if let automationDashboardID {
        record[AutomationRunnerTXT.dashboardKey] = automationDashboardID
        if let automationClaim {
            record[AutomationRunnerTXT.claimKey] = AutomationRunnerTXT.encode(automationClaim)
            if automationsHeld { record[AutomationRunnerTXT.heldKey] = "1" }
        }
        if let automationFingerprint {
            record[AutomationRunnerTXT.fingerprintKey] = automationFingerprint
        }
    }

    return record
}

private func handleIncoming(_ connection: NWConnection) {
    connection.start(queue: .global(qos: .userInitiated))
    receiveHTTP(connection)
}

/// Reads the request line-by-line into `buffer` until the full HTTP request (headers + declared
/// Content-Length body) has arrived, then dispatches once to `route(request:)`.
///
/// A single `connection.receive()` call only returns whatever happened to be in the socket buffer
/// at that moment — for larger POST bodies (e.g. a synced-tab snapshot) sent over a real Wi-Fi hop
/// (Mac<->iPad) rather than loopback/same-machine testing, the headers and body frequently arrive
/// as separate TCP reads. Calling `route(request:)` as soon as "\r\n\r\n" is seen — without waiting
/// for Content-Length bytes to actually arrive — silently truncates the body, producing intermittent
/// "bodyBytes=0" / 400 invalid-payload failures that vary by network timing rather than any real
/// client or server bug.
private func receiveHTTP(_ connection: NWConnection, buffer: Data = Data(), idleTimer: DispatchWorkItem? = nil) {
    idleTimer?.cancel()
    let timer = DispatchWorkItem { connection.cancel() }
    DispatchQueue.global().asyncAfter(deadline: .now() + HTTPRequestLimits.idleTimeout, execute: timer)

    connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
        Task { @MainActor [weak self] in
            guard let self else { timer.cancel(); return }
            var buffer = buffer
            if let data, !data.isEmpty { buffer.append(data) }

            switch HTTPRequestLimits.evaluate(buffer: buffer) {
            case .needMore:
                if isComplete || error != nil {
                    timer.cancel()
                    connection.cancel()
                } else {
                    self.receiveHTTP(connection, buffer: buffer, idleTimer: timer)
                }
            case .headersTooLarge:
                timer.cancel()
                connection.send(content: httpStatusOnly(431, "Request Header Fields Too Large"),
                                completion: .contentProcessed { _ in connection.cancel() })
            case .bodyTooLarge:
                timer.cancel()
                connection.send(content: httpStatusOnly(413, "Payload Too Large"),
                                completion: .contentProcessed { _ in connection.cancel() })
            case .malformed:
                timer.cancel()
                connection.send(content: httpStatusOnly(400, "Bad Request"),
                                completion: .contentProcessed { _ in connection.cancel() })
            case .ready:
                timer.cancel()
                let request = String(decoding: buffer, as: UTF8.self)
                let response = self.route(request: request)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }
}

func route(request: String) -> Data {
    // Force a fresh read of sharing settings before evaluating auth. The debounced
    // UserDefaults observer (750ms) keeps the cache current for the common case, but incoming
    // requests must never authorize against a stale cached sharing/view-only setting — a race
    // or missed notification there would make a settings change silently not take effect for
    // inbound traffic (outbound pushes already force-refresh before sending; this matches that
    // guarantee). Device trust itself (pairedDevices) isn't cached at all — isAuthorized() reads
    // it directly, so it's always current.
    refreshSettingsCache(force: true)

    // Minimal HTTP parser for GET/POST requests.
    // Parse request line + headers so we can enforce pairing.
    let requestParts = request.components(separatedBy: "\r\n\r\n")
    let headerBlock = requestParts.first ?? request
    let bodyData = Data(requestParts.dropFirst().joined(separator: "\r\n\r\n").utf8)
    let rawLines = headerBlock.split(separator: "\r\n", omittingEmptySubsequences: false)
    guard let first = rawLines.first else { return http404() }

    let requestLineParts = first.split(separator: " ")
    guard requestLineParts.count >= 2 else { return http404() }

    let method = requestLineParts[0]
    let requestTarget = String(requestLineParts[1])
    let targetParts = requestTarget.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    let path = String(targetParts.first ?? "")
    let queryItems = URLComponents(string: "http://relay.local\(requestTarget)")?.queryItems ?? []

    // Collect headers
    var headers: [String: String] = [:]
    if rawLines.count > 1 {
        for line in rawLines.dropFirst() {
            if line.isEmpty { break }
            if let idx = line.firstIndex(of: ":") {
                let key = line[..<idx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let value = line[line.index(after: idx)...].trimmingCharacters(in: .whitespacesAndNewlines)
                headers[key] = value
            }
        }
    }

    // If browser hosting is disabled, act like endpoints don't exist.
    guard browserViewerHostingEnabled else { return http404() }

    // Authorization check — is the deviceId on this request a trusted paired device?
    // Memoized per request: verifying a signature consumes its nonce, so a second evaluation
    // within the same request must not be treated as a replay.
    var authorizedMemo: Bool? = nil
    func isAuthorized() -> Bool {
        if let memo = authorizedMemo { return memo }
        let result = evaluateAuthorization()
        authorizedMemo = result
        return result
    }
    func evaluateAuthorization() -> Bool {
        if let requestDeviceId = headers["x-relay-device-id"] {
            guard DevicePairingStore.isAuthorized(deviceId: requestDeviceId, in: pairedDevices) else { return false }
            if let secret = pairingSecretStore.secret(for: requestDeviceId) {
                guard let ts = headers["x-relay-timestamp"].flatMap(Int.init),
                      let nonce = headers["x-relay-nonce"], !nonce.isEmpty, nonce.count <= 64,
                      let sig = headers["x-relay-signature"] else { return false }
                guard LANRequestSigner.verify(secret: secret, signature: sig, method: String(method),
                                              target: requestTarget, timestamp: ts, nonce: nonce,
                                              body: bodyData, now: Date()) else { return false }
                return consumeNonce("\(requestDeviceId)|\(nonce)")
            }
            // Pair established by an older build: no secret to check. Allowed during the
            // transition release; devices that hold a secret are always enforced above.
            return defaults.object(forKey: "lan_allow_legacy_unsigned") as? Bool ?? true
        }

        // Compatibility with older Relay releases that authenticated requests using a
        // shared pairing code. Never use this fallback when a modern device ID is present:
        // that prevents an untrusted modern peer from bypassing per-device approval.
        guard let configuredCode = defaults.string(forKey: "lan_pairing_code"),
              !configuredCode.isEmpty else {
            print("🟠 isAuthorized[\(method) \(path)]: FAIL — no device ID or legacy code configured")
            return false
        }
        let bearer = headers["authorization"].flatMap { value -> String? in
            guard value.lowercased().hasPrefix("bearer ") else { return nil }
            return String(value.dropFirst("bearer ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let legacyCode = headers["x-relay-pairing"] ?? headers["x-prodlink-pairing"]
        return bearer == configuredCode || legacyCode == configuredCode
    }

    // Timecode sharing: a paired device with a pairing secret asks for a subscription; the
    // reply carries the UDP port and a nonce both sides turn into the packet-signing key.
    if method == "POST", path == "/timecode/subscribe" {
        guard fullRelaySharingEnabled, isAuthorized(),
              let requesterID = headers["x-relay-device-id"],
              let secret = pairingSecretStore.secret(for: requesterID) else { return http401() }
        guard let response = LinkTimecodeHub.shared.makeSubscription(for: requesterID, pairingSecret: secret),
              let data = try? JSONEncoder().encode(response) else { return http404() }
        return http200(json: data)
    }

    if method == "GET", path == "/linkedVariables/v1" {
        guard fullRelaySharingEnabled,
              isAuthorized(),
              let requesterID = headers["x-relay-device-id"] else { return http401() }
        guard pairedDevices[requesterID]?.sharesVariables == true else { return http403() }
        let values = LinkedDeviceVariableSnapshot.outbound(
            from: SharedValueStore.shared.snapshot.values,
            localTabIDs: linkedVariableLocalTabIDs,
            people: linkedVariableLocalPeople
        )
        let data = (try? JSONEncoder().encode(values)) ?? Data("[]".utf8)
        return http200(json: data)
    }

    // Health check: version, features, and whether this computer trusts the one asking. Lets
    // Settings show one status line per linked computer instead of each feature guessing from
    // its own 401/404. Unauthenticated callers learn only the version and features.
    if method == "GET", path == "/peer/v1" {
        guard fullRelaySharingEnabled else { return http404() }
        let trusted = isAuthorized()
        let requesterID = headers["x-relay-device-id"]
        let report = PeerHealthReport(
            version: Self.appVersion,
            features: Self.peerFeatures,
            trustsYou: trusted,
            sharesVariablesWithYou: trusted && requesterID.flatMap { pairedDevices[$0]?.sharesVariables } == true
        )
        let data = (try? JSONEncoder().encode(report)) ?? Data("{}".utf8)
        return http200(json: data)
    }

    // A linked computer unlinking this one: drop its trust and key, and remember who did it.
    if method == "POST", path == "/pair/unlink" {
        guard fullRelaySharingEnabled else { return http404() }
        guard isAuthorized(), let requesterID = headers["x-relay-device-id"] else { return http401() }
        let payload = try? JSONDecoder().decode(PairingUnlinkPayload.self, from: bodyData)
        let name = PairingInputSanitizer.deviceName(
            payload?.deviceName ?? pairedDevices[requesterID]?.deviceName ?? "Another computer")
        forgetDevice(deviceId: requesterID)
        unlinkedByPeer[requesterID] = name
        return http200(json: Data("{\"ok\":true}".utf8))
    }

    // Battery-in-channel-names setups, so paired computers share them (the computer running
    // automations is the one that renames).
    if method == "GET", path == "/batteryNames/v1" {
        guard fullRelaySharingEnabled, isAuthorized(),
              let requesterID = headers["x-relay-device-id"],
              pairedDevices[requesterID]?.isEnabled == true else { return http401() }
        let data = (try? JSONEncoder().encode(ConsoleBatteryNameService.shared.sharedSettings())) ?? Data("[]".utf8)
        return http200(json: data)
    }

    if method == "GET", path == "/syncedVariables/v1" {
        guard fullRelaySharingEnabled, isAuthorized(),
              let requesterID = headers["x-relay-device-id"] else { return http401() }
        guard let groupID = queryItems.first(where: { $0.name == "groupID" })?.value,
              localSyncedGroupIDs.contains(groupID),
              let snapshot = localSyncedSnapshotsByGroupID[groupID] else { return http404() }
        // Asking for the values shows the tab is still open there. A computer with tile settings
        // or the automation board open stops asking for tabs, but not for values.
        recordLiveSubscriber(deviceId: requesterID, groupID: groupID)
        let values = SyncedTabVariableSnapshot.referenced(
            in: snapshot.exportedTabJSON,
            values: SharedValueStore.shared.snapshot.values
        )
        let data = (try? JSONEncoder().encode(values)) ?? Data("[]".utf8)
        return http200(json: data)
    }

    if method == "GET", path == "/sharedTabs" {
        // Discovery is intentionally NOT gated on isAuthorized() — same reasoning as
        // /syncedTabs below: a device must be able to see that a Mirror tab exists before it
        // can ever request pairing to import it. This route returns manifest metadata only
        // (names, device names), not actual content; the "allow view-only without pairing"
        // toggle governs actual content routes (/sharedTabRender/, /localFile/,
        // /localPersonPhoto/), not this listing.
        guard fullRelaySharingEnabled else { return http404() }
        let data = (try? JSONEncoder().encode(localManifests)) ?? Data()
        return http200(json: data)
    }

    if method == "GET", (path == "/" || path == "/index.html") {
        guard browserViewOnlyEnabled else { return http404() }
        return http200HTML(browserViewerHTML())
    }

    if method == "GET", path == "/browserState" {
        guard browserViewOnlyEnabled else { return http404() }
        let shareId = queryItems.first(where: { $0.name == "shareId" })?.value
        let data = (try? JSONEncoder().encode(currentBrowserViewerState(for: shareId))) ?? Data()
        return http200(json: data)
    }

    if method == "GET", path.hasPrefix("/view/") {
        guard browserViewOnlyEnabled else { return http404() }
        let shareId = path.replacingOccurrences(of: "/view/", with: "")
        guard let manifest = localManifests.first(where: { $0.shareId == shareId }) else {
            return http404()
        }
        renderRequestLastSeenByShareId[shareId] = Date()
        return http200HTML(browserViewerHTML(lockedShareId: manifest.shareId))
    }

    if method == "GET", path.hasPrefix("/sharedTab/") {
        guard fullRelaySharingEnabled else { return http404() }
        // Payload is always protected.
        if !isAuthorized() {
            return http401()
        }
        let shareId = path.replacingOccurrences(of: "/sharedTab/", with: "")
        if let payload = localPayloadsByShareId[shareId],
           let data = try? JSONEncoder().encode(payload) {
            return http200(json: data)
        }
        return http404()
    }

    if method == "GET", path.hasPrefix("/sharedTabBundle/") {
        guard fullRelaySharingEnabled else { return http404() }
        // Bundle is always protected.
        if !isAuthorized() {
            return http401()
        }

        let shareId = path.replacingOccurrences(of: "/sharedTabBundle/", with: "")
        guard let payload = localPayloadsByShareId[shareId] else {
            return http404()
        }

        // Encode the host's external devices snapshot (so the importing device can connect).
        var externalDevicesJSON: Data? = nil
        do {
            let encoder = JSONEncoder()
            externalDevicesJSON = try encoder.encode(ExternalDevicesStore.shared.currentSnapshot())
        } catch {
            externalDevicesJSON = nil
        }

        // ProPresenter settings snapshot (profiles + active selection + global keys)
        var proPresenterSettingsJSON: Data? = nil
        do {
            let snap = ProPresenterLANSettingsSnapshot.loadFromUserDefaults(defaults)
            proPresenterSettingsJSON = try JSONEncoder().encode(snap)
        } catch {
            proPresenterSettingsJSON = nil
        }

        // Resolume profiles store persisted blob (matches ResolumeProfilesStore.storageKey)
        let resolumeSettingsJSON: Data? = defaults.data(forKey: "Relay.ResolumeProfilesStore.v1")

        // Planning Center snapshot: this is optional and may already be present in exportedTabJSON.
        // If you later add a safe persisted cache key for service data, wire it here.
        let planningCenterServiceJSON: Data? = nil

        let bundle = LANSharedTabImportBundle(
            payload: payload,
            externalDevicesJSON: externalDevicesJSON,
            proPresenterSettingsJSON: proPresenterSettingsJSON,
            resolumeSettingsJSON: resolumeSettingsJSON,
            companionSettingsJSON: CompanionProfilesStore.exportedData(in: defaults),
            planningCenterServiceJSON: planningCenterServiceJSON
        )
        if let data = try? JSONEncoder().encode(bundle) {
            return http200(json: data)
        }
        return http404()
    }

    if method == "GET", path.hasPrefix("/sharedTabRender/") {
        // Tab pictures are open to the network while the web browser link is on; otherwise
        // only linked computers can fetch them. Imports remain protected.
        if !browserViewOnlyEnabled && !isAuthorized() {
            return http401()
        }

        let shareId = path.replacingOccurrences(of: "/sharedTabRender/", with: "")
        renderRequestLastSeenByShareId[shareId] = Date()
        guard let imageData = localRenderImagesByShareId[shareId] else {
            return http404()
        }
        return http200Image(data: imageData)
    }

    // A trigger word heard on a linked computer that holds while this one runs the automations.
    if method == "POST", path == "/automation/wordTrigger/v1" {
        guard fullRelaySharingEnabled else { return http404() }
        guard isAuthorized(), let requesterID = headers["x-relay-device-id"] else { return http401() }
        guard bodyData.count <= 16_384,
              var trigger = try? JSONDecoder().decode(ForwardedWordTrigger.self, from: bodyData) else {
            return http400(message: "invalid_word_trigger_payload")
        }
        trigger.fromDeviceName = PairingInputSanitizer.deviceName(
            pairedDevices[requesterID]?.deviceName ?? peers.first { $0.deviceId == requesterID }?.deviceName ?? "Another computer")
        guard onForwardedWordTrigger?(trigger) == true else {
            return httpStatusOnly(409, "Conflict")
        }
        return http202(json: Data("{\"ok\":true}".utf8))
    }

    // A trigger only a linked computer received (OSC, MIDI, a dB level, a keystroke) while it
    // holds and this one runs the automations.
    if method == "POST", path == "/automation/triggerFire/v1" {
        guard fullRelaySharingEnabled else { return http404() }
        guard isAuthorized(), let requesterID = headers["x-relay-device-id"] else { return http401() }
        guard bodyData.count <= 16_384,
              var fire = try? JSONDecoder().decode(ForwardedTriggerFire.self, from: bodyData) else {
            return http400(message: "invalid_trigger_fire_payload")
        }
        fire.fromDeviceName = PairingInputSanitizer.deviceName(
            pairedDevices[requesterID]?.deviceName ?? peers.first { $0.deviceId == requesterID }?.deviceName ?? "Another computer")
        guard onForwardedTriggerFire?(fire) == true else {
            return httpStatusOnly(409, "Conflict")
        }
        return http202(json: Data("{\"ok\":true}".utf8))
    }

    // A Button tile pressed on a linked computer that has a tab of this one open.
    if method == "POST", path == "/automation/buttonPress/v1" {
        guard fullRelaySharingEnabled else { return http404() }
        guard isAuthorized(), let requesterID = headers["x-relay-device-id"] else { return http401() }
        guard bodyData.count <= 1_024,
              var press = try? JSONDecoder().decode(ForwardedButtonPress.self, from: bodyData) else {
            return http400(message: "invalid_button_press_payload")
        }
        press.fromDeviceName = PairingInputSanitizer.deviceName(
            pairedDevices[requesterID]?.deviceName ?? peers.first { $0.deviceId == requesterID }?.deviceName ?? "Another computer")
        switch onForwardedButtonPress?(press) ?? .refused {
        case .ran: return http202(json: Data("{\"ran\":true}".utf8))
        case .nothingLinked: return http200(json: Data("{\"ran\":false}".utf8))
        case .refused: return httpStatusOnly(409, "Conflict")
        }
    }

    // Hold Automations (or resume) pressed on a linked computer while this one runs them.
    if method == "POST", path == "/automation/hold/v1" {
        guard fullRelaySharingEnabled else { return http404() }
        guard isAuthorized(), headers["x-relay-device-id"] != nil else { return http401() }
        guard bodyData.count <= 1_024,
              let request = try? JSONDecoder().decode(AutomationHoldRequest.self, from: bodyData) else {
            return http400(message: "invalid_automation_hold_payload")
        }
        guard onAutomationHoldRequest?(request) == true else {
            return httpStatusOnly(409, "Conflict")
        }
        return http202(json: Data("{\"ok\":true}".utf8))
    }

    if method == "POST", path == "/notify" {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() {
            return http401()
        }
        guard let payload = try? JSONDecoder().decode(LANPeerNotificationRequest.self, from: bodyData) else {
            return http400(message: "invalid_notification_payload")
        }

        NotificationCenter.default.post(
            name: ActionNodeNotifications.notify,
            object: nil,
            userInfo: [
                ActionNodeUserInfoKeys.title: payload.title,
                ActionNodeUserInfoKeys.message: payload.message,
                ActionNodeUserInfoKeys.durationSeconds: payload.durationSeconds
            ]
        )

        return http202(json: Data("{\"ok\":true}".utf8))
    }

    if method == "GET", path == "/syncedTabs" {
        // Discovery is intentionally NOT gated on isAuthorized(): a device has to be able to
        // see that a Synced Tab exists before it can ever request pairing to join it. Gating
        // this would be a chicken-and-egg deadlock — the only way to initiate pairing (tapping
        // Join on a discovered manifest) requires already seeing a manifest that discovery
        // refuses to return. Matches this codebase's own LAN threat model (same-LAN presence
        // is the trust boundary for *visibility*; explicit approval is only required for
        // actions that persist a relationship — joining, importing). The actual full snapshot
        // (/syncedTab/{groupID}, tile content) and pushes (/syncedTab/push) remain gated.
        guard fullRelaySharingEnabled else {
            return http404()
        }

        // Live subscriber tracking piggybacks on this same poll: the caller (if paired) reports
        // which groups it currently holds via `?joined=`, recorded against groups we host. Only
        // recorded for authorized callers — see recordLiveSubscriber's doc comment for why.
        if isAuthorized(), let callerDeviceId = headers["x-relay-device-id"] {
            let joinedGroupIDs = (queryItems.first(where: { $0.name == "joined" })?.value ?? "")
                .split(separator: ",")
                .map(String.init)
            for groupID in joinedGroupIDs where localSyncedGroupIDs.contains(groupID) {
                recordLiveSubscriber(deviceId: callerDeviceId, groupID: groupID)
            }
        }

        // Subscriber device IDs are only for paired peers; strangers just see the groups.
        let liveForResponse = isAuthorized()
            ? liveSubscribersByGroupID
            : liveSubscribersByGroupID.mapValues { _ in Set<String>() }
        let response = SyncedTabsResponse(
            manifests: localSyncedManifests,
            localPresence: nil,
            liveSubscribersByGroupID: liveForResponse,
            automatedButtonIDsByGroupID: isAuthorized() ? automatedButtonIDs.map { buttons in
                Dictionary(uniqueKeysWithValues: localSyncedGroupIDs.map { ($0, buttons($0)) })
            } : nil
        )
        let data = (try? JSONEncoder().encode(response)) ?? Data()
        return http200(json: data)
    }

    if method == "GET", path == "/syncedPresence" {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() {
            return http401()
        }
        guard let gid = localPresenceGroupID,
              (localPresenceTileID != nil || !localPresenceSelectedTileIDs.isEmpty) else {
            return http204()
        }
        var editingByGroup: [String: [String]] = [:]
        if let tid = localPresenceTileID { editingByGroup[gid] = [tid] }
        let selectedByGroup: [String: [String]] = localPresenceSelectedTileIDs.isEmpty
            ? [:] : [gid: localPresenceSelectedTileIDs]
        let payload = SyncedPresencePayload(
            deviceID: deviceId,
            deviceName: deviceName,
            editingByGroup: editingByGroup,
            selectedByGroup: selectedByGroup
        )
        let data = (try? JSONEncoder().encode(payload)) ?? Data()
        return http200(json: data)
    }

    if method == "POST", path == "/syncedPresence" {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() {
            return http401()
        }
        guard let payload = try? JSONDecoder().decode(SyncedPresencePayload.self, from: bodyData) else {
            return http400(message: "invalid_presence")
        }
        let senderID = payload.deviceID
        let isEmpty = payload.editingByGroup.isEmpty && (payload.selectedByGroup?.isEmpty ?? true)
        pushedPresenceExpiryTasks[senderID]?.cancel()
        if isEmpty {
            pushedPresence.removeValue(forKey: senderID)
            pushedPresenceExpiryTasks[senderID] = nil
        } else {
            pushedPresence[senderID] = payload
            pushedPresenceExpiryTasks[senderID] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                self?.pushedPresence.removeValue(forKey: senderID)
                self?.pushedPresenceExpiryTasks.removeValue(forKey: senderID)
            }
        }
        return http200(json: Data("{\"ok\":true}".utf8))
    }

    if method == "GET", path.hasPrefix("/syncedTab/") {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() {
            return http401()
        }
        let groupID = path.replacingOccurrences(of: "/syncedTab/", with: "")
        if let snapshot = localSyncedSnapshotsByGroupID[groupID],
           let data = try? JSONEncoder().encode(snapshot) {
            return http200(json: data)
        }
        return http404()
    }

    if method == "GET", path.hasPrefix("/localFile/") {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() { return http401() }
        let hash = (String(path.dropFirst("/localFile/".count)).removingPercentEncoding ?? String(path.dropFirst("/localFile/".count)))
        guard let file = files.file(id: hash),
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return http404() }
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Length: \(data.count)\r\n"
        header += "Content-Type: application/octet-stream\r\n"
        header += "Connection: close\r\n\r\n"
        return header.data(using: .utf8)! + data
    }

    if method == "GET", path.hasPrefix("/localPersonPhoto/") {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() { return http401() }
        let rawFilename = String(path.dropFirst("/localPersonPhoto/".count))
        // URL-decode the filename — appendingPathComponent percent-encodes spaces and special chars.
        let filename = rawFilename.removingPercentEncoding ?? rawFilename
        guard !localPersonImageFolderPath.isEmpty,
              let filePath = SafeFilePath.resolve(filename: filename, inFolder: localPersonImageFolderPath),
              let id = files.id(ofFileAt: filePath) else { return http404() }
        if headers["if-none-match"] == id {
            return Data("HTTP/1.1 304 Not Modified\r\nConnection: close\r\n\r\n".utf8)
        }
        guard let data = FileManager.default.contents(atPath: filePath) else { return http404() }
        var header = "HTTP/1.1 200 OK\r\n"
        header += "Content-Length: \(data.count)\r\n"
        header += "Content-Type: image/jpeg\r\n"
        header += "Connection: close\r\n\r\n"
        return header.data(using: .utf8)! + data
    }

    if method == "POST", path == "/syncedTab/push" {
        print("🟢 POST /syncedTab/push received, bodyBytes=\(bodyData.count)")
        guard fullRelaySharingEnabled else {
            print("🟢 POST /syncedTab/push → 404 (sharing disabled)")
            return http404()
        }
        if !isAuthorized() {
            print("🟢 POST /syncedTab/push → 401 (unauthorized)")
            return http401()
        }
        guard let incoming = try? JSONDecoder().decode(SyncedTabSnapshot.self, from: bodyData) else {
            print("🟢 POST /syncedTab/push → 400 (invalid payload)")
            return http400(message: "invalid_synced_tab_snapshot")
        }

        // Only accept pushes for groups this device hosts or has already joined.
        // Pushes for unknown groups would incorrectly mark this device as a host and
        // suppress LAN discovery of the real host.
        let isKnownGroup = localSyncedGroupIDs.contains(incoming.groupID) || joinedSyncGroupIDs.contains(incoming.groupID)
        guard isKnownGroup else {
            print("🟢 POST /syncedTab/push → applied=false (unknown groupID=\(incoming.groupID))")
            return http200(json: Data("{\"ok\":true,\"applied\":false}".utf8))
        }

        // The host is back, but the two versions haven't been compared yet. The next poll does that.
        if uncomparedSyncGroupIDs.contains(incoming.groupID), isHost(headers["x-relay-device-id"], of: incoming.groupID) {
            return http200(json: Data("{\"ok\":true,\"applied\":false}".utf8))
        }

        if let existing = localSyncedSnapshotsByGroupID[incoming.groupID], !(incoming.version > existing.version) {
            print("🟢 POST /syncedTab/push → applied=false (incoming rev\(incoming.version.revision) not newer than existing rev\(existing.version.revision))")
            return http200(json: Data("{\"ok\":true,\"applied\":false}".utf8))
        }
        print("🟢 POST /syncedTab/push → applied=true (groupID=\(incoming.groupID), rev\(incoming.version.revision))")

        localSyncedSnapshotsByGroupID[incoming.groupID] = incoming
        if let idx = localSyncedManifests.firstIndex(where: { $0.groupID == incoming.groupID }) {
            localSyncedManifests[idx] = SyncedTabManifest(
                groupID: incoming.groupID,
                tabName: incoming.tabName,
                deviceID: localSyncedManifests[idx].deviceID,
                deviceName: localSyncedManifests[idx].deviceName,
                version: incoming.version,
                summary: localSyncedManifests[idx].summary
            )
        }
        pendingSyncedSnapshots.append(incoming)

        // If the pusher piggybacked their editing presence, record it with a 5-second TTL.
        let presenceTileID = queryItems.first(where: { $0.name == "presenceTileID" })?.value
        let presenceGroupID = queryItems.first(where: { $0.name == "presenceGroupID" })?.value
        if let tid = presenceTileID, let gid = presenceGroupID {
            let senderID = incoming.version.editedByDeviceID
            let payload = SyncedPresencePayload(
                deviceID: senderID,
                deviceName: incoming.lastEditedByDeviceName,
                editingByGroup: [gid: [tid]]
            )
            pushedPresence[senderID] = payload
            pushedPresenceExpiryTasks[senderID]?.cancel()
            pushedPresenceExpiryTasks[senderID] = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.pushedPresence.removeValue(forKey: senderID)
                self?.pushedPresenceExpiryTasks.removeValue(forKey: senderID)
            }
        }

        return http200(json: Data("{\"ok\":true,\"applied\":true}".utf8))
    }

    if method == "POST", path == "/syncedTab/stop" {
        guard fullRelaySharingEnabled else { return http404() }
        if !isAuthorized() { return http401() }
        guard let payload = try? JSONDecoder().decode(SyncedTabStopPayload.self, from: bodyData) else {
            return http400(message: "invalid_stop_payload")
        }
        // Only mark orphaned if we actually joined this group (not the host or an unrelated device),
        // and the host said so. Relay up to 2.4.0 also sends this from a computer that only
        // joined and is leaving.
        let hostID = hostDeviceIDByJoinedGroupID[payload.groupID]
        if joinedSyncGroupIDs.contains(payload.groupID),
           hostID == nil || hostID == headers["x-relay-device-id"] {
            noteHostStopped(payload.groupID)
        }
        return http200(json: Data("{\"ok\":true}".utf8))
    }

    if method == "POST", path == "/pair/request" {
        guard fullRelaySharingEnabled else { return http404() }
        guard let decoded = try? JSONDecoder().decode(PairingRequestPayload.self, from: bodyData) else {
            return http400(message: "invalid_pairing_request")
        }
        guard decoded.requestId.count <= 64, decoded.deviceId.count <= 64 else {
            return http400(message: "invalid_pairing_request")
        }
        let payload = PairingRequestPayload(
            requestId: decoded.requestId,
            deviceId: decoded.deviceId,
            deviceName: PairingInputSanitizer.deviceName(decoded.deviceName),
            deviceKind: decoded.deviceKind,
            reason: decoded.reason,
            publicKey: decoded.publicKey
        )

        // Existing trust is enough for an operation-triggered request such as Join or
        // Import. A manual Connect is different: the requester has no local trust entry,
        // so require an explicit approval even if this computer retained stale trust.
        let hasSecret = pairingSecretStore.secret(for: payload.deviceId) != nil
        if DevicePairingStore.isAuthorized(deviceId: payload.deviceId, in: pairedDevices),
           payload.reason != "connect", (!hasSecret || isAuthorized()) {
            recordPairingOutcome(.approved, for: payload.requestId)
            return http202(json: Data("{\"status\":\"approved\"}".utf8))
        }

        // Explicitly blocked — silently reject, never surface a prompt.
        if DevicePairingStore.status(for: payload.deviceId, in: pairedDevices) == .blocked {
            recordPairingOutcome(.denied, for: payload.requestId)
            return http202(json: Data("{\"status\":\"denied\"}".utf8))
        }

        // Cooldown after a recent denial/timeout for this device — reject without prompting.
        if let cooldownUntil = pairingCooldownByDeviceId[payload.deviceId], cooldownUntil > Date() {
            recordPairingOutcome(.denied, for: payload.requestId)
            return http202(json: Data("{\"status\":\"denied\"}".utf8))
        }

        pruneStalePendingPairingRequests()

        // Bound the approval queue so a stranger can't flood the host with prompts.
        guard pendingPairingRequests.count < PairingInputSanitizer.maxPendingRequests
                || pendingPairingRequests.contains(where: { $0.payload.deviceId == payload.deviceId }) else {
            recordPairingOutcome(.denied, for: payload.requestId)
            return http202(json: Data("{\"status\":\"denied\"}".utf8))
        }

        // Replace any still-pending request from this same device rather than piling up
        // duplicates (e.g. a retry after a client-side timeout) — only the latest request
        // per device should ever be waiting for a decision.
        pendingPairingRequests.removeAll { $0.payload.deviceId == payload.deviceId }
        recordPairingOutcome(.pending, for: payload.requestId)
        pendingPairingRequests.append(PendingPairingRequest(payload: payload, receivedAt: Date()))
        var pendingBody: [String: Any] = ["status": "pending"]
        if payload.publicKey != nil {
            let hostKey = LANPairingKeyAgreement.makeKeyPair()
            pairingHostKeysByRequestId[payload.requestId] = (hostKey, Date())
            pendingBody["hostPublicKey"] = hostKey.publicBase64
        }
        return http202(json: (try? JSONSerialization.data(withJSONObject: pendingBody)) ?? Data("{\"status\":\"pending\"}".utf8))
    }

    if method == "GET", path == "/pair/status" {
        guard fullRelaySharingEnabled else { return http404() }
        guard let requestId = queryItems.first(where: { $0.name == "requestId" })?.value else {
            return http400(message: "missing_requestId")
        }
        let outcome = pairingOutcomesByRequestId[requestId]?.outcome ?? .pending
        var statusBody: [String: Any] = ["status": outcome.rawValue]
        if outcome == .approved, let host = pairingHostKeysByRequestId[requestId] {
            statusBody["hostPublicKey"] = host.key.publicBase64
        }
        return http200(json: (try? JSONSerialization.data(withJSONObject: statusBody)) ?? Data("{\"status\":\"\(outcome.rawValue)\"}".utf8))
    }

    if method != "GET" && method != "POST" {
        return http405()
    }

    return http404()
}

private func http200(json: Data) -> Data {
    var header = "HTTP/1.1 200 OK\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
    header += "Pragma: no-cache\r\n"
    header += "Expires: 0\r\n"
    header += "Content-Length: \(json.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(json)
    return out
}

private func http202(json: Data) -> Data {
    var header = "HTTP/1.1 202 Accepted\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
    header += "Pragma: no-cache\r\n"
    header += "Expires: 0\r\n"
    header += "Content-Length: \(json.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(json)
    return out
}

private func http200HTML(_ html: String) -> Data {
    let data = Data(html.utf8)
    var header = "HTTP/1.1 200 OK\r\n"
    header += "Content-Type: text/html; charset=utf-8\r\n"
    header += "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
    header += "Pragma: no-cache\r\n"
    header += "Expires: 0\r\n"
    header += "Content-Length: \(data.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(data)
    return out
}

private func http200Image(data: Data) -> Data {
    var header = "HTTP/1.1 200 OK\r\n"
    header += "Content-Type: image/jpeg\r\n"
    header += "Cache-Control: no-store, no-cache, must-revalidate, max-age=0\r\n"
    header += "Pragma: no-cache\r\n"
    header += "Expires: 0\r\n"
    header += "Content-Length: \(data.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(data)
    return out
}

private func http401() -> Data {
    let body = Data("{\"error\":\"unauthorized\"}".utf8)
    var header = "HTTP/1.1 401 Unauthorized\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Content-Length: \(body.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(body)
    return out
}

private func http403() -> Data {
    let body = Data("{\"error\":\"variable_sharing_disabled\"}".utf8)
    var header = "HTTP/1.1 403 Forbidden\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Content-Length: \(body.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(body)
    return out
}

private func http400(message: String) -> Data {
    let body = Data("{\"error\":\"\(message)\"}".utf8)
    var header = "HTTP/1.1 400 Bad Request\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Content-Length: \(body.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(body)
    return out
}

private func httpStatusOnly(_ code: Int, _ reason: String) -> Data {
    Data("HTTP/1.1 \(code) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
}

private func http404() -> Data {
    let body = Data("{\"error\":\"not_found\"}".utf8)
    var header = "HTTP/1.1 404 Not Found\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Content-Length: \(body.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(body)
    return out
}

private func http204() -> Data {
    var header = "HTTP/1.1 204 No Content\r\n"
    header += "Content-Length: 0\r\n"
    header += "Connection: close\r\n\r\n"
    return Data(header.utf8)
}

private func http405() -> Data {
    let body = Data("{\"error\":\"method_not_allowed\"}".utf8)
    var header = "HTTP/1.1 405 Method Not Allowed\r\n"
    header += "Content-Type: application/json\r\n"
    header += "Content-Length: \(body.count)\r\n"
    header += "Connection: close\r\n\r\n"
    var out = Data(header.utf8)
    out.append(body)
    return out
}

private struct BrowserViewerState: Codable {
    let shareId: String?
    let tabTitle: String
    let deviceLabel: String
    let imagePath: String?
    let hasContent: Bool
    let notification: BrowserViewerNotificationState?
}

private func browserViewerHTML(lockedShareId: String? = nil) -> String {
    let statePath: String
    if let lockedShareId {
        statePath = "/browserState?shareId=\(lockedShareId)"
    } else {
        statePath = "/browserState"
    }

    return """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
      <title>Relay Viewer</title>
      <style>
        :root { color-scheme: dark; --bg:#05070a; --panel:#11161d; --line:#273142; --text:#f5f7fa; --muted:#94a3b8; }
        * { box-sizing:border-box; }
        body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif; color:var(--text); background:radial-gradient(circle at top, #18212d 0%, #0b0f14 45%, #05070a 100%); }
        .shell { min-height:100vh; display:flex; flex-direction:column; }
        .topbar { display:flex; justify-content:space-between; gap:12px; align-items:center; padding:14px 18px; background:rgba(10,14,20,0.82); border-bottom:1px solid var(--line); backdrop-filter: blur(18px); position:sticky; top:0; transition:transform 180ms ease, opacity 180ms ease; }
        body.chrome-hidden .topbar { transform:translateY(-100%); opacity:0; pointer-events:none; position:fixed; left:0; right:0; }
        .title { font-size:17px; font-weight:700; }
        .meta { color:var(--muted); font-size:12px; }
        .controls { display:flex; gap:8px; align-items:center; }
        .control-btn { width:40px; height:40px; display:inline-flex; align-items:center; justify-content:center; border:1px solid var(--line); background:rgba(17,22,29,0.94); color:var(--text); border-radius:999px; padding:0; font-size:18px; line-height:1; cursor:pointer; }
        .control-btn svg { width:18px; height:18px; display:block; }
        .control-btn.exit-mode { font-size:20px; }
        .floating-exit { position:fixed; top:16px; right:16px; z-index:30; box-shadow:0 10px 30px rgba(0,0,0,0.28); }
        body:not(.chrome-hidden) .floating-exit { display:none; }
        .viewer { flex:1; display:flex; align-items:center; justify-content:center; padding:14px; transition:padding-top 180ms ease; }
        body.chrome-hidden .viewer { padding-top:0; }
        .stage { position:relative; width:100%; height:100%; display:flex; align-items:center; justify-content:center; }
        img { max-width:100%; max-height:calc(100vh - 92px); object-fit:contain; border-radius:20px; border:1px solid rgba(255,255,255,0.08); background:#000; }
        body.chrome-hidden img { max-height:100vh; }
        .empty { max-width:520px; margin:24px; padding:24px; border-radius:20px; background:rgba(17,22,29,0.94); border:1px solid var(--line); }
        .overlay { position:absolute; inset:0; display:flex; align-items:center; justify-content:center; pointer-events:none; }
        .spinner-shell, .warning-shell { max-width:520px; margin:24px; padding:24px; border-radius:20px; background:rgba(17,22,29,0.94); border:1px solid var(--line); text-align:center; }
        .spinner { width:42px; height:42px; margin:0 auto 14px; border-radius:50%; border:4px solid rgba(148,163,184,0.22); border-top-color:#f5f7fa; animation:spin 0.9s linear infinite; }
        .warning-shell { border-color:#7f1d1d; background:rgba(69,10,10,0.88); }
        .warning-title { font-size:20px; font-weight:700; margin-bottom:8px; }
        .warning-meta, .spinner-meta { color:var(--muted); font-size:14px; }
        .status { position:fixed; right:16px; bottom:16px; padding:8px 12px; border-radius:999px; background:rgba(17,22,29,0.9); border:1px solid var(--line); color:var(--muted); font-size:12px; }
        .banner { position:fixed; left:50%; bottom:18px; transform:translateX(-50%); max-width:min(720px, calc(100vw - 32px)); padding:14px 18px; border-radius:18px; background:rgba(17,22,29,0.94); border:1px solid rgba(96,165,250,0.32); box-shadow:0 18px 46px rgba(0,0,0,0.28); backdrop-filter: blur(18px); z-index:40; }
        .banner-title { font-size:15px; font-weight:700; margin-bottom:4px; }
        .banner-message { color:var(--muted); font-size:13px; }
        body.chrome-hidden .status { display:none; }
        [hidden] { display:none !important; }
        @keyframes spin { to { transform:rotate(360deg); } }
      </style>
    </head>
    <body>
      <div class="shell">
        <div class="topbar" id="topbar">
          <div>
            <div class="title" id="tab-title">Relay Viewer</div>
            <div class="meta" id="tab-meta">Waiting for source device…</div>
          </div>
          <div class="controls">
            <button class="control-btn" id="toggle-fullscreen" type="button" aria-label="Enter fullscreen">
              <svg id="fullscreen-enter-icon" viewBox="0 0 24 24" aria-hidden="true">
                <path fill="currentColor" d="M5 9V5h4v2H7v2H5Zm10-4h4v4h-2V7h-2V5ZM5 19v-4h2v2h2v2H5Zm12-2v-2h2v4h-4v-2h2Z"/>
              </svg>
              <span id="fullscreen-exit-icon" hidden>×</span>
            </button>
          </div>
        </div>
        <div class="viewer" id="viewer">
          <div class="stage">
            <img id="tab-image" alt="Relay Viewer" hidden>
            <div class="empty" id="empty-state">No active tab selected on the source device.</div>
            <div class="overlay" id="loading-overlay">
              <div class="spinner-shell">
                <div class="spinner"></div>
                <div class="spinner-meta" id="loading-label">Connecting to source device…</div>
              </div>
            </div>
            <div class="overlay" id="disconnect-overlay" hidden>
              <div class="warning-shell">
                <div class="warning-title">Source Disconnected</div>
                <div class="warning-meta">The source Relay device is unavailable. Reconnect the source or refresh this page once it returns.</div>
              </div>
            </div>
          </div>
        </div>
      </div>
      <button class="control-btn floating-exit" id="exit-viewer-mode" type="button" aria-label="Exit fullscreen" hidden>×</button>
      <div class="banner" id="viewer-banner" hidden>
        <div class="banner-title" id="viewer-banner-title"></div>
        <div class="banner-message" id="viewer-banner-message"></div>
      </div>
      <div class="status" id="status">Connecting…</div>
      <script>
        const image = document.getElementById('tab-image');
        const status = document.getElementById('status');
        const title = document.getElementById('tab-title');
        const meta = document.getElementById('tab-meta');
        const emptyState = document.getElementById('empty-state');
        const loadingOverlay = document.getElementById('loading-overlay');
        const loadingLabel = document.getElementById('loading-label');
        const disconnectOverlay = document.getElementById('disconnect-overlay');
        const fullscreenButton = document.getElementById('toggle-fullscreen');
        const exitViewerModeButton = document.getElementById('exit-viewer-mode');
        const fullscreenEnterIcon = document.getElementById('fullscreen-enter-icon');
        const fullscreenExitIcon = document.getElementById('fullscreen-exit-icon');
        const banner = document.getElementById('viewer-banner');
        const bannerTitle = document.getElementById('viewer-banner-title');
        const bannerMessage = document.getElementById('viewer-banner-message');
        let currentShareId = null;
        let currentImagePath = null;
        let currentNotificationId = null;
        let bannerHideTimeout = null;
        let hasEverConnected = false;
        let hasLoadedImageOnce = false;
        let isLoadingImage = false;
        let chromeHidden = false;

        function setChromeHidden(hidden) {
          chromeHidden = hidden;
          document.body.classList.toggle('chrome-hidden', hidden);
          fullscreenButton.classList.toggle('exit-mode', hidden);
          fullscreenEnterIcon.hidden = hidden;
          fullscreenExitIcon.hidden = !hidden;
          exitViewerModeButton.hidden = !hidden;
          fullscreenButton.setAttribute('aria-label', hidden ? 'Exit fullscreen' : 'Enter fullscreen');
        }

        function showLoading(message) {
          if (hasLoadedImageOnce) {
            loadingOverlay.hidden = true;
            return;
          }
          loadingLabel.textContent = message;
          loadingOverlay.hidden = false;
        }

        function hideLoading() {
          loadingOverlay.hidden = true;
        }

        function showDisconnectWarning(show) {
          disconnectOverlay.hidden = !show;
        }

        function showBanner(notification) {
          if (!notification || !notification.id) {
            if (bannerHideTimeout) {
              clearTimeout(bannerHideTimeout);
              bannerHideTimeout = null;
            }
            currentNotificationId = null;
            banner.hidden = true;
            return;
          }
          if (notification.id === currentNotificationId) {
            return;
          }
          currentNotificationId = notification.id;
          bannerTitle.textContent = notification.title || 'Automation';
          bannerMessage.textContent = notification.message || '';
          banner.hidden = false;
          if (bannerHideTimeout) {
            clearTimeout(bannerHideTimeout);
          }
          bannerHideTimeout = setTimeout(() => {
            banner.hidden = true;
          }, Math.max(500, (notification.durationSeconds || 3) * 1000));
        }

        function beginImageLoad(imagePath, loadingMessage) {
          if (!imagePath || isLoadingImage) {
            return;
          }

          isLoadingImage = true;
          const nextURL = `${imagePath}?t=${Date.now()}`;
          if (loadingMessage) {
            showLoading(loadingMessage);
          }

          const loader = new Image();
          loader.onload = () => {
            hasLoadedImageOnce = true;
            isLoadingImage = false;
            image.src = nextURL;
            hideLoading();
            showDisconnectWarning(false);
            status.textContent = 'Updated ' + new Date().toLocaleTimeString();
          };
          loader.onerror = () => {
            isLoadingImage = false;
            if (!hasLoadedImageOnce) {
              showLoading('Waiting for first render…');
              status.textContent = 'Waiting for first render…';
            } else {
              hideLoading();
              status.textContent = 'Waiting for updated render…';
            }
          };
          loader.src = nextURL;
        }

        setChromeHidden(false);

        fullscreenButton.addEventListener('click', async () => {
          const shouldHideChrome = !chromeHidden;
          setChromeHidden(shouldHideChrome);

          try {
            if (shouldHideChrome && !document.fullscreenElement && document.documentElement.requestFullscreen) {
              await document.documentElement.requestFullscreen();
            } else if (!shouldHideChrome && document.fullscreenElement) {
              await document.exitFullscreen();
            }
          } catch (_) {}
        });

        exitViewerModeButton.addEventListener('click', async () => {
          setChromeHidden(false);
          try {
            if (document.fullscreenElement) {
              await document.exitFullscreen();
            }
          } catch (_) {}
        });

        document.addEventListener('fullscreenchange', () => {
          if (!document.fullscreenElement && chromeHidden) {
            setChromeHidden(false);
          }
        });

        async function fetchState() {
          const response = await fetch('\(statePath)', { cache: 'no-store' });
          if (!response.ok) {
            throw new Error('state request failed');
          }
          return await response.json();
        }

        function applyState(state) {
          hasEverConnected = true;
          showDisconnectWarning(false);
          showBanner(state.notification);
          title.textContent = state.tabTitle;
          meta.textContent = state.deviceLabel;
          document.title = state.hasContent ? `${state.tabTitle} • Relay Viewer` : 'Relay Viewer';
          if (!state.hasContent || !state.imagePath) {
            currentShareId = null;
            currentImagePath = null;
            isLoadingImage = false;
            image.hidden = true;
            emptyState.hidden = false;
            hideLoading();
            status.textContent = 'Waiting for source tab…';
            return;
          }

          emptyState.hidden = true;
          image.hidden = false;
          image.alt = state.tabTitle;

          const imageChanged = state.shareId !== currentShareId || state.imagePath !== currentImagePath;
          currentShareId = state.shareId;
          currentImagePath = state.imagePath;
          if (imageChanged) {
            beginImageLoad(state.imagePath, hasLoadedImageOnce ? null : 'Loading current tab…');
          }
        }

        async function refreshViewer() {
          try {
            const state = await fetchState();
            applyState(state);
            if (state.hasContent && state.imagePath && !isLoadingImage) {
              beginImageLoad(state.imagePath, null);
            }
          } catch (_) {
            if (hasEverConnected) {
              showDisconnectWarning(true);
              hideLoading();
              status.textContent = 'Source disconnected';
            } else {
              showLoading('Connecting to source device…');
              status.textContent = 'Waiting for source device…';
            }
          }
        }
        refreshViewer();
        setInterval(refreshViewer, 1200);
      </script>
    </body>
    </html>
    """
}

private func escapeHTML(_ value: String) -> String {
    value
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "'", with: "&#39;")
}

private func activeBrowserManifest() -> LANSharedTabManifest? {
    if let shareId = activeBrowserViewShareId,
       let match = localManifests.first(where: { $0.shareId == shareId }) {
        return match
    }
    return localManifests.first
}

private func currentBrowserViewerState(for shareId: String? = nil) -> BrowserViewerState {
    let manifest: LANSharedTabManifest?
    if let shareId,
       let exact = localManifests.first(where: { $0.shareId == shareId }) {
        manifest = exact
    } else {
        manifest = activeBrowserManifest()
    }

    guard let manifest else {
        return BrowserViewerState(
            shareId: nil,
            tabTitle: "Relay Viewer",
            deviceLabel: "No active tab selected",
            imagePath: nil,
            hasContent: false,
            notification: currentBrowserViewerNotificationState()
        )
    }

    return BrowserViewerState(
        shareId: manifest.shareId,
        tabTitle: manifest.tabName.isEmpty ? "Untitled Tab" : manifest.tabName,
        deviceLabel: manifest.deviceDisplayLabel,
        imagePath: "/sharedTabRender/\(manifest.shareId)",
        hasContent: true,
        notification: currentBrowserViewerNotificationState()
    )
}

private func currentBrowserViewerNotificationState() -> BrowserViewerNotificationState? {
    guard let active = browserViewerNotification else { return nil }
    if active.expiresAt <= Date() {
        browserViewerNotification = nil
        return nil
    }
    return BrowserViewerNotificationState(
        id: active.id,
        title: active.title,
        message: active.message,
        durationSeconds: active.durationSeconds
    )
}

// MARK: - Discovery

private func startBrowse() {
    let params = NWParameters.tcp
    params.includePeerToPeer = true

    let descriptor = Self.makeBrowseDescriptor(serviceType: config.serviceType, domain: config.serviceDomain)

    browser = NWBrowser(for: descriptor, using: params)

    browser?.stateUpdateHandler = { [weak self] state in
        Task { @MainActor [weak self] in
            guard let self else { return }
            switch state {
            case .setup:
                self.browseStateText = "setup"
            case .ready:
                self.browseStateText = "ready"
                self.lastBrowseErrorText = ""
            case .waiting(let error):
                self.browseStateText = "waiting"
                self.lastBrowseErrorText = String(describing: error)
            case .failed(let error):
                self.browseStateText = "failed"
                self.lastBrowseErrorText = String(describing: error)
            case .cancelled:
                self.browseStateText = "cancelled"
            @unknown default:
                self.browseStateText = "unknown"
            }
        }
    }

    let thisBrowser = browser
    browser?.browseResultsChangedHandler = { [weak self, weak thisBrowser] results, changes in
        let removed = changes.compactMap { change -> String? in
            guard case let .removed(result) = change,
                  case let .service(name: name, type: _, domain: _, interface: _) = result.endpoint else { return nil }
            return name
        }
        let remaining = results.compactMap { result -> String? in
            guard case let .service(name: name, type: _, domain: _, interface: _) = result.endpoint else { return nil }
            return name
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.lastBrowseUpdateAt = Date()
            self.updatePeers(from: results)
            // Only the browser now running: the 10 s re-browse replaces it, and a replaced
            // browser's last word mustn't make computers that are still here disappear.
            if let thisBrowser, self.browser === thisBrowser {
                self.forgetPeers(departedServiceNames: Self.departedServiceNames(removed: removed, remaining: remaining))
            }
        }
    }

    browser?.start(queue: .global(qos: .userInitiated))
}

/// Must request TXT records: plain `.bonjour` browsing always reports `metadata == .none`,
/// which silently made every peer's deviceId fall back to its Bonjour service name (the
/// computer's display name). Pairing trust was then saved under that name and never matched
/// the `X-Relay-Device-Id` the peer's requests actually carry.
nonisolated static func makeBrowseDescriptor(serviceType: String, domain: String) -> NWBrowser.Descriptor {
    .bonjourWithTXTRecord(type: serviceType, domain: domain)
}

private func updatePeers(from results: Set<NWBrowser.Result>) {
    for r in results {
        guard case let .service(name: serviceName, type: _, domain: _, interface: _) = r.endpoint else { continue }

        // Pull TXT record values if present.
        var txtDeviceId: String? = nil
        var txtDeviceName: String? = nil
        var txtEnabled: Bool? = nil
        var txtDeviceKind: LANDeviceKind? = nil
        var txtPairingRequired: Bool? = nil
        var txtSharesTimecode = false
        var txtAutomationDashboardID: String? = nil
        var txtAutomationClaim: AutomationRunnerClaim? = nil
        var txtAutomationFingerprint: String? = nil
        var txtAutomationsHeld = false

        switch r.metadata {
        case .bonjour(let bonjour):
            // In this SDK, the associated value is the TXT record itself.
            txtDeviceId = bonjour[LANKeys.deviceId]
            txtDeviceName = bonjour[LANKeys.deviceName]
            if let v = bonjour[LANKeys.enabled] {
                txtEnabled = (v == "1" || v.lowercased() == "true")
            }
            if let v = bonjour[LANKeys.pairing] {
                txtPairingRequired = (v == "1" || v.lowercased() == "true")
            }
            if let raw = bonjour[LANKeys.deviceKind] {
                txtDeviceKind = LANDeviceKind(rawValue: raw)
            }
            txtSharesTimecode = bonjour[LANKeys.timecode] == "1"
            txtAutomationDashboardID = bonjour[AutomationRunnerTXT.dashboardKey].flatMap { $0.isEmpty ? nil : $0 }
            txtAutomationClaim = AutomationRunnerTXT.decodeClaim(bonjour[AutomationRunnerTXT.claimKey])
            txtAutomationFingerprint = bonjour[AutomationRunnerTXT.fingerprintKey].flatMap { $0.isEmpty ? nil : $0 }
            txtAutomationsHeld = bonjour[AutomationRunnerTXT.heldKey] == "1"
        default:
            break
        }

        // Filter out self (this is why a single device can show "Peers: 1")
        if let txtDeviceId, txtDeviceId == self.deviceId {
            continue
        }

        // Fallback: some OS versions do not expose TXT metadata for browse results.
        // If we can't read deviceId, still avoid counting our own advertised service.
        if txtDeviceId == nil {
            // Our listener advertises with name = deviceName.
            if serviceName == self.deviceName {
                continue
            }
        }

        // If the advertiser is explicitly disabled, ignore it.
        if let txtEnabled, txtEnabled == false {
            continue
        }

        let peerRequiresPairing = txtPairingRequired == true

        // Resolve service -> host/port
        let conn = NWConnection(to: r.endpoint, using: .tcp)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                if let path = conn.currentPath,
                   let remote = path.remoteEndpoint,
                   case let .hostPort(host: host, port: port) = remote {

                    Task { @MainActor in
                        let peer = Peer(
                            endpointKey: "\(host):\(port)",
                            deviceId: txtDeviceId ?? serviceName,
                            deviceName: (txtDeviceName?.isEmpty == false ? txtDeviceName : serviceName),
                            deviceKind: txtDeviceKind,
                            requiresPairing: peerRequiresPairing,
                            host: host,
                            port: port,
                            lastSeen: Date(),
                            sharesTimecode: txtSharesTimecode,
                            automationDashboardID: txtAutomationDashboardID,
                            automationClaim: txtAutomationClaim,
                            automationFingerprint: txtAutomationFingerprint,
                            automationsHeld: txtAutomationsHeld,
                            serviceName: serviceName
                        )
                        self.mergePeer(peer)
                    }
                }
                conn.cancel()
            }
        }
        conn.start(queue: .global(qos: .userInitiated))
    }
}

/// Services Bonjour says left that it no longer lists on any network interface (a computer on
/// Wi-Fi and Ethernet that drops one is still here).
nonisolated static func departedServiceNames(removed: [String], remaining: [String]) -> Set<String> {
    Set(removed).subtracting(remaining)
}

/// Forgets the computers whose Bonjour service left, at once and in every view (the stale-peer
/// prune pauses while editing), with their tabs, presence and auth-failure flags.
func forgetPeers(departedServiceNames names: Set<String>) {
    guard !names.isEmpty else { return }
    let departed = Set(peers.filter { $0.serviceName.map(names.contains) == true }.map(\.endpointKey))
    guard !departed.isEmpty else { return }
    let cleanup = Self.applyingPeerRemoval(
        departedEndpointKeys: departed,
        peers: peers,
        peerManifests: peerManifests,
        peerSyncedManifests: peerSyncedManifests,
        peerPresence: peerPresence,
        authFailedPeerEndpointKeys: authFailedPeerEndpointKeys
    )
    peers = cleanup.peers
    peerManifests = cleanup.peerManifests
    peerSyncedManifests = cleanup.peerSyncedManifests
    peerPresence = cleanup.peerPresence
    setIfChanged(\.authFailedPeerEndpointKeys, cleanup.authFailedPeerEndpointKeys)
    rebuildSyncedRemoteManifests()
    rebuildRemoteTabs()
}

private func mergePeer(_ peer: Peer) {
    // Carry over trust saved by older builds under this peer's name rather than its deviceId.
    if let name = peer.deviceName {
        let migrated = DevicePairingStore.migratingLegacyNameKeyedEntry(
            toDeviceId: peer.deviceId,
            deviceName: name,
            deviceKind: peer.deviceKind,
            in: pairedDevices
        )
        if migrated != pairedDevices {
            pairedDevices = migrated
            DevicePairingStore.save(migrated, to: defaults)
        }
    }

    // Update or append
    if let idx = peers.firstIndex(where: { $0.endpointKey == peer.endpointKey }) {
        peers[idx] = peer
    } else {
        if peers.count < config.maxPeers {
            peers.append(peer)
        }
    }
    // New/updated peer — poll both endpoints so LAN and synced tabs appear quickly.
    guard pollingEnabled else { return }
    Task { [weak self] in
        await self?.pollPeersOnce()
        await self?.pollSyncedPeersOnce()
    }
}

// MARK: - Change-only writes

// `@Published` notifies on every assignment, even of an equal value (and `Set.remove` of a
// missing element still counts as a mutation). The dashboard root observes this service, so
// each no-op write from the 1 s polls re-rendered the whole app.
private func setIfChanged<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<LANSharedTabsService, T>, _ value: T) {
    if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
}

private func insertIfMissing(_ keyPath: ReferenceWritableKeyPath<LANSharedTabsService, Set<String>>, _ element: String) {
    if !self[keyPath: keyPath].contains(element) { self[keyPath: keyPath].insert(element) }
}

private func removeIfPresent(_ keyPath: ReferenceWritableKeyPath<LANSharedTabsService, Set<String>>, _ element: String) {
    if self[keyPath: keyPath].contains(element) { self[keyPath: keyPath].remove(element) }
}

// MARK: - Polling

private func pollPeersOnce() async {
    guard pollingEnabled else { return }
    guard !pollingOverrideDisabled else { return }
    // Snapshot peers to avoid main-thread mutation mid-loop
    let peersSnapshot = await MainActor.run { self.peers }

    // If polling was disabled while we awaited the snapshot, bail out.
    guard pollingEnabled else { return }

    await MainActor.run {
        guard self.pollingEnabled else { return }
        self.lastPollAt = Date()
        self.pollCount += 1

        let activeEndpointKeys = Set(peersSnapshot.map { $0.endpointKey })
        if !activeEndpointKeys.isEmpty {
            self.peerManifests = self.peerManifests.filter { activeEndpointKeys.contains($0.key) }
        }

        // Drop stale peers that haven’t been seen recently, along with their cached manifests
        // (mirror and synced), presence, and any auth-failure flag (so a different peer that
        // later reuses this same host:port endpointKey doesn't inherit a stale "Not authorized"
        // warning). Leaving synced manifests behind kept a gone host's groups "visible", so
        // joined tabs never orphaned. Pulled out into a pure function so this cleanup can be
        // tested directly without a live poll cycle.
        let cutoff = Date().addingTimeInterval(-self.config.peerStaleSeconds)
        let cleanup = Self.applyingStalePeerCleanup(
            peers: self.peers,
            peerManifests: self.peerManifests,
            peerSyncedManifests: self.peerSyncedManifests,
            peerPresence: self.peerPresence,
            authFailedPeerEndpointKeys: self.authFailedPeerEndpointKeys,
            cutoff: cutoff
        )
        self.setIfChanged(\.peers, cleanup.peers)
        self.peerManifests = cleanup.peerManifests
        self.setIfChanged(\.authFailedPeerEndpointKeys, cleanup.authFailedPeerEndpointKeys)
        if cleanup.removedAny {
            self.peerSyncedManifests = cleanup.peerSyncedManifests
            self.peerPresence = cleanup.peerPresence
            self.rebuildSyncedRemoteManifests()
        }

        if cleanup.removedAny || (!activeEndpointKeys.isEmpty && self.peerManifests.count < peersSnapshot.count) {
            self.rebuildRemoteTabs()
        }
    }

    var requests: [(key: String, request: URLRequest)] = []
    for p in peersSnapshot where !disabledPeerEndpointKeys.contains(p.endpointKey) {
        // Skip if port isn’t resolved yet
        guard let url = makePeerURL(host: p.host, port: p.port, path: "/sharedTabs") else { continue }
        requests.append((p.endpointKey, makePeerRequest(url: url)))
    }
    let fetched = await Self.fetchConcurrently(requests)

    for p in peersSnapshot {
        guard let result = fetched[p.endpointKey] else { continue }
        do {
            let (data, resp) = try result.get()
            let statusCode: Int = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if statusCode != 200 {
#if DEBUG
                if shouldLogPoll(for: p.endpointKey, isError: true) {
                    if let s = String(data: data, encoding: .utf8) {
                        let preview = String(s.prefix(220)).replacingOccurrences(of: "\n", with: " ")
                        print("🟥 LAN poll: \(p.endpointKey) /sharedTabs status=\(statusCode) preview: \(preview)")
                    } else {
                        print("🟥 LAN poll: \(p.endpointKey) /sharedTabs status=\(statusCode) received \(data.count) bytes")
                    }
                }
#endif
                await MainActor.run {
                    guard self.pollingEnabled else { return }
                    self.peerManifests.removeValue(forKey: p.endpointKey)
                    self.rebuildRemoteTabs()
                }
                continue
            }
            let manifests = try JSONDecoder().decode([LANSharedTabManifest].self, from: data)

#if DEBUG
            if shouldLogPoll(for: p.endpointKey, isError: false) {
                if manifests.isEmpty {
                    print("🟩 LAN poll: \(p.endpointKey) returned 0 manifests")
                } else {
                    let sample = manifests.prefix(3)
                    for m in sample {
                        let wStr = m.referenceCanvasWidth.map { String($0) } ?? "nil"
                        let hStr = m.referenceCanvasHeight.map { String($0) } ?? "nil"
                        print("🟩 LAN poll: \(p.endpointKey) device=\(m.deviceName) tab=\(m.tabName) shareId=\(m.shareId) ref=\(wStr)x\(hStr)")
                    }
                    let missing = manifests.filter { $0.referenceCanvasWidth == nil || $0.referenceCanvasHeight == nil }.count
                    if missing > 0 {
                        print("🟩 LAN poll: \(p.endpointKey) manifests missing ref canvas size: \(missing)/\(manifests.count)")
                    }
                }
            }
#endif

            await MainActor.run {
                guard self.pollingEnabled else { return }
                self.peerManifests[p.endpointKey] = manifests
                self.rebuildRemoteTabs()
            }
        } catch {
#if DEBUG
            if shouldLogPoll(for: p.endpointKey, isError: true) {
                print("🟥 LAN poll failed for \(p.endpointKey): \(error)")
            }
#endif
            await MainActor.run {
                guard self.pollingEnabled else { return }
                self.peerManifests.removeValue(forKey: p.endpointKey)
                self.rebuildRemoteTabs()
            }
        }
    }
}

private func pollSyncedPeersOnce() async {
    guard pollingEnabled else { return }
    guard !pollingOverrideDisabled else { return }
    let peersSnapshot = peers

    // Every peer's synced-tab list and presence at once (see fetchConcurrently).
    let syncedTabsPath = joinedSyncGroupIDs.isEmpty
        ? "/syncedTabs"
        : "/syncedTabs?joined=\(joinedSyncGroupIDs.joined(separator: ","))"
    var requests: [(key: String, request: URLRequest)] = []
    for p in peersSnapshot where !disabledPeerEndpointKeys.contains(p.endpointKey) {
        guard let url = makePeerURL(host: p.host, port: p.port, path: syncedTabsPath) else { continue }
        requests.append(("tabs " + p.endpointKey, makePeerRequest(url: url)))
        if let presenceURL = makePeerURL(host: p.host, port: p.port, path: "/syncedPresence") {
            requests.append(("presence " + p.endpointKey, makePeerRequest(url: presenceURL)))
        }
    }
    let fetched = await Self.fetchConcurrently(requests)
    guard pollingEnabled else { return }

    for p in peersSnapshot {
        guard let tabsResult = fetched["tabs " + p.endpointKey] else { continue }

        let manifests: [SyncedTabManifest]
        var remoteLiveSubscribers: [String: Set<String>] = [:]
        do {
            let (data, resp) = try tabsResult.get()
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            guard status == 200 else {
                peerSyncedManifests.removeValue(forKey: p.endpointKey)
                peerPresence.removeValue(forKey: p.endpointKey)
                rebuildSyncedRemoteManifests()
                continue
            }
            if let wrapped = try? JSONDecoder().decode(SyncedTabsResponse.self, from: data) {
                manifests = wrapped.manifests
                remoteLiveSubscribers = wrapped.liveSubscribersByGroupID ?? [:]
                noteAutomatedButtons(wrapped.automatedButtonIDsByGroupID ?? [:], from: p.deviceId)
            } else {
                manifests = try JSONDecoder().decode([SyncedTabManifest].self, from: data)
            }
        } catch {
            peerSyncedManifests.removeValue(forKey: p.endpointKey)
            peerPresence.removeValue(forKey: p.endpointKey)
            rebuildSyncedRemoteManifests()
            continue
        }

        guard pollingEnabled else { return }
        peerSyncedManifests[p.endpointKey] = manifests
        rebuildSyncedRemoteManifests()

        // Adopt the host's live-subscriber report for any group we've joined — this is how a
        // subscriber device (not just the host) sees an accurate "who's here" list, since the
        // host is the only device that can actually observe inbound /syncedTabs polls.
        for (groupID, deviceIDs) in remoteLiveSubscribers where joinedSyncGroupIDs.contains(groupID) {
            liveSubscribersByGroupID[groupID] = deviceIDs
        }

        // Best-effort presence poll (separate endpoint, fails silently for peers without
        // support). Also serves as the auth-failure heartbeat for this peer: it's the only
        // gated route hit unconditionally on every fixed-interval poll cycle (not just when
        // local edits happen), so its status code is what drives authFailedPeerEndpointKeys /
        // hasAuthFailedSyncedTab now that /sharedTabs is intentionally un-gated (see
        // authFailureState's doc comment).
        if let presenceResult = fetched["presence " + p.endpointKey] {
            if let (presenceData, presenceResp) = try? presenceResult.get() {
                let presenceStatus = (presenceResp as? HTTPURLResponse)?.statusCode ?? -1
                switch Self.authFailureState(forPresencePollStatusCode: presenceStatus) {
                case true:
                    insertIfMissing(\.authFailedPeerEndpointKeys, p.endpointKey)
                case false:
                    removeIfPresent(\.authFailedPeerEndpointKeys, p.endpointKey)
                case nil:
                    break
                }
                if presenceStatus == 200, let payload = try? JSONDecoder().decode(SyncedPresencePayload.self, from: presenceData) {
                    if peerPresence[p.endpointKey] != payload { peerPresence[p.endpointKey] = payload }
                } else if peerPresence[p.endpointKey] != nil {
                    peerPresence.removeValue(forKey: p.endpointKey)
                }
            } else if peerPresence[p.endpointKey] != nil {
                peerPresence.removeValue(forKey: p.endpointKey)
            }
        }

        // Fallback resync: if this peer has a newer revision for a group we already hold
        // (either as host or as a joiner), fetch the full snapshot and queue it for DashboardRootView to apply.
        for m in manifests {
            guard localSyncedGroupIDs.contains(m.groupID) || joinedSyncGroupIDs.contains(m.groupID) else { continue }
            guard !uncomparedSyncGroupIDs.contains(m.groupID) else { continue }
            let localVersion = localSyncedSnapshotsByGroupID[m.groupID]?.version
            guard localVersion == nil || m.version > localVersion! else { continue }

            guard let snapshotURL = makePeerURL(host: p.host, port: p.port, path: "/syncedTab/\(m.groupID)") else { continue }
            let snapshotReq = makePeerRequest(url: snapshotURL)
            guard let (snapData, snapResp) = try? await URLSession.shared.data(for: snapshotReq),
                  (snapResp as? HTTPURLResponse)?.statusCode == 200,
                  let snapshot = try? JSONDecoder().decode(SyncedTabSnapshot.self, from: snapData)
            else { continue }

            guard pollingEnabled else { return }
            localSyncedSnapshotsByGroupID[m.groupID] = snapshot
            pendingSyncedSnapshots.append(snapshot)
        }
    }

    updateJoinedGroups(visible: Set(peerSyncedManifests.values.flatMap { $0.map(\.groupID) }))
}

/// Notes which joined groups a poll found on the network, and signals the ones that are back.
///
/// Orphan detection: if a joined group disappears from all peers for enough consecutive polls,
/// mark orphaned. Groups just resumed from an autosaved document (unverifiedSyncGroupIDs) use a
/// much shorter threshold (~2 polls) since their displayed content hasn't been confirmed live
/// since the app restarted — a genuinely-gone host should surface the orphan banner quickly
/// instead of leaving stale content on screen under a "still synced" icon.
func updateJoinedGroups(visible: Set<String>) {
    for groupID in joinedSyncGroupIDs {
        if visible.contains(groupID) {
            consecutiveGroupMisses[groupID] = 0
            removeIfPresent(\.orphanedSyncGroupIDs, groupID)
            removeIfPresent(\.unverifiedSyncGroupIDs, groupID)
            if uncomparedSyncGroupIDs.contains(groupID) {
                // The host is back, or seen for the first time since the tab was opened. Either
                // side may have changed meanwhile: DashboardRootView compares the versions.
                insertIfMissing(\.reconnectedSyncGroupIDs, groupID)
            }
        } else {
            let misses = (consecutiveGroupMisses[groupID] ?? 0) + 1
            consecutiveGroupMisses[groupID] = misses
            removeIfPresent(\.reconnectedSyncGroupIDs, groupID)
            let missThreshold = unverifiedSyncGroupIDs.contains(groupID) ? 2 : 8
            if misses >= missThreshold {
                insertIfMissing(\.orphanedSyncGroupIDs, groupID)
                insertIfMissing(\.uncomparedSyncGroupIDs, groupID)
                removeIfPresent(\.unverifiedSyncGroupIDs, groupID)
            }
        }
    }
}

private func pollLinkedVariablesOnce() async {
    guard backgroundPollingAllowed else { return }
    let availableIDs = Set(peers.map(\.deviceId))
    for entry in LinkedDeviceVariableStore.shared.entries where !availableIDs.contains(entry.deviceID) {
        LinkedDeviceVariableStore.shared.disconnected(deviceID: entry.deviceID)
    }
    let peersSnapshot = peers
    var requests: [(key: String, request: URLRequest)] = []
    for peer in peersSnapshot {
        guard !disabledPeerEndpointKeys.contains(peer.endpointKey),
              let pair = pairedDevices[peer.deviceId], pair.isEnabled, pair.sharesVariables,
              let url = makePeerURL(host: peer.host, port: peer.port, path: "/linkedVariables/v1") else { continue }
        requests.append((peer.endpointKey, makePeerRequest(url: url)))
    }
    let fetched = await Self.fetchConcurrently(requests)
    guard backgroundPollingAllowed else { return }
    for peer in peersSnapshot {
        guard !disabledPeerEndpointKeys.contains(peer.endpointKey),
              let pair = pairedDevices[peer.deviceId], pair.isEnabled, pair.sharesVariables else {
            LinkedDeviceVariableStore.shared.clear(deviceID: peer.deviceId)
            continue
        }
        guard let result = fetched[peer.endpointKey] else { continue }
        do {
            let (data, response) = try result.get()
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200:
                guard data.count <= 2_000_000,
                      let values = try? JSONDecoder().decode([LinkedDeviceVariable].self, from: data),
                      values.count <= 2_000 else {
                    LinkedDeviceVariableStore.shared.disconnected(deviceID: peer.deviceId)
                    continue
                }
                LinkedDeviceVariableStore.shared.receive(values, deviceID: peer.deviceId, deviceName: peer.deviceName ?? pair.deviceName)
            case 401, 403, 404:
                LinkedDeviceVariableStore.shared.clear(deviceID: peer.deviceId)
            default:
                LinkedDeviceVariableStore.shared.disconnected(deviceID: peer.deviceId)
            }
        } catch {
            LinkedDeviceVariableStore.shared.disconnected(deviceID: peer.deviceId)
        }
    }
}

/// Adopts newer battery-name setups from paired computers. A peer running an older Relay
/// answers 404 and is skipped.
private func pollBatteryNamesOnce() async {
    guard backgroundPollingAllowed else { return }
    let now = Date()
    if let last = lastBatteryNamesPollAt, now.timeIntervalSince(last) < 5 { return }
    lastBatteryNamesPollAt = now
    let service = ConsoleBatteryNameService.shared
    var polled = Set<String>()
    let peersSnapshot = peers
    var requests: [(key: String, request: URLRequest)] = []
    for peer in peersSnapshot {
        guard !disabledPeerEndpointKeys.contains(peer.endpointKey),
              let pair = pairedDevices[peer.deviceId], pair.isEnabled,
              let url = makePeerURL(host: peer.host, port: peer.port, path: "/batteryNames/v1") else { continue }
        requests.append((peer.endpointKey, makePeerRequest(url: url)))
    }
    let fetched = await Self.fetchConcurrently(requests)
    for peer in peersSnapshot {
        guard let result = fetched[peer.endpointKey],
              let pair = pairedDevices[peer.deviceId], pair.isEnabled else { continue }
        polled.insert(peer.deviceId)
        let name = peer.deviceName ?? pair.deviceName
        guard let (data, response) = try? result.get(),
              backgroundPollingAllowed else {
            service.notePeerSharing(peerID: peer.deviceId, name: name, sharing: nil)
            continue
        }
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200:
            guard data.count <= 1_000_000,
                  let shares = try? JSONDecoder().decode([ConsoleBatteryNameShare].self, from: data),
                  shares.count <= 200 else { continue }
            service.notePeerSharing(peerID: peer.deviceId, name: name, sharing: true)
            service.receiveShared(shares)
        case 404:
            // Relay before battery names doesn't know this request.
            service.notePeerSharing(peerID: peer.deviceId, name: name, sharing: false,
                                    reason: "runs an older Relay; update it there")
        case 401, 403:
            service.notePeerSharing(peerID: peer.deviceId, name: name, sharing: false,
                                    reason: "has Relay sharing off, or isn\u{2019}t linked with this computer")
        default:
            service.notePeerSharing(peerID: peer.deviceId, name: name, sharing: nil)
        }
    }
    service.keepPeers(polled)
}

/// Checks each linked computer on the network (`GET /peer/v1`) at most every 5 s.
private func pollPeerHealthOnce() async {
    guard backgroundPollingAllowed else { return }
    var requests: [String: URLRequest] = [:]
    for peer in peers where requests[peer.deviceId] == nil {
        guard DevicePairingStore.isAuthorized(deviceId: peer.deviceId, in: pairedDevices),
              let url = makePeerURL(host: peer.host, port: peer.port, path: "/peer/v1") else { continue }
        requests[peer.deviceId] = makePeerRequest(url: url)
    }
    // All at once: the slowest computer sets the pace, not the sum of them.
    let answers = await withTaskGroup(of: (String, Int?, Data?).self) { group in
        for (deviceId, request) in requests {
            group.addTask {
                let result = try? await URLSession.shared.data(for: request)
                return (deviceId, (result?.1 as? HTTPURLResponse)?.statusCode, result?.0)
            }
        }
        var collected: [(String, Int?, Data?)] = []
        for await answer in group { collected.append(answer) }
        return collected
    }
    guard backgroundPollingAllowed else { return }
    for (deviceId, statusCode, body) in answers {
        // Skip computers unlinked while the check was in flight.
        guard DevicePairingStore.isAuthorized(deviceId: deviceId, in: pairedDevices) else { continue }
        let health = PeerHealth.from(statusCode: statusCode, body: body)
        if peerHealth[deviceId] != health { peerHealth[deviceId] = health }
    }
    // Linked computers that left the network (or were unlinked) have no current status.
    let stale = peerHealth.keys.filter { requests[$0] == nil || !DevicePairingStore.isAuthorized(deviceId: $0, in: pairedDevices) }
    for key in stale { peerHealth.removeValue(forKey: key) }
}

private func pollSyncedVariablesOnce() async {
    guard backgroundPollingAllowed else { return }
    let manifests = joinedSyncedManifests.filter { joinedSyncGroupIDs.contains($0.groupID) }
    var requests: [(key: String, request: URLRequest)] = []
    for manifest in manifests {
        guard let peer = peers.first(where: { $0.deviceId == manifest.deviceID && !disabledPeerEndpointKeys.contains($0.endpointKey) }),
              let baseURL = makePeerURL(host: peer.host, port: peer.port, path: "/syncedVariables/v1"),
              var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { continue }
        components.queryItems = [URLQueryItem(name: "groupID", value: manifest.groupID)]
        guard let url = components.url else { continue }
        requests.append((manifest.groupID, makePeerRequest(url: url)))
    }
    let fetched = await Self.fetchConcurrently(requests)
    guard backgroundPollingAllowed else { return }
    for manifest in manifests {
        guard peers.contains(where: { $0.deviceId == manifest.deviceID && !disabledPeerEndpointKeys.contains($0.endpointKey) }) else {
            SyncedTabVariableStore.shared.disconnected(groupID: manifest.groupID)
            continue
        }
        guard let result = fetched[manifest.groupID] else { continue }
        do {
            let (data, response) = try result.get()
            switch (response as? HTTPURLResponse)?.statusCode {
            case 200:
                guard data.count <= 1_000_000,
                      let values = try? JSONDecoder().decode([LinkedDeviceVariable].self, from: data),
                      values.count <= 500 else {
                    SyncedTabVariableStore.shared.disconnected(groupID: manifest.groupID)
                    continue
                }
                SyncedTabVariableStore.shared.receive(values, groupID: manifest.groupID, tabName: manifest.tabName, deviceName: manifest.deviceName)
            case 401, 403, 404:
                SyncedTabVariableStore.shared.clear(groupID: manifest.groupID)
            default:
                SyncedTabVariableStore.shared.disconnected(groupID: manifest.groupID)
            }
        } catch {
            SyncedTabVariableStore.shared.disconnected(groupID: manifest.groupID)
        }
    }
}

private func shouldLogPoll(for endpointKey: String, isError: Bool) -> Bool {
    guard debugLoggingEnabled else { return false }
    let key = endpointKey + (isError ? "|err" : "|ok")
    let now = Date()
    if let last = lastPollLogAtByKey[key], now.timeIntervalSince(last) < pollLogIntervalSeconds {
        return false
    }
    lastPollLogAtByKey[key] = now
    return true
}

// MARK: - Peer Networking Helper

private func makePeerURL(host: NWEndpoint.Host, port: NWEndpoint.Port, path: String) -> URL? {
    var hostString = String(describing: host)

    // If the host is IPv6, it must be wrapped in brackets for a valid URL.
    if hostString.contains(":") && !hostString.hasPrefix("[") {
        hostString = "[\(hostString)]"
    }

    // Ensure path begins with '/'
    let normalizedPath = path.hasPrefix("/") ? path : "/" + path
    return URL(string: "http://\(hostString):\(port)\(normalizedPath)")
}

nonisolated static func signingTarget(for url: URL) -> String {
    guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.path }
    return c.percentEncodedPath + (c.percentEncodedQuery.map { "?\($0)" } ?? "")
}

/// Finds which discovered peer a request URL targets, so the right pairing secret is used.
private func peerDeviceId(for url: URL) -> String? {
    guard let host = url.host, let port = url.port else { return nil }
    let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    return peers.first { String(describing: $0.host) == bare && Int($0.port.rawValue) == port }?.deviceId
}

/// Sends every request at once and returns each answer under its key. A computer that's
/// asleep or unplugged costs its own timeout alongside the others, instead of holding up every
/// computer polled after it.
///
/// Keep the key a plain `String` and build `result` before returning it. With a generic key and
/// `return (key, .success(try await …))`, Swift 6.4's optimizer left the key unset whenever a
/// computer answered: Release builds lost the answer or crashed (2.3.0 and 2.3.1), while Debug
/// builds, and tests calling the generic version, worked.
nonisolated static func fetchConcurrently(
    _ requests: [(key: String, request: URLRequest)],
    session: URLSession = .shared
) async -> [String: Result<(Data, URLResponse), Error>] {
    await withTaskGroup(of: (String, Result<(Data, URLResponse), Error>).self) { group in
        for (key, request) in requests {
            group.addTask {
                let result: Result<(Data, URLResponse), Error>
                do {
                    let answer = try await session.data(for: request)
                    result = .success(answer)
                } catch {
                    result = .failure(error)
                }
                return (key, result)
            }
        }
        var results: [String: Result<(Data, URLResponse), Error>] = [:]
        for await (key, result) in group {
            results[key] = result
        }
        return results
    }
}

private func makePeerRequest(
    url: URL,
    method: String = "GET",
    body: Data? = nil,
    contentType: String? = nil
) -> URLRequest {
    var req = URLRequest(url: url)
    req.httpMethod = method
    req.httpBody = body
    // With the 60 s default a single sleeping or unplugged peer stalled a whole poll pass for
    // a minute. Passes now ask every peer at once (fetchConcurrently), so this caps the pass.
    req.timeoutInterval = (method == "GET") ? 5 : 20
    if let contentType {
        req.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }

    // Identify ourselves so the peer can check our deviceId against its trusted device list.
    req.setValue(deviceId, forHTTPHeaderField: "X-Relay-Device-Id")

    if let peerId = peerDeviceId(for: url), let secret = pairingSecretStore.secret(for: peerId) {
        let timestamp = Int(Date().timeIntervalSince1970)
        let nonce = UUID().uuidString
        let target = Self.signingTarget(for: url)
        let sig = LANRequestSigner.signature(secret: secret, method: method, target: target,
                                             timestamp: timestamp, nonce: nonce, body: body ?? Data())
        req.setValue(String(timestamp), forHTTPHeaderField: "X-Relay-Timestamp")
        req.setValue(nonce, forHTTPHeaderField: "X-Relay-Nonce")
        req.setValue(sig, forHTTPHeaderField: "X-Relay-Signature")
    }

    // Older Relay hosts do not understand per-device trust headers. Retain the legacy
    // shared-code headers when the user has configured a code for mixed-version networks.
    if let code = defaults.string(forKey: "lan_pairing_code"), !code.isEmpty {
        req.setValue(code, forHTTPHeaderField: "X-Relay-Pairing")
        req.setValue(code, forHTTPHeaderField: "X-Prodlink-Pairing")
        req.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization")
    }

    return req
}

private func rebuildRemoteTabs() {
    let chosen = Self.chooseRemoteTabs(peerManifests: peerManifests, disabled: disabledPeerEndpointKeys, dismissed: dismissed)
    shareIdOwnerEndpointKey = chosen.owners
    setIfChanged(\.remoteTabs, chosen.tabs)
}

/// The other computers' tabs to list, and which address to ask for each. One entry per tab: a
/// computer heard at two addresses, or answering again, lists its tabs once (the newest wins).
nonisolated static func chooseRemoteTabs(
    peerManifests: [String: [LANSharedTabManifest]], disabled: Set<String>, dismissed: [String: String]
) -> (tabs: [LANSharedTabManifest], owners: [String: String]) {
    var bestByKey: [String: (manifest: LANSharedTabManifest, endpointKey: String)] = [:]
    // In a fixed order, so two copies heard at the same moment always settle the same way.
    for endpointKey in peerManifests.keys.sorted() where !disabled.contains(endpointKey) {
        for m in peerManifests[endpointKey] ?? [] {
            // Hidden only while it's the version that was dismissed.
            if let h = dismissed[m.shareId], h == m.hash { continue }
            // By the tab's own id: two tabs can share a name.
            let key = "\(m.deviceId)|\(m.shareId)"
            if let existing = bestByKey[key], m.updatedAt < existing.manifest.updatedAt { continue }
            bestByKey[key] = (m, endpointKey)
        }
    }
    var owners: [String: String] = [:]
    for entry in bestByKey.values { owners[entry.manifest.shareId] = entry.endpointKey }
    let tabs = bestByKey.values.map(\.manifest).sorted {
        if $0.deviceName != $1.deviceName { return $0.deviceName < $1.deviceName }
        if $0.tabName != $1.tabName { return $0.tabName < $1.tabName }
        return $0.shareId < $1.shareId
    }
    return (tabs, owners)
}

private func rebuildSyncedRemoteManifests() {
    // Flatten all peer-advertised synced-tab manifests, keeping the newest version per groupID.
    // ownerByGroupID is populated for ALL remote groups (including already-joined ones) so that
    // peerBaseURL(for:) can resolve the host URL for file proxy fetches.
    var bestByGroupID: [String: SyncedTabManifest] = [:]
    var ownerByGroupID: [String: String] = [:]

    for (endpointKey, list) in peerSyncedManifests {
        if disabledPeerEndpointKeys.contains(endpointKey) { continue }
        for m in list {
            if localSyncedGroupIDs.contains(m.groupID) { continue }
            if m.deviceID == deviceId { continue }  // never show our own tabs as joinable
            if let existing = bestByGroupID[m.groupID] {
                if m.version > existing.version {
                    bestByGroupID[m.groupID] = m
                    ownerByGroupID[m.groupID] = endpointKey
                }
            } else {
                bestByGroupID[m.groupID] = m
                ownerByGroupID[m.groupID] = endpointKey
            }
        }
    }

    syncedGroupOwnerEndpointKey = ownerByGroupID

    // Track what version the host is advertising for each joined group (for missed-push detection).
    var joinedPeerVersions: [String: SyncedTabVersion] = [:]
    for (_, list) in peerSyncedManifests {
        for m in list {
            guard joinedSyncGroupIDs.contains(m.groupID) else { continue }
            if let existing = joinedPeerVersions[m.groupID] {
                if m.version > existing { joinedPeerVersions[m.groupID] = m.version }
            } else {
                joinedPeerVersions[m.groupID] = m.version
            }
        }
    }
    setIfChanged(\.peerVersionsForJoinedGroups, joinedPeerVersions)

    // Exclude already-joined groups from the "available to join" list — EXCEPT orphaned ones,
    // which should reappear in the sync button so the user can reconnect.
    var all = Array(bestByGroupID.values.filter {
        !joinedSyncGroupIDs.contains($0.groupID) || orphanedSyncGroupIDs.contains($0.groupID)
    })
    all.sort {
        if $0.deviceName != $1.deviceName { return $0.deviceName < $1.deviceName }
        return $0.tabName < $1.tabName
    }
    setIfChanged(\.syncedRemoteManifests, all)
}


// MARK: - Exported Tab JSON Helpers

/// Best-effort extraction of a reference canvas size from the exported tab JSON.
/// This allows LAN manifests to advertise the same coordinate space the tab was authored/exported with,
/// preventing mirror clipping when the peer's window/screen size differs.
private static func extractReferenceCanvasSize(from exportedTabJSON: Data) -> CGSize? {
    // We intentionally use JSONSerialization to avoid depending on DashboardTab types.
    guard
        let obj = try? JSONSerialization.jsonObject(with: exportedTabJSON, options: []),
        let dict = obj as? [String: Any]
    else {
        return nil
    }

    func cgSizeFrom(width: Any?, height: Any?) -> CGSize? {
        let w = (width as? NSNumber)?.doubleValue ?? (width as? Double) ?? (width as? Int).map(Double.init)
        let h = (height as? NSNumber)?.doubleValue ?? (height as? Double) ?? (height as? Int).map(Double.init)
        guard let w, let h, w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    // 1) Direct numeric fields
    if let s = cgSizeFrom(width: dict["referenceCanvasWidth"], height: dict["referenceCanvasHeight"]) { return s }
    if let s = cgSizeFrom(width: dict["canvasWidth"], height: dict["canvasHeight"]) { return s }

    // 2) Nested objects like { referenceCanvasSize: { width, height } }
    if let rc = dict["referenceCanvasSize"] as? [String: Any] {
        if let s = cgSizeFrom(width: rc["width"], height: rc["height"]) { return s }
    }
    if let cs = dict["canvasSize"] as? [String: Any] {
        if let s = cgSizeFrom(width: cs["width"], height: cs["height"]) { return s }
    }

    // 3) Some encoders may store as an array [w, h]
    if let arr = dict["referenceCanvasSize"] as? [Any], arr.count >= 2 {
        if let s = cgSizeFrom(width: arr[0], height: arr[1]) { return s }
    }
    if let arr = dict["canvasSize"] as? [Any], arr.count >= 2 {
        if let s = cgSizeFrom(width: arr[0], height: arr[1]) { return s }
    }

    return nil
}

// MARK: - Hash helper

private static func sha256Hex(_ data: Data) -> String {
    #if canImport(CryptoKit)
    let digest = SHA256.hash(data: data)
    return digest.map { String(format: "%02x", $0) }.joined()
    #else
    return data.base64EncodedString()
    #endif
}

// MARK: - Auth-failure classification

/// Classifies a /syncedPresence poll's response status for auth-failure purposes. This is
/// the only route still gated by isAuthorized() that's hit on every fixed-interval poll cycle
/// for a peer with joined synced groups (see pollSyncedPeersOnce), which makes it the right
/// signal for detecting a host-side trust revocation independent of local activity -- unlike
/// the routes /syncedTab/{groupID} and /syncedTab/push, which only fire when there's actually
/// something to fetch or push.
///
/// Returns true if the peer is rejecting us (401/403), false if it accepts us (200, or 204
/// meaning "authorized but nothing to report"), or nil if inconclusive (any other status, or
/// the request didn't complete) -- callers should leave authFailedPeerEndpointKeys unchanged
/// on nil, so a transient network blip doesn't flip the "Not authorized" warning on and off.
static func authFailureState(forPresencePollStatusCode statusCode: Int) -> Bool? {
    if statusCode == 401 || statusCode == 403 { return true }
    if statusCode == 200 || statusCode == 204 { return false }
    return nil
}

// MARK: - Stale-peer cleanup

/// Computes updated peers/peerManifests/authFailedPeerEndpointKeys after dropping any peer
/// not seen since `cutoff`. Pure and side-effect-free so pollPeersOnce()'s stale-peer cleanup
/// -- removing a stale peer, its cached manifest, and its auth-failure flag together -- can be
/// tested directly without needing a live polling cycle.
static func applyingStalePeerCleanup(
    peers: [Peer],
    peerManifests: [String: [LANSharedTabManifest]],
    peerSyncedManifests: [String: [SyncedTabManifest]] = [:],
    peerPresence: [String: SyncedPresencePayload] = [:],
    authFailedPeerEndpointKeys: Set<String>,
    cutoff: Date
) -> (
    peers: [Peer],
    peerManifests: [String: [LANSharedTabManifest]],
    peerSyncedManifests: [String: [SyncedTabManifest]],
    peerPresence: [String: SyncedPresencePayload],
    authFailedPeerEndpointKeys: Set<String>,
    removedAny: Bool
) {
    let stale = peers.filter { $0.lastSeen < cutoff }
    guard !stale.isEmpty else {
        return (peers, peerManifests, peerSyncedManifests, peerPresence, authFailedPeerEndpointKeys, false)
    }
    let removed = applyingPeerRemoval(
        departedEndpointKeys: Set(stale.map(\.endpointKey)),
        peers: peers,
        peerManifests: peerManifests,
        peerSyncedManifests: peerSyncedManifests,
        peerPresence: peerPresence,
        authFailedPeerEndpointKeys: authFailedPeerEndpointKeys
    )
    return (removed.peers, removed.peerManifests, removed.peerSyncedManifests, removed.peerPresence,
            removed.authFailedPeerEndpointKeys, true)
}

/// Drops these computers with their cached manifests (mirror and synced), presence and
/// auth-failure flags. Pure, so it can be tested without a network.
static func applyingPeerRemoval(
    departedEndpointKeys: Set<String>,
    peers: [Peer],
    peerManifests: [String: [LANSharedTabManifest]],
    peerSyncedManifests: [String: [SyncedTabManifest]],
    peerPresence: [String: SyncedPresencePayload],
    authFailedPeerEndpointKeys: Set<String>
) -> (
    peers: [Peer],
    peerManifests: [String: [LANSharedTabManifest]],
    peerSyncedManifests: [String: [SyncedTabManifest]],
    peerPresence: [String: SyncedPresencePayload],
    authFailedPeerEndpointKeys: Set<String>
) {
    let stale = peers.filter { departedEndpointKeys.contains($0.endpointKey) }
    var newPeers = peers
    newPeers.removeAll { departedEndpointKeys.contains($0.endpointKey) }

    var newManifests = peerManifests
    var newSyncedManifests = peerSyncedManifests
    var newPresence = peerPresence
    var newAuthFailed = authFailedPeerEndpointKeys
    for dead in stale {
        newManifests.removeValue(forKey: dead.endpointKey)
        newSyncedManifests.removeValue(forKey: dead.endpointKey)
        newPresence.removeValue(forKey: dead.endpointKey)
        newAuthFailed.remove(dead.endpointKey)
    }

    return (newPeers, newManifests, newSyncedManifests, newPresence, newAuthFailed)
}

    // MARK: - Device Kind Helper

    private static var currentDeviceKind: LANDeviceKind {
        #if os(iOS)
        switch UIDevice.current.userInterfaceIdiom {
        case .phone: return .iphone
        case .pad: return .ipad
        default: return .unknown
        }
        #elseif os(macOS)
        // Heuristic: if the device name contains "MacBook", treat as laptop
        let name = Host.current().localizedName?.lowercased() ?? ""
        if name.contains("macbook") { return .macbook }
        return .mac
        #else
        return .unknown
        #endif
    }
}

// MARK: - URLRequest Helper

private extension URLRequest {
    func withJSONBody(_ body: Data, method: String) -> URLRequest {
        var req = self
        req.httpMethod = method
        req.httpBody = body
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return req
    }
}

// MARK: - Timecode over the Relay link

extension LANSharedTabsService: LinkTimecodeLink {
    /// Paired, enabled devices advertising timecode, for the Timecode tile's source picker.
    func publishTimecodeSources() {
        guard LinkTimecodeHub.shared.link === self else { return }
        var seen: Set<String> = []
        let sources = peers
            .filter { $0.sharesTimecode && pairedDevices[$0.deviceId]?.isEnabled == true }
            .compactMap { peer -> LinkTimecodeSourceInfo? in
                guard seen.insert(peer.deviceId).inserted else { return nil }
                let name = peer.deviceName ?? pairedDevices[peer.deviceId]?.deviceName ?? "Relay device"
                return LinkTimecodeSourceInfo(deviceID: peer.deviceId, name: name)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        LinkTimecodeHub.shared.updateAvailableSources(sources)
    }

    func subscribeToTimecode(deviceID: String) async -> LinkTimecodeSubscription? {
        guard let peer = peers.first(where: { $0.deviceId == deviceID && $0.sharesTimecode
                                              && !disabledPeerEndpointKeys.contains($0.endpointKey) }),
              pairedDevices[deviceID]?.isEnabled == true,
              let secret = pairingSecretStore.secret(for: deviceID),
              let url = makePeerURL(host: peer.host, port: peer.port, path: "/timecode/subscribe") else { return nil }
        var request = makePeerRequest(url: url, method: "POST", body: Data(), contentType: "application/json")
        request.timeoutInterval = 5
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let reply = try? JSONDecoder().decode(LinkTimecodeSubscribeResponse.self, from: data),
              let sessionID = UInt64(reply.sessionID),
              let nonce = Data(base64Encoded: reply.nonce),
              let port = NWEndpoint.Port(rawValue: reply.port) else { return nil }
        return LinkTimecodeSubscription(
            host: peer.host,
            port: port,
            sessionID: sessionID,
            key: LinkTimecodeCodec.sessionKey(pairingSecret: secret, nonce: nonce)
        )
    }

    func timecodeSharingChanged() {
        updateServerState()
    }
}
