import Foundation

// MARK: - Wire format

/// KLANG immersive in-ear processors (KLANG:vokal, :konductor, :fabrik, DMI-KLANG) over OSC.
///
/// Found on a KLANG:vokal+ running KOS 6.1.3 (2026-12-07). Reading takes four messages:
///
/// 1. `/KLANGfabrik/control/ConnectRequest i <replyPort> i 60103 i 40 s <name> s <uid>` to UDP
///    9110. The processor answers with one `/KLANGapp/control/UserInfo` per mix. The version
///    int is the app version (major·10000 + minor·100 + patch); the documented 50609 gets
///    "Version Mismatch". It must be 6.1 or later: an older client makes the processor send
///    every device's meters the old (unicast) way.
/// 2. `/KLANGfabrik/control/SwitchUser i <mix> s "" i 40 s <uid>` picks the mix Relay follows.
///    The processor then sends that mix's full state as zlib-compressed datagrams, and
///    `InputMeters`/`OutputMeters` start arriving.
/// 3. `/KLANGfabrik/user/DeviceWantsRelayedMessages T s <uid>` asks for other devices' changes
///    to the followed mix, as `/Kf/ui/<mix>/…/Relayed`.
/// 4. `ConnectRequest` again about every 20 s. A client silent for 60 s stops getting meters.
///
/// Replies come from another source port than 9110, so the socket must not be connected.
/// Everything under `/Kf/ui` (without `/Relayed`), `/adm` and `/Kf/co` changes the processor.
/// The read path sends only `KLANGRequest`s, none of which change anything. Changes
/// (`KLANGWrite`) go through `KLANGProcessorHub.perform`, which refuses them unless control is
/// turned on for the processor, for that kind of change, and (for a mix) for that mix.
nonisolated enum KLANGProtocol {
    /// Where processors listen.
    static let processorPort: UInt16 = 9110
    /// Where KLANG:app and KLANG:kontrollers listen. Relay never binds it, so KLANG:app can
    /// run on the same Mac.
    static let appPort: UInt16 = 9111
    /// Relay identifies as KLANG:app 6.1.3, the newest version tested.
    static let clientVersion: Int32 = 60103
    /// `clientVersion` as KLANG:app writes it.
    static let clientVersionText = "6.1.3"

    /// What to tell the operator when a processor refuses `clientVersion`. A processor older
    /// than KOS 6.1 needs updating; one newer than Relay knows about may have stopped
    /// accepting this version, and then it's Relay that needs updating.
    static func versionMismatchAdvice(kos: String?) -> String {
        let refused = "The processor didn\u{2019}t accept Relay\u{2019}s KLANG version (\(clientVersionText))."
        let parts = (kos ?? "").split(separator: ".").compactMap { Int($0.filter(\.isNumber)) }
        guard parts.count >= 2 else {
            return refused + " If it runs a KOS older than 6.1, update it. If it\u{2019}s newer, check for a Relay update."
        }
        if (parts[0], parts[1]) < (6, 1) {
            return refused + " Update the processor to KOS 6.1 or later."
        }
        return refused + " It runs KOS \(kos ?? ""), which may be newer than this Relay supports. Check for a Relay update."
    }
    /// The technician mode KLANG:app sends. 40 (Admin) is the only value tested.
    static let technicianMode: Int32 = 40
    static let keepAliveInterval: TimeInterval = 20
    /// Ask again this often while the processor isn't answering.
    static let retryInterval: TimeInterval = 3
    /// No packet for this long and the processor counts as gone.
    static let offlineAfter: TimeInterval = 8
    /// Meter bytes at or above this mean no signal. 80 is what an unused output sends;
    /// nothing between 63 and 79 has been seen.
    static let silentMeterByte: UInt8 = 80

    // MARK: Addresses

    static let connectAddress = "/KLANGfabrik/control/ConnectRequest"
    static let switchUserAddress = "/KLANGfabrik/control/SwitchUser"
    static let wantRelayedAddress = "/KLANGfabrik/user/DeviceWantsRelayedMessages"

    /// Every address Relay may send. Tests check `KLANGRequest` stays inside it.
    static let readOnlyAddresses: Set<String> = [connectAddress, switchUserAddress, wantRelayedAddress]

    /// True for mix addresses that change a processor (the short syntax). `KLANGWrite` also
    /// sends a few `/KLANGfabrik/control` commands, which this doesn't flag.
    static func isWriteAddress(_ address: String) -> Bool {
        let parts = address.lowercased().split(separator: "/")
        guard let first = parts.first, parts.last != "relayed" else { return false }
        if first == "adm" { return true }
        guard first == "kf" || first == "klangfabrik", parts.count > 1 else { return false }
        return parts[1] == "ui" || parts[1] == "co"
    }

    // MARK: Meters

    /// The bytes of a byte-packed meter message (`,i i i …`: a count, then one byte per meter
    /// packed four to an int, least significant first). Checked live against KLANG:app's
    /// meter page: read most significant first, neighbouring mixes come out swapped.
    static func meterBytes(_ arguments: [KLANGOSCArgument]) -> [UInt8]? {
        guard case .int(let count)? = arguments.first, count >= 0, count <= 1024 else { return nil }
        var bytes: [UInt8] = []
        bytes.reserveCapacity(Int(count) + 3)
        for argument in arguments.dropFirst() {
            guard case .int(let packed) = argument else { return nil }
            let value = UInt32(bitPattern: packed)
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
            bytes.append(UInt8(truncatingIfNeeded: value >> 16))
            bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        }
        guard bytes.count >= Int(count) else { return nil }
        return Array(bytes.prefix(Int(count)))
    }

    /// One meter byte in dBFS: the byte is dB below full scale (27–62 seen live), matching
    /// the numbers KLANG:app shows above its meters.
    static func levelDB(meterByte byte: UInt8, floorDB: Float = X32MeterProtocol.floorDB) -> Float {
        guard byte < silentMeterByte else { return floorDB }
        return max(floorDB, -Float(byte))
    }

    // MARK: Parsing

    /// Everything a datagram from a processor says. Compressed state datagrams are inflated.
    static func events(from datagram: Data) -> [KLANGEvent] {
        guard let first = datagram.first else { return [] }
        if first == 0x78 {
            guard let inflated = inflateZlib(datagram) else { return [] }
            return KLANGOSC.decode(inflated).compactMap(event(from:))
        }
        return KLANGOSC.decode(datagram).compactMap(event(from:))
    }

    static func event(from message: KLANGOSCMessage) -> KLANGEvent? {
        let address = message.address
        let args = message.arguments
        switch address {
        case "/KLANGapp/control/UserInfo", "/Ka/control/UserInfo":
            return userInfoEvent(args)
        case "/KLANGapp/user/UserInfo", "/Ka/user/UserInfo":
            guard case .string(let xml)? = args.first,
                  let segment = KLANGStateXML.parse(xml) else { return nil }
            return .stateSegment(segment)
        case "/KLANGapp/control/SwitchedUser", "/Ka/control/SwitchedUser":
            guard case .bool(let ok)? = args.first else { return nil }
            return .switchedUser(ok: ok)
        case "/KLANGfabrik/user/InputMeters", "/Kf/user/InputMeters":
            return meterBytes(args).map(KLANGEvent.inputMeters)
        case "/KLANGfabrik/user/OutputMeters", "/Kf/user/OutputMeters":
            return meterBytes(args).map(KLANGEvent.outputMeters)
        default:
            return relayedEvent(address: address, args)
        }
    }

    private static func userInfoEvent(_ args: [KLANGOSCArgument]) -> KLANGEvent? {
        func string(_ index: Int) -> String? {
            guard index < args.count, case .string(let value) = args[index] else { return nil }
            return value
        }
        func int(_ index: Int) -> Int? {
            guard index < args.count, case .int(let value) = args[index] else { return nil }
            return Int(value)
        }
        guard let name = string(0) else { return nil }
        if name == "Version Mismatch" { return .versionMismatch }
        guard let mix = int(2) else { return nil }
        let unit = KLANGUnitInfo(
            serial: string(4) ?? "",
            address: string(5) ?? "",
            product: string(7) ?? "",
            kos: string(8) ?? "",
            unitName: string(11) ?? "",
            channelCount: int(12) ?? 0,
            mixCount: int(13) ?? 0,
            processorUID: string(18) ?? ""
        )
        return .userInfo(mix: mix, name: name, icon: string(1) ?? "", unit: unit)
    }

    /// `/Kf/ui/<mix>/ch/<n>/<param>/Relayed` or `/Kf/ui/<mix>/<param>/Relayed`; the last
    /// argument is the UID of the device that made the change.
    private static func relayedEvent(address: String, _ args: [KLANGOSCArgument]) -> KLANGEvent? {
        guard address.hasSuffix("/Relayed") else { return nil }
        var parts = address.split(separator: "/").map(String.init)
        guard parts.count >= 5, parts.removeLast() == "Relayed" else { return nil }
        guard parts[0] == "Kf" || parts[0] == "KLANGfabrik", parts[1] == "ui", let mix = Int(parts[2]) else { return nil }
        let rest = Array(parts.dropFirst(3))
        let source: String? = {
            guard args.count >= 2, case .string(let uid)? = args.last else { return nil }
            return uid
        }()
        let value = args.first
        let change: KLANGRelayedChange
        if rest.count == 3, rest[0] == "ch", let channel = Int(rest[1]) {
            switch (rest[2], value) {
            case ("gaindB", .float(let dB)?): change = .channelGain(channel: channel, dB: Double(dB))
            case ("mute", .bool(let on)?): change = .channelMute(channel: channel, on: on)
            case ("solo", .bool(let on)?): change = .channelSolo(channel: channel, on: on)
            case ("name", .string(let name)?): change = .channelName(channel: channel, name: name)
            default: change = .other(parameter: "ch/\(channel)/\(rest[2])")
            }
        } else if rest.count == 1 {
            switch (rest[0], value) {
            case ("gaindB", .float(let dB)?): change = .masterGain(dB: Double(dB))
            case ("name", .string(let name)?): change = .mixName(name)
            default: change = .other(parameter: rest[0])
            }
        } else {
            change = .other(parameter: rest.joined(separator: "/"))
        }
        return .relayed(mix: mix, change: change, sourceUID: source)
    }

    /// Inflates a zlib stream (2-byte header, deflate data, Adler-32), or nil.
    static func inflateZlib(_ data: Data) -> Data? {
        guard data.count > 6, data[data.startIndex] == 0x78 else { return nil }
        // The Compression framework's zlib is raw deflate: drop the header and the checksum.
        let deflate = Data(data.dropFirst(2).dropLast(4))
        return try? (deflate as NSData).decompressed(using: .zlib) as Data
    }
}

// MARK: - Requests

/// Everything the read path sends. None of these change a mix (see `KLANGWrite`).
nonisolated enum KLANGRequest: Equatable, Sendable {
    case connect(replyPort: UInt16, clientName: String, uid: String)
    case switchUser(mix: Int, uid: String)
    case wantRelayed(uid: String)

    var address: String {
        switch self {
        case .connect: return KLANGProtocol.connectAddress
        case .switchUser: return KLANGProtocol.switchUserAddress
        case .wantRelayed: return KLANGProtocol.wantRelayedAddress
        }
    }

    var arguments: [KLANGOSCArgument] {
        switch self {
        case .connect(let replyPort, let clientName, let uid):
            return [.int(Int32(replyPort)), .int(KLANGProtocol.clientVersion), .int(KLANGProtocol.technicianMode),
                    .string(clientName), .string(uid)]
        case .switchUser(let mix, let uid):
            return [.int(Int32(clamping: mix)), .string(""), .int(KLANGProtocol.technicianMode), .string(uid)]
        case .wantRelayed(let uid):
            return [.bool(true), .string(uid)]
        }
    }

    var encoded: Data { KLANGOSC.encode(address: address, arguments: arguments) }
}

// MARK: - Writes

/// The changes Relay can make to a processor. Kept apart from `KLANGRequest` so the read path
/// can't send one; only `KLANGProcessorHub.perform` makes them, after its checks.
///
/// Checked live on a KLANG:vokal+ (KOS 6.1.3, 2026-12-08), on mixes that weren't followed:
/// - `/Kf/ui/<mix>/ch/<input>/mute T|F s <uid>` mutes or unmutes an input.
/// - `/Kf/ui/<mix>/ch/<input>/gaindB f <dB> s <uid>` sets an input's level.
/// - `/Kf/ui/<mix>/gaindB f <dB> s <uid>` is the mix master fader. At 0 dB or below it sets
///   the mix's output level (`OutputLeveldB` in the state): −1 then −2 then 0 read back as
///   exactly that, and no input moved. Above 0 it instead raises every input by that much and
///   leaves the output at 0, which is hard to undo, so Relay never sends a value above 0.
///
/// The processor sends no reply and no echo to the sender, so the client reads the mix again
/// to see a change land. Other remotes (KLANG:app) show the changes.
nonisolated enum KLANGWrite: Equatable, Sendable {
    case channelMute(mix: Int, input: Int, on: Bool)
    case channelGain(mix: Int, input: Int, dB: Double)
    /// The mix's output level (its master fader), 0 dB or below.
    case mixOutput(mix: Int, dB: Double)
    /// Copies a mix to the processor's cue output; mix 0 turns it off. Taken from KLANG:app
    /// ("Engineer Cue") on 2026-12-08. The processor doesn't say which mix is cued, so nothing
    /// can check it.
    case engineerCue(mix: Int)
    /// Untested: the processor had no snapshots to try it with. Addresses are KLANG:app's.
    case recallSnapshot(KLANGSnapshotTarget)

    static let minGainDB: Double = -90
    static let maxGainDB: Double = 10
    /// The largest mix nudge Relay sends in one go.
    static let maxNudgeDB: Double = 10
    static let minOutputDB: Double = -90
    static let maxOutputDB: Double = 0

    static let cueAddress = "/KLANGfabrik/control/AssignCueOut"
    static let recallByIndexAddress = "/KLANGfabrik/control/RecallSnapshotByIndex"
    static let recallNextAddress = "/KLANGfabrik/control/RecallNextSnapshot"
    static let recallPreviousAddress = "/KLANGfabrik/control/RecallPreviousSnapshot"

    /// The mix it changes, if just one.
    var mix: Int? {
        switch self {
        case .channelMute(let mix, _, _), .channelGain(let mix, _, _), .mixOutput(let mix, _): return mix
        case .engineerCue, .recallSnapshot: return nil
        }
    }

    var address: String {
        switch self {
        case .channelMute(let mix, let input, _): return "/Kf/ui/\(mix)/ch/\(input)/mute"
        case .channelGain(let mix, let input, _): return "/Kf/ui/\(mix)/ch/\(input)/gaindB"
        case .mixOutput(let mix, _): return "/Kf/ui/\(mix)/gaindB"
        case .engineerCue: return Self.cueAddress
        case .recallSnapshot(.index): return Self.recallByIndexAddress
        case .recallSnapshot(.next): return Self.recallNextAddress
        case .recallSnapshot(.previous): return Self.recallPreviousAddress
        }
    }

    func arguments(uid: String) -> [KLANGOSCArgument] {
        switch self {
        case .channelMute(_, _, let on): return [.bool(on), .string(uid)]
        case .channelGain(_, _, let dB): return [.float(Float(dB)), .string(uid)]
        case .mixOutput(_, let dB): return [.float(Float(min(Self.maxOutputDB, dB))), .string(uid)]
        case .engineerCue(let mix): return [.int(Int32(clamping: mix)), .string(uid)]
        // KLANG:app numbers snapshots from 1 on screen; the index is assumed to start at 0.
        case .recallSnapshot(.index(let number)): return [.int(Int32(clamping: number - 1)), .string(uid)]
        case .recallSnapshot(.next), .recallSnapshot(.previous): return [.string(uid)]
        }
    }

    func encoded(uid: String) -> Data { KLANGOSC.encode(address: address, arguments: arguments(uid: uid)) }

    /// True when reading the mix again can show whether it landed.
    var isCheckable: Bool { mix != nil }

    /// True when `mix` (as last read) shows this change; nil when the read can't tell.
    func isApplied(in mix: KLANGMix) -> Bool? {
        switch self {
        case .channelMute(_, let input, let on):
            return mix.channels[input].map { $0.isMuted == on }
        case .channelGain(_, let input, let dB):
            return mix.channels[input].map { abs($0.gainDB - dB) < 0.05 }
        case .mixOutput(_, let dB):
            return mix.outputLevelDB.map { abs($0 - dB) < 0.05 }
        case .engineerCue, .recallSnapshot:
            return nil
        }
    }
}

nonisolated enum KLANGSnapshotTarget: Codable, Equatable, Sendable {
    /// Numbered from 1, as KLANG:app shows them.
    case index(Int)
    case next
    case previous
}

// MARK: - Events and state pieces

nonisolated struct KLANGUnitInfo: Equatable, Sendable {
    var serial: String
    var address: String
    /// "KLANG:vokal+"
    var product: String
    /// KLANG OS version, "6.1.3".
    var kos: String
    /// The name set on the processor.
    var unitName: String
    var channelCount: Int
    var mixCount: Int
    var processorUID: String
}

nonisolated enum KLANGRelayedChange: Equatable, Sendable {
    case channelGain(channel: Int, dB: Double)
    case channelMute(channel: Int, on: Bool)
    case channelSolo(channel: Int, on: Bool)
    case channelName(channel: Int, name: String)
    /// The mix master. On processors where it's relative it springs back to 0 and the move
    /// lands in every channel's gain, so the mix has to be read again.
    case masterGain(dB: Double)
    case mixName(String)
    /// Position, width, EQ and the rest: not shown yet.
    case other(parameter: String)
}

nonisolated enum KLANGEvent: Equatable, Sendable {
    case userInfo(mix: Int, name: String, icon: String, unit: KLANGUnitInfo)
    case versionMismatch
    case switchedUser(ok: Bool)
    case stateSegment(KLANGStateSegment)
    case inputMeters([UInt8])
    /// Two per mix, left then right.
    case outputMeters([UInt8])
    case relayed(mix: Int, change: KLANGRelayedChange, sourceUID: String?)
}

nonisolated struct KLANGChannel: Equatable, Sendable {
    /// 1-based processor input.
    var input: Int
    var name: String
    /// ARGB, as the processor stores it.
    var colorARGB: UInt32?
    var isVisible: Bool
    var gainDB: Double
    var isMuted: Bool
    var isSoloed: Bool
    var linkedStereoChannel: Int?
    var groupID: Int?
}

/// One compressed state datagram: up to eight channels of the followed mix, or the
/// closing remote-settings piece.
nonisolated struct KLANGStateSegment: Equatable, Sendable {
    /// Only the first segment of a mix carries the mix's name.
    var mixName: String?
    var outputLevelDB: Double?
    var outputLeft: Int?
    var outputRight: Int?
    var totalChannels: Int?
    var isLastSegment: Bool = false
    var channels: [KLANGChannel] = []
    /// The closing `<RemoteSettings>` piece.
    var isRemoteSettings: Bool = false
}

// MARK: - State XML

/// Parses the `<BinauralMonitorSettings>` XML inside a state datagram.
nonisolated enum KLANGStateXML {
    static func parse(_ xml: String) -> KLANGStateSegment? {
        guard let data = xml.data(using: .utf8) else { return nil }
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        _ = parser.parse()
        return delegate.sawRoot ? delegate.segment : nil
    }

    private nonisolated final class Delegate: NSObject, XMLParserDelegate {
        var segment = KLANGStateSegment()
        var sawRoot = false

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes: [String: String] = [:]) {
            switch elementName {
            case "BinauralMonitorSettings":
                sawRoot = true
            case "User":
                segment.mixName = attributes["Name"]
                segment.outputLevelDB = attributes["OutputLeveldB"].flatMap(Double.init)
                segment.outputLeft = attributes["OutChannelLeft"].flatMap { Int($0) }
                segment.outputRight = attributes["OutChannelRight"].flatMap { Int($0) }
            case "ChannelSettingsList":
                segment.totalChannels = attributes["TotalChannels"].flatMap { Int($0) }
                segment.isLastSegment = attributes["LastSeg"] == "1"
            case "ChannelSettings":
                guard let input = attributes["InputChannel"].flatMap({ Int($0) }) else { return }
                let linked = attributes["LinkedStereoChannel"].flatMap { Int($0) }
                segment.channels.append(KLANGChannel(
                    input: input,
                    name: attributes["Name"] ?? "",
                    colorARGB: attributes["Color"].flatMap { UInt32($0, radix: 16) },
                    isVisible: attributes["Visible"] != "0",
                    gainDB: attributes["ChannelGaindB"].flatMap(Double.init) ?? 0,
                    isMuted: attributes["Mute"] == "1",
                    isSoloed: attributes["Solo"] == "1",
                    linkedStereoChannel: (linked ?? -1) >= 0 ? linked : nil,
                    groupID: attributes["GroupID"].flatMap { Int($0) }
                ))
            case "RemoteSettings":
                segment.isRemoteSettings = true
            default:
                break
            }
        }
    }
}

// MARK: - OSC

nonisolated enum KLANGOSCArgument: Equatable, Sendable {
    case int(Int32)
    case float(Float)
    case string(String)
    case bool(Bool)
    case blob(Data)
    case other(Character)
}

nonisolated struct KLANGOSCMessage: Equatable, Sendable {
    var address: String
    var arguments: [KLANGOSCArgument]
}

/// Just enough OSC 1.0 for KLANG: messages, nested bundles, and the i f s b T F N tags.
nonisolated enum KLANGOSC {
    static func encode(address: String, arguments: [KLANGOSCArgument]) -> Data {
        var tags = ","
        var payload = Data()
        for argument in arguments {
            switch argument {
            case .int(let value):
                tags += "i"
                appendBigEndian(UInt32(bitPattern: value), to: &payload)
            case .float(let value):
                tags += "f"
                appendBigEndian(value.bitPattern, to: &payload)
            case .string(let value):
                tags += "s"
                payload.append(paddedString(value))
            case .bool(let value):
                tags += value ? "T" : "F"
            case .blob(let data):
                tags += "b"
                appendBigEndian(UInt32(data.count), to: &payload)
                payload.append(data)
                payload.append(contentsOf: [UInt8](repeating: 0, count: (4 - data.count % 4) % 4))
            case .other:
                continue
            }
        }
        var data = paddedString(address)
        data.append(paddedString(tags))
        data.append(payload)
        return data
    }

    static func decode(_ data: Data) -> [KLANGOSCMessage] {
        let bytes = [UInt8](data)
        var messages: [KLANGOSCMessage] = []
        decode(bytes[...], into: &messages, depth: 0)
        return messages
    }

    private static func decode(_ bytes: ArraySlice<UInt8>, into messages: inout [KLANGOSCMessage], depth: Int) {
        guard depth < 8, let first = bytes.first else { return }
        if first == UInt8(ascii: "#") {
            guard bytes.count >= 16, String(decoding: bytes.prefix(7), as: UTF8.self) == "#bundle" else { return }
            var index = bytes.startIndex + 16
            while index + 4 <= bytes.endIndex {
                let length = Int(readUInt32(bytes, at: index))
                index += 4
                guard length >= 0, index + length <= bytes.endIndex else { return }
                decode(bytes[index..<(index + length)], into: &messages, depth: depth + 1)
                index += length
            }
            return
        }
        guard first == UInt8(ascii: "/"), let message = decodeMessage(bytes) else { return }
        messages.append(message)
    }

    private static func decodeMessage(_ bytes: ArraySlice<UInt8>) -> KLANGOSCMessage? {
        var index = bytes.startIndex
        guard let address = readString(bytes, at: &index) else { return nil }
        guard index < bytes.endIndex else { return KLANGOSCMessage(address: address, arguments: []) }
        guard let tags = readString(bytes, at: &index), tags.first == "," else {
            return KLANGOSCMessage(address: address, arguments: [])
        }
        var arguments: [KLANGOSCArgument] = []
        for tag in tags.dropFirst() {
            switch tag {
            case "i":
                guard index + 4 <= bytes.endIndex else { return nil }
                arguments.append(.int(Int32(bitPattern: readUInt32(bytes, at: index))))
                index += 4
            case "f":
                guard index + 4 <= bytes.endIndex else { return nil }
                arguments.append(.float(Float(bitPattern: readUInt32(bytes, at: index))))
                index += 4
            case "s", "S":
                guard let value = readString(bytes, at: &index) else { return nil }
                arguments.append(.string(value))
            case "b":
                guard index + 4 <= bytes.endIndex else { return nil }
                let length = Int(readUInt32(bytes, at: index))
                index += 4
                guard length >= 0, index + length <= bytes.endIndex else { return nil }
                arguments.append(.blob(Data(bytes[index..<(index + length)])))
                index = min(bytes.endIndex, index + ((length + 3) & ~3))
            case "T":
                arguments.append(.bool(true))
            case "F":
                arguments.append(.bool(false))
            case "h", "d", "t":
                guard index + 8 <= bytes.endIndex else { return nil }
                arguments.append(.other(tag))
                index += 8
            default:
                arguments.append(.other(tag))
            }
        }
        return KLANGOSCMessage(address: address, arguments: arguments)
    }

    private static func readString(_ bytes: ArraySlice<UInt8>, at index: inout Int) -> String? {
        guard index < bytes.endIndex, let end = bytes[index...].firstIndex(of: 0) else { return nil }
        let value = String(decoding: bytes[index..<end], as: UTF8.self)
        let consumed = end - index + 1
        index = min(bytes.endIndex, index + ((consumed + 3) & ~3))
        return value
    }

    private static func readUInt32(_ bytes: ArraySlice<UInt8>, at index: Int) -> UInt32 {
        UInt32(bytes[index]) << 24 | UInt32(bytes[index + 1]) << 16 | UInt32(bytes[index + 2]) << 8 | UInt32(bytes[index + 3])
    }

    private static func paddedString(_ value: String) -> Data {
        var data = Data(value.utf8)
        data.append(0)
        data.append(contentsOf: [UInt8](repeating: 0, count: (4 - data.count % 4) % 4))
        return data
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        data.append(contentsOf: [UInt8(value >> 24), UInt8((value >> 16) & 0xFF), UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)])
    }
}
