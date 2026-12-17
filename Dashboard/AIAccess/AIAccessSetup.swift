//
//  AIAccessSetup.swift
//  Relay
//
//  What someone pastes into Claude to connect it to this copy of Relay.
//

import Foundation

nonisolated struct AIAccessSetup: Equatable {
    /// The helper inside this copy of Relay.
    let helperPath: String
    /// Relay is somewhere it won't stay, such as Downloads, so a path to it would soon be wrong.
    let hasToMove: Bool

    init(appURL: URL = Bundle.main.bundleURL, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        let app = appURL.standardizedFileURL.path
        helperPath = app + "/Contents/Helpers/relay-mcp"
        hasToMove = !app.hasPrefix("/Applications/") && !app.hasPrefix(home.appendingPathComponent("Applications").path + "/")
    }

    /// For the Terminal. Without `--scope user`, it would only work in the folder it was pasted in.
    var claudeCodeCommand: String { "claude mcp add --scope user --transport stdio relay -- \(Self.quoted(helperPath))" }

    /// For the Claude desktop app's settings file.
    var claudeDesktopJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        let settings = ["mcpServers": ["relay": ["command": helperPath]]]
        return (try? encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    private static func quoted(_ path: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-")
        guard path.unicodeScalars.contains(where: { !safe.contains($0) }) else { return path }
        return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
