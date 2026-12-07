//
//  LinkTimecodeFollower.swift
//  Relay
//
//  The following side of one subscription: pings the source to measure the clock offset,
//  takes in its anchors, and answers "what's the timecode now?" from the local clock.
//

import Foundation
import Network
import CryptoKit

nonisolated final class LinkTimecodeFollower: @unchecked Sendable {
    /// Quick pings right after subscribing so the follower locks within about half a second.
    static let burstCount = 8
    static let burstInterval: DispatchTimeInterval = .milliseconds(50)
    /// Steady-state pings, which also keep the subscription alive on the source.
    static let steadyInterval: DispatchTimeInterval = .seconds(2)

    private let queue = DispatchQueue(label: "Relay.LinkTimecode.Follower")
    private let lock = NSLock()
    private let connection: NWConnection
    private let sessionID: UInt64
    private let key: SymmetricKey
    private let onStateChange: @Sendable () -> Void

    // Guarded by `lock` (read from the main thread on every redraw).
    private var clock = LinkTimecodeFollowerClock()

    // Queue only.
    private var sendSequence: UInt32 = 0
    private var lastReceivedSequence: UInt32?
    private var pingsSent = 0
    private var timer: DispatchSourceTimer?
    private var lastAnchorState: TimecodeAnchor.State?
    private var lastAnchorRate: TimecodeRate?

    /// `onStateChange` runs on the follower's queue when the source starts, stops, changes
    /// rate or ends sharing, so the display can change its redraw rate.
    init(host: NWEndpoint.Host, port: NWEndpoint.Port, sessionID: UInt64, key: SymmetricKey,
         onStateChange: @escaping @Sendable () -> Void) {
        self.connection = NWConnection(host: host, port: port, using: .udp)
        self.sessionID = sessionID
        self.key = key
        self.onStateChange = onStateChange
    }

    func start() {
        connection.start(queue: queue)
        receive()
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: Self.burstInterval, leeway: .milliseconds(5))
            timer.setEventHandler { [weak self] in self?.sendPing() }
            self.timer = timer
            timer.resume()
        }
    }

    func cancel() {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            connection.cancel()
        }
    }

    func reading(atLocalNs now: UInt64 = TimecodeHostClock.nowNs()) -> LinkTimecodeFollowerClock.Reading {
        lock.lock()
        defer { lock.unlock() }
        return clock.reading(atLocalNs: now)
    }

    /// For tests and diagnostics.
    var offsetEstimate: (offsetNs: Int64, delayNs: Int64)? {
        lock.lock()
        defer { lock.unlock() }
        guard let offset = clock.estimator.offsetNs, let delay = clock.estimator.bestDelayNs else { return nil }
        return (offset, delay)
    }

    // MARK: - Queue

    private func sendPing() {
        pingsSent += 1
        if pingsSent == Self.burstCount {
            timer?.schedule(deadline: .now() + Self.steadyInterval, repeating: Self.steadyInterval, leeway: .milliseconds(100))
        }
        sendSequence &+= 1
        let packet = LinkTimecodePacket(sessionID: sessionID, sequence: sendSequence,
                                        message: .ping(t1: TimecodeHostClock.nowNs()))
        connection.send(content: LinkTimecodeCodec.encode(packet, key: key), completion: .idempotent)
    }

    private func receive() {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data { self.handle(data, receivedAt: TimecodeHostClock.nowNs()) }
            if error == nil {
                self.receive()
            }
        }
    }

    private func handle(_ data: Data, receivedAt now: UInt64) {
        guard data.count <= 256,
              let packet = LinkTimecodeCodec.decode(data, key: key),
              packet.sessionID == sessionID else { return }
        if let last = lastReceivedSequence, packet.sequence <= last { return }
        lastReceivedSequence = packet.sequence

        var notify = false
        lock.lock()
        switch packet.message {
        case .anchor(let anchor):
            clock.receive(anchor: anchor, atLocalNs: now)
            if anchor.state != lastAnchorState || anchor.rate != lastAnchorRate {
                lastAnchorState = anchor.state
                lastAnchorRate = anchor.rate
                notify = true
            }
        case .pong(let t1, let t2, let t3):
            let hadOffset = clock.estimator.offsetNs != nil
            clock.receivePong(t1: t1, t2: t2, t3: t3, atLocalNs: now)
            notify = !hadOffset && clock.estimator.offsetNs != nil
        case .bye:
            clock.receiveBye(atLocalNs: now)
            notify = true
        case .ping:
            break
        }
        lock.unlock()
        if notify { onStateChange() }
    }
}
