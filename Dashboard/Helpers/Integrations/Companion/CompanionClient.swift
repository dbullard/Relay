//
//  CompanionClient.swift
//  Relay
//
//  Talks to Bitfocus Companion's HTTP remote control: presses buttons, sets custom
//  variables, reads values and lists the devices Companion controls. Every answer becomes a
//  typed result; nothing here retries.
//

import Foundation

/// Where a Companion is on the network.
nonisolated struct CompanionEndpoint: Codable, Hashable, Sendable {
    static let defaultPort = 8000

    var host: String
    var port: Int

    init(host: String, port: Int = CompanionEndpoint.defaultPort) {
        self.host = host
        self.port = port
    }

    /// Accepts "host", "host:port" or a pasted "http://host:port/…". Nil when no host is left.
    init?(userInput: String) {
        let trimmed = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let address = trimmed.contains("://") ? trimmed : "http://\(trimmed)"
        guard let parts = URLComponents(string: address), let host = parts.host, !host.isEmpty else { return nil }
        self.init(host: host, port: parts.port ?? Self.defaultPort)
    }
}

/// A button's position, as Companion shows it: page/row/column. Rows and columns start at 0
/// and can be negative.
nonisolated struct CompanionLocation: Codable, Hashable, Sendable {
    var page: Int
    var row: Int
    var column: Int

    var label: String { "\(page)/\(row)/\(column)" }
}

nonisolated enum CompanionVariable: Codable, Hashable, Sendable {
    /// A value from a device Companion controls, such as `atem` / `pgm1_input`.
    case connection(label: String, name: String)
    case custom(name: String)

    var name: String {
        switch self {
        case .connection(_, let name), .custom(let name): return name
        }
    }

    /// As Companion shows it and copies it: `$(atem:pgm1_input)`, or `$(custom:name)` for a
    /// custom variable.
    var token: String {
        switch self {
        case .connection(let label, let name): return "$(\(label):\(name))"
        case .custom(let name): return "$(custom:\(name))"
        }
    }

    /// Reads `token`'s form, with or without the `$(…)`. Nil when it isn't one variable.
    init?(userInput: String) {
        var text = userInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("$("), text.hasSuffix(")") { text = String(text.dropFirst(2).dropLast()) }
        guard !text.contains("$("), let colon = text.firstIndex(of: ":") else { return nil }
        let label = text[..<colon].trimmingCharacters(in: .whitespaces)
        let name = text[text.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        guard !label.isEmpty, !name.isEmpty else { return nil }
        self = label == "custom" ? .custom(name: name) : .connection(label: label, name: name)
    }
}

nonisolated enum CompanionCommand: Hashable, Sendable {
    case press(CompanionLocation)
    case down(CompanionLocation)
    case up(CompanionLocation)
    case rotateLeft(CompanionLocation)
    case rotateRight(CompanionLocation)
    case setCustomVariable(name: String, value: String)

    /// The button it's for, or nil when it sets a variable.
    var location: CompanionLocation? {
        switch self {
        case .press(let spot), .down(let spot), .up(let spot), .rotateLeft(let spot), .rotateRight(let spot): return spot
        case .setCustomVariable: return nil
        }
    }
}

nonisolated enum CompanionError: Error, Equatable, LocalizedError {
    case noButton(CompanionLocation)
    case badLocation
    case variableNotFound(String)
    case remoteControlOff
    case noAnswer
    case unreachable(String)
    case notSupported
    /// Waited too long behind an earlier command, so it was dropped.
    case expired
    case unexpected(Int)

    var errorDescription: String? {
        switch self {
        case .noButton(let location):
            return "There's no button at \(location.label) in Companion. Check the page, row and column."
        case .badLocation:
            return "Companion didn't accept that button position."
        case .variableNotFound(let name):
            return "Companion has no variable called “\(name)”."
        case .remoteControlOff:
            return "Companion's HTTP API is turned off. Turn it on in Companion under Settings › Protocols."
        case .noAnswer:
            return "Companion didn't answer within 2 seconds. Check in Companion whether it went through."
        case .unreachable(let reason):
            return "Relay couldn't reach Companion: \(reason)"
        case .notSupported:
            return "This Companion doesn't list its devices. That needs Companion 4.3 or later."
        case .expired:
            return "Not sent: Companion was still busy with an earlier command."
        case .unexpected(let status):
            return "Companion answered with an error (\(status))."
        }
    }

    /// For when Relay only asked for something, so nothing can have "gone through".
    var readingDescription: String {
        self == .noAnswer ? "Companion didn't answer within 2 seconds." : localizedDescription
    }
}

/// A device Companion controls (Companion calls it a connection).
nonisolated struct CompanionDevice: Decodable, Equatable, Sendable {
    struct Status: Decodable, Equatable, Sendable {
        var category: String?
        var level: String?
        var message: String?
    }

    var id: String
    var label: String
    var moduleId: String?
    var enabled: Bool
    var status: Status?
}

nonisolated struct CompanionClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let timeout: TimeInterval = 2

    private let transport: Transport

    init(transport: @escaping Transport = CompanionClient.urlSession) {
        self.transport = transport
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        // The request timeout restarts whenever data arrives; this is the limit overall.
        configuration.timeoutIntervalForResource = timeout * 2
        // Reading values uses up to 4 at a time, which is all an iPad allows by default: leave
        // room so a press never waits behind them.
        configuration.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: configuration)
    }()

    static let urlSession: Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    // MARK: Commands

    func send(_ command: CompanionCommand, to endpoint: CompanionEndpoint) async -> Result<Void, CompanionError> {
        let path: [String]
        var value: String?
        var location: CompanionLocation?
        var variable: String?
        switch command {
        case .press(let spot): location = spot; path = Self.buttonPath(spot, "press")
        case .down(let spot): location = spot; path = Self.buttonPath(spot, "down")
        case .up(let spot): location = spot; path = Self.buttonPath(spot, "up")
        case .rotateLeft(let spot): location = spot; path = Self.buttonPath(spot, "rotate-left")
        case .rotateRight(let spot): location = spot; path = Self.buttonPath(spot, "rotate-right")
        case .setCustomVariable(let name, let text):
            path = ["custom-variable", name, "value"]
            value = text
            variable = name
        }
        switch await answer(to: "POST", path, value: value, at: endpoint) {
        case .failure(let error):
            return .failure(error)
        case .success(let (status, _)):
            switch status {
            case 200:
                return .success(())
            // Companion answers an empty position with a success code and does nothing.
            case 204 where location != nil:
                return .failure(location.map(CompanionError.noButton) ?? .badLocation)
            case 400 where location != nil:
                return .failure(.badLocation)
            case 404 where variable != nil:
                return .failure(.variableNotFound(variable ?? ""))
            default:
                return .failure(.unexpected(status))
            }
        }
    }

    private static func buttonPath(_ location: CompanionLocation, _ action: String) -> [String] {
        ["location", String(location.page), String(location.row), String(location.column), action]
    }

    // MARK: Reading

    func value(of variable: CompanionVariable, at endpoint: CompanionEndpoint) async -> Result<String, CompanionError> {
        let path: [String]
        switch variable {
        case .connection(let label, let name): path = ["variable", label, name, "value"]
        case .custom(let name): path = ["custom-variable", name, "value"]
        }
        return await answer(to: "GET", path, at: endpoint).flatMap { status, data in
            switch status {
            case 200: return .success(String(decoding: data, as: UTF8.self))
            case 404: return .failure(.variableNotFound(variable.name))
            default: return .failure(.unexpected(status))
            }
        }
    }

    func devices(at endpoint: CompanionEndpoint) async -> Result<[CompanionDevice], CompanionError> {
        await answer(to: "GET", ["connections"], at: endpoint).flatMap { status, data in
            switch status {
            case 200:
                // Something else on this port can answer 200 with a web page.
                guard let devices = try? JSONDecoder().decode([CompanionDevice].self, from: data) else {
                    return .failure(.notSupported)
                }
                return .success(devices)
            case 404: return .failure(.notSupported)
            default: return .failure(.unexpected(status))
            }
        }
    }

    // MARK: Request

    private static let pathPartAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
    /// `+` and `&` mean something in a query, so they're escaped too.
    private static let queryValueAllowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "+&=;?/"))

    private func answer(
        to method: String, _ path: [String], value: String? = nil, at endpoint: CompanionEndpoint
    ) async -> Result<(Int, Data), CompanionError> {
        var parts = URLComponents()
        parts.scheme = "http"
        parts.host = endpoint.host
        parts.port = endpoint.port
        parts.percentEncodedPath = "/api/" + path.map {
            $0.addingPercentEncoding(withAllowedCharacters: Self.pathPartAllowed) ?? $0
        }.joined(separator: "/")
        if let value {
            // In the query rather than the body: Companion refuses an empty body, so a
            // variable could never be cleared.
            parts.percentEncodedQuery = "value=" + (value.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? "")
        }
        guard !endpoint.host.isEmpty, let url = parts.url else {
            return .failure(.unreachable("“\(endpoint.host)” isn't a valid address."))
        }
        var request = URLRequest(url: url, timeoutInterval: Self.timeout)
        request.httpMethod = method
        do {
            let (data, response) = try await transport(request)
            guard response.statusCode != 403 else { return .failure(.remoteControlOff) }
            return .success((response.statusCode, data))
        } catch let error as URLError where error.code == .timedOut {
            return .failure(.noAnswer)
        } catch {
            return .failure(.unreachable(error.localizedDescription))
        }
    }
}
