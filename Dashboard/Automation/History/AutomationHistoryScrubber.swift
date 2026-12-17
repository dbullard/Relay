//
//  AutomationHistoryScrubber.swift
//  Relay
//
//  Takes addresses, sign-ins and names out of failure text before it's saved in the automation
//  history. It would rather remove too much than too little.
//

import Foundation

nonisolated enum AutomationHistoryScrubber {
    static let maxLength = 200

    /// In order: whole addresses go before the parts of them that later rules look for.
    private static let rules: [(pattern: String, replacement: String)] = [
        (#"[A-Za-z][A-Za-z0-9+.\-]*://\S+"#, "[address]"),
        (#"[\w.+\-]+@[\w\-]+(\.[\w\-]+)+"#, "[address]"),
        (#"/(Users|Volumes|private|home|var|tmp)/\S+"#, "[path]"),
        (#"(?i)\b(bearer|basic)\s+[^\s",]+"#, "[hidden]"),
        (#"(?i)["']?[\w\-]*(token|passw|secret|api[_\-]?key|auth|signature|credential)\w*["']?\s*[:=]\s*["']?[^\s"',}&]+["']?"#, "[hidden]"),
        (#"\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b"#, "[address]"),
        // IPv6 and hardware addresses.
        (#"(?<![\w:])([0-9A-Fa-f]{0,4}:){2,7}[0-9A-Fa-f]{0,4}(%\w+)?(?![\w:])"#, "[address]"),
        // "foh-desk.example.com", "console.local:51325", "console:51325".
        (#"\b([A-Za-z0-9_\-]+\.)+[A-Za-z]{2,}(:\d+)?\b"#, "[address]"),
        (#"\b[\w\-]+:\d{4,5}\b"#, "[address]"),
        (#"\b(?=[\w\-]*\d)[\w\-]{24,}"#, "[hidden]"),
        // Anything in quotes is usually something a person typed, such as a clip's name.
        (#"‘.*’"#, "[name]"),
        (#"“[^”]*”"#, "[name]"),
        (#""[^"]*""#, "[name]")
    ]

    /// `names` are the device names Relay knows, which some messages start with.
    static func scrub(_ message: String, names: [String] = []) -> String {
        var text = message
        for name in Set(names).sorted(by: { $0.count > $1.count }) where name.count > 1 {
            text = text.replacingOccurrences(
                of: #"(?<!\w)\#(NSRegularExpression.escapedPattern(for: name))(?!\w)"#, with: "[name]",
                options: [.regularExpression, .caseInsensitive])
        }
        for rule in rules {
            text = text.replacingOccurrences(of: rule.pattern, with: rule.replacement, options: .regularExpression)
        }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(text.prefix(maxLength))
    }
}
