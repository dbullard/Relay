//
//  LinkTimecodeProtocol.swift
//  Relay
//
//  The UDP packets a timecode source and its followers exchange over the Relay link.
//  Packets are signed (HMAC-SHA256 with a per-subscription key derived from the pairing
//  secret), not encrypted, matching the rest of the link: timecode isn't secret, but a
//  faked timecode must be rejected.
//

import Foundation
import CryptoKit

/// "This frame position was true at this source host time."
nonisolated struct TimecodeAnchor: Equatable, Sendable {
    enum State: UInt8, Sendable {
        case running = 1
        case stopped = 2
        /// The source is sharing but its input has never produced timecode.
        case noSignal = 3
    }

    var state: State
    var rate: TimecodeRate
    /// Frame count since 00:00:00:00 (see `TimecodeMath.frameNumber`), with sub-frame precision.
    var frameCount: Double
    /// When `frameCount` was true, on the source's `TimecodeHostClock`.
    var hostTimeNs: UInt64

    /// Where the timecode is at `hostTimeNs` (source clock), counting forward while running.
    func frames(atHostTimeNs t: UInt64) -> Double {
        guard state == .running else { return frameCount }
        let elapsed = Double(Int64(bitPattern: t &- hostTimeNs)) / 1e9
        return frameCount + elapsed * rate.framesPerSecond
    }
}

nonisolated enum LinkTimecodeMessage: Equatable, Sendable {
    case anchor(TimecodeAnchor)
    /// Follower → source; also renews the subscription.
    case ping(t1: UInt64)
    case pong(t1: UInt64, t2: UInt64, t3: UInt64)
    /// The source stopped sharing.
    case bye
}

nonisolated struct LinkTimecodePacket: Equatable, Sendable {
    var sessionID: UInt64
    var sequence: UInt32
    var message: LinkTimecodeMessage
}

nonisolated enum LinkTimecodeCodec {
    static let magic: [UInt8] = Array("RTC1".utf8)
    static let tagLength = 16
    /// HKDF info for the subscription key.
    static let keyInfo = Data("relay-timecode-v1".utf8)

    static func sessionKey(pairingSecret: Data, nonce: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: pairingSecret),
            salt: nonce,
            info: keyInfo,
            outputByteCount: 32
        )
    }

    static func encode(_ packet: LinkTimecodePacket, key: SymmetricKey) -> Data {
        var out = Data(magic)
        out.reserveCapacity(64)
        switch packet.message {
        case .anchor: out.append(1)
        case .ping: out.append(2)
        case .pong: out.append(3)
        case .bye: out.append(4)
        }
        append(packet.sessionID, to: &out)
        append(packet.sequence, to: &out)
        switch packet.message {
        case .anchor(let anchor):
            out.append(anchor.state.rawValue)
            out.append(anchor.rate.rawValue)
            append(anchor.frameCount.bitPattern, to: &out)
            append(anchor.hostTimeNs, to: &out)
        case .ping(let t1):
            append(t1, to: &out)
        case .pong(let t1, let t2, let t3):
            append(t1, to: &out)
            append(t2, to: &out)
            append(t3, to: &out)
        case .bye:
            break
        }
        let tag = HMAC<SHA256>.authenticationCode(for: out, using: key)
        out.append(contentsOf: Data(tag).prefix(tagLength))
        return out
    }

    /// The session ID without checking the tag, so a source can look up which key to use.
    static func peekSessionID(_ data: Data) -> UInt64? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 + 1 + 8 + tagLength, Array(bytes[0..<4]) == magic else { return nil }
        var reader = Reader(bytes: bytes, offset: 5)
        return reader.u64()
    }

    /// Nil when the packet is malformed or its tag doesn't match `key`.
    static func decode(_ data: Data, key: SymmetricKey) -> LinkTimecodePacket? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 + 1 + 8 + 4 + tagLength, Array(bytes[0..<4]) == magic else { return nil }
        let body = Data(bytes[0..<(bytes.count - tagLength)])
        let tag = Data(bytes[(bytes.count - tagLength)...])
        let expected = Data(HMAC<SHA256>.authenticationCode(for: body, using: key)).prefix(tagLength)
        guard constantTimeEqual(tag, expected) else { return nil }

        var reader = Reader(bytes: [UInt8](body), offset: 4)
        guard let type = reader.u8(), let sessionID = reader.u64(), let sequence = reader.u32() else { return nil }
        let message: LinkTimecodeMessage
        switch type {
        case 1:
            guard let stateRaw = reader.u8(), let state = TimecodeAnchor.State(rawValue: stateRaw),
                  let rateRaw = reader.u8(), let rate = TimecodeRate(rawValue: rateRaw),
                  let frameBits = reader.u64(), let hostTime = reader.u64() else { return nil }
            let frameCount = Double(bitPattern: frameBits)
            guard frameCount.isFinite else { return nil }
            message = .anchor(TimecodeAnchor(state: state, rate: rate, frameCount: frameCount, hostTimeNs: hostTime))
        case 2:
            guard let t1 = reader.u64() else { return nil }
            message = .ping(t1: t1)
        case 3:
            guard let t1 = reader.u64(), let t2 = reader.u64(), let t3 = reader.u64() else { return nil }
            message = .pong(t1: t1, t2: t2, t3: t3)
        case 4:
            message = .bye
        default:
            return nil
        }
        guard reader.isAtEnd else { return nil }
        return LinkTimecodePacket(sessionID: sessionID, sequence: sequence, message: message)
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        withUnsafeBytes(of: value.bigEndian) { data.append(contentsOf: $0) }
    }

    private static func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) { diff |= x ^ y }
        return diff == 0
    }

    private struct Reader {
        let bytes: [UInt8]
        var offset: Int

        var isAtEnd: Bool { offset == bytes.count }

        mutating func u8() -> UInt8? {
            guard offset < bytes.count else { return nil }
            defer { offset += 1 }
            return bytes[offset]
        }

        mutating func u32() -> UInt32? { read(UInt32.self) }
        mutating func u64() -> UInt64? { read(UInt64.self) }

        private mutating func read<T: FixedWidthInteger>(_: T.Type) -> T? {
            let size = MemoryLayout<T>.size
            guard offset + size <= bytes.count else { return nil }
            var value: T = 0
            for byte in bytes[offset..<(offset + size)] { value = (value << 8) | T(byte) }
            offset += size
            return value
        }
    }
}

/// What `POST /timecode/subscribe` returns.
nonisolated struct LinkTimecodeSubscribeResponse: Codable, Equatable, Sendable {
    /// UInt64 as a string, so JSON number precision can't change it.
    var sessionID: String
    var nonce: String
    var port: UInt16
}
