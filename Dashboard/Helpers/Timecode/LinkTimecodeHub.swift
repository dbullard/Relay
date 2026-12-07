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

    init(storedValue: String?) {
        switch storedValue {
        case "auto": self = .automaticMIDI
        case let value? where value.hasPrefix("midi:"):
            if let id = Int32(value.dropFirst("midi:".count)) { self = .midi(id) } else { self = .off }
        default: self = .off
        }
    }

    var storedValue: String {
        switch self {
        case .off: return "off"
        case .automaticMIDI: return "auto"
        case .midi(let id): return "midi:\(id)"
        }
    }

    /// True when packets from `sourceID` feed the shared anchor.
    func includes(sourceID: Int32?) -> Bool {
        switch self {
        case .off: return false
        case .automaticMIDI: return true
        case .midi(let id): return sourceID == id
        }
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
    private var source: LinkTimecodeSource?
    private var followChannels: [String: LinkTimecodeFollowChannel] = [:]

    var isSharing: Bool { sharePort != nil }

    init(router: TimecodeSourceRouter? = nil, defaults: UserDefaults = .standard) {
        self.routerOverride = router
        self.defaults = defaults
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

    private func applyShareSelection() {
        guard shareSelection != .off else {
            if source != nil { router.setShare(.off, onEvent: nil) }
            source?.stop()
            source = nil
            if sharePort != nil {
                sharePort = nil
                link?.timecodeSharingChanged()
            }
            return
        }
        let router = self.router
        let source = self.source ?? LinkTimecodeSource { now in router.shareAnchor(nowNs: now) }
        router.setShare(shareSelection) { [weak source] in source?.anchorChanged() }
        guard self.source == nil else { return }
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

    fileprivate func subscribe(to deviceID: String) async -> LinkTimecodeSubscription? {
        guard availableSources.contains(where: { $0.deviceID == deviceID }), let link else { return nil }
        return await link.subscribeToTimecode(deviceID: deviceID)
    }
}

/// One source device's follower, retry loop and display timer, feeding a `TimecodeChannel`.
private final class LinkTimecodeFollowChannel {
    /// How often a missing, lost or ended subscription is retried.
    static let retryInterval: Duration = .seconds(5)

    let deviceID: String
    var sourceName: String
    let channel = TimecodeChannel()

    private weak var hub: LinkTimecodeHub?
    private var follower: LinkTimecodeFollower?
    private var followerStartedAt: Date?
    private var retryTask: Task<Void, Never>?
    private var displayTimer: Timer?
    private var displayInterval: TimeInterval?

    init(deviceID: String, sourceName: String, hub: LinkTimecodeHub) {
        self.deviceID = deviceID
        self.sourceName = sourceName
        self.hub = hub
        channel.onVisibilityChange = { [weak self] in self?.refresh() }
    }

    func start() {
        refresh()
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
            refresh()
            return
        }
        let follower = LinkTimecodeFollower(
            host: subscription.host,
            port: subscription.port,
            sessionID: subscription.sessionID,
            key: subscription.key
        ) { [owner = WeakMainActorRef(self)] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { owner.value?.refresh() }
            }
        }
        self.follower = follower
        followerStartedAt = Date()
        follower.start()
        refresh()
    }

    /// Pushes the current reading into the channel and sets the redraw rate: every frame
    /// while running and on screen, twice a second for status changes when on screen,
    /// nothing when off screen.
    func refresh() {
        let reading = follower?.reading()
        apply(reading)

        let wanted: TimeInterval?
        if channel.visibleCount == 0 {
            wanted = nil
        } else if let reading, reading.status == .locked || reading.status == .freewheel {
            wanted = 1 / (reading.rate?.framesPerSecond ?? 30)
        } else {
            wanted = 0.5
        }
        guard wanted != displayInterval else { return }
        displayInterval = wanted
        displayTimer?.invalidate()
        displayTimer = nil
        if let wanted {
            let timer = Timer(timeInterval: wanted, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = wanted * 0.1
            RunLoop.main.add(timer, forMode: .common)
            displayTimer = timer
        }
    }

    private var lastStatus: LinkTimecodeFollowerClock.Status?

    private func tick() {
        let reading = follower?.reading()
        apply(reading)
        // Status changes that come from time passing (freewheel, lost) change the redraw rate.
        if reading?.status != lastStatus { refresh() }
    }

    private func apply(_ reading: LinkTimecodeFollowerClock.Reading?) {
        lastStatus = reading?.status
        let placeholder = "--:--:--:--"
        guard let reading else {
            channel.applyLink(text: channel.timecodeString, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: "Waiting for \(sourceName)", lastFrameAt: nil)
            return
        }
        let text = reading.frame.flatMap { frame in
            reading.rate.map { TimecodeMath.format(frame: frame, rate: $0) }
        } ?? (reading.status == .waiting || reading.status == .noSignal ? placeholder : channel.timecodeString)
        let rateLabel = reading.rate?.label
        switch reading.status {
        case .locked:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: nil,
                              unlockedReason: nil, lastFrameAt: Date())
        case .freewheel:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: "Freewheel",
                              unlockedReason: nil, lastFrameAt: nil)
        case .stopped:
            channel.applyLink(text: text, isLocked: true, rateLabel: rateLabel, note: "Stopped",
                              unlockedReason: nil, lastFrameAt: Date())
        case .waiting:
            channel.applyLink(text: text, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: "Connecting to \(sourceName)", lastFrameAt: nil)
        case .noSignal:
            channel.applyLink(text: text, isLocked: false, rateLabel: nil, note: nil,
                              unlockedReason: "No timecode at \(sourceName)", lastFrameAt: nil)
        case .lost:
            channel.applyLink(text: text, isLocked: false, rateLabel: rateLabel, note: nil,
                              unlockedReason: "Link lost · \(sourceName)", lastFrameAt: nil)
        case .ended:
            channel.applyLink(text: text, isLocked: false, rateLabel: rateLabel, note: nil,
                              unlockedReason: "\(sourceName) stopped sharing", lastFrameAt: nil)
        }
    }
}

/// Lets a background callback hop back to the main actor and reach an object without
/// keeping it alive. Only `value` crosses threads, and it is read on the main actor.
nonisolated private final class WeakMainActorRef<Object: AnyObject>: @unchecked Sendable {
    weak var value: Object?
    init(_ value: Object) { self.value = value }
}
