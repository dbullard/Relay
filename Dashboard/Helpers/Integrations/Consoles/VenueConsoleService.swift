//
//  VenueConsoleService.swift
//  Relay
//
//  Avid VENUE | S6L OSC integration (software 8.2+). VENUE's OSC is event/trigger-routed —
//  there is no fixed, Avid-published address space like X32/WING — so this service sends
//  raw address+value messages built from per-device address templates the operator
//  configures to match Events they've built in VENUE's own Events editor. See
//  docs/superpowers/specs/2026-07-30-avid-venue-s6l-integration-design.md.
//

import Foundation
import Network
import Combine

@MainActor
final class VenueConsoleService: ObservableObject {
    enum ConnectionStatus: String {
        case disconnected
        case ready
    }

    @Published private(set) var connectionStatus: ConnectionStatus = .disconnected

    private let externalDeviceId: UUID
    private var host: String
    private var port: UInt16
    private var transportMode: VenueOSCTransportMode
    private var framing: VenueOSCFraming = .slip

    private var oscConnection: NWConnection?
    private var currentHost: String = ""
    private var currentPort: UInt16 = 0
    private var currentTransportMode: VenueOSCTransportMode = .tcp

    init(host: String, port: UInt16, transportMode: VenueOSCTransportMode, externalDeviceId: UUID) {
        self.host = host
        self.port = port
        self.transportMode = transportMode
        self.externalDeviceId = externalDeviceId
    }

    func updateFromDevice(_ device: ExternalDeviceConfig) {
        host = device.host
        port = device.port
        transportMode = device.venueTransportMode ?? .tcp
        framing = device.venueOSCFraming ?? .slip
    }

    /// Sends a raw OSC message built from an operator-configured address template.
    /// Returns a failure message when nothing was sent. In TCP mode the message is sent only
    /// once the connection is ready; if it isn't ready within the connect timeout the attempt
    /// is dropped, so a console that comes back later never receives a stale command.
    func send(address: String, value: OSCValue) async -> String? {
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return "VENUE action has no OSC address" }
        configureConnectionIfNeeded()
        guard let conn = oscConnection else { return "VENUE host or port isn't set" }

        if transportMode == .tcp {
            let ready = await Self.waitUntilReady(conn, timeout: ConsoleTransportTimeouts.tcpConnect)
            guard ready else {
                if oscConnection === conn {
                    conn.cancel()
                    oscConnection = nil
                    connectionStatus = .disconnected
                }
                return "Couldn't connect to the VENUE console over TCP"
            }
        }

        let packet = OSCCodec.encode(message: OSCMessage(address: trimmedAddress, args: [value]))
        let payload = transportMode == .tcp ? Self.framedForTCP(packet, framing: framing) : packet
        conn.send(content: payload, completion: .contentProcessed { _ in })
        return nil
    }

    /// One OSC packet framed for a TCP stream. OSC 1.1 uses double-ended SLIP (RFC 1055):
    /// END (C0) before and after, with C0 sent as DB DC and DB as DB DD. OSC 1.0 puts the
    /// packet's size in front as a big-endian int32.
    nonisolated static func framedForTCP(_ packet: Data, framing: VenueOSCFraming) -> Data {
        switch framing {
        case .slip:
            let end: UInt8 = 0xC0, esc: UInt8 = 0xDB
            var out = Data([end])
            out.reserveCapacity(packet.count + 2)
            for byte in packet {
                switch byte {
                case end: out.append(contentsOf: [esc, 0xDC])
                case esc: out.append(contentsOf: [esc, 0xDD])
                default: out.append(byte)
                }
            }
            out.append(end)
            return out
        case .lengthPrefix:
            var size = UInt32(packet.count).bigEndian
            var out = Data(bytes: &size, count: 4)
            out.append(packet)
            return out
        }
    }

    /// Polls the connection state until it is ready, gives up (failed, waiting, cancelled),
    /// or the timeout passes.
    private static func waitUntilReady(_ conn: NWConnection, timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            switch conn.state {
            case .ready:
                return true
            case .failed, .waiting, .cancelled:
                return false
            default:
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        if case .ready = conn.state { return true }
        return false
    }

    func stop() {
        oscConnection?.cancel()
        oscConnection = nil
        connectionStatus = .disconnected
    }

    // MARK: - OSC

    private func configureConnectionIfNeeded() {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, port != 0 else { return }

        if oscConnection != nil, trimmedHost == currentHost, port == currentPort, transportMode == currentTransportMode {
            return
        }
        currentHost = trimmedHost
        currentPort = port
        currentTransportMode = transportMode

        oscConnection?.cancel()
        let nwHost = NWEndpoint.Host(trimmedHost)
        let nwPort = NWEndpoint.Port(rawValue: port)!
        let params: NWParameters = transportMode == .tcp ? .tcp : .udp
        if transportMode == .udp {
            params.allowFastOpen = true
        }
        let conn = NWConnection(host: nwHost, port: nwPort, using: params)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            guard let self, let conn else { return }
            DispatchQueue.main.async {
                // Ignore stale callbacks from a connection that's already been superseded/replaced.
                guard self.oscConnection === conn else { return }
                switch state {
                case .ready:
                    self.connectionStatus = .ready
                case .failed, .cancelled:
                    self.oscConnection = nil
                    self.connectionStatus = .disconnected
                case .waiting:
                    // TCP to an offline or refusing console parks here forever; drop it so
                    // nothing buffered is delivered late and the next send starts fresh.
                    if self.currentTransportMode == .tcp {
                        conn.cancel()
                        self.oscConnection = nil
                        self.connectionStatus = .disconnected
                    }
                default:
                    break
                }
            }
        }
        oscConnection = conn
        conn.start(queue: .global(qos: .userInitiated))
        conn.discardReplies(isStream: transportMode == .tcp) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                // Forget it before closing, so the next send opens a new connection.
                if let self, self.oscConnection === conn {
                    self.oscConnection = nil
                    self.connectionStatus = .disconnected
                }
                conn.cancel()
            }
        }
    }

    // MARK: - Trigger values

    /// The S6L's OSC triggers are "Message Received", "Integer" (>, <, =) and "Boolean";
    /// there is no float trigger (VENUE 8.2 OSC page). So level and pan go out as integers
    /// an Event can compare against.

    /// Level in whole dB, -90...10 (for example -10 for -10 dB).
    nonisolated static func levelTriggerValue(db: Double) -> Int32 {
        Int32(max(-90.0, min(10.0, db)).rounded())
    }

    /// Pan from -100 (full left) through 0 (centre) to 100 (full right).
    nonisolated static func panTriggerValue(normalized: Double) -> Int32 {
        Int32((max(-1.0, min(1.0, normalized)) * 100.0).rounded())
    }

    // MARK: - Address template substitution

    /// Substitutes `{channel}` in a template with the 1-based channel index.
    /// `nonisolated` because this is a pure function that touches no actor-isolated state,
    /// and tests need to call it synchronously without hopping onto the main actor.
    nonisolated static func filledAddress(template: String, channel: Int) -> String {
        template.replacingOccurrences(of: "{channel}", with: String(channel))
    }

    /// Substitutes `{scene}` in a template with the trimmed scene identifier.
    /// `nonisolated` for the same reason as `filledAddress(template:channel:)` above.
    nonisolated static func filledAddress(template: String, scene: String) -> String {
        template.replacingOccurrences(of: "{scene}", with: scene)
    }
}

@MainActor
final class VenueConsoleServiceRegistry: ObservableObject {
    static let shared = VenueConsoleServiceRegistry()

    private var services: [UUID: VenueConsoleService] = [:]
    private var cancellable: AnyCancellable?

    private init() {
        cancellable = ExternalDevicesStore.shared.$devices
            .receive(on: RunLoop.main)
            .sink { [weak self] devices in
                self?.syncDevices(devices)
            }
    }

    func service(for device: ExternalDeviceConfig) -> VenueConsoleService? {
        guard device.consoleModelIdentifier == AudioConsoleModel.avidVenueS6L.rawValue else { return nil }
        if let existing = services[device.id] {
            existing.updateFromDevice(device)
            return existing
        }

        let service = VenueConsoleService(
            host: device.host,
            port: device.port,
            transportMode: device.venueTransportMode ?? .tcp,
            externalDeviceId: device.id
        )
        services[device.id] = service
        return service
    }

    private func syncDevices(_ devices: [ExternalDeviceConfig]) {
        let venueDevices = devices.filter { $0.consoleModelIdentifier == AudioConsoleModel.avidVenueS6L.rawValue }
        let activeIds = Set(venueDevices.map { $0.id })

        for device in venueDevices {
            _ = service(for: device)
        }

        let toRemove = services.keys.filter { !activeIds.contains($0) }
        for id in toRemove {
            services[id]?.stop()
            services[id] = nil
        }
    }
}
