//
//  ResolumeAllLayersView.swift
//  Relay
//
//  The Resolume tile's All layers view: one row per layer with its clip, its state and the
//  time left. For watching only: nothing here sends anything to Resolume.
//

import SwiftUI
import ImageIO

struct ResolumeAllLayersView: View {
    /// The tile's text settings, worked out by `ResolumeModuleView`.
    struct Style {
        var baseFontSize: CGFloat
        var weight: Font.Weight
        var primary: Color
        var secondary: Color
        var capitalize: (String) -> String

        /// Small text stops being readable across a booth, so nothing goes below this.
        static let minimumFontSize: CGFloat = 11

        var nameSize: CGFloat { max(Self.minimumFontSize, baseFontSize * 0.6) }
        var detailSize: CGFloat { max(Self.minimumFontSize, baseFontSize * 0.5) }
    }

    let rows: [ResolumeLayerOverviewRow]
    let hasLayers: Bool
    let outputWarning: String?
    let warningSeconds: Int
    /// The Resolume to load pictures from, or nil for no pictures.
    let thumbnailBase: URL?
    let thumbnailHeight: CGFloat
    let style: Style
    let positionMs: (ResolumeClipSlot) -> Double?

    /// Rows below the visible part of the scrolling list, once it has been scrolled.
    @State private var scrolledRowsBelow: Int?

    private static let fullSpacing: CGFloat = 8
    private static let compactSpacing: CGFloat = 4
    private static let barHeight: CGFloat = 3
    /// Narrower than this, the picture would leave too little room for the clip's name.
    private static let minimumWidthForPictures: CGFloat = 220

    private var fullRowHeight: CGFloat {
        let text = style.nameSize * 1.25 + 2 + style.detailSize * 1.25 + 4 + Self.barHeight
        return (thumbnailBase == nil ? text : max(text, thumbnailHeight)).rounded(.up)
    }

    /// Tall enough for the highlighted time, which has a background.
    private var compactRowHeight: CGFloat { (style.nameSize * 1.25 + 4).rounded(.up) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let outputWarning {
                Label(style.capitalize(outputWarning), systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: style.nameSize, weight: .semibold))
                    .lineLimit(1)
                    .modifier(ResolumeHighlight())
            }
            if rows.isEmpty {
                Text(style.capitalize(hasLayers ? "Nothing playing" : "No layers in this composition"))
                    .font(.system(size: max(Style.minimumFontSize, style.baseFontSize * 0.7)))
                    .foregroundStyle(style.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { geometry in
                    list(in: geometry.size)
                }
            }
        }
    }

    @ViewBuilder
    private func list(in size: CGSize) -> some View {
        switch ResolumeLayerOverview.fit(
            rowCount: rows.count,
            height: size.height,
            fullRowHeight: fullRowHeight,
            compactRowHeight: compactRowHeight,
            fullSpacing: Self.fullSpacing,
            compactSpacing: Self.compactSpacing
        ) {
        case .full:
            VStack(alignment: .leading, spacing: Self.fullSpacing) {
                ForEach(rows, id: \.layerIndex) { row in
                    fullRow(row, width: size.width)
                        .frame(height: fullRowHeight)
                }
            }
        case .compact:
            compactRows
        case .scrolling:
            scrollingRows(in: size)
        }
    }

    private var compactRows: some View {
        VStack(alignment: .leading, spacing: Self.compactSpacing) {
            ForEach(rows, id: \.layerIndex) { row in
                live(row) { compactRow(row, status: $0) }
                    .frame(height: compactRowHeight)
            }
        }
    }

    private func scrollingRows(in size: CGSize) -> some View {
        let footerHeight = (style.detailSize * 1.4).rounded(.up)
        // Whole rows only, so no sliver of the next one shows at the bottom.
        let rowStep = compactRowHeight + Self.compactSpacing
        let wholeRows = max(1, ((size.height - footerHeight + Self.compactSpacing) / rowStep).rounded(.down))
        let listHeight = wholeRows * rowStep - Self.compactSpacing
        let below = scrolledRowsBelow ?? rowsBelow(visibleBottom: listHeight)
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                compactRows
            }
            .onScrollGeometryChange(for: Int.self) { geometry in
                rowsBelow(visibleBottom: geometry.visibleRect.maxY)
            } action: { _, newValue in
                scrolledRowsBelow = newValue
            }
            .frame(height: listHeight)
            // Keeps its place at the end of the list, so the rows don't shift.
            Text(below > 0 ? style.capitalize("\(below) more below") : " ")
                .font(.system(size: style.detailSize, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(style.secondary)
                .lineLimit(1)
                .frame(height: footerHeight, alignment: .bottomLeading)
                .accessibilityHidden(below == 0)
        }
    }

    private func rowsBelow(visibleBottom: CGFloat) -> Int {
        ResolumeLayerOverview.rowsBelow(
            rowCount: rows.count,
            visibleBottom: visibleBottom,
            rowHeight: compactRowHeight,
            spacing: Self.compactSpacing
        )
    }

    // MARK: Rows

    /// Redraws a row as its clip's time runs. Rows with no time to show don't tick.
    @ViewBuilder
    private func live<Row: View>(
        _ row: ResolumeLayerOverviewRow,
        @ViewBuilder content: @escaping (ResolumeLayerStatus) -> Row
    ) -> some View {
        Group {
            if let clip = row.clip, clip.playsOnce, row.offReason == nil {
                TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                    described(row, status: status(of: row), content: content)
                }
            } else {
                described(row, status: status(of: row), content: content)
            }
        }
    }

    private func described<Row: View>(
        _ row: ResolumeLayerOverviewRow,
        status: ResolumeLayerStatus,
        content: (ResolumeLayerStatus) -> Row
    ) -> some View {
        content(status)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(row.spokenDescription(status: status))
    }

    private func status(of row: ResolumeLayerOverviewRow) -> ResolumeLayerStatus {
        row.status(positionMs: row.clip.flatMap(positionMs), warningSeconds: warningSeconds)
    }

    /// The picture stays outside `live`, which rebuilds its content when a row starts or stops
    /// counting down and would lose a picture that can't be loaded again.
    private func fullRow(_ row: ResolumeLayerOverviewRow, width: CGFloat) -> some View {
        HStack(spacing: 10) {
            if let thumbnailBase, width >= Self.minimumWidthForPictures {
                ResolumeThumbnailView(
                    clipID: row.clip?.id,
                    url: row.clip?.thumbnailURL(base: thumbnailBase),
                    version: row.clip?.thumbnailLastUpdate
                )
                .frame(width: thumbnailHeight * 16 / 9, height: thumbnailHeight)
                .opacity(row.offReason == nil ? 1 : 0.4)
            }
            live(row) { fullRowText(row, status: $0) }
        }
    }

    private func fullRowText(_ row: ResolumeLayerOverviewRow, status: ResolumeLayerStatus) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                name(row, status: status, fallback: "Nothing playing")
                HStack(spacing: 4) {
                    Text(style.capitalize(row.layerName))
                        .lineLimit(1)
                    if row.clip != nil, let opacityText = row.opacityText {
                        Text(style.capitalize("· \(opacityText)"))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .font(.system(size: style.detailSize))
                .foregroundStyle(style.secondary)
                if case .ending(_, let progress, let isSoon) = status {
                    progressBar(progress, isSoon: isSoon)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // The second line already says nothing is playing.
            if status != .empty {
                statusLabel(status)
            }
        }
    }

    private func compactRow(_ row: ResolumeLayerOverviewRow, status: ResolumeLayerStatus) -> some View {
        // What doesn't fit is left out whole: "60%" cut to "6" would be wrong.
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                compactText(row, status: status, showsLayer: true).fixedSize()
                compactText(row, status: status, showsLayer: false)
            }
            Spacer(minLength: 0)
            statusLabel(status)
        }
    }

    private func compactText(_ row: ResolumeLayerOverviewRow, status: ResolumeLayerStatus, showsLayer: Bool) -> some View {
        HStack(spacing: 8) {
            // With no clip to name, the layer's own name leads.
            name(row, status: status, fallback: row.layerName)
            if row.clip != nil {
                if showsLayer {
                    Text(style.capitalize(row.layerName))
                        .lineLimit(1)
                }
                if let opacityText = row.shortOpacityText {
                    Text(opacityText)
                        .monospacedDigit()
                        .fixedSize()
                }
            }
        }
        .font(.system(size: style.detailSize))
        .foregroundStyle(style.secondary)
    }

    private func name(_ row: ResolumeLayerOverviewRow, status: ResolumeLayerStatus, fallback: String) -> some View {
        Text(style.capitalize(row.clipName ?? fallback))
            .font(.system(size: style.nameSize, weight: row.clip == nil ? .regular : style.weight))
            .foregroundStyle(row.clip == nil || status.isOff ? style.secondary : style.primary)
            .lineLimit(1)
    }

    @ViewBuilder
    private func statusLabel(_ status: ResolumeLayerStatus) -> some View {
        let label = HStack(spacing: 4) {
            if let systemImage = status.systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: style.detailSize))
            }
            Text(style.capitalize(status.text))
                .monospacedDigit()
                .lineLimit(1)
        }
        .font(.system(size: style.nameSize, weight: .medium))
        .fixedSize()

        if case .ending(_, _, isSoon: true) = status {
            label.modifier(ResolumeHighlight())
        } else {
            label.foregroundStyle(isQuiet(status) ? style.secondary : style.primary)
        }
    }

    /// Loops, stills and empty layers are the background; the rest is worth a look.
    private func isQuiet(_ status: ResolumeLayerStatus) -> Bool {
        switch status {
        case .looping, .on, .empty: return true
        default: return false
        }
    }

    private func progressBar(_ progress: Double, isSoon: Bool) -> some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(style.primary.opacity(0.18))
                Capsule()
                    .fill(isSoon ? Color.orange : style.primary.opacity(0.7))
                    .frame(width: geometry.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: Self.barHeight)
    }
}

/// Dark text on orange: readable on a dark or a light tile, unlike orange text.
private struct ResolumeHighlight: ViewModifier {
    func body(content: Content) -> some View {
        content
            .foregroundStyle(Color.black)
            .padding(.horizontal, 7)
            .padding(.vertical, 1)
            .background(Color.orange, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// A clip's picture in its 16:9 box. Keeps the old picture until a new one has loaded, so a
/// clip change doesn't flash grey.
struct ResolumeThumbnailView: View {
    let clipID: Int64?
    let url: URL?
    /// Resolume's stamp for the picture: the address stays the same when the picture changes.
    let version: String?

    private struct Key: Equatable {
        var clipID: Int64?
        var url: URL?
        var version: String?
    }

    @State private var image: CGImage?
    @State private var imageClipID: Int64?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        ZStack {
            shape.fill(Color.secondary.opacity(0.15))
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
        .accessibilityHidden(true)
        .task(id: Key(clipID: clipID, url: url, version: version)) { await load() }
    }

    private func load() async {
        guard let url else {
            // Resolume stops giving out a clip's picture once another deck is open, so the one
            // already loaded stays while that clip is still on.
            if clipID == nil || clipID != imageClipID { image = nil }
            return
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 4
        let data = try? await URLSession.shared.data(for: request).0
        // A newer clip has taken over this row.
        guard !Task.isCancelled else { return }
        image = data.flatMap(Self.decode)
        imageClipID = image == nil ? nil : clipID
    }

    private static func decode(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
