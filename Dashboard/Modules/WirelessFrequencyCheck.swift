//
//  WirelessFrequencyCheck.swift
//  Relay
//
//  A quick compatibility check of the frequencies the receivers report: two channels too
//  close together, and third-order intermodulation, where two transmitters together create
//  a signal at 2·f1 − f2 that lands on a third channel. It checks the plan that's running;
//  it doesn't scan for open spectrum or pick new frequencies.
//

import Foundation

struct WirelessFrequencyChannel: Equatable {
    let id: String
    let name: String
    let location: String
    /// In kHz, so comparisons are exact.
    let kHz: Int
}

struct WirelessFrequencyConflict: Equatable, Identifiable {
    enum Kind: Equatable {
        /// Two channels closer than the minimum spacing.
        case tooClose(spacingKHz: Int)
        /// `sources` create 2·f1 − f2 within the margin of `victim`.
        case intermod(productKHz: Int)
    }

    let kind: Kind
    /// The channel that gets hit (for too-close pairs, the higher one).
    let victim: WirelessFrequencyChannel
    /// The other channel(s) involved.
    let sources: [WirelessFrequencyChannel]

    var id: String {
        let ids = ([victim.id] + sources.map(\.id)).joined(separator: "|")
        switch kind {
        case .tooClose: return "close|\(ids)"
        case .intermod(let product): return "imd|\(product)|\(ids)"
        }
    }

    var title: String {
        switch kind {
        case .tooClose(let spacing):
            return "\(sources.first?.name ?? "?") and \(victim.name) are \(spacing) kHz apart"
        case .intermod:
            return "\(victim.name) is hit by intermod"
        }
    }

    var detail: String {
        switch kind {
        case .tooClose:
            let names = ([sources.first, victim].compactMap { $0 }).map { "\($0.name) \(WirelessFrequencyCheck.mhzText($0.kHz))" }
            return names.joined(separator: ", ") + "."
        case .intermod(let product):
            guard sources.count == 2 else { return "" }
            return "2 × \(sources[0].name) (\(WirelessFrequencyCheck.mhzText(sources[0].kHz))) − \(sources[1].name) (\(WirelessFrequencyCheck.mhzText(sources[1].kHz))) = \(WirelessFrequencyCheck.mhzText(product)), next to \(victim.name) at \(WirelessFrequencyCheck.mhzText(victim.kHz))."
        }
    }
}

enum WirelessFrequencyCheck {
    /// Digital systems in standard mode want about this much between channels.
    static let defaultMinimumSpacingKHz = 350
    /// How close an intermod product may come to a channel.
    static let defaultIntermodMarginKHz = 100

    /// Reads a frequency label like "554.125 MHz" (or a bare number in MHz or kHz).
    nonisolated static func kHz(fromLabel label: String?) -> Int? {
        guard let label else { return nil }
        let numberText = label.prefix { $0.isNumber || $0 == "." || $0 == " " }.trimmingCharacters(in: .whitespaces)
        guard let value = Double(numberText), value > 0 else { return nil }
        // Wireless mics live between roughly 40 MHz and 2.5 GHz; bigger numbers are kHz.
        return value >= 10_000 ? Int(value.rounded()) : Int((value * 1000).rounded())
    }

    nonisolated static func mhzText(_ kHz: Int) -> String {
        String(format: "%.3f MHz", Double(kHz) / 1000)
    }

    static func conflicts(
        _ channels: [WirelessFrequencyChannel],
        minimumSpacingKHz: Int = defaultMinimumSpacingKHz,
        intermodMarginKHz: Int = defaultIntermodMarginKHz
    ) -> [WirelessFrequencyConflict] {
        let sorted = channels.sorted { ($0.kHz, $0.id) < ($1.kHz, $1.id) }
        var result: [WirelessFrequencyConflict] = []

        // Too close: neighbours in frequency order are enough to find every close pair
        // that matters, but a cluster of three needs every pair inside the window.
        for i in sorted.indices {
            var j = i + 1
            while j < sorted.count, sorted[j].kHz - sorted[i].kHz < minimumSpacingKHz {
                result.append(WirelessFrequencyConflict(
                    kind: .tooClose(spacingKHz: sorted[j].kHz - sorted[i].kHz),
                    victim: sorted[j],
                    sources: [sorted[i]]
                ))
                j += 1
            }
        }

        // Third-order, two transmitters: 2·a − b near any third channel.
        var seenVictims: Set<String> = []
        for a in sorted {
            for b in sorted where b.id != a.id {
                let product = 2 * a.kHz - b.kHz
                // Binary search would be faster; the channel counts here are small.
                for victim in sorted where victim.id != a.id && victim.id != b.id {
                    guard abs(victim.kHz - product) <= intermodMarginKHz else { continue }
                    // One entry per victim and pair of sources.
                    let key = "\(victim.id)|\(a.id)|\(b.id)"
                    guard seenVictims.insert(key).inserted else { continue }
                    result.append(WirelessFrequencyConflict(
                        kind: .intermod(productKHz: product),
                        victim: victim,
                        sources: [a, b]
                    ))
                }
            }
        }
        return result
    }
}
