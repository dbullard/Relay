//
//  ResolumeLayerOverview.swift
//  Relay
//
//  What the Resolume tile's All layers view says about each layer: what is on, whether it is
//  about to end, and whether anything keeps it off the output. No drawing and no networking.
//

import Foundation

/// The one thing a row says about its layer. Reasons a layer is off the output come before
/// what its clip is doing, because a clip can run on a layer nobody can see.
nonisolated enum ResolumeLayerStatus: Equatable {
    case empty
    case bypassed
    case groupBypassed
    /// Another layer or group is soloed, so this one isn't shown.
    case notSoloed
    case paused
    /// A clip that plays once and has reached its last frame.
    case ended
    case ending(timeLeft: String, progress: Double, isSoon: Bool)
    /// Nil when Resolume gives no length.
    case looping(length: String?)
    /// A still, a generator, or anything else without a length.
    case on

    /// The layer can't be seen in the output, whatever its clip is doing.
    var isOff: Bool {
        switch self {
        case .bypassed, .groupBypassed, .notSoloed: return true
        default: return false
        }
    }

    var text: String {
        switch self {
        case .empty: return "Empty"
        case .bypassed: return "Bypassed"
        case .groupBypassed: return "Group bypassed"
        case .notSoloed: return "Not soloed"
        case .paused: return "Paused"
        case .ended: return "Ended"
        case .ending(let timeLeft, _, _): return "\(timeLeft) left"
        case .looping(let length): return length.map { "Loop \($0)" } ?? "Loop"
        case .on: return "On"
        }
    }

    var systemImage: String? {
        switch self {
        case .empty, .on: return nil
        case .bypassed, .groupBypassed, .notSoloed: return "eye.slash"
        case .paused: return "pause.fill"
        case .ended: return "stop.fill"
        case .ending(_, _, let isSoon): return isSoon ? "exclamationmark.triangle.fill" : "clock"
        case .looping: return "repeat"
        }
    }
}

nonisolated struct ResolumeLayerOverviewRow: Equatable {
    /// Why the layer is kept off the output, if it is.
    enum OffReason: Equatable { case bypassed, groupBypassed, notSoloed }

    var layerIndex: Int
    var layerName: String
    var clip: ResolumeClipSlot?
    /// The layer's opacity with its group's taken into account, 0...1.
    var opacity: Double
    var offReason: OffReason?

    var clipName: String? {
        guard let clip else { return nil }
        if !clip.name.isEmpty { return clip.name }
        // A clip from a deck that isn't open has no known slot number.
        return clip.clipIndex > 0 ? "Clip \(clip.clipIndex)" : "Unnamed clip"
    }

    var opacityText: String? { shortOpacityText.map { "\($0) opacity" } }

    /// "60%", or nil at full. Never rounds a visible layer down to 0%.
    var shortOpacityText: String? {
        var percent = Int((opacity * 100).rounded())
        if opacity > 0 { percent = max(percent, 1) }
        return percent >= 100 ? nil : "\(percent)%"
    }

    /// `positionMs` is where the clip is now. `warningSeconds` of 0 turns the warning off.
    func status(positionMs: Double?, warningSeconds: Int) -> ResolumeLayerStatus {
        guard let clip else {
            return offReason == nil ? .empty : offStatus
        }
        if offReason != nil { return offStatus }
        guard let durationMs = clip.durationMs, durationMs > 0 else { return clip.isPaused ? .paused : .on }
        guard clip.playsOnce, let positionMs else {
            return clip.isPaused ? .paused : .looping(length: clip.playsOnce ? nil : ResolumeTimeFormat.string(ms: durationMs))
        }
        let leftMs = durationMs - min(max(0, positionMs), durationMs)
        if leftMs <= Self.endedWithinMs { return .ended }
        if clip.isPaused { return .paused }
        // Rounded up, so it never reads 0:00 while the clip is still running.
        let leftSeconds = (leftMs / 1000).rounded(.up)
        return .ending(
            timeLeft: ResolumeTimeFormat.string(ms: leftSeconds * 1000),
            progress: 1 - leftMs / durationMs,
            isSoon: warningSeconds > 0 && leftSeconds <= Double(warningSeconds)
        )
    }

    /// Less than a frame or two from the end counts as ended.
    private static let endedWithinMs = 50.0

    private var offStatus: ResolumeLayerStatus {
        switch offReason {
        case .bypassed: return .bypassed
        case .groupBypassed: return .groupBypassed
        case .notSoloed: return .notSoloed
        case nil: return .on
        }
    }

    /// The whole row as one sentence for VoiceOver.
    func spokenDescription(status: ResolumeLayerStatus) -> String {
        guard let clipName else {
            let off = status == .empty ? nil : status.text
            return [layerName, "nothing playing", off].compactMap { $0 }.joined(separator: ", ")
        }
        return [layerName, clipName, status.text, opacityText].compactMap { $0 }.joined(separator: ", ")
    }
}

nonisolated enum ResolumeLayerOverview {
    /// Every layer, top layer first as Resolume lists them.
    static func rows(for composition: ResolumeComposition, showsEmpty: Bool) -> [ResolumeLayerOverviewRow] {
        // Solo works between neighbours (checked against Arena 7.29's output): among the layers
        // of one group, and among the groups and ungrouped layers of the composition. Soloing a
        // layer inside a group hides nothing outside it. A bypassed layer's solo still counts.
        let groupedIDs = Set(composition.groups.flatMap(\.layerIDs))
        let soloedIDs = Set(composition.layers.filter(\.isSolo).compactMap(\.id))
        let soloAtTopLevel = composition.groups.contains(where: \.isSolo)
            || composition.layers.contains { layer in layer.isSolo && !(layer.id.map(groupedIDs.contains) ?? false) }
        return composition.layers
            .sorted { $0.index > $1.index }
            .compactMap { layer in
                let clip = layer.currentClip
                guard showsEmpty || clip != nil else { return nil }
                let group = layer.id.flatMap { id in composition.groups.first { $0.layerIDs.contains(id) } }

                let isHiddenBySolo: Bool
                if let group {
                    isHiddenBySolo = (soloAtTopLevel && !group.isSolo)
                        || (!layer.isSolo && !soloedIDs.isDisjoint(with: group.layerIDs))
                } else {
                    isHiddenBySolo = soloAtTopLevel && !layer.isSolo
                }
                let offReason: ResolumeLayerOverviewRow.OffReason?
                if layer.isBypassed {
                    offReason = .bypassed
                } else if group?.isBypassed == true {
                    offReason = .groupBypassed
                } else if isHiddenBySolo {
                    offReason = .notSoloed
                } else {
                    offReason = nil
                }
                return ResolumeLayerOverviewRow(
                    layerIndex: layer.index,
                    layerName: layer.name,
                    clip: clip,
                    opacity: layer.opacity * (group?.opacity ?? 1),
                    offReason: offReason
                )
            }
    }

    /// Why nothing at all reaches the output, or nil.
    static func outputWarning(for composition: ResolumeComposition) -> String? {
        if composition.isBypassed { return "Output is bypassed" }
        if composition.master < 0.005 { return "Master is at 0%" }
        return nil
    }

    enum Fit: Equatable {
        case full
        /// One line per layer, no pictures.
        case compact
        /// Compact rows that scroll, because even those don't all fit.
        case scrolling
    }

    /// The roomiest style in which every row fits.
    static func fit(
        rowCount: Int,
        height: CGFloat,
        fullRowHeight: CGFloat,
        compactRowHeight: CGFloat,
        fullSpacing: CGFloat,
        compactSpacing: CGFloat
    ) -> Fit {
        func needed(_ row: CGFloat, _ spacing: CGFloat) -> CGFloat {
            CGFloat(rowCount) * row + CGFloat(max(0, rowCount - 1)) * spacing
        }
        if needed(fullRowHeight, fullSpacing) <= height { return .full }
        if needed(compactRowHeight, compactSpacing) <= height { return .compact }
        return .scrolling
    }

    /// How many rows are still below what can be seen. A row that is mostly visible counts as seen.
    static func rowsBelow(rowCount: Int, visibleBottom: CGFloat, rowHeight: CGFloat, spacing: CGFloat) -> Int {
        guard rowHeight > 0, visibleBottom.isFinite else { return 0 }
        let seen = Int(((visibleBottom + spacing + rowHeight * 0.25) / (rowHeight + spacing)).rounded(.down))
        return min(max(0, rowCount - max(0, seen)), rowCount)
    }
}
