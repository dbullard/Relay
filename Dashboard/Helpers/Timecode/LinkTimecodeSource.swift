//
//  LinkTimecodeSource.swift
//  Relay
//
//  The sharing side: a UDP socket that sends anchors to subscribed followers and answers
//  their pings. Followers subscribe first over the signed HTTP link (`/timecode/subscribe`),
//  which hands each one a session ID and a key; packets from anyone else are ignored.
//

import Foundation
import Network
import CryptoKit

nonisolated final class LinkTimecodeSource: @unchecked Sendable {
    /// A follower that hasn't pinged for this long is dropped.
    static let sessionTimeoutNs: UInt64 = 10_000_000_000
    static let maxSessions = 32
    /// Stop detection runs this often while anyone is subscribed …
    static let tickInterval: DispatchTimeInterval = .milliseconds(100)
    /// … and every this many ticks each follower gets a fresh anchor (the heartbeat).
    static let heartbeatTicks = 5

    /// Returns the current anchor, after letting the tracker check for a stop at `nowNs`;
    /// `changed` is true when that check stopped it.
    typealias AnchorProvider = @Sendable (_ nowNs: UInt64) -> (anchor: TimecodeAnchor?, changed: Bool)

    private struct Session {
        let key: SymmetricKey
        let deviceID: String
        var lastHeardNs: UInt64
        var connection: NWConnection?
        var lastPingSequence: UInt32?
        var sendSequence: UInt32 = 0
    }

    private let queue = DispatchQueue(label: "Relay.LinkTimecode.Source")
    private let anchorProvider: AnchorProvider
    private let requestedPort: NWEndpoint.Port
    private var listener: NWListener?
    private var port: UInt16?
    private var sessions: [UInt64: Session] = [:]
    private var timer: DispatchSourceTimer?
    private var tickCount = 0

    init(port: NWEndpoint.Port = .any, anchorProvider: @escaping AnchorProvider) {
        self.requestedPort = port
        self.anchorProvider = anchorProvider
    }

    /// `onPort` gets the bound port once the socket is ready (nil if it failed).
    func start(onPort: @escaping @Sendable (UInt16?) -> Void) {
        queue.async { [self] in
            guard listener == nil else { onPort(port); return }
            do {
                let listener = try NWListener(using: .udp, on: requestedPort)
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.port = listener?.port?.rawValue
                        onPort(self.port)
                    case .failed, .cancelled:
                        self.port = nil
                        onPort(nil)
                    default:
                        break
                    }
                }
                self.listener = listener
                listener.start(queue: queue)
            } catch {
                onPort(nil)
            }
        }
    }

    /// Tells every follower sharing has ended, then closes the socket.
    func stop() {
        queue.async { [self] in
            for id in sessions.keys {
                send(.bye, sessionID: id) { $0.cancel() }
            }
            sessions = [:]
            timer?.cancel()
            timer = nil
            let listener = self.listener
            self.listener = nil
            port = nil
            // Give the byes a moment to leave before the socket closes.
            queue.asyncAfter(deadline: .now() + .milliseconds(200)) { listener?.cancel() }
        }
    }

    var currentPort: UInt16? { queue.sync { port } }
    var sessionCount: Int { queue.sync { sessions.count } }

    /// A new subscription for a paired device. Nil until the socket is ready or when full.
    func createSession(deviceID: String, pairingSecret: Data) -> LinkTimecodeSubscribeResponse? {
        queue.sync {
            guard let port else { return nil }
            // One subscription per device: a re-subscribe replaces the old one.
            sessions = sessions.filter { $0.value.deviceID != deviceID }
            guard sessions.count < Self.maxSessions else { return nil }
            var sessionID: UInt64 = 0
            repeat { sessionID = UInt64.random(in: 1...UInt64.max) } while sessions[sessionID] != nil
            var nonce = Data(count: 16)
            for index in nonce.indices { nonce[index] = UInt8.random(in: 0...255) }
            let key = LinkTimecodeCodec.sessionKey(pairingSecret: pairingSecret, nonce: nonce)
            sessions[sessionID] = Session(key: key, deviceID: deviceID, lastHeardNs: TimecodeHostClock.nowNs())
            startTimerIfNeeded()
            return LinkTimecodeSubscribeResponse(
                sessionID: String(sessionID),
                nonce: nonce.base64EncodedString(),
                port: port
            )
        }
    }

    /// The input started, stopped, jumped or changed rate: tell followers now.
    func anchorChanged() {
        queue.async { [self] in
            guard !sessions.isEmpty else { return }
            broadcastAnchor()
        }
    }

    // MARK: - Socket (queue)

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(on: connection)
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data { self.handle(data, from: connection, receivedAt: TimecodeHostClock.nowNs()) }
            if error == nil {
                self.receive(on: connection)
            } else {
                connection.cancel()
            }
        }
    }

    private func handle(_ data: Data, from connection: NWConnection, receivedAt t2: UInt64) {
        guard data.count <= 256,
              let sessionID = LinkTimecodeCodec.peekSessionID(data),
              var session = sessions[sessionID],
              let packet = LinkTimecodeCodec.decode(data, key: session.key),
              packet.sessionID == sessionID,
              case .ping(let t1) = packet.message else { return }
        if let last = session.lastPingSequence, packet.sequence <= last { return }
        session.lastPingSequence = packet.sequence
        session.lastHeardNs = t2
        let isNewEndpoint = session.connection !== connection
        if isNewEndpoint {
            if let old = session.connection { old.cancel() }
            session.connection = connection
        }
        sessions[sessionID] = session
        send(.pong(t1: t1, t2: t2, t3: TimecodeHostClock.nowNs()), sessionID: sessionID)
        if isNewEndpoint {
            send(.anchor(currentAnchor(changedOut: nil)), sessionID: sessionID)
        }
    }

    private func send(_ message: LinkTimecodeMessage, sessionID: UInt64, then: (@Sendable (NWConnection) -> Void)? = nil) {
        guard var session = sessions[sessionID], let connection = session.connection else { return }
        session.sendSequence &+= 1
        sessions[sessionID] = session
        let packet = LinkTimecodePacket(sessionID: sessionID, sequence: session.sendSequence, message: message)
        let data = LinkTimecodeCodec.encode(packet, key: session.key)
        connection.send(content: data, completion: .contentProcessed { _ in then?(connection) })
    }

    private func currentAnchor(changedOut: UnsafeMutablePointer<Bool>?) -> TimecodeAnchor {
        let now = TimecodeHostClock.nowNs()
        let result = anchorProvider(now)
        changedOut?.pointee = result.changed
        return result.anchor
            ?? TimecodeAnchor(state: .noSignal, rate: .fps30, frameCount: 0, hostTimeNs: now)
    }

    private func broadcastAnchor(_ anchor: TimecodeAnchor? = nil) {
        let message = LinkTimecodeMessage.anchor(anchor ?? currentAnchor(changedOut: nil))
        for id in sessions.keys { send(message, sessionID: id) }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.tickInterval, repeating: Self.tickInterval, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in self?.tick() }
        self.timer = timer
        timer.resume()
    }

    private func tick() {
        let now = TimecodeHostClock.nowNs()
        let expired = sessions.filter { now > $0.value.lastHeardNs && now - $0.value.lastHeardNs >= Self.sessionTimeoutNs }
        for (id, session) in expired {
            session.connection?.cancel()
            sessions[id] = nil
        }
        guard !sessions.isEmpty else {
            timer?.cancel()
            timer = nil
            return
        }
        tickCount += 1
        var changed = false
        let anchor = currentAnchor(changedOut: &changed)
        if changed || tickCount % Self.heartbeatTicks == 0 {
            broadcastAnchor(anchor)
        }
    }
}
