//
//  LinkTimecodeHub.swift
//  Relay
//
//  Ties timecode sharing to the Relay link: which input this device shares, which paired
//  devices are sharing, and one following channel per source device for Timecode tiles.
//

import Foundation
import Network
import CryptoKit
import Combine

/// Which input this device shares over the Relay link.
nonisolated enum TimecodeShareSelection: Equatable, Hashable, Sendable {
    case off
    /// Every MIDI source, merged (the Timecode tile's Automatic).
    case automaticMIDI
    case midi(Int32)
    /// LTC on an audio input (macOS).
    case ltc(LTCInputRef)

    init(storedValue: String?) {
        switch storedValue {
        case "auto": self = .automaticMIDI
        case let value? where value.hasPrefix("midi:"):
            if let id = Int32(value.dropFirst("midi:".count)) { self = .midi(id) } else { self = .off }
        case let value? where value.hasPrefix("ltc:"):
            if let ref = LTCInputRef(storedValue: value) { self = .ltc(ref) } else { self = .off }
        default: self = .off
        }
    }

    var storedValue: String {
        switch self {
        case .off: return "off"
        case .automaticMIDI: return "auto"
        case .midi(let id): return "midi:\(id)"
        case .ltc(let ref): return ref.storedValue
        }
    }

    var isMIDI: Bool {
        switch self {
        case .automaticMIDI, .midi: return true
        case .off, .ltc: return false
        }
    }

    /// True when MIDI packets from `sourceID` feed the shared anchor.
    func includes(sourceID: Int32?) -> Bool {
        switch self {
        case .off, .ltc: return false
        case .automaticMIDI: return true
        case .midi(let id): return sourceID == id
        }
    }
}

/// One channel of one audio input carrying LTC. Two refs are the same input when the device
/// and channel match; the name is only for display.
nonisolated struct LTCInputRef: Hashable, Sendable {
    var deviceUID: String
    /// Zero-based.
    var channel: Int
    var deviceName: String?

    init(deviceUID: String, channel: Int, deviceName: String? = nil) {
        self.deviceUID = deviceUID
        self.channel = max(0, channel)
        self.deviceName = deviceName
    }

    /// `ltc:<channel>:<device UID>` (the UID may contain colons).
    init?(storedValue: String) {
        let parts = storedValue.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "ltc", let channel = Int(parts[1]), channel >= 0, !parts[2].isEmpty else { return nil }
        self.init(deviceUID: String(parts[2]), channel: channel)
    }

    var storedValue: String { "ltc:\(channel):\(deviceUID)" }

    var displayName: String { "\(deviceName ?? "Audio input") · Ch \(channel + 1)" }

    static func == (lhs: LTCInputRef, rhs: LTCInputRef) -> Bool {
        lhs.deviceUID == rhs.deviceUID && lhs.channel == rhs.channel
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(deviceUID)
        hasher.combine(channel)
    }
}

/// A non-MIDI input feeding the shared anchor (an LTC capture).
protocol TimecodeShareInput: AnyObject, Sendable {
    /// Called from the share source's queue.
    func shareAnchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool)
    func stopSharing()
}

/// Opens an LTC input for sharing; `onEvent` runs when it starts, jumps, changes rate or stops.
typealias LTCShareOpener = (_ ref: LTCInputRef, _ onEvent: @escaping @Sendable () -> Void) -> TimecodeShareInput?

/// The share source's anchor provider, switchable between inputs while sharing.
nonisolated private final class ShareAnchorFeed: @unchecked Sendable {
    private let lock = NSLock()
    private var provider: LinkTimecodeSource.AnchorProvider?

    func set(_ provider: LinkTimecodeSource.AnchorProvider?) {
        lock.lock()
        self.provider = provider
        lock.unlock()
    }

    func anchor(nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool) {
        lock.lock()
        let provider = self.provider
        lock.unlock()
        return provider?(nowNs) ?? (nil, false)
    }
}

/// A subscription the link negotiated: where to send pings and the key to sign them with.
nonisolated struct LinkTimecodeSubscription: Sendable {
    var host: NWEndpoint.Host
    var port: NWEndpoint.Port
    var sessionID: UInt64
    var key: SymmetricKey
}

/// A paired device that is sharing timecode.
struct LinkTimecodeSourceInfo: Identifiable, Equatable, Hashable {
    var id: String { deviceID }
    let deviceID: String
    let name: String
}

/// What the hub needs from the Relay link (`LANSharedTabsService`).
protocol LinkTimecodeLink: AnyObject {
    /// Signed `POST /timecode/subscribe` to a paired device. Never starts pairing.
    func subscribeToTimecode(deviceID: String) async -> LinkTimecodeSubscription?
    /// This device started or stopped sharing: refresh the Bonjour advertisement.
    func timecodeSharingChanged()
}

final class LinkTimecodeHub: ObservableObject {
    static let shared = LinkTimecodeHub()
    static let shareDefaultsKey = "link_timecode_share_source"

    @Published private(set) var shareSelection: TimecodeShareSelection
    /// The UDP port while sharing is up.
    @Published private(set) var sharePort: UInt16?
    @Published private(set) var availableSources: [LinkTimecodeSourceInfo] = []

    weak var link: LinkTimecodeLink?

    /// Only touched while sharing, so a device that never shares never starts CoreMIDI for it.
    private lazy var router: TimecodeSourceRouter = routerOverride ?? TimecodeService.shared.router
    private let routerOverride: TimecodeSourceRouter?
    private let defaults: UserDefaults
    private let openLTC: LTCShareOpener
    private var source: LinkTimecodeSource?
    private let feed = ShareAnchorFeed()
    private var routerSharing = false
    private var ltcShare: (ref: LTCInputRef, input: TimecodeShareInput)?
    private var followChannels: [String: LinkTimecodeFollowChannel] = [:]

    var isSharing: Bool { sharePort != nil }

    init(router: TimecodeSourceRouter? = nil, defaults: UserDefaults = .standard, openLTC: LTCShareOpener? = nil) {
        self.routerOverride = router
        self.defaults = defaults
        self.openLTC = openLTC ?? Self.defaultLTCOpener
        self.shareSelection = TimecodeShareSelection(storedValue: defaults.string(forKey: Self.shareDefaultsKey))
        applyShareSelection()
    }

    // MARK: - Sharing

    func setShareSelection(_ selection: TimecodeShareSelection) {
        guard selection != shareSelection else { return }
        shareSelection = selection
        defaults.set(selection.storedValue, forKey: Self.shareDefaultsKey)
        applyShareSelection()
    }

    private static var defaultLTCOpener: LTCShareOpener {
        #if os(macOS)
        return { ref, onEvent in LTCInputService.shared.openShare(ref, onEvent: onEvent) }
        #else
        return { _, _ in nil }
        #endif
    }

    private func applyShareSelection() {
        guard shareSelection != .off else {
            detachInputs(keeping: nil)
            feed.set(nil)
            source?.stop()
            source = nil
            if sharePort != nil {
                sharePort = nil
                link?.timecodeSharingChanged()
            }
            return
        }
        let feed = self.feed
        let source = self.source ?? LinkTimecodeSource { now in feed.anchor(nowNs: now) }
        attachInput(for: shareSelection, source: source)
        guard self.source == nil else {
            source.anchorChanged()
            return
        }
        self.source = source
        let hub = WeakMainActorRef(self)
        source.start { port in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self = hub.value, self.source === source, self.sharePort != port else { return }
                    self.sharePort = port
                    self.link?.timecodeSharingChanged()
                }
            }
        }
    }

    /// Points the feed at the selected input and lets go of the others.
    private func attachInput(for selection: TimecodeShareSelection, source: LinkTimecodeSource) {
        detachInputs(keeping: selection)
        let onEvent: @Sendable () -> Void = { [weak source] in source?.anchorChanged() }
        switch selection {
        case .off:
            feed.set(nil)
        case .automaticMIDI, .midi:
            let router = self.router
            router.setShare(selection, onEvent: onEvent)
            routerSharing = true
            feed.set { now in router.shareAnchor(nowNs: now) }
        case .ltc(let ref):
            if ltcShare?.ref != ref, let input = openLTC(ref, onEvent) {
                ltcShare = (ref, input)
            }
            if let input = ltcShare?.input {
                feed.set { now in input.shareAnchor(nowNs: now) }
            } else {
                feed.set(nil)
            }
        }
    }

    private func detachInputs(keeping selection: TimecodeShareSelection?) {
        if routerSharing, selection?.isMIDI != true {
            router.setShare(.off, onEvent: nil)
            routerSharing = false
        }
        if let share = ltcShare {
            if case .ltc(let ref)? = selection, ref == share.ref { return }
            share.input.stopSharing()
            ltcShare = nil
        }
    }

    /// Answers a paired device's subscribe request. Nil when this device isn't sharing.
    func makeSubscription(for deviceID: String, pairingSecret: Data) -> LinkTimecodeSubscribeResponse? {
        guard shareSelection != .off else { return nil }
        return source?.createSession(deviceID: deviceID, pairingSecret: pairingSecret)
    }

    // MARK: - Following

    func updateAvailableSources(_ sources: [LinkTimecodeSourceInfo]) {
        if availableSources != sources { availableSources = sources }
        for source in sources {
            followChannels[source.deviceID]?.sourceName = source.name
        }
    }

    /// The stream a Timecode tile shows for a sharing device. Subscribes on first use and
    /// keeps retrying while the device is away.
    func channel(forDeviceID deviceID: String, name: String?) -> TimecodeChannel {
        if let existing = followChannels[deviceID] { return existing.channel }
        let displayName = availableSources.first { $0.deviceID == deviceID }?.name ?? name ?? "the source"
        let follow = LinkTimecodeFollowChannel(deviceID: deviceID, sourceName: displayName, hub: self)
        followChannels[deviceID] = follow
        follow.start()
        return follow.channel
    }

    /// A thread-safe reading of a sharing device, for MTC out. Subscribes like a tile does and
    /// keeps following whether or not a tile is on screen.
    func outputReader(forDeviceID deviceID: String, name: String?) -> @Sendable (UInt64) -> LinkTimecodeFollowerClock.Reading? {
        _ = channel(forDeviceID: deviceID, name: name)
        guard let box = followChannels[deviceID]?.followerBox else { return { _ in nil } }
        return { now in box.follower?.reading(atLocalNs: now) }
    }

    fileprivate func subscribe(to deviceID: String) async -> LinkTimecodeSubscription? {
        guard availableSources.contains(where: { $0.deviceID == deviceID }), let link else { return nil }
        return await link.subscribeToTimecode(deviceID: deviceID)
    }
}

/// One source device's follower and retry loop, shown through a `TimecodeChannelDriver`.
private final class LinkTimecodeFollowChannel {
    /// How often a missing, lost or ended subscription is retried.
    static let retryInterval: Duration = .seconds(5)

    let deviceID: String
    var sourceName: String {
        get { driver.sourceName }
        set { driver.sourceName = newValue }
    }
    var channel: TimecodeChannel { driver.channel }

    /// The current follower, readable from any thread (MTC out).
    let followerBox = LinkTimecodeFollowerBox()

    private let driver: TimecodeChannelDriver
    private weak var hub: LinkTimecodeHub?
    private var follower: LinkTimecodeFollower? {
        didSet { followerBox.follower = follower }
    }
    private var followerStartedAt: Date?
    private var retryTask: Task<Void, Never>?

    init(deviceID: String, sourceName: String, hub: LinkTimecodeHub) {
        self.deviceID = deviceID
        self.hub = hub
        driver = TimecodeChannelDriver(kind: .link, sourceName: sourceName) { nil }
        driver.readingProvider = { [weak self] in self?.follower?.reading() }
    }

    func start() {
        driver.refresh()
        retryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.subscribeIfNeeded()
                try? await Task.sleep(for: Self.retryInterval)
            }
        }
    }

    private func subscribeIfNeeded() async {
        if let follower {
            switch follower.reading().status {
            case .lost, .ended:
                break
            case .waiting where (followerStartedAt?.timeIntervalSinceNow ?? 0) < -5:
                break
            default:
                return
            }
            follower.cancel()
            self.follower = nil
        }
        guard let subscription = await hub?.subscribe(to: deviceID) else {
            driver.refresh()
            return
        }
        let follower = LinkTimecodeFollower(
            host: subscription.host,
            port: subscription.port,
            sessionID: subscription.sessionID,
            key: subscription.key
        ) { [owner = WeakMainActorRef(driver)] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { owner.value?.refresh() }
            }
        }
        self.follower = follower
        followerStartedAt = Date()
        follower.start()
        driver.refresh()
    }
}

nonisolated final class LinkTimecodeFollowerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current: LinkTimecodeFollower?

    var follower: LinkTimecodeFollower? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

/// Lets a background callback hop back to the main actor and reach an object without
/// keeping it alive. Only `value` crosses threads, and it is read on the main actor.
nonisolated private final class WeakMainActorRef<Object: AnyObject>: @unchecked Sendable {
    weak var value: Object?
    init(_ value: Object) { self.value = value }
}
