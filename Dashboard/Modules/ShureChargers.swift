//
//  ShureChargers.swift
//  Relay
//
//  Shure networked battery chargers (SBC220, SBC240, SBC840, SBC840M): which bays hold a
//  battery, how charged each is, how long until full, its health, and any charger error.
//  They speak the same TCP 2202 command strings as the receivers, with the bay number in
//  place of the channel (0 means the whole charger).
//

import Combine
import Foundation
import Network

/// A charger the Shure Overview tile watches.
struct ShureChargerConfig: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String = ""
    var host: String = ""
    var port: Int = 2202
}

struct ShureChargerBay: Equatable, Identifiable {
    let index: Int
    var batteryPresent: Bool?
    var chargePercent: Int?
    var healthPercent: Int?
    var cycleCount: Int?
    /// The charger's own state word, e.g. NORMAL, FULL, WARM, READY_TO_STORE.
    var state: String?
    var errorCode: Int?
    var minutesToFull: Int?
    var isFull = false
    var temperatureC: Int?

    var id: Int { index }

    enum Tone: Equatable { case good, charging, warning, bad, empty }

    var hasBattery: Bool {
        if let batteryPresent { return batteryPresent }
        return state.map { $0 != "NO_BATT" } ?? (chargePercent != nil)
    }

    /// The charger's error in words, or nil when there's none.
    var errorText: String? {
        switch errorCode {
        case nil, 0, 255: return state == "ERROR" ? "Charger error" : nil
        case 1: return "Unknown battery module"
        case 2: return "Battery not recognized"
        case 3: return "Deep discharge recovery failed"
        case 4: return "Charge failed"
        case 5: return "Check battery"
        case 6: return "Check charger"
        case 7: return "Can't talk to the battery"
        default: return "Error \(errorCode ?? 0)"
        }
    }

    /// One line for the bay, and how worried to be about it.
    var summary: (text: String, tone: Tone) {
        guard hasBattery else { return ("Empty", .empty) }
        if let error = errorText { return (error, .bad) }
        let percent = chargePercent.map { "\($0)%" }
        switch state {
        case "FULL", "WARM_FULL":
            return ("Full", .good)
        case "READY_TO_STORE":
            return (["Ready to store", percent].compactMap { $0 }.joined(separator: " · "), .good)
        case "HOT":
            return ("Too hot to charge", .warning)
        case "COLD":
            return ("Too cold to charge", .warning)
        case "DISCHARGING", "DISCHARGING_WARM", "DISCHARGING_COLD", "DISCHARGE_CALC":
            return (["Discharging for storage", percent].compactMap { $0 }.joined(separator: " · "), .charging)
        default:
            break
        }
        if isFull { return ("Full", .good) }
        var parts = ["Charging"]
        if let percent { parts.append(percent) }
        if let minutes = minutesToFull { parts.append("\(WirelessAlertEvaluator.durationText(minutes: minutes)) to full") }
        if state == "WARM" { parts.append("warm") }
        return (parts.joined(separator: " · "), .charging)
    }
}

struct ShureChargerState: Equatable {
    enum Connection: Equatable {
        case connecting
        case connected
        case offline(String)
    }

    var connection: Connection = .connecting
    var model: String?
    var deviceName: String?
    var bays: [Int: ShureChargerBay] = [:]

    var sortedBays: [ShureChargerBay] { bays.values.sorted { $0.index < $1.index } }

    /// Counts for the summary chip.
    var fullCount: Int { bays.values.filter { $0.hasBattery && $0.summary.tone == .good }.count }
    var chargingCount: Int { bays.values.filter { $0.hasBattery && $0.summary.tone == .charging }.count }
    var problemCount: Int { bays.values.filter { $0.hasBattery && ($0.summary.tone == .bad || $0.summary.tone == .warning) }.count }
}

enum ShureChargerParser {
    /// Applies one line (with or without its angle brackets). Returns whether anything changed.
    @discardableResult
    static func apply(line rawLine: String, to state: inout ShureChargerState) -> Bool {
        let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "<> \r\n\t"))
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 4, parts[0].uppercased() == "REP", let bay = Int(parts[1]) else { return false }
        let key = parts[2].uppercased()
        let value = parts[3].uppercased()
        let before = state

        if bay == 0 {
            switch key {
            case "MODEL":
                state.model = braced(line)?.components(separatedBy: " ").first.flatMap { $0.isEmpty ? nil : $0 }
            case "DEVICE_ID":
                state.deviceName = braced(line).flatMap { $0.isEmpty ? nil : $0 }
            default:
                break
            }
            return state != before
        }

        var slot = state.bays[bay] ?? ShureChargerBay(index: bay)
        switch key {
        case "BATT_DETECTED":
            slot.batteryPresent = value == "YES" ? true : (value == "NO" ? false : nil)
        case "BATT_CHARGE":
            slot.chargePercent = Int(value).flatMap { $0 <= 100 ? $0 : nil }
        case "BATT_HEALTH":
            slot.healthPercent = Int(value).flatMap { $0 <= 100 ? $0 : nil }
        case "BATT_CYCLE":
            slot.cycleCount = Int(value).flatMap { $0 < 65_534 ? $0 : nil }
        case "BATT_STATE":
            slot.state = value
        case "BATT_ERROR":
            slot.errorCode = Int(value)
        case "BATT_TIME_TO_FULL":
            // Minutes up to 65528; 65529 means full; higher values are calculating/error/unknown.
            if let minutes = Int(value) {
                slot.isFull = minutes == 65_529
                slot.minutesToFull = minutes <= 65_528 ? minutes : nil
            }
        case "BATT_TEMP_C":
            // Reported with a +40 offset.
            slot.temperatureC = Int(value).flatMap { $0 == 255 ? nil : $0 - 40 }
        default:
            return false
        }
        state.bays[bay] = slot
        return state != before
    }

    private static func braced(_ line: String) -> String? {
        guard let open = line.firstIndex(of: "{"), let close = line[open...].firstIndex(of: "}") else { return nil }
        return line[line.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
    }
}

/// One TCP connection to a charger.
@MainActor
final class ShureChargerConnection {
    private let host: String
    private let port: Int
    private let onLine: (String) -> Void
    private let onConnection: (ShureChargerState.Connection) -> Void

    private var connection: NWConnection?
    private var buffer = ""
    /// How often a full read is asked for (shortened by tests).
    private let refreshInterval: TimeInterval
    private let initialRetryDelay: TimeInterval
    private var retryDelay: TimeInterval
    private var lastHeardAt = Date()
    private var retryWork: DispatchWorkItem?
    private var refreshTimer: Timer?
    private var stopped = false

    init(
        host: String,
        port: Int,
        refreshInterval: TimeInterval = 60,
        initialRetryDelay: TimeInterval = 5,
        onLine: @escaping (String) -> Void,
        onConnection: @escaping (ShureChargerState.Connection) -> Void
    ) {
        self.host = host
        self.port = port
        self.refreshInterval = refreshInterval
        self.initialRetryDelay = initialRetryDelay
        self.retryDelay = initialRetryDelay
        self.onLine = onLine
        self.onConnection = onConnection
    }

    func start() {
        stopped = false
        connect()
    }

    func stop() {
        stopped = true
        retryWork?.cancel()
        retryWork = nil
        refreshTimer?.invalidate()
        refreshTimer = nil
        connection?.cancel()
        connection = nil
    }

    private func connect() {
        guard !stopped, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        onConnection(.connecting)
        buffer = ""
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handle(state, for: connection) }
        }
        connection.start(queue: .main)
    }

    private func handle(_ state: NWConnection.State, for connection: NWConnection) {
        guard connection === self.connection else { return }
        switch state {
        case .ready:
            retryDelay = initialRetryDelay
            lastHeardAt = Date()
            onConnection(.connected)
            send("GET 0 ALL")
            receive(on: connection)
            // The charger reports changes as they happen; a full read now and then
            // keeps the connection busy enough to notice when it drops. A charger that
            // answered nothing since the last read is treated as gone: a connection that
            // stays open but silent never fails by itself.
            refreshTimer?.invalidate()
            refreshTimer = Timer.scheduledTimer(withTimeInterval: refreshInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refreshOrDropIfSilent() }
            }
        case .failed(let error):
            fail(error.localizedDescription)
        case .waiting(let error):
            fail(error.localizedDescription)
        case .cancelled:
            break
        default:
            break
        }
    }

    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                guard let self, connection === self.connection else { return }
                if let data, !data.isEmpty {
                    self.lastHeardAt = Date()
                }
                if let data, let text = String(data: data, encoding: .utf8) {
                    self.consume(text)
                }
                if let error {
                    self.fail(error.localizedDescription)
                } else if isComplete {
                    self.fail("The charger closed the connection.")
                } else {
                    self.receive(on: connection)
                }
            }
        }
    }

    private func refreshOrDropIfSilent() {
        if Date().timeIntervalSince(lastHeardAt) > refreshInterval * 1.5 {
            fail("The charger stopped answering.")
            return
        }
        send("GET 0 ALL")
    }

    private func consume(_ text: String) {
        buffer += text
        while let end = buffer.firstIndex(of: ">") {
            let frame = String(buffer[...end])
            buffer.removeSubrange(...end)
            onLine(frame)
        }
        if buffer.count > 16_384 { buffer = "" }
    }

    private func send(_ body: String) {
        connection?.send(content: Data("< \(body) >".utf8), completion: .contentProcessed { _ in })
    }

    private func fail(_ reason: String) {
        refreshTimer?.invalidate()
        refreshTimer = nil
        connection?.cancel()
        connection = nil
        onConnection(.offline(reason))
        guard !stopped else { return }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + retryDelay, execute: work)
        retryDelay = min(retryDelay * 2, 60)
    }
}

/// Shares one connection per charger across every tile that shows it, only while a tile
/// showing it is live.
@MainActor
final class ShureChargerHub: ObservableObject {
    static let shared = ShureChargerHub()

    @Published private(set) var states: [UUID: ShureChargerState] = [:]

    private var wanted: [UUID: [ShureChargerConfig]] = [:]
    private var connections: [UUID: (config: ShureChargerConfig, connection: ShureChargerConnection)] = [:]

    /// Sets the chargers one tile needs connected; an empty list releases them.
    func setChargers(_ chargers: [ShureChargerConfig], for instance: UUID) {
        let usable = chargers.filter { !$0.host.trimmingCharacters(in: .whitespaces).isEmpty }
        if usable.isEmpty {
            wanted.removeValue(forKey: instance)
        } else {
            wanted[instance] = usable
        }
        reconcile()
    }

    private func reconcile() {
        var desired: [UUID: ShureChargerConfig] = [:]
        for config in wanted.values.flatMap({ $0 }) { desired[config.id] = config }

        for (id, entry) in connections where desired[id] != entry.config {
            entry.connection.stop()
            connections.removeValue(forKey: id)
            states.removeValue(forKey: id)
        }
        for (id, config) in desired where connections[id] == nil {
            let host = config.host.trimmingCharacters(in: .whitespaces)
            let connection = ShureChargerConnection(
                host: host,
                port: config.port,
                onLine: { [weak self] line in self?.ingest(line, for: id) },
                onConnection: { [weak self] state in self?.setConnection(state, for: id) }
            )
            connections[id] = (config, connection)
            states[id] = ShureChargerState()
            connection.start()
        }
    }

    private func ingest(_ line: String, for id: UUID) {
        guard var state = states[id] else { return }
        if ShureChargerParser.apply(line: line, to: &state) { states[id] = state }
    }

    private func setConnection(_ connection: ShureChargerState.Connection, for id: UUID) {
        guard var state = states[id], state.connection != connection else { return }
        state.connection = connection
        states[id] = state
    }
}
